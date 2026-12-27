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
    case ready(profile: ZLibProfile, cliPath: String, isBundled: Bool)
    case cliMissing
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
        case .cliMissing: "未安装找书引擎"
        case .notLoggedIn: "尚未登录"
        case .networkIssue: "网络未连通"
        case .failed: "检测失败"
        }
    }

    /// 状态携带的技术性原因，ready 与 cliMissing 没有附加信息
    var message: String? {
        switch self {
        case .ready, .cliMissing: nil
        case let .notLoggedIn(message), let .networkIssue(message), let .failed(message): message
        }
    }

    /// 大白话诊断结论与下一步建议
    var advice: String {
        switch self {
        case let .ready(profile, _, _):
            "连接正常，可以直接搜书下载。今日剩余 \(profile.remaining) / \(profile.total) 本。"
        case .cliMissing:
            "这台电脑还没有找书引擎（zlib）。请用「方案三」导入 zlib 程序，或安装内置引擎的 Folio 版本。"
        case .notLoggedIn:
            "还没登录 Z-Library。导入家人分享的配置包，或在「方案二」输入账号密码登录即可。"
        case .networkIssue:
            "连不上 Z-Library，多半是网络或代理问题。先确认电脑能正常打开网页；需要代理的话，在下方「代理地址」填好后点「检测连接」重试。"
        case .failed:
            "找书引擎运行出错。可点「检测连接」重试；仍不行时，在「方案二」重新登录或导入配置包。"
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

    private static let defaultSearchPaths = [
        NSHomeDirectory() + "/.local/bin/zlib",
        "/opt/homebrew/bin/zlib",
        "/usr/local/bin/zlib",
    ]

    /// App 包内置的 zlib 引擎路径（构建打包时嵌入，开箱即用）
    nonisolated static func bundledCLIPath(bundleURL: URL = Bundle.main.bundleURL) -> String {
        bundleURL.appendingPathComponent("Contents/Helpers/zlib").path
    }

    /// zlib CLI 存放账号配置与会话的目录
    static var defaultConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/zlib", isDirectory: true)
    }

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
        // 顺序：用户自定义路径 → App 内置引擎 → 常见安装位置
        paths.append(Self.bundledCLIPath())
        paths += Self.defaultSearchPaths
        return paths
    }

    /// 当前是否正在使用 App 内置的 zlib 引擎
    var isUsingBundledCLI: Bool {
        resolvedCLIPath() == Self.bundledCLIPath()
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

    // MARK: 零终端配置

    /// 把本机已登录的 zlib 配置打包；`includeProxy` 为 true 时附带当前生效的代理地址
    func exportConfigBundleData(includeProxy: Bool) throws -> Data {
        try ZLibHelpers.exportConfigBundle(
            from: Self.defaultConfigDirectory,
            proxyURL: includeProxy ? effectiveProxyURL() : nil
        )
    }

    /// 导入配置包到本机 zlib 配置目录，返回导入的文件名；包内带代理地址且 `applyProxy` 时一并写入设置
    func importConfigBundleData(_ data: Data, applyProxy: Bool = true) throws -> [String] {
        let result = try ZLibHelpers.importConfigBundle(data, to: Self.defaultConfigDirectory)
        if applyProxy, let importedProxy = result.proxyURL {
            proxyURL = importedProxy
        }
        return result.importedFiles
    }

    /// 把用户选择的 zlib 可执行文件安装到 ~/.local/bin/zlib，返回安装后的路径。
    /// 之前填过的自定义路径若已失效则清空，交回自动探测。
    func installCLIFromFile(_ sourceURL: URL) throws -> String {
        let destination = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/zlib")
        let installedPath = try ZLibHelpers.installCLIBinary(from: sourceURL, to: destination)
        let custom = cliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty, !fileManager.isExecutableFile(atPath: (custom as NSString).expandingTildeInPath) {
            cliPath = ""
        }
        return installedPath
    }

    /// 用账号密码登录 Z-Library；失败时遮住密码后再抛出，避免密码出现在报错里
    func login(email: String, password: String, domain: String? = nil, useEAPI: Bool = false) async throws {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            throw ZLibError.commandFailed(exitCode: 1, message: "请输入 Z-Library 的账号邮箱与密码")
        }
        let arguments = ZLibHelpers.buildLoginArguments(email: trimmedEmail, password: password, domain: domain, useEAPI: useEAPI)
        let output = try await run(arguments, timeout: 45)
        guard output.exitCode != 0 else { return }
        throw ZLibHelpers.classifyFailure(
            exitCode: output.exitCode,
            stdout: ZLibHelpers.sanitizeSensitiveText(String(data: output.stdout, encoding: .utf8) ?? "", secrets: [password]),
            stderr: ZLibHelpers.sanitizeSensitiveText(String(data: output.stderr, encoding: .utf8) ?? "", secrets: [password])
        )
    }

    /// 退出登录：先让 zlib 清除会话，再兜底删除 session.json；任一步失败都不阻断后续清理
    func logout() async throws {
        _ = try? await run(["logout"], timeout: 15)
        let sessionFile = Self.defaultConfigDirectory.appendingPathComponent("session.json")
        if fileManager.fileExists(atPath: sessionFile.path) {
            try fileManager.removeItem(at: sessionFile)
        }
    }

    /// 一键连通性检测：引擎 → 登录 → 网络，逐层给出大白话结论
    func diagnose() async -> ZLibHealthStatus {
        guard let cliPath = resolvedCLIPath() else { return .cliMissing }
        do {
            let profile = try await checkProfile()
            return .ready(profile: profile, cliPath: cliPath, isBundled: cliPath == Self.bundledCLIPath())
        } catch let error as ZLibError {
            switch error {
            case .notLoggedIn:
                return .notLoggedIn(message: "zlib 尚未登录或登录已过期")
            case .timeout:
                return .networkIssue(message: "连接超时")
            case let .commandFailed(_, message), let .invalidOutput(message):
                if ZLibHelpers.isNetworkFailureMessage(message) {
                    return .networkIssue(message: message)
                }
                return .failed(message: message)
            case .cliNotFound, .invalidQuery, .downloadDirectoryUnavailable:
                return .failed(message: error.localizedDescription)
            }
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }
}
