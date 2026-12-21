import Foundation
import CFNetwork
import Darwin
import Observation

// zlib CLI 封装：搜索、配额查询与下载均通过子进程调用本机 `zlib` 命令行，
// 本文件只做参数拼装、输出解析与进程调度。

// MARK: - 值类型模型

nonisolated struct ZLibBook: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let hash: String?
    let isbn: String?
    let url: String?
    let cover: String?
    let authors: [String]?
    let publisher: String?
    let year: String?
    let language: String?
    let fileExtension: String?
    let size: String?
    let rating: String?
    let quality: String?
    let description: String?
    let downloadURL: String?

    enum CodingKeys: String, CodingKey {
        case id, name, hash, isbn, url, cover, authors, publisher, year, language
        case fileExtension = "extension"
        case size, rating, quality, description
        case downloadURL = "download_url"
    }

    /// 作者展示文本，缺失时回退为「未知作者」
    var authorDisplay: String {
        let names = (authors ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return names.isEmpty ? "未知作者" : names.joined(separator: "、")
    }

    /// 格式展示文本，缺失时回退为「未知格式」
    var formatLabel: String {
        let ext = (fileExtension ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ext.isEmpty ? "未知格式" : ext.uppercased()
    }

    /// 去掉 HTML 标签后的简介，无有效内容时为 nil
    var plainDescription: String? {
        guard let description else { return nil }
        let text = ZLibHelpers.stripHTML(description)
        return text.isEmpty ? nil : text
    }
}

nonisolated struct ZLibSearchResponse: Codable, Sendable {
    let books: [ZLibBook]
    let page: Int
    let totalPages: Int

    enum CodingKeys: String, CodingKey {
        case books, page
        case totalPages = "total_pages"
    }

    init(books: [ZLibBook], page: Int = 1, totalPages: Int = 1) {
        self.books = books
        self.page = page
        self.totalPages = totalPages
    }

    // CLI 在无结果或异常时可能省略 books，这里统一兜底
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        books = try container.decodeIfPresent([ZLibBook].self, forKey: .books) ?? []
        page = try container.decodeIfPresent(Int.self, forKey: .page) ?? 1
        totalPages = try container.decodeIfPresent(Int.self, forKey: .totalPages) ?? 1
    }
}

/// 每日下载额度：已用 / 总量 / 剩余
nonisolated struct ZLibProfile: Equatable, Sendable {
    let used: Int
    let total: Int
    let remaining: Int
}

nonisolated enum ZLibFormatFilter: String, CaseIterable, Identifiable, Sendable {
    case all, epub, pdf, mobi

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .mobi: "MOBI"
        }
    }

    var cliExtension: String? {
        switch self {
        case .all: nil
        case .epub: "epub"
        case .pdf: "pdf"
        case .mobi: "mobi"
        }
    }
}

nonisolated struct ZLibDirectoryOption: Hashable, Identifiable, Sendable {
    let label: String
    let path: String

    var id: String { path }
}

nonisolated enum ZLibError: LocalizedError, Equatable, Sendable {
    case cliNotFound(searched: [String])
    case invalidQuery
    case timeout
    case notLoggedIn
    case commandFailed(exitCode: Int32, message: String)
    case invalidOutput(String)
    case downloadDirectoryUnavailable(String)

    var errorDescription: String? {
        switch self {
        case let .cliNotFound(searched):
            "未找到 zlib 命令行工具，已查找：\(searched.joined(separator: "、"))"
        case .invalidQuery:
            "请输入搜索关键词"
        case .timeout:
            "请求超时，请检查网络或代理后重试"
        case .notLoggedIn:
            "zlib 尚未登录或登录已过期，请先在终端执行 zlib login"
        case let .commandFailed(exitCode, message):
            "zlib 执行失败（退出码 \(exitCode)）：\(message)"
        case let .invalidOutput(message):
            "无法解析 zlib 输出：\(message)"
        case let .downloadDirectoryUnavailable(path):
            "下载目录不可用：\(path)"
        }
    }
}

/// 子进程的原始输出
nonisolated struct ZLibProcessOutput: Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

// MARK: - 纯函数工具

nonisolated enum ZLibHelpers {
    static let ebookExtensions: Set<String> = ["epub", "pdf", "mobi", "azw3", "azw", "kf8", "prc"]

    /// 拼装 `zlib search <query> --json -n <count> -p <page> [--ext <ext>]`
    static func buildSearchArguments(query: String, page: Int, count: Int, format: ZLibFormatFilter) -> [String] {
        var arguments = ["search", query.trimmingCharacters(in: .whitespacesAndNewlines), "--json", "-n", "\(max(1, count))", "-p", "\(max(1, page))"]
        if let ext = format.cliExtension {
            arguments += ["--ext", ext]
        }
        return arguments
    }

    /// 拼装 `zlib download <id> -d <directory>`
    static func buildDownloadArguments(bookId: String, directory: String) -> [String] {
        ["download", bookId, "-d", directory]
    }

    /// 剥离终端转义序列（颜色、光标控制等）
    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        return replacing(in: text, pattern: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "")
    }

    /// 去掉 HTML 标签与常见实体，并合并空白
    static func stripHTML(_ html: String) -> String {
        let withoutTags = replacing(in: html, pattern: "<[^>]+>", with: " ")
        // &amp; 放最后还原，避免「&amp;lt;」被二次解码成「<」
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&amp;", "&"),
        ]
        var text = withoutTags
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 解析 `zlib search --json` 的输出，容错前后夹杂的提示文本
    static func decodeSearchResponse(from data: Data) throws -> ZLibSearchResponse {
        let decoder = JSONDecoder()
        if let response = try? decoder.decode(ZLibSearchResponse.self, from: data) {
            return response
        }
        if let text = String(data: data, encoding: .utf8),
           let start = text.firstIndex(of: "{"),
           let end = text.lastIndex(of: "}"), start < end
        {
            let slice = String(text[start...end])
            if let response = try? decoder.decode(ZLibSearchResponse.self, from: Data(slice.utf8)) {
                return response
            }
        }
        let preview = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        throw ZLibError.invalidOutput(String(preview.prefix(300)))
    }

    /// 解析 `zlib profile` 输出中的「已用 / 总量」与「Remaining N」
    static func parseProfile(output: String) -> ZLibProfile? {
        let cleaned = stripANSI(output)
        guard let quota = firstMatch(in: cleaned, pattern: "(\\d+)\\s*/\\s*(\\d+)"),
              let used = Int(quota[1]),
              let total = Int(quota[2])
        else { return nil }
        let matchedRemaining = firstMatch(in: cleaned, pattern: "Remaining\\s+(\\d+)", options: [.caseInsensitive]).flatMap { Int($0[1]) }
        return ZLibProfile(used: used, total: total, remaining: matchedRemaining ?? max(0, total - used))
    }

    /// 从系统代理设置中取 HTTPS（优先）或 HTTP 代理地址
    static func systemProxyURL(from settings: [String: Any]?) -> String? {
        guard let settings else { return nil }
        if flag(settings[kCFNetworkProxiesHTTPSEnable as String]),
           let host = hostName(settings[kCFNetworkProxiesHTTPSProxy as String]),
           let port = portNumber(settings[kCFNetworkProxiesHTTPSPort as String])
        {
            return "http://\(host):\(port)"
        }
        if flag(settings[kCFNetworkProxiesHTTPEnable as String]),
           let host = hostName(settings[kCFNetworkProxiesHTTPProxy as String]),
           let port = portNumber(settings[kCFNetworkProxiesHTTPPort as String])
        {
            return "http://\(host):\(port)"
        }
        return nil
    }

    /// 构造子进程环境：补全 PATH、写入代理变量并关闭 CLI 彩色输出
    static func buildEnvironment(base: [String: String], customProxy: String?, systemProxy: String?) -> [String: String] {
        var environment = base

        let homeBin = (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin")
        var path = "\(homeBin):/opt/homebrew/bin:/usr/local/bin".split(separator: ":").map(String.init)
        for existing in (base["PATH"] ?? "").split(separator: ":") where !path.contains(String(existing)) {
            path.append(String(existing))
        }
        environment["PATH"] = path.joined(separator: ":")

        let custom = (customProxy ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = (systemProxy ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let proxy = custom.isEmpty ? fallback : custom
        if !proxy.isEmpty {
            environment["HTTP_PROXY"] = proxy
            environment["HTTPS_PROXY"] = proxy
            environment["http_proxy"] = proxy
            environment["https_proxy"] = proxy
            let existingNoProxy = (base["NO_PROXY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            environment["NO_PROXY"] = existingNoProxy.isEmpty ? "127.0.0.1,localhost" : base["NO_PROXY"]
        }

        environment["NO_COLOR"] = "1"
        return environment
    }

    /// 对比下载前后的目录快照，定位本次新下载的电子书文件路径
    static func detectNewBookFile(before: [String: Date], after: [String: Date], directory: String) -> String? {
        let visible = after.filter { !$0.key.hasPrefix(".") }
        let added = visible.filter { before[$0.key] == nil }
        let updated = visible.filter { entry in
            guard let oldDate = before[entry.key] else { return false }
            return entry.value > oldDate
        }
        let best = pickBookFile(from: added) ?? pickBookFile(from: updated)
        guard let best else { return nil }
        return (directory as NSString).appendingPathComponent(best)
    }

    /// 把非零退出码归一化为具体错误
    static func classifyFailure(exitCode: Int32, stdout: String, stderr: String) -> ZLibError {
        let combined = stripANSI([stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n"))
        let cleaned = combined.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = cleaned.lowercased()
        if lower.contains("timed out") || lower.contains("timeout") {
            return .timeout
        }
        let loginHints = ["not logged in", "please login", "unauthorized", "session expired"]
        if loginHints.contains(where: lower.contains) {
            return .notLoggedIn
        }
        let message = cleaned.isEmpty ? "命令执行失败（退出码 \(exitCode)）" : cleaned
        return .commandFailed(exitCode: exitCode, message: message)
    }

    // MARK: 私有辅助

    /// 多个候选时优先电子书扩展名，并取修改时间最新的一个
    private static func pickBookFile(from entries: [String: Date]) -> String? {
        let books = entries.filter { name, _ in
            let ext = (name as NSString).pathExtension.lowercased()
            return ebookExtensions.contains(ext)
        }
        let pool = books.isEmpty ? entries : books
        return pool.max { $0.value < $1.value }?.key
    }

    private static func replacing(in text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    private static func firstMatch(in text: String, pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func flag(_ value: Any?) -> Bool {
        (value as? NSNumber)?.intValue == 1
    }

    private static func hostName(_ value: Any?) -> String? {
        guard let host = value as? String else { return nil }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func portNumber(_ value: Any?) -> Int? {
        guard let port = (value as? NSNumber)?.intValue, port > 0, port <= 65_535 else { return nil }
        return port
    }
}

// MARK: - 子进程状态（跨队列读写，加锁保护）

private nonisolated final class ZLibProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var timedOut = false
    private var finished = false

    func setStdout(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        stdoutData = data
    }

    func setStderr(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        stderrData = data
    }

    /// 首个调用方胜出，返回 true 表示由本次调用结束等待
    func claimFinish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }

    func claimTimeout() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        timedOut = true
        return true
    }

    var snapshot: ZLibProcessOutput? {
        lock.lock(); defer { lock.unlock() }
        return ZLibProcessOutput(exitCode: 0, stdout: stdoutData, stderr: stderrData)
    }

    var isTimedOut: Bool {
        lock.lock(); defer { lock.unlock() }
        return timedOut
    }
}

// MARK: - 服务

@Observable
final class ZLibService {
    static let shared = ZLibService()

    private static let defaultSearchPaths = [
        NSHomeDirectory() + "/.local/bin/zlib",
        "/opt/homebrew/bin/zlib",
        "/usr/local/bin/zlib",
    ]

    var cliPath: String {
        didSet { defaults.set(cliPath, forKey: "zlibCLIPath") }
    }
    var proxyURL: String {
        didSet { defaults.set(proxyURL, forKey: "zlibProxyURL") }
    }
    var downloadDirectory: String {
        didSet { defaults.set(downloadDirectory, forKey: "zlibDownloadDirectory") }
    }

    private let defaults: UserDefaults
    private let fileManager = FileManager.default

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        cliPath = defaults.string(forKey: "zlibCLIPath") ?? ""
        proxyURL = defaults.string(forKey: "zlibProxyURL") ?? ""
        downloadDirectory = defaults.string(forKey: "zlibDownloadDirectory") ?? ""
    }

    // MARK: CLI 与代理

    /// 返回首个可执行的 zlib 路径
    func resolvedCLIPath() -> String? {
        candidateCLIPaths().first { fileManager.isExecutableFile(atPath: $0) }
    }

    private func candidateCLIPaths() -> [String] {
        var paths: [String] = []
        let custom = cliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            paths.append((custom as NSString).expandingTildeInPath)
        }
        paths += Self.defaultSearchPaths
        return paths
    }

    private var manualProxy: String? {
        let trimmed = proxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var detectedSystemProxy: String? {
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
        return ZLibHelpers.systemProxyURL(from: settings)
    }

    /// 生效的代理地址：手动配置优先，其次系统代理，都没有返回 nil
    func effectiveProxyURL() -> String? {
        manualProxy ?? detectedSystemProxy
    }

    func effectiveProxyDisplay() -> String {
        if let manualProxy { return "手动（\(manualProxy)）" }
        if let detectedSystemProxy { return "自动（\(detectedSystemProxy)）" }
        return "直连"
    }

    /// 封面等图片请求用的会话，手动代理时走独立 ephemeral 配置，否则复用共享会话
    func imageSession() -> URLSession {
        guard let manualProxy else { return URLSession.shared }
        var candidate = manualProxy
        if let range = candidate.range(of: "://") { candidate = String(candidate[range.upperBound...]) }
        if let slash = candidate.firstIndex(of: "/") { candidate = String(candidate[..<slash]) }
        let parts = candidate.split(separator: ":", maxSplits: 1).map(String.init)
        guard let host = parts.first, !host.isEmpty else { return URLSession.shared }
        let port = parts.count > 1 ? Int(parts[1]) ?? 80 : 80
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: host,
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: host,
            kCFNetworkProxiesHTTPSPort as String: port,
        ] as [String: Any]
        return URLSession(configuration: configuration)
    }

    // MARK: 下载目录

    /// 书库中所有可选目录（根目录与子目录逐级展平），为空时兜底 ~/Downloads
    func availableDownloadDirectories(from library: LibraryStore) -> [ZLibDirectoryOption] {
        var options: [ZLibDirectoryOption] = []
        var seen: Set<String> = []
        func append(_ path: String, _ label: String) {
            let normalized = (path as NSString).standardizingPath
            guard seen.insert(normalized).inserted else { return }
            options.append(ZLibDirectoryOption(label: label, path: path))
        }
        func flatten(_ folder: LibraryFolder, parentLabel: String?) {
            let label: String
            if let parentLabel {
                label = "\(parentLabel) / \(folder.name)"
            } else if folder.path.contains("CloudDocs") {
                label = "\(folder.name) (iCloud)"
            } else {
                label = folder.name
            }
            append(folder.path, label)
            folder.folders.forEach { flatten($0, parentLabel: label) }
        }
        library.folders.forEach { flatten($0, parentLabel: nil) }

        let custom = (downloadDirectory.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if !custom.isEmpty, !seen.contains((custom as NSString).standardizingPath), isDirectory(custom) {
            append(custom, (custom as NSString).lastPathComponent)
        }

        if options.isEmpty {
            let fallback = NSHomeDirectory() + "/Downloads"
            options = [ZLibDirectoryOption(label: "Downloads", path: fallback)]
        }
        return options
    }

    /// 默认下载目录：自定义 → 首个 iCloud 目录 → 首项 → ~/Downloads
    func resolvedDefaultDownloadDirectory(from library: LibraryStore) -> String {
        let custom = (downloadDirectory.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if !custom.isEmpty, isDirectory(custom) { return custom }
        let options = availableDownloadDirectories(from: library)
        if let cloud = options.first(where: { $0.path.contains("CloudDocs") }) { return cloud.path }
        return options.first?.path ?? NSHomeDirectory() + "/Downloads"
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: 子进程执行

    nonisolated private static func runProcess(cliPath: String, arguments: [String], environment: [String: String], timeout: TimeInterval) async throws -> ZLibProcessOutput {
        try await Task.detached(priority: .userInitiated) {
            let queue = DispatchQueue.global(qos: .userInitiated)
            let group = DispatchGroup()
            let state = ZLibProcessState()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: cliPath)
            process.arguments = arguments
            process.environment = environment
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            do {
                try process.run()
            } catch {
                throw ZLibError.commandFailed(exitCode: 127, message: "无法启动 zlib：\(error.localizedDescription)")
            }

            // 两个管道并发读完，避免任一管道写满缓冲区导致子进程阻塞
            group.enter()
            queue.async {
                state.setStdout(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }
            group.enter()
            queue.async {
                state.setStderr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }

            // 等待进程结束或超时，二者只会有一个生效
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                group.notify(queue: queue) {
                    guard state.claimFinish() else { return }
                    continuation.resume()
                }
                queue.asyncAfter(deadline: .now() + timeout) {
                    guard state.claimTimeout() else { return }
                    if process.isRunning { process.terminate() }
                    // 兜底：SIGTERM 被忽略时强制结束
                    queue.asyncAfter(deadline: .now() + 5) {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                    continuation.resume()
                }
            }
            // 确保两个读任务与进程都已收尾，再读取输出
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                group.notify(queue: queue) { continuation.resume() }
            }
            process.waitUntilExit()

            if state.isTimedOut { throw ZLibError.timeout }
            let data = state.snapshot
            return ZLibProcessOutput(exitCode: process.terminationStatus, stdout: data?.stdout ?? Data(), stderr: data?.stderr ?? Data())
        }.value
    }

    private func makeEnvironment() -> [String: String] {
        ZLibHelpers.buildEnvironment(
            base: ProcessInfo.processInfo.environment,
            customProxy: proxyURL,
            systemProxy: detectedSystemProxy
        )
    }

    private func run(_ arguments: [String], timeout: TimeInterval) async throws -> ZLibProcessOutput {
        guard let cliPath = resolvedCLIPath() else {
            throw ZLibError.cliNotFound(searched: candidateCLIPaths())
        }
        return try await Self.runProcess(cliPath: cliPath, arguments: arguments, environment: makeEnvironment(), timeout: timeout)
    }

    /// 目录内所有条目的修改时间快照
    private func snapshotDirectory(_ directory: String) -> [String: Date] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else { return [:] }
        var snapshot: [String: Date] = [:]
        for name in names {
            let attributes = try? fileManager.attributesOfItem(atPath: (directory as NSString).appendingPathComponent(name))
            snapshot[name] = attributes?[.modificationDate] as? Date
        }
        return snapshot
    }

    // MARK: 对外操作

    /// 查询当日下载额度
    func checkProfile() async throws -> ZLibProfile {
        let output = try await run(["profile"], timeout: 25)
        let stdout = String(data: output.stdout, encoding: .utf8) ?? ""
        let stderr = String(data: output.stderr, encoding: .utf8) ?? ""
        if output.exitCode != 0 {
            throw ZLibHelpers.classifyFailure(exitCode: output.exitCode, stdout: stdout, stderr: stderr)
        }
        let cleaned = ZLibHelpers.stripANSI(stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let profile = ZLibHelpers.parseProfile(output: stdout) else {
            throw ZLibError.invalidOutput(String(cleaned.prefix(300)))
        }
        return profile
    }

    /// 搜索书籍
    func search(query: String, page: Int = 1, count: Int = 20, format: ZLibFormatFilter = .all) async throws -> ZLibSearchResponse {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ZLibError.invalidQuery
        }
        let arguments = ZLibHelpers.buildSearchArguments(query: query, page: page, count: count, format: format)
        let output = try await run(arguments, timeout: 30)
        if output.exitCode != 0 {
            throw failure(output)
        }
        return try ZLibHelpers.decodeSearchResponse(from: output.stdout)
    }

    /// 下载书籍到指定目录，返回新文件路径；无法定位新文件时返回 nil
    func download(book: ZLibBook, to directory: String) async throws -> String? {
        guard isDirectory(directory) else {
            throw ZLibError.downloadDirectoryUnavailable(directory)
        }
        let before = snapshotDirectory(directory)
        let arguments = ZLibHelpers.buildDownloadArguments(bookId: book.id, directory: directory)
        let output = try await run(arguments, timeout: 180)
        if output.exitCode != 0 {
            throw failure(output)
        }
        let newFile = ZLibHelpers.detectNewBookFile(before: before, after: snapshotDirectory(directory), directory: directory)
        await refreshLibrary(around: directory)
        return newFile
    }

    /// 下载目录在书库某根目录内则刷新该根目录，否则加入书库
    private func refreshLibrary(around directory: String) async {
        let target = (directory as NSString).standardizingPath
        let store = LibraryStore.shared
        if let rootFolder = store.folders.first(where: {
            let normalized = ($0.path as NSString).standardizingPath
            return target == normalized || target.hasPrefix(normalized + "/")
        }) {
            await store.refreshFolder(rootFolder.path)
        } else {
            await store.addFolders([URL(fileURLWithPath: directory)])
        }
    }

    private func failure(_ output: ZLibProcessOutput) -> ZLibError {
        ZLibHelpers.classifyFailure(
            exitCode: output.exitCode,
            stdout: String(data: output.stdout, encoding: .utf8) ?? "",
            stderr: String(data: output.stderr, encoding: .utf8) ?? ""
        )
    }
}
