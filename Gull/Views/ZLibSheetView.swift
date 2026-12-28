import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Z-Library 在线找书面板：搜书、筛选格式、选下载目录（带实时进度），下载后直接进书库阅读；
/// 找书引擎为纯 Swift 原生内置，未登录时直接切入全鼠标配置向导，全程不要求打开终端。
struct ZLibSheetView: View {
    /// 下载后点「立即阅读」的回调；不提供时直接切到书库内该书
    var onOpenDownloadedBook: ((String) -> Void)? = nil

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
    @State private var showsSetup = false
    @State private var healthStatus: ZLibHealthStatus?
    /// 点击书行封面或标题后弹出的「书籍详情与读者书评」
    @State private var selectedDetailBook: ZLibBook?

    private enum ProfileState { case loading, ready, failed }

    /// expected 为 0 表示站点未返回总长度，此时只展示已接收字节
    fileprivate enum DownloadState: Sendable {
        case idle
        case downloading(received: Int64, expected: Int64)
        case downloaded(String?)
        case failed(String)
    }

    /// 明确未登录时，结果区必须停在配置向导
    private var requiresSetup: Bool {
        if case .notLoggedIn = healthStatus { return true }
        return false
    }

    private var showsSetupView: Bool { requiresSetup || showsSetup }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showsSetupView {
                ZLibSetupView(initialStatus: healthStatus) { Task { await finishSetup() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                searchControls
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                Divider()
                    .padding(.top, 14)
                results
                Divider()
            }
            statusBar
        }
        .frame(width: 780, height: 580)
        .task { await refreshHealth() }
        .onAppear {
            syncDirectories()
            queryFocused = !showsSetupView
        }
        .onChange(of: zlib.downloadDirectory) { _, _ in
            syncDirectories()
        }
        .onChange(of: library.folders) { _, _ in
            syncDirectories()
        }
        .sheet(item: $selectedDetailBook) { book in
            ZLibBookDetailSheet(
                book: book,
                state: Binding(
                    get: { downloadStates[book.id] ?? .idle },
                    set: { downloadStates[book.id] = $0 }
                ),
                download: { download(book) },
                read: { read(book) },
                reveal: { reveal(book) }
            )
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
            Label("在线找书 · Z-Library", systemImage: "icloud.and.arrow.down")
                .font(.headline)
            quotaBadge
            Button(showsSetupView ? "返回找书" : "配置向导") { toggleSetup() }
                .buttonStyle(.bordered)
                .help(showsSetupView ? "回到搜书界面" : "可视化配置 Z-Library：导入配置包、账号登录、切换站点")
            Spacer()
            Button("关闭") { dismiss() }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    /// 在搜书界面与配置向导之间切换；返回搜书时撤掉「强制停留在向导」的未登录判定
    private func toggleSetup() {
        if showsSetupView {
            showsSetup = false
            healthStatus = nil
            queryFocused = true
        } else {
            showsSetup = true
        }
    }

    /// 配置成功后回到搜书页并刷新额度
    private func finishSetup() async {
        showsSetup = false
        await refreshHealth()
        if case .ready = healthStatus {
            queryFocused = true
        }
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
                    .background(Color.green.opacity(0.14), in: Capsule())
                    .foregroundStyle(.green)
            }
        case .failed:
            Button("需要配置 · 点击检测") {
                if case .notLoggedIn = healthStatus {
                    showsSetup = true
                } else {
                    Task { await refreshHealth() }
                }
            }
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
            if isSearching {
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
                            .buttonStyle(.borderedProminent)
                        Button("打开配置向导") { showsSetup = true }
                            .buttonStyle(.bordered)
                    }
                }
            } else if !hasSearched {
                ContentUnavailableView {
                    Label("搜索并下载电子书", systemImage: "book")
                } description: {
                    Text("输入书名或作者开始搜索，下载后将自动加入 Gull 书库。")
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
                                showDetail: { selectedDetailBook = book },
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
            Text("原生内置引擎 · 站点: \(zlib.domain) · 代理: \(zlib.effectiveProxyDisplay())")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if !showsSetupView, totalPages > 1 {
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
        guard !keyword.isEmpty else { return }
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
                // 同步刷新健康状态：登录失效时结果区会自动切回配置向导
                await refreshHealth()
            }
            if !Task.isCancelled { isSearching = false }
        }
    }

    private func refreshHealth() async {
        profileState = .loading
        let status = await ZLibService.shared.diagnose()
        healthStatus = status
        switch status {
        case let .ready(loadedProfile, _):
            profile = loadedProfile
            profileState = .ready
        default:
            profile = nil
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
        let bookID = book.id
        let directory = selectedDirectory
        downloadStates[bookID] = .downloading(received: 0, expected: 0)
        let updateProgress: @MainActor (Int64, Int64) -> Void = { received, expected in
            downloadStates[bookID] = .downloading(received: received, expected: expected)
        }
        Task { @MainActor in
            do {
                let path = try await ZLibService.shared.download(book: book, to: directory) { received, expected in
                    Task { @MainActor in
                        updateProgress(received, expected)
                    }
                }
                guard !Task.isCancelled else { return }
                downloadStates[bookID] = .downloaded(path)
                await refreshHealth()
            } catch {
                guard !Task.isCancelled else { return }
                downloadStates[bookID] = .failed(error.localizedDescription)
            }
        }
    }

    private func read(_ book: ZLibBook) {
        // 先收起详情弹窗，再关闭找书面板，避免两层 sheet 同时关闭时残留
        selectedDetailBook = nil
        guard case .downloaded(let path) = downloadStates[book.id] else { return }
        if let path, !path.isEmpty {
            if let onOpenDownloadedBook {
                onOpenDownloadedBook(path)
            } else {
                library.activePath = path
            }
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
    let showDetail: () -> Void
    let download: () -> Void
    let read: () -> Void
    let reveal: () -> Void

    @State private var isTitleHovered = false

    /// 未完成下载时不允许重复点击下载，避免同一本书并发下载
    private var isDownloading: Bool {
        if case .downloading = state { return true }
        return false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { showDetail() } label: {
                ZLibCoverView(urlString: book.cover)
            }
            .buttonStyle(.plain)
            .help("查看详情与读者书评")

            VStack(alignment: .leading, spacing: 4) {
                Button { showDetail() } label: {
                    Text(book.name)
                        .font(.headline)
                        .foregroundStyle(isTitleHovered ? Color.accentColor : Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isTitleHovered = $0 }
                .help("查看详情与读者书评")
                Text(metaLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    formatCapsule
                    if !sizeLabel.isEmpty {
                        Text(sizeLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let rating = ZLibDisplayText.positiveRating(book.rating) {
                        Label(rating, systemImage: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                if !descriptionText.isEmpty {
                    Text(descriptionText)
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

            ZLibDownloadActionView(state: state, compact: true, download: download, read: read, reveal: reveal)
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
        let parts = ZLibDisplayText.metaParts(author: book.authors, publisher: book.publisher, year: book.year, language: book.language)
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    private var sizeLabel: String {
        let trimmed = (book.size ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed
    }

    private var descriptionText: String {
        ZLibDisplayText.plainText(book.description)
    }

    private var formatCapsule: some View {
        Text(ZLibDisplayText.formatLabel(book.fileExtension))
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
}

// MARK: - 下载操作与实时进度（书行与详情页共用）

private struct ZLibDownloadActionView: View {
    let state: ZLibSheetView.DownloadState
    /// 书行内只放图标，详情页放完整文字
    var compact = true
    let download: () -> Void
    let read: () -> Void
    let reveal: () -> Void

    var body: some View {
        switch state {
        case .idle:
            Button(compact ? "下载" : "下载本书") { download() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        case let .downloading(received, expected):
            ZLibDownloadProgressView(received: received, expected: expected, compact: compact)
        case let .downloaded(path):
            HStack(spacing: 6) {
                if let path, !path.isEmpty {
                    Button("立即阅读") { read() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                } else {
                    Label("已下载", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button { reveal() } label: {
                    if compact {
                        Image(systemName: "folder")
                    } else {
                        Label("访达显示", systemImage: "folder")
                    }
                }
                .controlSize(.small)
                .disabled(path == nil || path?.isEmpty == true)
                .help("在 Finder 中显示")
            }
        case let .failed(message):
            VStack(alignment: .trailing, spacing: 4) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .multilineTextAlignment(compact ? .trailing : .leading)
                    .help(message)
                Button("重试") { download() }
                    .controlSize(.small)
            }
        }
    }
}

private struct ZLibDownloadProgressView: View {
    let received: Int64
    let expected: Int64
    var compact = true

    /// 站点未返回总长度时为 nil
    private var fraction: Double? {
        guard expected > 0 else { return nil }
        return min(max(Double(received) / Double(expected), 0), 1)
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    private var progressText: String {
        guard let fraction else { return "已接收 \(Self.bytes(received))" }
        let percent = Int((fraction * 100).rounded())
        let receivedText = Self.bytes(received)
        guard !compact else { return "\(percent)% · \(receivedText)" }
        return "\(percent)% · \(receivedText) / \(Self.bytes(expected))"
    }

    var body: some View {
        Group {
            if let fraction {
                if compact {
                    VStack(alignment: .trailing, spacing: 3) {
                        ProgressView(value: fraction)
                            .controlSize(.small)
                        Text(progressText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView(value: fraction)
                            .controlSize(.small)
                            .frame(width: 220)
                        Text(progressText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progressText)
                        .font(compact ? .caption2 : .caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - 书籍详情与读者书评

private struct ZLibBookDetailSheet: View {
    let book: ZLibBook
    @Binding var state: ZLibSheetView.DownloadState
    let download: () -> Void
    let read: () -> Void
    let reveal: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// 详情接口补全的详尽信息；请求失败或无 hash 时为 nil，界面回退到搜索结果字段
    @State private var detail: ZLibraryBook?
    @State private var commentsState: CommentsState = .loading

    private enum CommentsState {
        case loading
        case loaded(ZLibraryCommentsResponse)
        case failed(String)
    }

    private var info: ZLibBookDetailInfo {
        ZLibBookDetailInfo(book: book, detail: detail)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("书籍详情")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    metadata
                    descriptionSection
                    Divider()
                    commentsSection
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 640, height: 700)
        // 详情与书评并行加载：两个独立的 .task 互不阻塞
        .task(id: book.id) { await loadDetail() }
        .task(id: book.id) { await loadComments() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 20) {
            ZLibCoverView(urlString: info.coverURL, width: 150, height: 212, cornerRadius: 10)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 12) {
                Text(info.title)
                    .font(.title2.weight(.bold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(info.author)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(info.format.isEmpty ? "未知格式" : info.format)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.blue, in: Capsule())
                    if !info.size.isEmpty {
                        Text(info.size)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let rating = info.rating {
                        Label(rating, systemImage: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                if let detail, detail.isSupportedByGull == false {
                    Text("该格式暂不支持在 Gull 内直接阅读，但可以下载后用其他应用打开。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ZLibDownloadActionView(state: state, compact: false, download: download, read: read, reveal: reveal)
            }
        }
    }

    private var metadata: some View {
        let items = info.metadataItems
        return Group {
            if !items.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(maximum: 300), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(items, id: \.label) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .leading)
                            Text(item.value)
                                .font(.callout)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder
    private var descriptionSection: some View {
        if !info.description.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("内容简介")
                    .font(.headline)
                Text(info.description)
                    .font(.callout)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch commentsState {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载读者书评…")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            case let .loaded(response):
                if response.commentsDisabled {
                    commentNote(icon: "speaker.slash", text: "这本书在站点上已关闭读者评论。")
                } else if response.threads.isEmpty {
                    commentNote(icon: "text.bubble", text: "还没有读者留下书评。")
                } else {
                    Text("读者书评（\(response.count)）")
                        .font(.headline)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(response.threads) { thread in
                            ZLibCommentView(comment: thread.comment)
                            ForEach(thread.replies) { reply in
                                ZLibCommentView(comment: reply)
                                    .padding(.leading, 32)
                            }
                        }
                    }
                }
            case let .failed(message):
                VStack(alignment: .leading, spacing: 8) {
                    Text("书评加载失败：\(message)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("重试") { Task { await loadComments() } }
                        .controlSize(.small)
                }
            }
        }
    }

    private func commentNote(icon: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("读者书评")
                .font(.headline)
            Label(text, systemImage: icon)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func loadDetail() async {
        guard let hash = book.hash, !hash.isEmpty, detail == nil else { return }
        do {
            let loaded = try await ZLibService.shared.fetchBookDetail(id: book.id, hash: hash)
            guard !Task.isCancelled else { return }
            detail = loaded
        } catch {
            // 详情补全失败时保留搜索结果已有字段，不打断阅读
        }
    }

    private func loadComments() async {
        commentsState = .loading
        do {
            let response = try await ZLibService.shared.fetchComments(bookId: book.id)
            guard !Task.isCancelled else { return }
            commentsState = .loaded(response)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            commentsState = .failed(error.localizedDescription)
        }
    }
}

private struct ZLibCommentView: View {
    let comment: ZLibraryComment

    private var initial: String {
        let trimmed = comment.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "?" : String(trimmed.prefix(1)).uppercased()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(initial)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26, height: 26)
                .background(Color.accentColor.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(comment.userName)
                        .font(.caption.weight(.semibold))
                    if !comment.displayDate.isEmpty {
                        Text(comment.displayDate)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(comment.text)
                    .font(.callout)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 详情页展示信息：详情接口返回的详尽字段优先，缺失时回退到搜索结果已有字段
private struct ZLibBookDetailInfo {
    var title: String
    var author: String
    var publisher: String
    var year: String
    var language: String
    var pages: String
    var format: String
    var size: String
    var isbn: String
    var series: String
    var rating: String?
    var description: String
    var coverURL: String?

    init(book: ZLibBook, detail: ZLibraryBook?) {
        let searchAuthor = ZLibDisplayText.joinedAuthors(book.authors)
        let detailAuthor = ZLibDisplayText.trimmed(detail?.author)
        let detailCover = ZLibDisplayText.trimmed(detail?.coverURL)

        title = ZLibDisplayText.trimmed(detail?.title).isEmpty ? book.name : ZLibDisplayText.trimmed(detail?.title)
        author = ZLibDisplayText.prefer(detailAuthor, searchAuthor)
        publisher = ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.publisher), ZLibDisplayText.trimmed(book.publisher))
        year = ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.year), ZLibDisplayText.trimmed(book.year))
        language = ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.language), ZLibDisplayText.trimmed(book.language))
        pages = ZLibDisplayText.trimmed(detail?.pages)
        format = ZLibDisplayText.formatLabel(ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.fileExtension), ZLibDisplayText.trimmed(book.fileExtension)))
        size = ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.displaySize), ZLibDisplayText.trimmed(book.size))
        isbn = ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.isbn), ZLibDisplayText.trimmed(book.isbn))
        series = ZLibDisplayText.trimmed(detail?.series)
        rating = ZLibDisplayText.positiveRating(detail?.displayRating) ?? ZLibDisplayText.positiveRating(book.rating)
        description = ZLibDisplayText.plainText(ZLibDisplayText.prefer(ZLibDisplayText.trimmed(detail?.description), ZLibDisplayText.trimmed(book.description)))
        coverURL = detailCover.isEmpty ? book.cover : detailCover
    }

    var metadataItems: [(label: String, value: String)] {
        [
            ("出版社", publisher),
            ("出版年份", year),
            ("语言", language),
            ("页数", pages),
            ("格式", format),
            ("体积", size),
            ("ISBN", isbn),
            ("丛书", series),
        ]
        .filter { !$0.value.isEmpty }
    }
}

/// 展示用纯函数：HTML 转纯文本、字段取舍与格式化
private enum ZLibDisplayText {
    static func trimmed(_ raw: String?) -> String {
        (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 首选值为空时回退到备用值
    static func prefer(_ preferred: String, _ fallback: String) -> String {
        preferred.isEmpty ? fallback : preferred
    }

    static func joinedAuthors(_ authors: [String]?) -> String {
        (authors ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "、")
    }

    static func formatLabel(_ raw: String?) -> String {
        let ext = trimmed(raw)
        return ext.isEmpty ? "" : ext.uppercased()
    }

    /// 仅当确有 HTML 标签时才转换，纯文本原样保留
    static func plainText(_ raw: String?) -> String {
        let source = trimmed(raw)
        guard source.contains("<"), source.contains(">") else { return source }
        return ZLibraryHTMLText.htmlToPlainText(source)
    }

    static func positiveRating(_ raw: String?) -> String? {
        let value = trimmed(raw)
        guard !value.isEmpty, let number = Double(value), number > 0 else { return nil }
        return String(format: "%.1f", number)
    }

    static func metaParts(author: [String]?, publisher: String?, year: String?, language: String?) -> [String] {
        let authorText = joinedAuthors(author)
        var parts: [String] = []
        if !authorText.isEmpty { parts.append(authorText) }
        let publisherText = trimmed(publisher)
        if !publisherText.isEmpty { parts.append(publisherText) }
        let yearText = trimmed(year)
        if !yearText.isEmpty { parts.append(yearText) }
        let languageText = trimmed(language)
        if !languageText.isEmpty { parts.append(languageText) }
        return parts
    }
}

// MARK: - 封面

private struct ZLibCoverView: View {
    let urlString: String?
    var width: CGFloat = 46
    var height: CGFloat = 64
    var cornerRadius: CGFloat = 6

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(Color.secondary.opacity(0.12))
                    Image(systemName: "book.closed")
                        .font(.system(size: min(width, height) * 0.28, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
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

// MARK: - 镜像站点探测结果的中文文案

extension ZLibraryMirrorStatus {
    /// 供配置向导与设置页共用的中文一句话结论
    var zlibProbeTitle: String {
        switch status {
        case .healthy: "站点可用"
        case .challenged: "需要人机验证"
        case .diamwallBlocked: "被站点拦截"
        case .redirectLoop: "跳转异常"
        case .httpError: "站点响应异常"
        case .networkError: "网络错误"
        case .invalidDomain: "域名无效"
        }
    }
}

// MARK: - 文件面板辅助（复用于找书向导与设置页）

enum ZLibConfigPanelHelper {
    /// 弹出保存面板导出 `.gull-zlib` 配置包，返回结果提示（是否成功, 文案）；用户取消时为 nil
    static func exportBundle(includeProxy: Bool) -> (ok: Bool, message: String)? {
        let data: Data
        do {
            data = try ZLibService.shared.exportConfigBundleData(includeProxy: includeProxy)
        } catch {
            return (false, error.localizedDescription)
        }
        let panel = NSSavePanel()
        panel.title = "导出 Z-Library 找书配置包"
        panel.message = "配置包包含当前登录凭证，仅通过隔空投送发给家人电脑导入，用完建议删除。"
        panel.nameFieldStringValue = "Gull-ZLib-Config.gull-zlib"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return (true, "已导出配置包：\(url.lastPathComponent)")
        } catch {
            return (false, "保存配置包失败：\(error.localizedDescription)")
        }
    }

    /// 弹出打开面板导入 `.gull-zlib`、`.folio-zlib` 或 `.json` 配置包
    static func importBundle() -> (ok: Bool, message: String)? {
        let panel = NSOpenPanel()
        panel.title = "导入 Z-Library 找书配置包"
        panel.message = "选择从已配置好的电脑导出的 Gull-ZLib-Config.gull-zlib 文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "gull-zlib") ?? .data,
            UTType(filenameExtension: "folio-zlib") ?? .data,
            .json,
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let data = try Data(contentsOf: url)
            let files = try ZLibService.shared.importConfigBundleData(data, applyProxy: true)
            return (true, "已导入 \(files.joined(separator: "、"))，正在自动检测连接…")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// 弹出打开面板选择浏览器导出的 Netscape 格式 Cookie 文本文件（.txt）；用户取消时为 nil
    static func importCookieFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "导入浏览器 Cookie 文件"
        panel.message = "选择在浏览器登录 Z-Library 后导出的 Cookie 文本文件（Netscape 格式，.txt）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .data]
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

// MARK: - 零终端可视化配置向导

struct ZLibSetupView: View {
    var initialStatus: ZLibHealthStatus?
    var onConfigured: (() -> Void)?

    @Bindable private var zlib = ZLibService.shared
    @State private var status: ZLibHealthStatus?
    @State private var isChecking = false
    @State private var includeProxyOnExport = false
    @State private var feedback: (ok: Bool, text: String)?

    // 方式二：账号密码与 Cookie 导入
    @State private var email = ""
    @State private var password = ""
    @State private var isLoggingIn = false
    @State private var isImportingCookie = false

    // 方式三：站点域名与连通性测试
    @State private var domainInput = ""
    @State private var isProbing = false
    @State private var probeResult: ZLibraryMirrorStatus?

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDomainInput: String { domainInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusCard
                if let feedback {
                    feedbackBanner(feedback)
                }

                configBundleCard
                loginCard
                mirrorCard
            }
            .padding(20)
        }
        .onAppear {
            if status == nil { status = initialStatus }
            if domainInput.isEmpty { domainInput = zlib.domain }
        }
        .onChange(of: initialStatus) { _, newValue in
            if let newValue { status = newValue }
        }
        .onChange(of: zlib.domain) { _, newValue in
            domainInput = newValue
        }
    }

    // MARK: 状态一览

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("当前找书状态", systemImage: "stethoscope")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await runCheck(notifyOnReady: false) }
                } label: {
                    if isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("检测连接", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isChecking)
            }

            HStack(spacing: 10) {
                statusBadge(title: "找书引擎", value: "原生内置", ok: true)
                statusBadge(title: "当前站点", value: zlib.domain, ok: siteOK)
                statusBadge(title: "登录状态", value: loginStatusLabel, ok: status?.isReady == true)
            }

            if let status {
                Text(status.advice)
                    .font(.caption)
                    .foregroundStyle(status.isReady ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(ZLibSetupCardStyle())
    }

    /// 站点探测显示「可用」时亮绿灯；其余状态不亮红灯，避免未探测时误导
    private var siteOK: Bool {
        guard let probeResult else { return true }
        return probeResult.status == .healthy
    }

    private var loginStatusLabel: String {
        switch status {
        case let .ready(profile, _): "今日剩余 \(profile.remaining)/\(profile.total)"
        case .notLoggedIn: "未登录"
        case .networkIssue: "网络异常"
        case .failed: "检测失败"
        case nil: zlib.isSignedIn ? "已登录 · 待检测" : "待检测"
        }
    }

    private func statusBadge(title: String, value: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Circle()
                    .fill(ok ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(value)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func feedbackBanner(_ feedback: (ok: Bool, text: String)) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: feedback.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(feedback.ok ? Color.green : Color.orange)
            Text(feedback.text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (feedback.ok ? Color.green : Color.orange).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    // MARK: 方式一：一键导入 / 导出配置包

    private var configBundleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("方式一：一键导入 / 导出配置包", systemImage: "shippingbox")
                    .font(.headline)
                Text("最推荐给家人 · 10 秒完成")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            Text("在已配好找书的电脑点「导出配置包」，隔空投送到新电脑后点「导入配置包」即可自动写入登录态、复测连接并回到搜书页，全程不用命令行。配置包含登录凭证，用完建议删除。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    if let res = ZLibConfigPanelHelper.importBundle() {
                        feedback = (res.ok, res.message)
                        if res.ok {
                            Task { await runCheck(notifyOnReady: true) }
                        }
                    }
                } label: {
                    Label("导入配置包…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    if let res = ZLibConfigPanelHelper.exportBundle(includeProxy: includeProxyOnExport) {
                        feedback = (res.ok, res.message)
                    }
                } label: {
                    Label("导出配置包…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)

                Spacer()

                Toggle("附带本机代理地址", isOn: $includeProxyOnExport)
                    .font(.caption)
                    .help("默认关闭：让新电脑自动跟随自己的系统代理，避免端口不一致")
            }
        }
        .modifier(ZLibSetupCardStyle())
    }

    // MARK: 方式二：直接登录或导入浏览器 Cookie

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("方式二：账号密码登录 / 导入浏览器 Cookie", systemImage: "person.badge.key")
                .font(.headline)

            Text("使用独立账号或原登录态过期时，可直接在此登录；若遇到反爬人机验证，也可在浏览器登录后导出 Netscape 格式 Cookie 文件（.txt）一键导入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("账号邮箱")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 68, alignment: .leading)
                    TextField("example@email.com", text: $email)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("密码")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    SecureField("输入 Z-Library 登录密码", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await performLogin() } }
                }
                GridRow {
                    Text("代理地址")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("留空自动跟随系统代理（当前：\(zlib.effectiveProxyDisplay())）", text: $zlib.proxyURL)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await performLogin() }
                } label: {
                    if isLoggingIn {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在登录…")
                        }
                    } else {
                        Label("登录并测试", systemImage: "checkmark.shield")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoggingIn || isImportingCookie || trimmedEmail.isEmpty || password.isEmpty)

                Button {
                    Task { await performCookieImport() }
                } label: {
                    if isImportingCookie {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("正在导入…")
                        }
                    } else {
                        Label("导入浏览器 Cookie…", systemImage: "doc.text")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isLoggingIn || isImportingCookie)

                Spacer()

                if zlib.isSignedIn {
                    Button("退出当前账号") {
                        Task { await performLogout() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoggingIn || isImportingCookie)
                }
            }
        }
        .modifier(ZLibSetupCardStyle())
    }

    // MARK: 方式三：站点域名与连通性测试

    private var mirrorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("方式三：站点域名与连通性检测", systemImage: "globe")
                .font(.headline)

            Text("如当前镜像无法访问，可从候选列表中切换，或输入新的 HTTPS 域名后点击「检测并使用」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("https://z-lib.gd", text: $domainInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await performProbe() } }

                Menu {
                    ForEach(zlib.allKnownDomains, id: \.self) { candidate in
                        Button(candidate) {
                            domainInput = candidate
                            zlib.setAndSaveDomain(candidate)
                        }
                    }
                } label: {
                    Label("候选站点", systemImage: "chevron.down")
                }
                .menuStyle(.borderedButton)
                .fixedSize()

                Button {
                    Task { await performProbe() }
                } label: {
                    if isProbing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("检测并使用")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isProbing || trimmedDomainInput.isEmpty)
            }

            if let probeResult {
                HStack(spacing: 6) {
                    Circle()
                        .fill(probeResult.status == .healthy ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text("\(probeResult.domain)：\(probeResult.zlibProbeTitle)\(probeResult.detail.isEmpty ? "" : "（\(probeResult.detail)）")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .modifier(ZLibSetupCardStyle())
    }

    // MARK: 动作

    private func runCheck(notifyOnReady: Bool) async {
        isChecking = true
        defer { isChecking = false }
        let result = await ZLibService.shared.diagnose()
        status = result
        switch result {
        case let .ready(profile, domain):
            feedback = (true, "连接正常（\(domain)），今日剩余 \(profile.remaining) / \(profile.total) 本。")
            if notifyOnReady {
                onConfigured?()
            }
        default:
            feedback = (false, result.advice)
        }
    }

    private func performLogin() async {
        isLoggingIn = true
        defer { isLoggingIn = false }
        do {
            try await ZLibService.shared.login(email: trimmedEmail, password: password, domain: nil)
            password = ""
            feedback = (true, "登录成功，正在验证当日额度…")
            await runCheck(notifyOnReady: true)
        } catch {
            feedback = (false, error.localizedDescription)
        }
    }

    private func performCookieImport() async {
        guard let url = ZLibConfigPanelHelper.importCookieFile() else { return }
        isImportingCookie = true
        defer { isImportingCookie = false }
        do {
            _ = try await ZLibService.shared.importCookieFile(at: url, domain: nil)
            feedback = (true, "Cookie 导入成功，正在验证当日额度…")
            await runCheck(notifyOnReady: true)
        } catch {
            // 导入失败时给出可操作的下一步，而不是只丢一行英文报错
            feedback = (false, "Cookie 导入失败：\(error.localizedDescription) 请确认选的是浏览器导出的 Netscape 格式 .txt 文件，且其中包含当前站点的登录 Cookie。")
        }
    }

    private func performProbe() async {
        let raw = trimmedDomainInput
        guard !raw.isEmpty else { return }
        isProbing = true
        defer { isProbing = false }
        let result = await ZLibService.shared.probeMirror(raw)
        probeResult = result
        switch result.status {
        case .healthy:
            zlib.setAndSaveDomain(result.domain)
            feedback = (true, "站点可用，已切换到 \(result.domain)，正在检测连接…")
            await runCheck(notifyOnReady: true)
        case .challenged, .diamwallBlocked:
            feedback = (false, "\(result.zlibProbeTitle)：该站点触发了反爬验证。可换一个镜像站点重试，或先用浏览器在该站点完成人机验证，再用「导入浏览器 Cookie…」登录。")
        default:
            feedback = (false, "\(result.zlibProbeTitle)，未能使用 \(raw)。请检查域名拼写与网络代理，或换一个镜像站点重试。")
        }
    }

    private func performLogout() async {
        await ZLibService.shared.logout()
        status = .notLoggedIn(message: "已退出登录")
        feedback = (true, "已退出当前 Z-Library 账号。")
    }
}

/// 向导卡片统一描边、底色与内边距的样式修饰器
private struct ZLibSetupCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1))
    }
}
