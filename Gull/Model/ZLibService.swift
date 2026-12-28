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

/// Z-Library 找书配置包：把已登录电脑的 zlib 配置文件打包成一个文件，
/// 发到家人电脑一键导入即可使用，全程不用命令行。内容含登录凭证，需按敏感数据处理。
nonisolated struct ZLibConfigBundle: Codable, Equatable, Sendable {
    static let currentVersion = 1
    /// 允许进出配置包的文件名白名单，同时用于拦截路径穿越
    static let allowedFileNames = ["config.json", "session.json", ".env"]

    var version: Int
    /// 导出时间（ISO 8601），仅用于给人看
    var exportedAt: String
    /// 文件名 → 文件内容（UTF-8）
    var files: [String: String]
    var proxyURL: String?

    init(version: Int = ZLibConfigBundle.currentVersion, exportedAt: String = "",
         files: [String: String] = [:], proxyURL: String? = nil) {
        self.version = version
        self.exportedAt = exportedAt
        self.files = files
        self.proxyURL = proxyURL
    }
}

/// 「检测连接」的健康状态，附带大白话说明，供界面直接展示。
nonisolated enum ZLibHealthStatus: Equatable, Sendable {
    case ready(profile: ZLibProfile, domain: String)
    case notLoggedIn(message: String)
    case networkIssue(message: String)
    case failed(message: String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    /// 一句话标题
    var title: String {
        switch self {
        case .ready: "连接正常"
        case .notLoggedIn: "尚未登录"
        case .networkIssue: "网络未连通"
        case .failed: "检测失败"
        }
    }

    /// 状态携带的技术性原因
    var message: String? {
        switch self {
        case .ready: nil
        case let .notLoggedIn(message), let .networkIssue(message), let .failed(message): message
        }
    }

    /// 大白话诊断结论与下一步建议
    var advice: String {
        switch self {
        case let .ready(profile, domain):
            "连接正常（\(domain)），可以直接搜书下载。今日剩余 \(profile.remaining) / \(profile.total) 本。"
        case .notLoggedIn:
            "还没登录 Z-Library。导入家人分享的配置包，或在下方输入账号密码／导入浏览器 Cookie 登录即可。"
        case .networkIssue:
            "连不上 Z-Library，多半是网络或代理问题。先确认电脑代理已打开，或在下方填写代理地址、切换可用镜像域名后重试。"
        case .failed(let detail):
            detail.isEmpty ? "检测失败，请重试或切换其他镜像域名。" : detail
        }
    }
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

    /// 判断报错文本是否指向网络或代理问题（DNS 解析失败、连接被拒、TLS、意外断开等）
    static func isNetworkFailureMessage(_ text: String) -> Bool {
        let lower = stripANSI(text).lowercased()
        let hints = ["eof", "no such host", "connection refused", "proxy", "tls", "network", "timed out"]
        return hints.contains(where: lower.contains)
    }

    // MARK: 登录

    /// 拼装 `zlib login --email <email> --password <password> [--domain <domain>] [--eapi]`
    static func buildLoginArguments(email: String, password: String, domain: String? = nil, useEAPI: Bool = false) -> [String] {
        var arguments = ["login", "--email", email.trimmingCharacters(in: .whitespacesAndNewlines), "--password", password]
        let trimmedDomain = (domain ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDomain.isEmpty {
            arguments += ["--domain", trimmedDomain]
        }
        if useEAPI {
            arguments.append("--eapi")
        }
        return arguments
    }

    /// 把密码等敏感串替换为 `***`，避免登录失败时密码随报错信息出现在界面上。
    /// 较长的敏感串优先替换，避免只遮住一部分。
    static func sanitizeSensitiveText(_ text: String, secrets: [String]) -> String {
        var result = text
        for secret in Set(secrets.filter { !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: secret, with: "***")
        }
        return result
    }

    // MARK: 配置包

    /// 读取 `configDirectory` 中存在的白名单文件并编码为配置包数据。
    /// 本机没有账号配置与会话时抛错，提示先登录再导出。
    static func exportConfigBundle(from configDirectory: URL, proxyURL: String?) throws -> Data {
        var files: [String: String] = [:]
        for name in ZLibConfigBundle.allowedFileNames {
            let fileURL = configDirectory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8) else { continue }
            files[name] = text
        }
        guard files["session.json"] != nil || files["config.json"] != nil else {
            throw ZLibError.commandFailed(exitCode: 1, message: "本机尚未配置或登录 Z-Library，请先登录成功后再导出配置包")
        }

        var bundle = ZLibConfigBundle(
            version: ZLibConfigBundle.currentVersion,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            files: files
        )
        bundle.proxyURL = normalizedProxyURL(proxyURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    /// 解码配置包并把白名单内的文件写入 `configDirectory`，返回导入的文件名与包内代理地址。
    /// 文件名只接受白名单，带路径分隔符或 `..` 的键一律丢弃，杜绝路径穿越。
    static func importConfigBundle(_ data: Data, to configDirectory: URL) throws -> (importedFiles: [String], proxyURL: String?) {
        let bundle: ZLibConfigBundle
        do {
            bundle = try JSONDecoder().decode(ZLibConfigBundle.self, from: data)
        } catch {
            throw ZLibError.invalidOutput("配置包无法识别，请确认选择的是 .folio-zlib 配置文件")
        }
        guard bundle.version == ZLibConfigBundle.currentVersion else {
            throw ZLibError.invalidOutput("配置包版本（\(bundle.version)）与当前 Folio 不兼容，请升级 Folio 后重新导入")
        }

        let allowedNames = Set(ZLibConfigBundle.allowedFileNames)
        let files = bundle.files
            .filter { allowedNames.contains($0.key) && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
        guard !files.isEmpty else {
            throw ZLibError.invalidOutput("配置包不包含有效的 Z-Library 配置文件")
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(atPath: configDirectory.path, withIntermediateDirectories: true)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: configDirectory.path)

        var importedFiles: [String] = []
        for (name, content) in files {
            let target = configDirectory.appendingPathComponent(name)
            try Data(content.utf8).write(to: target, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            importedFiles.append(name)
        }
        return (importedFiles, normalizedProxyURL(bundle.proxyURL))
    }

    // MARK: 引擎安装

    /// 把用户选择的 zlib 可执行文件复制到 `destinationURL` 并赋予可执行权限，返回目标路径。
    /// 目标已存在时先移除旧文件再复制；源与目标相同则只补权限，避免把源文件删掉。
    static func installCLIBinary(from sourceURL: URL, to destinationURL: URL) throws -> String {
        let fileManager = FileManager.default
        let sourcePath = sourceURL.standardizedFileURL.path
        let destinationPath = destinationURL.standardizedFileURL.path

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: sourcePath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw ZLibError.commandFailed(exitCode: 1, message: "未找到 zlib 程序文件：\(sourceURL.path)")
        }

        if sourcePath != destinationPath {
            try fileManager.createDirectory(
                atPath: destinationURL.deletingLastPathComponent().standardizedFileURL.path,
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: destinationPath) {
                var existingIsDirectory: ObjCBool = false
                let occupiedByFolder = fileManager.fileExists(atPath: destinationPath, isDirectory: &existingIsDirectory)
                    && existingIsDirectory.boolValue
                guard !occupiedByFolder else {
                    throw ZLibError.commandFailed(exitCode: 1, message: "目标位置被同名文件夹占用，无法安装：\(destinationPath)")
                }
                // 先移走旧文件再复制；复制失败时把旧文件放回，不留下半截状态
                let backupPath = destinationPath + ".bak-\(UUID().uuidString)"
                try fileManager.moveItem(atPath: destinationPath, toPath: backupPath)
                do {
                    try fileManager.copyItem(atPath: sourcePath, toPath: destinationPath)
                } catch {
                    try? fileManager.moveItem(atPath: backupPath, toPath: destinationPath)
                    throw error
                }
                try? fileManager.removeItem(atPath: backupPath)
            } else {
                try fileManager.copyItem(atPath: sourcePath, toPath: destinationPath)
            }
        }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destinationPath)
        return destinationPath
    }

    // MARK: 私有辅助

    /// 去除空白后的代理地址，空串视为未设置
    private static func normalizedProxyURL(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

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

    private static let domainDefaultsKey = "zlibDomain"
    private static let customMirrorsDefaultsKey = "zlibCustomMirrors"

    /// 历史兼容：保留给既有单测检查打包辅助路径约定
    nonisolated static func bundledCLIPath(bundleURL: URL = Bundle.main.bundleURL) -> String {
        bundleURL.appendingPathComponent("Contents/Helpers/zlib").path
    }

    /// 历史 `zlib` CLI 配置目录，用于首启自动平滑迁移已有登录态
    static var defaultConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/zlib", isDirectory: true)
    }

    var cliPath: String {
        didSet { defaults.set(cliPath, forKey: "zlibCLIPath") }
    }
    var proxyURL: String {
        didSet {
            defaults.set(proxyURL, forKey: "zlibProxyURL")
            let proxy = manualProxy
            let client = self.client
            Task { await client.updateProxy(proxy) }
        }
    }
    var downloadDirectory: String {
        didSet { defaults.set(downloadDirectory, forKey: "zlibDownloadDirectory") }
    }
    var domain: String {
        didSet {
            let normalized = ZLibraryDomainPolicy.normalizeDomain(domain)
            defaults.set(normalized, forKey: Self.domainDefaultsKey)
        }
    }

    private(set) var session: ZLibrarySession?
    private(set) var customMirrors: [String] = []

    var isSignedIn: Bool { session?.isValid == true }
    var isUsingNativeEngine: Bool { true }

    var allKnownDomains: [String] {
        var list = ZLibraryConstants.allowedDomainSuffixes.map { "https://\($0)" }
        for mirror in customMirrors where !list.contains(mirror) {
            list.append(mirror)
        }
        return list
    }

    private let defaults: UserDefaults
    private let fileManager = FileManager.default
    @ObservationIgnored private let client = ZLibraryClient()
    @ObservationIgnored private var recentNativeBooks: [String: ZLibraryBook] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        cliPath = defaults.string(forKey: "zlibCLIPath") ?? ""
        proxyURL = defaults.string(forKey: "zlibProxyURL") ?? ""
        downloadDirectory = defaults.string(forKey: "zlibDownloadDirectory") ?? ""
        let savedDomain = defaults.string(forKey: Self.domainDefaultsKey)
        domain = (savedDomain?.isEmpty == false ? savedDomain! : ZLibraryConstants.defaultDomain)
        customMirrors = defaults.stringArray(forKey: Self.customMirrorsDefaultsKey) ?? []

        // 优先加载 Folio 原生凭证；缺失时自动平滑迁移旧 `~/.config/zlib/session.json`，三台电脑零重登
        if let stored = ZLibraryCredentialsStore.load(), let loaded = stored.session, loaded.isValid {
            self.session = loaded
            self.domain = ZLibraryDomainPolicy.normalizeDomain(loaded.domain)
        } else if let migrated = Self.migrateLegacyCLISessionIfAvailable() {
            self.session = migrated
            self.domain = ZLibraryDomainPolicy.normalizeDomain(migrated.domain)
        }

        let initialSession = self.session
        let initialProxy = manualProxy
        let client = self.client
        Task {
            await client.updateProxy(initialProxy)
            await client.updateSession(initialSession)
        }
    }

    /// 首次升级到纯 Swift 原生引擎时，自动从 `~/.config/zlib/session.json` 迁移已有登录会话。
    private static func migrateLegacyCLISessionIfAvailable() -> ZLibrarySession? {
        let legacyURL = defaultConfigDirectory.appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: legacyURL),
              let raw = try? JSONDecoder().decode(ZLibrarySession.self, from: data),
              raw.isValid
        else { return nil }
        let normalized = ZLibrarySession(
            domain: ZLibraryDomainPolicy.normalizeDomain(raw.domain),
            cookies: raw.cookies
        )
        let stored = ZLibraryStoredCredentials(email: "", password: "", session: normalized)
        _ = ZLibraryCredentialsStore.save(stored)
        return normalized
    }

    /// 每次网络调用前同步最新代理与会话到 actor，杜绝启动竞态。
    private func syncClientState() async {
        await client.updateProxy(manualProxy)
        await client.updateSession(session)
    }

    // MARK: 代理与域名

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
        guard let proxyDict = ZLibraryClient.proxyDictionary(for: manualProxy) else {
            return URLSession.shared
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = proxyDict
        return URLSession(configuration: configuration)
    }

    /// 保存并应用选定的镜像域名；若当前已登录则同步更新会话域名。
    func setAndSaveDomain(_ rawDomain: String) {
        let normalized = ZLibraryDomainPolicy.normalizeDomain(rawDomain)
        guard !normalized.isEmpty else { return }
        domain = normalized
        if !ZLibraryConstants.allowedDomainSuffixes.map({ "https://\($0)" }).contains(normalized),
           !customMirrors.contains(normalized)
        {
            customMirrors.append(normalized)
            defaults.set(customMirrors, forKey: Self.customMirrorsDefaultsKey)
        }
        if var current = session, current.isValid {
            current.domain = normalized
            persistSession(current)
        }
    }

    private func persistSession(_ newSession: ZLibrarySession, email: String = "") {
        var normalized = newSession
        normalized.domain = ZLibraryDomainPolicy.normalizeDomain(newSession.domain)
        session = normalized
        domain = normalized.domain
        let existingEmail = email.isEmpty ? (ZLibraryCredentialsStore.load()?.email ?? "") : email
        // 只持久化会话 Cookie，不落盘明文密码
        let stored = ZLibraryStoredCredentials(email: existingEmail, password: "", session: normalized)
        _ = ZLibraryCredentialsStore.save(stored)
        let client = self.client
        Task { await client.updateSession(normalized) }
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

    // MARK: 原生 EAPI 对外操作

    /// 查询当日下载额度
    func checkProfile() async throws -> ZLibProfile {
        await syncClientState()
        let profile = try await client.fetchProfile()
        return ZLibProfile(used: profile.downloadsToday, total: profile.downloadsLimit, remaining: profile.remaining)
    }

    /// 搜索书籍（纯 Swift EAPI，结果同时缓存原生模型供详情与下载复用）
    func search(query: String, page: Int = 1, count: Int = 20, format: ZLibFormatFilter = .all) async throws -> ZLibSearchResponse {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            throw ZLibError.invalidQuery
        }
        await syncClientState()
        let options = ZLibrarySearchOptions(
            query: keyword,
            page: max(1, page),
            limit: min(ZLibraryConstants.maxSearchLimit, max(1, count)),
            extensions: format.cliExtension.map { [$0] } ?? []
        )
        let result = try await client.search(options)
        if recentNativeBooks.count > 300 {
            recentNativeBooks.removeAll(keepingCapacity: true)
        }
        for native in result.books {
            recentNativeBooks[native.id] = native
        }
        let mapped = result.books.map(Self.convertToZLibBook)
        return ZLibSearchResponse(books: mapped, page: result.currentPage, totalPages: result.totalPages)
    }

    /// 拉取单本书的完整详情（出版社、页数、ISBN、完整简介等）
    func fetchBookDetail(id: String, hash: String) async throws -> ZLibraryBook {
        await syncClientState()
        let detail = try await client.fetchBookDetail(id: id, hash: hash)
        recentNativeBooks[detail.id] = detail
        return detail
    }

    /// 拉取单本书的读者书评
    func fetchComments(bookId: String) async throws -> ZLibraryCommentsResponse {
        await syncClientState()
        return try await client.fetchComments(bookID: bookId)
    }

    /// 流式下载书籍到指定目录，支持实时字节进度回调，下载完成后自动刷新书库。
    func download(
        book: ZLibBook,
        to directory: String,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> String? {
        guard isDirectory(directory) else {
            throw ZLibError.downloadDirectoryUnavailable(directory)
        }
        await syncClientState()

        let nativeBook: ZLibraryBook
        if let cached = recentNativeBooks[book.id] {
            nativeBook = cached
        } else {
            let hash = (book.hash ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dl = (book.downloadURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hash.isEmpty || !dl.isEmpty else {
                throw ZLibraryError.downloadFailed("缺少书籍校验信息，请重新搜索后再下载。")
            }
            nativeBook = ZLibraryBook(
                id: book.id,
                hash: hash,
                title: book.name,
                fileExtension: book.fileExtension ?? "",
                dl: dl
            )
        }

        let destination = try await client.downloadBook(
            nativeBook,
            to: URL(fileURLWithPath: directory, isDirectory: true),
            onProgress: { received, expected in
                onProgress?(received, expected)
            }
        )
        await refreshLibrary(around: directory)
        return destination.path
    }

    /// 账号密码登录 Z-Library（纯 Swift EAPI）；报错自动脱敏密码。
    func login(email: String, password: String, domain: String? = nil) async throws {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            throw ZLibError.commandFailed(exitCode: 1, message: "请输入 Z-Library 的账号邮箱与密码")
        }
        let targetDomain: String
        let trimmedDomain = (domain ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDomain.isEmpty {
            targetDomain = ZLibraryDomainPolicy.normalizeDomain(trimmedDomain)
        } else {
            targetDomain = ZLibraryDomainPolicy.normalizeDomain(self.domain)
        }
        await client.updateProxy(manualProxy)
        do {
            let newSession = try await client.login(domain: targetDomain, email: trimmedEmail, password: password)
            persistSession(newSession, email: trimmedEmail)
        } catch {
            let sanitized = ZLibHelpers.sanitizeSensitiveText(error.localizedDescription, secrets: [password])
            throw ZLibraryError.loginFailed(sanitized)
        }
    }

    /// 导入浏览器 Netscape 格式 Cookie 文件并立即校验额度。
    func importCookieFile(at url: URL, domain: String? = nil) async throws -> ZLibProfile {
        let trimmedDomain = (domain ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetDomain = trimmedDomain.isEmpty
            ? ZLibraryDomainPolicy.normalizeDomain(self.domain)
            : ZLibraryDomainPolicy.normalizeDomain(trimmedDomain)
        let cookies = try ZLibraryCookieParser.parseNetscapeFile(at: url, targetDomain: targetDomain)
        let candidate = ZLibrarySession(domain: targetDomain, cookies: cookies)
        await client.updateProxy(manualProxy)
        await client.updateSession(candidate)
        do {
            let profile = try await client.fetchProfile()
            persistSession(candidate)
            return ZLibProfile(used: profile.downloadsToday, total: profile.downloadsLimit, remaining: profile.remaining)
        } catch {
            await client.updateSession(session)
            throw error
        }
    }

    /// 探测镜像域名连通性（支持自动或手动代理）。
    func probeMirror(_ rawDomain: String) async -> ZLibraryMirrorStatus {
        await client.updateProxy(manualProxy)
        return await client.probeMirror(rawDomain)
    }

    /// 退出当前登录并清除本地持久化凭证。
    func logout() async {
        session = nil
        recentNativeBooks.removeAll()
        await client.updateSession(nil)
        _ = ZLibraryCredentialsStore.clear()
    }

    /// 一键连通性检测：未登录 / 正常 / 网络或代理异常 / 其他错误。
    func diagnose() async -> ZLibHealthStatus {
        guard isSignedIn else {
            return .notLoggedIn(message: "尚未登录 Z-Library")
        }
        do {
            let profile = try await checkProfile()
            return .ready(profile: profile, domain: session?.domain ?? domain)
        } catch let error as ZLibraryError {
            switch error {
            case .notLoggedIn, .sessionExpired:
                return .notLoggedIn(message: error.localizedDescription)
            case .botProtection:
                return .networkIssue(message: error.localizedDescription)
            default:
                if ZLibHelpers.isNetworkFailureMessage(error.localizedDescription) {
                    return .networkIssue(message: error.localizedDescription)
                }
                return .failed(message: error.localizedDescription)
            }
        } catch let urlError as URLError {
            return .networkIssue(message: urlError.localizedDescription)
        } catch {
            if ZLibHelpers.isNetworkFailureMessage(error.localizedDescription) {
                return .networkIssue(message: error.localizedDescription)
            }
            return .failed(message: error.localizedDescription)
        }
    }

    // MARK: 家人零终端配置包（兼容原生会话与旧版配置包）

    /// 导出 `.folio-zlib` 配置包：把当前有效会话打包为标准 JSON，可选附带代理地址。
    func exportConfigBundleData(includeProxy: Bool) throws -> Data {
        let activeSession = session ?? ZLibraryCredentialsStore.load()?.session
        if let activeSession, activeSession.isValid {
            let sessionEncoder = JSONEncoder()
            sessionEncoder.outputFormatting = [.sortedKeys]
            let sessionData = try sessionEncoder.encode(activeSession)
            let sessionText = String(data: sessionData, encoding: .utf8) ?? ""
            var bundle = ZLibConfigBundle(
                version: ZLibConfigBundle.currentVersion,
                exportedAt: ISO8601DateFormatter().string(from: Date()),
                files: ["session.json": sessionText]
            )
            if includeProxy, let proxy = effectiveProxyURL() {
                bundle.proxyURL = proxy
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(bundle)
        }
        // 兜底：若原生尚无会话但旧 CLI 目录存在，仍允许导出
        return try ZLibHelpers.exportConfigBundle(
            from: Self.defaultConfigDirectory,
            proxyURL: includeProxy ? effectiveProxyURL() : nil
        )
    }

    /// 导入 `.folio-zlib` 配置包：直接写入 Folio 原生凭证库（0600），同时兼容旧版配置包。
    func importConfigBundleData(_ data: Data, applyProxy: Bool = true) throws -> [String] {
        let bundle: ZLibConfigBundle
        do {
            bundle = try JSONDecoder().decode(ZLibConfigBundle.self, from: data)
        } catch {
            throw ZLibError.invalidOutput("配置包无法识别，请确认选择的是 .folio-zlib 配置文件")
        }
        guard bundle.version == ZLibConfigBundle.currentVersion else {
            throw ZLibError.invalidOutput("配置包版本（\(bundle.version)）与当前 Folio 不兼容")
        }
        let allowed = Set(ZLibConfigBundle.allowedFileNames)
        let validFiles = bundle.files.filter { allowed.contains($0.key) && !$0.value.isEmpty }
        guard let sessionJSON = validFiles["session.json"],
              let importedSession = try? JSONDecoder().decode(ZLibrarySession.self, from: Data(sessionJSON.utf8)),
              importedSession.isValid
        else {
            throw ZLibError.invalidOutput("配置包中缺少有效的 Z-Library 登录凭证（session.json）")
        }

        persistSession(importedSession)
        if applyProxy, let importedProxy = bundle.proxyURL?.trimmingCharacters(in: .whitespacesAndNewlines), !importedProxy.isEmpty {
            proxyURL = importedProxy
        }
        return validFiles.keys.sorted()
    }

    // MARK: 内部辅助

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

    private static func convertToZLibBook(_ native: ZLibraryBook) -> ZLibBook {
        let authors = native.author
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return ZLibBook(
            id: native.id,
            name: native.title,
            hash: native.hash.isEmpty ? nil : native.hash,
            isbn: native.isbn.isEmpty ? nil : native.isbn,
            url: native.href.isEmpty ? nil : native.href,
            cover: native.coverURL.isEmpty ? nil : native.coverURL,
            authors: authors.isEmpty ? nil : authors,
            publisher: native.publisher.isEmpty ? nil : native.publisher,
            year: native.year.isEmpty ? nil : native.year,
            language: native.language.isEmpty ? nil : native.language,
            fileExtension: native.fileExtension.isEmpty ? nil : native.fileExtension,
            size: native.filesizeString.isEmpty ? nil : native.filesizeString,
            rating: native.interestScore.isEmpty ? nil : native.interestScore,
            quality: native.qualityScore.isEmpty ? nil : native.qualityScore,
            description: native.description.isEmpty ? nil : native.description,
            downloadURL: native.dl.isEmpty ? nil : native.dl
        )
    }
}
