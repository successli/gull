import AppKit
import Observation
import SwiftUI

/// Z-Library 搜索与下载面板：搜书、筛选格式、选下载目录，下载后直接进书库阅读。
struct ZLibSheetView: View {
    @Bindable private var zlib = ZLibService.shared
    @Bindable private var library = LibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @FocusState private var queryFocused: Bool

    @State private var query = ""
    @State private var format: ZLibFormatFilter = .all
    @State private var selectedDirectory = ""
    @State private var books: [ZLibBook] = []
    @State private var currentPage = 1
    @State private var totalPages = 1
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    @State private var profile: ZLibProfile?
    @State private var profileState: ProfileState = .loading
    @State private var downloadStates: [String: DownloadState] = [:]
    @State private var expandedDescriptions: Set<String> = []
    @State private var searchTask: Task<Void, Never>?
    @State private var directories: [ZLibDirectoryOption] = []

    private enum ProfileState { case loading, ready, failed }

    fileprivate enum DownloadState {
        case idle
        case downloading
        case downloaded(String?)
        case failed(String)
    }

    private var cliMissing: Bool { ZLibService.shared.resolvedCLIPath() == nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchControls
                .padding(.horizontal, 20)
                .padding(.top, 14)
            Divider()
                .padding(.top, 14)
            results
            Divider()
            statusBar
        }
        .frame(width: 780, height: 580)
        .task { await loadProfile() }
        .onAppear {
            syncDirectories()
            queryFocused = true
        }
        .onChange(of: zlib.downloadDirectory) { _, _ in
            syncDirectories()
        }
        .onChange(of: library.folders) { _, _ in
            syncDirectories()
        }
    }

    private func syncDirectories() {
        directories = ZLibService.shared.availableDownloadDirectories(from: library)
        let resolved = ZLibService.shared.resolvedDefaultDownloadDirectory(from: library)
        if selectedDirectory.isEmpty || !directories.contains(where: { $0.path == selectedDirectory }) || selectedDirectory != resolved {
            selectedDirectory = resolved
        }
    }

    // MARK: 顶部栏

    private var header: some View {
        HStack(spacing: 10) {
            Label("Z-Library 搜索与下载", systemImage: "books.vertical")
                .font(.headline)
            quotaBadge
            Spacer()
            Button("设置") { SettingsWindowController.shared.show(nil) }
                .controlSize(.small)
            Button("关闭") { dismiss() }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    @ViewBuilder
    private var quotaBadge: some View {
        switch profileState {
        case .loading:
            ProgressView()
                .controlSize(.small)
        case .ready:
            if let profile {
                Text("今日剩余 \(profile.remaining) / \(profile.total)")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }
        case .failed:
            Button("额度未知 · 点击重试") { Task { await loadProfile() } }
                .controlSize(.small)
                .font(.caption)
                .buttonStyle(.link)
        }
    }

    // MARK: 搜索与筛选

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("输入书名、作者或 ISBN…", text: $query)
                        .textFieldStyle(.plain)
                        .focused($queryFocused)
                        .onSubmit { startSearch(page: 1) }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            queryFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("清空")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }

                Button("搜索") { startSearch(page: 1) }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSearching || query.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            HStack(spacing: 12) {
                Picker("格式", selection: $format) {
                    ForEach([ZLibFormatFilter.all, .epub, .pdf, .mobi]) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 250)
                .onChange(of: format) { _, _ in
                    if hasSearched { startSearch(page: 1) }
                }

                Spacer()

                Text("下载到")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("下载目录", selection: $selectedDirectory) {
                    ForEach(directories, id: \.id) { option in
                        Text(option.label).tag(option.path)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 380)
                .onChange(of: selectedDirectory) { _, newValue in
                    ZLibService.shared.downloadDirectory = newValue
                }
                .help(selectedDirectory)
            }
        }
    }

    // MARK: 结果区

    @ViewBuilder
    private var results: some View {
        Group {
            if cliMissing {
                ContentUnavailableView {
                    Label("未检测到 zlib CLI", systemImage: "terminal")
                } description: {
                    Text("Z-Library 功能依赖 zlib 命令行工具，请先安装并登录，或在设置中填写可执行文件路径（如 ~/.local/bin/zlib）。")
                } actions: {
                    Button("打开设置") { SettingsWindowController.shared.show(nil) }
                }
            } else if isSearching {
                ProgressView("正在搜索 Z-Library…")
            } else if let errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text("搜索失败")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                    HStack {
                        Button("重试") { startSearch(page: currentPage) }
                        Button("打开设置") { SettingsWindowController.shared.show(nil) }
                    }
                }
            } else if !hasSearched {
                ContentUnavailableView {
                    Label("搜索并下载电子书", systemImage: "book")
                } description: {
                    Text("输入书名或作者开始搜索，下载后将自动加入 Folio 书库。")
                }
            } else if books.isEmpty {
                ContentUnavailableView {
                    Label("未找到匹配书籍", systemImage: "magnifyingglass")
                } description: {
                    Text("请尝试更换关键词，或将格式筛选切换为「全部」。")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(books, id: \.id) { book in
                            ZLibBookRow(
                                book: book,
                                state: downloadStates[book.id] ?? .idle,
                                isExpanded: expandedDescriptions.contains(book.id),
                                toggleExpanded: { toggleExpanded(book.id) },
                                download: { download(book) },
                                read: { read(book) },
                                reveal: { reveal(book) }
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 底部状态栏

    private var statusBar: some View {
        HStack {
            Text("CLI: \(ZLibService.shared.resolvedCLIPath() ?? "未检测到") · 代理: \(ZLibService.shared.effectiveProxyDisplay())")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if totalPages > 1 {
                HStack(spacing: 8) {
                    Button("上一页") { startSearch(page: currentPage - 1) }
                        .controlSize(.small)
                        .disabled(isSearching || currentPage <= 1)
                    Text("第 \(currentPage) / \(totalPages) 页")
                        .font(.caption)
                        .monospacedDigit()
                    Button("下一页") { startSearch(page: currentPage + 1) }
                        .controlSize(.small)
                        .disabled(isSearching || currentPage >= totalPages)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: 动作

    private func startSearch(page: Int) {
        let keyword = query.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty, !cliMissing else { return }
        searchTask?.cancel()
        searchTask = Task {
            isSearching = true
            errorMessage = nil
            do {
                let response = try await ZLibService.shared.search(query: keyword, page: page, format: format)
                guard !Task.isCancelled else { return }
                books = response.books
                currentPage = response.page
                totalPages = response.totalPages
                hasSearched = true
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                hasSearched = true
            }
            if !Task.isCancelled { isSearching = false }
        }
    }

    private func loadProfile() async {
        profileState = .loading
        do {
            profile = try await ZLibService.shared.checkProfile()
            profileState = .ready
        } catch {
            profileState = .failed
        }
    }

    private func toggleExpanded(_ id: String) {
        if expandedDescriptions.contains(id) {
            expandedDescriptions.remove(id)
        } else {
            expandedDescriptions.insert(id)
        }
    }

    private func download(_ book: ZLibBook) {
        downloadStates[book.id] = .downloading
        let directory = selectedDirectory
        Task {
            do {
                let path = try await ZLibService.shared.download(book: book, to: directory)
                downloadStates[book.id] = .downloaded(path)
                await loadProfile()
            } catch {
                downloadStates[book.id] = .failed(error.localizedDescription)
            }
        }
    }

    private func read(_ book: ZLibBook) {
        guard case .downloaded(let path) = downloadStates[book.id] else { return }
        if let path, !path.isEmpty {
            library.activePath = path
        }
        dismiss()
    }

    private func reveal(_ book: ZLibBook) {
        guard case .downloaded(let path) = downloadStates[book.id], let path, !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

// MARK: - 书籍行

private struct ZLibBookRow: View {
    let book: ZLibBook
    let state: ZLibSheetView.DownloadState
    let isExpanded: Bool
    let toggleExpanded: () -> Void
    let download: () -> Void
    let read: () -> Void
    let reveal: () -> Void

    private var isDownloaded: Bool {
        if case .downloaded = state { return true }
        return false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZLibCoverView(urlString: book.cover)
                .frame(width: 46, height: 64)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.headline)
                    .lineLimit(2)
                Text(metaLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    formatCapsule
                    if let size = book.size, !size.isEmpty {
                        Text(size)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let rating = book.rating, rating != "0.0", !rating.isEmpty {
                        Label(rating, systemImage: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                if let description = book.plainDescription, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(isExpanded ? "收起" : "展开") { toggleExpanded() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .controlSize(.small)
                }
            }

            Spacer(minLength: 8)

            actionArea
                .frame(width: 112, alignment: .trailing)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if !book.authorDisplay.isEmpty { parts.append(book.authorDisplay) }
        if let publisher = book.publisher, !publisher.isEmpty { parts.append(publisher) }
        if let year = book.year, !year.isEmpty { parts.append(year) }
        if let language = book.language, !language.isEmpty { parts.append(language) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    private var formatCapsule: some View {
        Text(book.formatLabel)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(formatColor, in: Capsule())
    }

    private var formatColor: Color {
        switch (book.fileExtension ?? "").lowercased() {
        case "epub": .blue
        case "pdf": .red
        case "mobi": .orange
        default: .gray
        }
    }

    @ViewBuilder
    private var actionArea: some View {
        switch state {
        case .idle:
            Button("下载") { download() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        case .downloading:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("下载中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .downloaded:
            HStack(spacing: 6) {
                Button("立即阅读") { read() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button {
                    reveal()
                } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.small)
                .help("在 Finder 中显示")
            }
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 4) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .help(message)
                Button("重试") { download() }
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - 封面

private struct ZLibCoverView: View {
    let urlString: String?

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.12))
                    Image(systemName: "book.closed")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 46, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: urlString) {
            guard image == nil, let urlString, let url = URL(string: urlString) else { return }
            do {
                let (data, response) = try await ZLibService.shared.imageSession().data(from: url)
                guard !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200,
                      let decoded = NSImage(data: data) else { return }
                image = decoded
            } catch {
                // 封面加载失败时保留占位图
            }
        }
    }
}
