import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Z-Library 在线找书面板：搜书、筛选格式、选下载目录，下载后直接进书库阅读；
/// 未安装引擎或未登录时直接切入全鼠标配置向导，不再要求打开终端。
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
    @State private var lastSearchError: ZLibError?
    @State private var profile: ZLibProfile?
    @State private var profileState: ProfileState = .loading
    @State private var downloadStates: [String: DownloadState] = [:]
    @State private var expandedDescriptions: Set<String> = []
    @State private var searchTask: Task<Void, Never>?
    @State private var directories: [ZLibDirectoryOption] = []
    @State private var showsSetup = false
    @State private var healthStatus: ZLibHealthStatus?

    private enum ProfileState { case loading, ready, failed }

    fileprivate enum DownloadState {
        case idle
        case downloading
        case downloaded(String?)
        case failed(String)
    }

    private var cliMissing: Bool { ZLibService.shared.resolvedCLIPath() == nil }

    /// 没装引擎或明确未登录时，结果区必须停在配置向导
    private var requiresSetup: Bool {
        if cliMissing { return true }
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
            if !cliMissing {
                Button(showsSetupView ? "返回找书" : "配置向导") { toggleSetup() }
                    .buttonStyle(.bordered)
                    .help(showsSetupView ? "回到搜书界面" : "可视化配置 Z-Library：导入配置包、账号登录、检测连接")
            }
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
                            .buttonStyle(.borderedProminent)
                        Button("打开配置向导") { showsSetup = true }
                            .buttonStyle(.bordered)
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
            Text("引擎: \(cliStatusSummary) · 代理: \(zlib.effectiveProxyDisplay())")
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

    private var cliStatusSummary: String {
        if zlib.isUsingBundledCLI { return "内置已就绪" }
        return zlib.resolvedCLIPath() ?? "未检测到"
    }

    // MARK: 动作

    private func startSearch(page: Int) {
        let keyword = query.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty, !cliMissing else { return }
        searchTask?.cancel()
        searchTask = Task {
            isSearching = true
            errorMessage = nil
            lastSearchError = nil
            do {
                let response = try await ZLibService.shared.search(query: keyword, page: page, format: format)
                guard !Task.isCancelled else { return }
                books = response.books
                currentPage = response.page
                totalPages = response.totalPages
                hasSearched = true
            } catch is CancellationError {
            } catch let zError as ZLibError {
                guard !Task.isCancelled else { return }
                lastSearchError = zError
                errorMessage = zError.localizedDescription
                if case .notLoggedIn = zError {
                    healthStatus = .notLoggedIn(message: zError.localizedDescription)
                }
                hasSearched = true
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                hasSearched = true
            }
            if !Task.isCancelled { isSearching = false }
        }
    }

    private func refreshHealth() async {
        profileState = .loading
        let status = await ZLibService.shared.diagnose()
        healthStatus = status
        switch status {
        case let .ready(loadedProfile, _, _):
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
        downloadStates[book.id] = .downloading
        let directory = selectedDirectory
        Task {
            do {
                let path = try await ZLibService.shared.download(book: book, to: directory)
                downloadStates[book.id] = .downloaded(path)
                await refreshHealth()
            } catch {
                downloadStates[book.id] = .failed(error.localizedDescription)
            }
        }
    }

    private func read(_ book: ZLibBook) {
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

// MARK: - 配置包文件面板辅助（复用于找书向导与设置页）

enum ZLibConfigPanelHelper {
    /// 弹出保存面板导出 `.folio-zlib` 配置包，返回结果提示（是否成功, 文案）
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
        panel.nameFieldStringValue = "Folio-ZLib-Config.folio-zlib"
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

    /// 弹出打开面板导入 `.folio-zlib` 或 `.json` 配置包
    static func importBundle() -> (ok: Bool, message: String)? {
        let panel = NSOpenPanel()
        panel.title = "导入 Z-Library 找书配置包"
        panel.message = "选择从已配置好的电脑导出的 Folio-ZLib-Config.folio-zlib 文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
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

    /// 弹出文件面板安装本地 `zlib` 可执行文件到 `~/.local/bin/zlib`
    static func installCLI() -> (ok: Bool, message: String)? {
        let panel = NSOpenPanel()
        panel.title = "选择 zlib 命令行程序"
        panel.message = "选择已下载的 zlib 可执行文件，Folio 会自动复制到 ~/.local/bin/zlib 并赋予执行权限"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let dest = try ZLibService.shared.installCLIFromFile(url)
            return (true, "已安装找书引擎到 \(dest)")
        } catch {
            return (false, error.localizedDescription)
        }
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

    // 账号密码表单
    @State private var email = ""
    @State private var password = ""
    @State private var customDomain = ""
    @State private var useEAPI = false
    @State private var showMoreLoginOptions = false
    @State private var isLoggingIn = false
    @State private var copiedInstallHint = false

    private var cliPath: String? { zlib.resolvedCLIPath() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusCard
                if let feedback {
                    HStack(spacing: 8) {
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

                if cliPath == nil {
                    cliInstallCard
                }

                configBundleCard
                loginCard

                if cliPath != nil {
                    cliInstallCard
                }
            }
            .padding(20)
        }
        .onAppear {
            if status == nil { status = initialStatus }
        }
        .onChange(of: initialStatus) { _, newValue in
            if let newValue { status = newValue }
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
                statusBadge(
                    title: "找书引擎",
                    value: zlib.isUsingBundledCLI ? "内置已就绪" : (cliPath != nil ? "已安装" : "未安装"),
                    ok: cliPath != nil
                )
                statusBadge(
                    title: "网络代理",
                    value: zlib.effectiveProxyDisplay(),
                    ok: true
                )
                statusBadge(
                    title: "登录状态",
                    value: loginStatusLabel,
                    ok: status?.isReady == true
                )
            }

            if let status {
                Text(status.advice)
                    .font(.caption)
                    .foregroundStyle(status.isReady ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1))
    }

    private var loginStatusLabel: String {
        switch status {
        case let .ready(profile, _, _): "剩余 \(profile.remaining)/\(profile.total)"
        case .notLoggedIn: "未登录"
        case .networkIssue: "网络异常"
        case .cliMissing: "缺少引擎"
        case .failed: "检测失败"
        case nil: "待检测"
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

    // MARK: 方案一：一键导出／导入配置包

    private var configBundleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("方式一：一键导入 / 导出配置包", systemImage: "shippingbox")
                    .font(.headline)
                Text("推荐给家人 · 10 秒完成")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            Text("在已配好找书的电脑点「导出配置包」，隔空投送到新电脑后点「导入配置包」即可自动写入登录态并开始搜书，全程不用命令行。配置包含登录凭证，用完建议删除。")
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
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1))
    }

    // MARK: 方案二：App 内账号密码登录

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("方式二：直接登录 Z-Library 账号", systemImage: "person.badge.key")
                .font(.headline)

            Text("如果使用独立账号，或原登录态已过期，可以直接在这里填写账号与代理完成登录。")
                .font(.caption)
                .foregroundStyle(.secondary)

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

            DisclosureGroup("更多登录选项（自定义域名 / EAPI）", isExpanded: $showMoreLoginOptions) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("登录域名")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .leading)
                        TextField("留空自动探测（如 https://z-library.sk）", text: $customDomain)
                            .textFieldStyle(.roundedBorder)
                    }
                    Toggle("使用移动端 EAPI 接口模式（网页验证困难时可开启）", isOn: $useEAPI)
                        .font(.caption)
                }
                .padding(.top, 6)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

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
                .disabled(isLoggingIn || cliPath == nil || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)

                if status?.isReady == true {
                    Button("退出当前账号") {
                        Task { await performLogout() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoggingIn)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1))
    }

    // MARK: 方案三：兜底导入 CLI 程序

    private var cliInstallCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(cliPath == nil ? "缺少找书引擎（zlib）" : "高级：找书引擎路径", systemImage: "terminal")
                .font(.subheadline.weight(.semibold))
            Text(cliPath == nil
                 ? "当前安装包未内置 zlib 程序。建议直接安装官方打包的 Folio-macOS14-arm64.dmg，或点下方按钮导入本机已有的 zlib 文件。"
                 : "当前使用：\(zlib.isUsingBundledCLI ? "Folio 内置 zlib 引擎" : (cliPath ?? ""))。如需替换自定义版本，可在下方导入或填写路径。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    if let res = ZLibConfigPanelHelper.installCLI() {
                        feedback = (res.ok, res.message)
                        if res.ok {
                            Task { await runCheck(notifyOnReady: true) }
                        }
                    }
                } label: {
                    Label("导入 zlib 程序文件…", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(copiedInstallHint ? "已复制命令" : "复制命令行安装参考") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        "mkdir -p ~/.local/bin && chmod +x ~/.local/bin/zlib && ~/.local/bin/zlib login",
                        forType: .string
                    )
                    copiedInstallHint = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1))
    }

    // MARK: 动作

    private func runCheck(notifyOnReady: Bool) async {
        isChecking = true
        defer { isChecking = false }
        let result = await ZLibService.shared.diagnose()
        status = result
        switch result {
        case let .ready(profile, _, _):
            feedback = (true, "连接正常，今日剩余 \(profile.remaining) / \(profile.total) 本。")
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
            try await ZLibService.shared.login(
                email: email,
                password: password,
                domain: customDomain,
                useEAPI: useEAPI
            )
            password = ""
            feedback = (true, "登录成功，正在验证当日额度…")
            await runCheck(notifyOnReady: true)
        } catch {
            feedback = (false, error.localizedDescription)
        }
    }

    private func performLogout() async {
        do {
            try await ZLibService.shared.logout()
            status = .notLoggedIn(message: "已退出登录")
            feedback = (true, "已退出当前 Z-Library 账号。")
        } catch {
            feedback = (false, error.localizedDescription)
        }
    }
}
