import CryptoKit
import Darwin
import Foundation
import Network
import Observation
import UniformTypeIdentifiers
import zlib

/// 内置局域网／Tailscale HTTP 服务器，将 Gull 的书库、进度与高亮以网页形式提供给手机端。
/// 数据完全由服务端 Gull 维护（LibraryStore / PositionStore / HighlightStore）。
@Observable
final class WebServer {
    static let shared = WebServer()

    static let defaultPort: UInt16 = 8789
    private static let enabledKey = "webServerEnabled"
    private static let portKey = "webServerPort"

    private(set) var isRunning = false
    private(set) var lastError: String?
    private(set) var activePort: UInt16 = defaultPort

    var port: UInt16 {
        didSet {
            if persistsSettings {
                UserDefaults.standard.set(Int(port), forKey: Self.portKey)
            }
            if isRunning && oldValue != port {
                restart()
            }
        }
    }

    var enabled: Bool {
        didSet {
            if persistsSettings {
                UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            }
            if enabled {
                start()
            } else {
                stop()
            }
        }
    }

    @ObservationIgnored private let libraryStore: LibraryStore
    @ObservationIgnored private let positionStore: PositionStore
    @ObservationIgnored private let highlightStore: HighlightStore
    @ObservationIgnored private let defaultThemeIds: () -> (light: String, dark: String)
    @ObservationIgnored private let persistsSettings: Bool

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "me.limboy.gull.webserver", qos: .userInitiated)

    // MARK: - 书库与解析缓存（严格控制 8 GB Mac mini 内存上限）

    @ObservationIgnored private var fileSizeCache: [String: Int] = [:]
    @ObservationIgnored private var bookIdCache: [String: String] = [:]
    @ObservationIgnored private var bookByIdCache: [String: LibraryBook] = [:]
    @ObservationIgnored private var bookIndexRevision: UInt64 = .max
    @ObservationIgnored private var libraryResponseCache: CachedLibraryResponse?

    @ObservationIgnored private var parsedCache: [String: CachedBook] = [:]
    @ObservationIgnored private var parsedOrder: [String] = []
    @ObservationIgnored private let maxCachedBooks: Int
    @ObservationIgnored private let maxCachedBytes: Int

    /// 供测试观测当前已缓存书目数量与字节数。
    var cachedBookCount: Int { parsedCache.count }
    var cachedBookBytes: Int { parsedCache.values.reduce(0) { $0 + $1.estimatedBytes } }

    private struct LibraryCacheKey: Equatable {
        let libraryRevision: UInt64
        let positionRevision: UInt64
        let lightThemeId: String
        let darkThemeId: String
    }

    private struct CachedLibraryResponse {
        let key: LibraryCacheKey
        let rawJSON: Data
        var gzipJSON: Data?
    }

    private struct DynamicContentState: Equatable {
        let pinned: Bool
        let finished: Bool
        let position: ReadingPosition?
        let highlights: [Highlight]
    }

    /// 仅保留资源提供器与预序列化静态 JSON 前缀，不重复持有整本 `chapters.text`／`html` 副本以节省内存。
    private final class CachedBook {
        let bookId: String
        let filePath: String
        let titleKey: String
        let mtime: TimeInterval
        let fileSize: Int
        let identifier: String
        let highlightKey: String
        let resources: any BookResourceProvider
        let staticJSONPrefix: Data
        var lastDynamicState: DynamicContentState?
        var lastGzipBody: Data?

        init(
            bookId: String,
            filePath: String,
            titleKey: String,
            mtime: TimeInterval,
            fileSize: Int,
            identifier: String,
            highlightKey: String,
            resources: any BookResourceProvider,
            staticJSONPrefix: Data
        ) {
            self.bookId = bookId
            self.filePath = filePath
            self.titleKey = titleKey
            self.mtime = mtime
            self.fileSize = fileSize
            self.identifier = identifier
            self.highlightKey = highlightKey
            self.resources = resources
            self.staticJSONPrefix = staticJSONPrefix
        }

        var estimatedBytes: Int {
            staticJSONPrefix.count + (lastGzipBody?.count ?? 0)
        }
    }

    private init() {
        self.libraryStore = .shared
        self.positionStore = .shared
        self.highlightStore = .shared
        self.defaultThemeIds = { (ReaderSettings.shared.lightThemeId, ReaderSettings.shared.darkThemeId) }
        self.persistsSettings = true
        self.maxCachedBooks = 6
        self.maxCachedBytes = 24 * 1024 * 1024

        let savedPort = UserDefaults.standard.integer(forKey: Self.portKey)
        let resolvedPort: UInt16 = (1024...65535).contains(savedPort) ? UInt16(savedPort) : Self.defaultPort
        self.port = resolvedPort
        self.activePort = resolvedPort
        self.enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    /// 供单元测试注入隔离的内存 Store，不读写 UserDefaults 或磁盘配置。
    init(
        libraryStore: LibraryStore,
        positionStore: PositionStore,
        highlightStore: HighlightStore,
        defaultThemeIds: @escaping () -> (light: String, dark: String) = { ("paper", "night") },
        port: UInt16 = 0,
        maxCachedBooks: Int = 6,
        maxCachedBytes: Int = 24 * 1024 * 1024
    ) {
        self.libraryStore = libraryStore
        self.positionStore = positionStore
        self.highlightStore = highlightStore
        self.defaultThemeIds = defaultThemeIds
        self.persistsSettings = false
        self.maxCachedBooks = maxCachedBooks
        self.maxCachedBytes = maxCachedBytes
        self.port = port
        self.activePort = port
        self.enabled = false
    }

    func startIfEnabled() {
        if enabled {
            start()
        }
    }

    func toggle() {
        enabled.toggle()
    }

    func start() {
        guard listener == nil else { return }
        lastError = nil

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            lastError = "无效端口：\(port)"
            isRunning = false
            return
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)

            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.activePort = listener.port?.rawValue ?? self.port
                        self.lastError = nil
                    case .failed(let error):
                        self.lastError = error.localizedDescription
                        self.isRunning = false
                        self.listener?.cancel()
                        self.listener = nil
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }

            self.listener = listener
            listener.start(queue: queue)
        } catch {
            lastError = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        lastError = nil
    }

    func restart() {
        stop()
        start()
    }

    /// 返回当前可用的访问地址列表（局域网 IP、Tailscale IP、localhost）。
    func accessURLs() -> [(label: String, url: String)] {
        let p = activePort
        var result: [(String, String)] = []
        let addrs = Self.localIPv4Addresses()
        for ip in addrs where ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") {
            result.append(("局域网", "http://\(ip):\(p)"))
        }
        for ip in addrs where ip.hasPrefix("100.") {
            result.append(("Tailscale", "http://\(ip):\(p)"))
        }
        result.append(("本机", "http://localhost:\(p)"))
        return result
    }

    // MARK: - 连接处理

    nonisolated private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTP(on: connection, buffer: Data())
    }

    nonisolated private func receiveHTTP(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            // 限制单次请求体最大 4 MB
            if accumulated.count > 4 * 1024 * 1024 {
                self.sendResponse(HTTPResponse.text(status: 413, reason: "Payload Too Large", body: "Request too large"), on: connection)
                return
            }

            switch HTTPRequest.parse(from: accumulated) {
            case .complete(let request):
                Task { @MainActor in
                    let response = await self.handle(request)
                    self.sendResponse(response, on: connection)
                }
            case .incomplete:
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveHTTP(on: connection, buffer: accumulated)
                }
            case .invalid:
                self.sendResponse(HTTPResponse.text(status: 400, reason: "Bad Request", body: "Bad Request"), on: connection)
            }
        }
    }

    nonisolated private func sendResponse(_ response: HTTPResponse, on connection: NWConnection) {
        let wire = response.serialize()
        connection.send(content: wire, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - 结构化定位日志（直写 stderr，落入 ~/Library/Logs/gull-headless.err.log）

    private static let logDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private static func sanitizeLogText(_ raw: String, maxLen: Int = 300) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= maxLen { return cleaned }
        return String(cleaned.prefix(maxLen)) + "…"
    }

    private func logDiagnostic(_ level: String, _ message: String) {
        let ts = Self.logDateFormatter.string(from: Date())
        let line = "[\(ts)] [FolioWeb] [\(level)] \(Self.sanitizeLogText(message, maxLen: 600))\n"
        if let data = line.data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }

    // MARK: - 路由分发

    func handle(_ req: HTTPRequest) async -> HTTPResponse {
        let start = CFAbsoluteTimeGetCurrent()
        let response = await dispatch(req)
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)

        // 记录 5xx 服务端异常、非常规 4xx 与慢请求，避免刷屏又确保问题可追溯
        if response.status >= 500 {
            let snippet = String(data: response.body.prefix(240), encoding: .utf8) ?? ""
            logDiagnostic("ERROR", "\(req.method) \(req.path) -> \(response.status) (\(elapsedMs)ms) body=\(snippet)")
        } else if response.status >= 400 && !req.path.hasSuffix("/cover") && req.path != "/favicon.ico" {
            let snippet = String(data: response.body.prefix(180), encoding: .utf8) ?? ""
            logDiagnostic("WARN", "\(req.method) \(req.path) -> \(response.status) (\(elapsedMs)ms) body=\(snippet)")
        } else if req.path.hasPrefix("/api/") && elapsedMs >= 1500 {
            logDiagnostic("SLOW", "\(req.method) \(req.path) -> \(response.status) (\(elapsedMs)ms)")
        }
        return response
    }

    private func dispatch(_ req: HTTPRequest) async -> HTTPResponse {
        if req.method == "OPTIONS" {
            return HTTPResponse(status: 204, reason: "No Content", headers: Self.corsHeaders(), body: Data())
        }

        let path = req.path
        let acceptsGzip = HTTPCompression.acceptsGzip(req.header("accept-encoding"))

        // 1. 静态资源与网页壳（同时支持 GET 与 HEAD，便于北辰等探活检查）
        if req.method == "GET" || req.method == "HEAD" {
            let isHead = req.method == "HEAD"
            if path == "/" || path == "/index.html" {
                return maybeHead(serveWebFile("mobile.html", acceptsGzip: acceptsGzip), isHead: isHead)
            }
            if path == "/mobile.css" || path == "/mobile.js" || path == "/reader.css"
                || path == "/sw.js" || path == "/manifest.webmanifest" || path == "/icon.svg" {
                return maybeHead(serveWebFile(String(path.dropFirst()), acceptsGzip: acceptsGzip), isHead: isHead)
            }
            if path.hasPrefix("/fonts/") {
                return maybeHead(serveWebFile(String(path.dropFirst()), acceptsGzip: acceptsGzip), isHead: isHead)
            }
        }

        // 2. 健康检查与前端错误诊断上报
        if (req.method == "GET" || req.method == "HEAD") && path == "/api/health" {
            return maybeHead(jsonResponse([
                "ok": true,
                "app": "Folio",
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.4.3",
                "booksCount": libraryStore.books.count,
                "port": Int(activePort),
                "headless": AppDelegate.shared?.isHeadless ?? false,
            ], acceptsGzip: acceptsGzip), isHead: req.method == "HEAD")
        }

        if req.method == "POST" && path == "/api/client-log" {
            if req.body.count <= 2048,
               let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] {
                let ctx = Self.sanitizeLogText(String(describing: obj["context"] ?? "client"), maxLen: 80)
                let msg = Self.sanitizeLogText(String(describing: obj["message"] ?? ""), maxLen: 260)
                let extra = Self.sanitizeLogText(String(describing: obj["detail"] ?? ""), maxLen: 200)
                logDiagnostic("CLIENT", "context=\(ctx) msg=\(msg) detail=\(extra)")
            }
            return jsonResponse(["ok": true])
        }

        // 3. 书库列表
        if req.method == "GET" && path == "/api/library" {
            return handleLibrary(acceptsGzip: acceptsGzip)
        }

        // 4. Z-Library 找书：状态、配额、搜索、书籍详情、读者书评、封面代理与下载入库
        if path.hasPrefix("/api/zlib/") {
            switch (req.method, path) {
            case ("GET", "/api/zlib/status"):
                return handleZLibStatus()
            case ("GET", "/api/zlib/profile"):
                return await handleZLibProfile()
            case ("GET", "/api/zlib/search"):
                return await handleZLibSearch(query: req.query)
            case ("GET", "/api/zlib/detail"):
                return await handleZLibDetail(query: req.query)
            case ("GET", "/api/zlib/comments"):
                return await handleZLibComments(query: req.query)
            case ("GET", "/api/zlib/cover"):
                return await handleZLibCover(rawURL: req.query["url"])
            case ("POST", "/api/zlib/download"):
                return await handleZLibDownload(body: req.body)
            default:
                return HTTPResponse.jsonError(status: 404, message: "Endpoint not found")
            }
        }

        // 5. 书籍接口 /api/books/<id>/...
        if path.hasPrefix("/api/books/") {
            let tail = String(path.dropFirst("/api/books/".count))
            let parts = tail.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else {
                return HTTPResponse.jsonError(status: 404, message: "Not Found")
            }
            let bookId = parts[0]
            let action = parts[1]

            guard let book = findBook(byId: bookId) else {
                return HTTPResponse.jsonError(status: 404, message: "Book not found")
            }

            switch (req.method, action) {
            case ("GET", "cover"):
                return await handleCover(book)
            case ("GET", "content"):
                return await handleContent(book, bookId: bookId, acceptsGzip: acceptsGzip)
            case ("GET", "res"):
                let resPath = parts.dropFirst(2).joined(separator: "/").removingPercentEncoding ?? ""
                return await handleResource(book, bookId: bookId, resourcePath: resPath)
            case ("GET", "file"), ("HEAD", "file"):
                let download = req.query["download"] == "1" || req.query["download"] == "true"
                return maybeHead(handleRawFile(book, rangeHeader: req.header("range"), forceDownload: download), isHead: req.method == "HEAD")
            case ("PUT", "position"), ("POST", "position"):
                return handleSavePosition(book, body: req.body)
            case ("POST", "highlights"):
                return handleAddHighlight(book, body: req.body)
            case ("DELETE", "highlights") where parts.count >= 3:
                return handleDeleteHighlight(book, highlightId: parts[2], query: req.query)
            case ("POST", "pin"):
                libraryStore.togglePin(book.filePath)
                libraryStore.flush()
                let updated = libraryStore.book(at: book.filePath)
                return jsonResponse(["ok": true, "pinned": updated?.pinned ?? false])
            case ("POST", "finish"):
                libraryStore.toggleFinished(book.filePath)
                libraryStore.flush()
                let updated = libraryStore.book(at: book.filePath)
                return jsonResponse(["ok": true, "finished": updated?.finished ?? false])
            default:
                return HTTPResponse.jsonError(status: 404, message: "Endpoint not found")
            }
        }

        return HTTPResponse.jsonError(status: 404, message: "Not Found")
    }

    // MARK: - API 处理函数

    private func handleLibrary(acceptsGzip: Bool) -> HTTPResponse {
        let themeIds = defaultThemeIds()
        let cacheKey = LibraryCacheKey(
            libraryRevision: libraryStore.revision,
            positionRevision: positionStore.revision,
            lightThemeId: themeIds.light,
            darkThemeId: themeIds.dark
        )

        if var cached = libraryResponseCache, cached.key == cacheKey {
            if acceptsGzip && cached.rawJSON.count >= HTTPCompression.minCompressSize {
                if cached.gzipJSON == nil {
                    cached.gzipJSON = HTTPCompression.gzip(cached.rawJSON)
                    libraryResponseCache = cached
                }
                if let gzipData = cached.gzipJSON {
                    return jsonDataResponse(gzipData, isGzipped: true)
                }
            }
            return jsonDataResponse(cached.rawJSON, isGzipped: false)
        }

        syncBookIndexesIfNeeded()
        let items: [[String: Any]] = libraryStore.books.map { book in
            let id = cachedBookId(for: book.filePath)
            let pos = positionStore.position(for: book.filePath)
            let ext = book.url.pathExtension.lowercased()
            let folderName = book.folderPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            let fileSize = cachedFileSize(for: book)
            var item: [String: Any] = [
                "id": id,
                "title": book.title,
                "format": ext,
                "fileName": book.url.lastPathComponent,
                "fileSize": fileSize,
                "fileUrl": "/api/books/\(id)/file",
                "downloadUrl": "/api/books/\(id)/file?download=1",
                "folder": folderName,
                "folderPath": book.folderPath ?? "",
                "pinned": book.pinned,
                "finished": book.finished,
                "createdAt": book.createdAt,
                "progress": pos?.progress ?? 0,
                "coverUrl": "/api/books/\(id)/cover",
            ]
            if let chapterId = pos?.chapterId {
                item["chapterId"] = chapterId
            }
            if let lastReadAt = pos?.lastReadAt, lastReadAt > 0 {
                item["lastReadAt"] = lastReadAt
            }
            return item
        }

        let folders = Self.encodeFolders(libraryStore.folders)
        let activeBookId = libraryStore.activePath.map { cachedBookId(for: $0) }

        let themes: [String: Any] = [
            "light": ReaderTheme.light.map { Self.themeDict($0) },
            "dark": ReaderTheme.dark.map { Self.themeDict($0) },
            "defaultLight": themeIds.light,
            "defaultDark": themeIds.dark,
        ]

        var payload: [String: Any] = [
            "books": items,
            "folders": folders,
            "count": items.count,
            "themes": themes,
        ]
        if let activeBookId { payload["activeBookId"] = activeBookId }

        let rawJSON = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let gzipJSON: Data? = (acceptsGzip && rawJSON.count >= HTTPCompression.minCompressSize)
            ? HTTPCompression.gzip(rawJSON)
            : nil
        libraryResponseCache = CachedLibraryResponse(key: cacheKey, rawJSON: rawJSON, gzipJSON: gzipJSON)

        if let gzipJSON {
            return jsonDataResponse(gzipJSON, isGzipped: true)
        }
        return jsonDataResponse(rawJSON, isGzipped: false)
    }

    // MARK: - Z-Library 找书与下载（复用 ZLibService 纯 Swift 原生 EAPI 引擎）

    /// 纯本地即时返回：原生引擎可用状态、登录状态、生效代理与可选下载目录，不联网
    private func handleZLibStatus() -> HTTPResponse {
        let service = ZLibService.shared
        let directories: [[String: String]] = service.availableDownloadDirectories(from: libraryStore).map {
            ["label": $0.label, "path": $0.path]
        }
        return jsonResponse([
            "ok": true,
            "available": true,
            "cliPath": "Folio 原生内置引擎",
            "signedIn": service.isSignedIn,
            "domain": service.domain,
            "proxy": service.effectiveProxyDisplay(),
            "directories": directories,
            "defaultDirectory": service.resolvedDefaultDownloadDirectory(from: libraryStore),
        ])
    }

    /// 查询当日下载额度（需联网，走 zlib CLI）
    private func handleZLibProfile() async -> HTTPResponse {
        do {
            let profile = try await ZLibService.shared.checkProfile()
            return jsonResponse([
                "ok": true,
                "used": profile.used,
                "total": profile.total,
                "remaining": profile.remaining,
            ])
        } catch {
            return zlibErrorResponse(error)
        }
    }

    private func handleZLibSearch(query: [String: String]) async -> HTTPResponse {
        let keyword = (query["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            return HTTPResponse.jsonError(status: 400, message: "请输入搜索关键词")
        }
        let page = max(1, Int(query["page"] ?? "") ?? 1)
        let count = min(50, max(1, Int(query["count"] ?? "") ?? 20))
        let format = ZLibFormatFilter(rawValue: (query["format"] ?? "").lowercased()) ?? .all

        do {
            let result = try await ZLibService.shared.search(query: keyword, page: page, count: count, format: format)
            let books: [[String: Any]] = result.books.map { book in
                [
                    "id": book.id,
                    "hash": book.hash ?? "",
                    "name": book.name,
                    "authors": book.authors ?? [],
                    "authorDisplay": book.authorDisplay,
                    "publisher": book.publisher ?? "",
                    "year": book.year ?? "",
                    "language": book.language ?? "",
                    "extension": book.fileExtension ?? "",
                    "formatLabel": book.formatLabel,
                    "size": book.size ?? "",
                    "rating": book.rating ?? "",
                    "description": book.plainDescription ?? "",
                    "coverUrl": zlibCoverProxyPath(book.cover),
                ]
            }
            return jsonResponse([
                "ok": true,
                "page": result.page,
                "totalPages": result.totalPages,
                "books": books,
            ])
        } catch {
            return zlibErrorResponse(error)
        }
    }

    /// 书籍详情：补全完整简介与出版信息，供手机端搜书卡片展开时按需拉取
    private func handleZLibDetail(query: [String: String]) async -> HTTPResponse {
        let id = (query["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hash = (query["hash"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !hash.isEmpty else {
            return HTTPResponse.jsonError(status: 400, message: "缺少书籍 ID 或校验参数")
        }

        do {
            let detail = try await ZLibService.shared.fetchBookDetail(id: id, hash: hash)
            return jsonResponse([
                "ok": true,
                "book": [
                    "id": detail.id,
                    "hash": detail.hash,
                    "title": detail.title,
                    "author": detail.author,
                    "publisher": detail.publisher,
                    "year": detail.year,
                    "language": detail.language,
                    "pages": detail.pages,
                    "extension": detail.fileExtension,
                    "size": detail.displaySize,
                    "isbn": detail.isbn,
                    "series": detail.series,
                    "rating": detail.displayRating ?? "",
                    // 简介原文可能带 HTML，统一去标签后再下发，前端仍按纯文本渲染
                    "description": ZLibHelpers.stripHTML(detail.description),
                    "coverUrl": zlibCoverProxyPath(detail.coverURL),
                ],
            ])
        } catch {
            return zlibErrorResponse(error)
        }
    }

    /// 读者书评：返回主评与各自的回复楼层，供手机端搜书卡片展开时按需拉取
    private func handleZLibComments(query: [String: String]) async -> HTTPResponse {
        let id = (query["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            return HTTPResponse.jsonError(status: 400, message: "缺少书籍 ID")
        }

        func commentJSON(_ comment: ZLibraryComment) -> [String: Any] {
            [
                "id": comment.id,
                "userName": comment.userName,
                "date": comment.date,
                "text": comment.text,
            ]
        }

        do {
            let response = try await ZLibService.shared.fetchComments(bookId: id)
            let threads: [[String: Any]] = response.threads.map { thread in
                var item: [String: Any] = ["comment": commentJSON(thread.comment)]
                if !thread.replies.isEmpty {
                    item["replies"] = thread.replies.map(commentJSON)
                }
                return item
            }
            return jsonResponse([
                "ok": true,
                "commentsDisabled": response.commentsDisabled,
                "count": response.count,
                "threads": threads,
            ])
        } catch {
            return zlibErrorResponse(error)
        }
    }

    /// 把搜索结果里的封面地址换成本服务器的代理地址；地址不合法时返回空串，前端降级为占位块
    private func zlibCoverProxyPath(_ cover: String?) -> String {
        guard let url = Self.validatedExternalCoverURL(cover),
              let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            return ""
        }
        return "/api/zlib/cover?url=" + encoded
    }

    /// 封面抓取过程中可识别的失败原因
    private nonisolated enum ZLibCoverError: Error {
        case notFound
        case redirectedToPrivateHost
        case tooLarge
    }

    /// 封面图片代理：先校验目标地址防 SSRF，再代为请求并原样返回图片
    private func handleZLibCover(rawURL: String?) async -> HTTPResponse {
        guard let url = Self.validatedExternalCoverURL(rawURL) else {
            return HTTPResponse.jsonError(status: 400, message: "非法的封面地址")
        }
        let session = ZLibService.shared.imageSession()
        do {
            // 读取放到后台线程，不占用主线程
            let (data, contentType) = try await Task.detached(priority: .userInitiated) {
                try await Self.fetchExternalImage(session: session, url: url, limit: 3 * 1024 * 1024)
            }.value
            var headers = Self.corsHeaders()
            headers["Content-Type"] = contentType
            headers["Cache-Control"] = "public, max-age=86400"
            return HTTPResponse(status: 200, reason: "OK", headers: headers, body: data)
        } catch ZLibCoverError.notFound {
            return HTTPResponse.jsonError(status: 404, message: "封面不存在")
        } catch ZLibCoverError.redirectedToPrivateHost {
            return HTTPResponse.jsonError(status: 502, message: "封面地址重定向到了不允许的主机")
        } catch ZLibCoverError.tooLarge {
            return HTTPResponse.jsonError(status: 502, message: "封面图片超过 3 MB 上限")
        } catch {
            return HTTPResponse.jsonError(status: 502, message: "封面获取失败：\(error.localizedDescription)")
        }
    }

    /// 流式读取外部图片并限制体积，返回图片数据与图片 MIME 类型
    nonisolated private static func fetchExternalImage(session: URLSession, url: URL, limit: Int) async throws -> (Data, String) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ZLibCoverError.notFound
        }
        // 跟随重定向后的最终地址同样不得落到内网
        if let finalURL = http.url, validatedExternalCoverURL(finalURL.absoluteString) == nil {
            throw ZLibCoverError.redirectedToPrivateHost
        }
        // 边收边计数，超限立即停止读取，避免超大响应占满内存
        var data = Data()
        data.reserveCapacity(Int(min(max(http.expectedContentLength, 0), Int64(limit))))
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit {
                throw ZLibCoverError.tooLarge
            }
        }
        guard !data.isEmpty else {
            throw ZLibCoverError.notFound
        }
        // 仅透传图片类型，其余一律按 JPEG 返回，防止借封面接口向本域注入脚本
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        return (data, contentType.hasPrefix("image/") ? contentType : "image/jpeg")
    }

    /// 下载入库：目录限定在书库白名单内，完成后返回可直达的书籍 ID
    private func handleZLibDownload(body: Data) async -> HTTPResponse {
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let zlibId = (payload["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !zlibId.isEmpty else {
            return HTTPResponse.jsonError(status: 400, message: "缺少书籍 ID")
        }
        let trimmedName = (payload["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedHash = (payload["hash"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let book = ZLibBook(
            id: zlibId,
            name: trimmedName.isEmpty ? "book" : trimmedName,
            hash: (trimmedHash?.isEmpty == false) ? trimmedHash : nil,
            isbn: nil, url: nil, cover: nil, authors: nil, publisher: nil,
            year: nil, language: nil, fileExtension: nil, size: nil, rating: nil, quality: nil,
            description: nil, downloadURL: nil
        )

        let service = ZLibService.shared
        let allowed = Set(service.availableDownloadDirectories(from: libraryStore).map { ($0.path as NSString).standardizingPath })
        let requested = (payload["directory"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetDirectory: String
        if requested.isEmpty {
            targetDirectory = service.resolvedDefaultDownloadDirectory(from: libraryStore)
        } else {
            guard allowed.contains((requested as NSString).standardizingPath) else {
                return HTTPResponse.jsonError(status: 403, message: "不允许下载到书库以外的目录")
            }
            targetDirectory = requested
        }

        do {
            let newFile = try await service.download(book: book, to: targetDirectory)
            // 书库已变化：丢弃列表缓存并重建索引，下面的查找才能命中新书
            libraryResponseCache = nil
            syncBookIndexesIfNeeded()
            var matchedBookId = ""
            if let newFile {
                let normalizedNew = (newFile as NSString).standardizingPath
                let matched = libraryStore.books.first { ($0.filePath as NSString).standardizingPath == normalizedNew }
                let candidate = cachedBookId(for: matched?.filePath ?? newFile)
                // 只有索引里确实存在这本书才返回，保证前端拿到的 ID 一定能打开
                if findBook(byId: candidate) != nil {
                    matchedBookId = candidate
                }
            }
            return jsonResponse([
                "ok": true,
                "filePath": newFile ?? "",
                "fileName": newFile.map { ($0 as NSString).lastPathComponent } ?? "",
                "bookId": matchedBookId,
            ])
        } catch {
            return zlibErrorResponse(error)
        }
    }

    /// 把 Z-Library 相关错误映射为 HTTP 状态码与中文说明
    private func zlibErrorResponse(_ error: Error) -> HTTPResponse {
        let status: Int
        if let native = error as? ZLibraryError {
            switch native {
            case .notLoggedIn, .sessionExpired: status = 401
            case .invalidDomain, .invalidBookRef, .invalidCookieFile, .missingSessionCookies: status = 400
            case .botProtection: status = 502
            default: status = 502
            }
        } else if let urlError = error as? URLError, urlError.code == .timedOut {
            status = 504
        } else {
            switch error as? ZLibError {
            case .cliNotFound: status = 503
            case .notLoggedIn: status = 401
            case .timeout: status = 504
            case .invalidQuery: status = 400
            default: status = 502
            }
        }
        return HTTPResponse.jsonError(status: status, message: error.localizedDescription)
    }

    /// 校验外部封面地址：仅放行 http／https 且指向公网主机的 URL，拒绝内网、回环与链路本地地址（防 SSRF）。
    nonisolated static func validatedExternalCoverURL(_ raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        // 兼容不同系统版本对 IPv6 字面量是否带方括号的差异
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !isPrivateHost(host) else { return nil }
        return url
    }

    nonisolated private static func isPrivateHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        if host.contains(":") {
            // IPv6：回环、未指定地址、链路本地（fe80::/10）与唯一本地地址（fc00::/7）
            if host == "::1" || host == "::" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") {
                return true
            }
            // IPv4 映射地址（如 ::ffff:127.0.0.1）按内嵌的 IPv4 再判一次；十六进制写法直接拒绝
            if host.hasPrefix("::ffff:") {
                let embedded = String(host.dropFirst(7))
                return embedded.contains(":") || isPrivateHost(embedded)
            }
            return false
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let octets = labels.compactMap { UInt8($0) }
        // 非四段十进制的纯数字或十六进制写法（如 2130706433、0x7f.1 即 127.0.0.1）一律拒绝
        guard octets.count == 4 else {
            return labels.allSatisfy { label in
                label.allSatisfy(\.isNumber)
                    || (label.hasPrefix("0x") && label.dropFirst(2).allSatisfy(\.isHexDigit))
            }
        }
        let first = Int(octets[0])
        let second = Int(octets[1])
        if first == 0 || first == 10 || first == 127 { return true }
        if first == 192 && second == 168 || first == 169 && second == 254 { return true }
        // 172.16~31 为私有地址；100.64~127 为运营商级 NAT 段（含 Tailscale 节点）
        if first == 172 && (16...31).contains(second) || first == 100 && (64...127).contains(second) { return true }
        return false
    }

    private func handleCover(_ book: LibraryBook) async -> HTTPResponse {
        guard let data = await CoverService.shared.coverData(for: book.filePath) else {
            return HTTPResponse(status: 404, reason: "Not Found", headers: Self.corsHeaders(), body: Data())
        }
        var headers = Self.corsHeaders()
        headers["Content-Type"] = "image/jpeg"
        headers["Cache-Control"] = "public, max-age=3600"
        return HTTPResponse(status: 200, reason: "OK", headers: headers, body: data)
    }

    private func handleContent(_ book: LibraryBook, bookId: String, acceptsGzip: Bool) async -> HTTPResponse {
        let format = BookFormat(url: book.url)
        let pos = positionStore.position(for: book.filePath)
        var posDict: [String: Any] = [
            "progress": pos?.progress ?? 0,
            "chapterId": pos?.chapterId as Any,
            "ratio": pos?.ratio as Any,
        ]
        if let lastReadAt = pos?.lastReadAt, lastReadAt > 0 {
            posDict["lastReadAt"] = lastReadAt
        }

        let fileName = book.url.lastPathComponent

        if format == .pdf {
            let fileSize = cachedFileSize(for: book)
            let hKey = HighlightStore.key(filePath: book.filePath, identifier: nil)
            let highlights = highlightStore.highlights(for: hKey).map { Self.highlightDict($0) }
            return jsonResponse([
                "id": bookId,
                "title": book.title,
                "format": "pdf",
                "fileName": fileName,
                "fileSize": fileSize,
                "fileUrl": "/api/books/\(bookId)/file",
                "downloadUrl": "/api/books/\(bookId)/file?download=1",
                "highlightKey": hKey,
                "pinned": book.pinned,
                "finished": book.finished,
                "position": posDict,
                "highlights": highlights,
            ], acceptsGzip: acceptsGzip)
        }

        do {
            let cached = try await loadCachedBook(book, bookId: bookId)
            highlightStore.migrate(from: book.filePath, to: cached.highlightKey)
            let highlights = highlightStore.highlights(for: cached.highlightKey)
            let dynamicState = DynamicContentState(
                pinned: book.pinned,
                finished: book.finished,
                position: pos,
                highlights: highlights
            )

            // 动态字段未变更且客户端接受 gzip 时，直接零拷贝返回已缓存 gzip 响应
            if acceptsGzip,
               cached.lastDynamicState == dynamicState,
               let cachedGzip = cached.lastGzipBody {
                return jsonDataResponse(cachedGzip, isGzipped: true)
            }

            // 仅序列化极小的动态尾部并与预序列化静态前缀拼接，避免重复组装和序列化整本书章节
            let dynamicObj: [String: Any] = [
                "pinned": book.pinned,
                "finished": book.finished,
                "position": posDict,
                "highlights": highlights.map { Self.highlightDict($0) },
            ]
            let dynamicData = try JSONSerialization.data(withJSONObject: dynamicObj)
            var fullJSON = Data(capacity: cached.staticJSONPrefix.count + dynamicData.count)
            fullJSON.append(cached.staticJSONPrefix)
            fullJSON.append(UInt8(ascii: ","))
            fullJSON.append(dynamicData.dropFirst())

            if acceptsGzip && fullJSON.count >= HTTPCompression.minCompressSize {
                let level: Int32 = fullJSON.count >= 131_072 ? Z_BEST_SPEED : Z_DEFAULT_COMPRESSION
                let payloadToCompress = fullJSON
                let compressed: Data?
                if payloadToCompress.count >= 65_536 {
                    compressed = await Task.detached(priority: .userInitiated) {
                        HTTPCompression.gzip(payloadToCompress, level: level)
                    }.value
                } else {
                    compressed = HTTPCompression.gzip(payloadToCompress, level: level)
                }

                if let compressed {
                    cached.lastDynamicState = dynamicState
                    cached.lastGzipBody = compressed
                    evictParsedCacheIfNeeded(preserving: bookId)
                    return jsonDataResponse(compressed, isGzipped: true)
                }
            }

            return jsonDataResponse(fullJSON, isGzipped: false)
        } catch {
            logDiagnostic("ERROR", "book request failed bookId=\(bookId) title=\"\(book.title)\" file=\"\(book.url.lastPathComponent)\" error=\(error)")
            return HTTPResponse.jsonError(status: 500, message: error.localizedDescription)
        }
    }

    private func handleResource(_ book: LibraryBook, bookId: String, resourcePath: String) async -> HTTPResponse {
        guard !resourcePath.isEmpty else {
            return HTTPResponse.jsonError(status: 404, message: "Resource not found")
        }
        do {
            let cached = try await loadCachedBook(book, bookId: bookId)
            let provider = cached.resources
            let resource = await Task.detached(priority: .userInitiated) {
                provider.resource(at: resourcePath)
            }.value
            guard let resource else {
                return HTTPResponse.jsonError(status: 404, message: "Resource not found")
            }
            var headers = Self.corsHeaders()
            headers["Content-Type"] = resource.mimeType
            headers["Cache-Control"] = "public, max-age=86400"
            return HTTPResponse(status: 200, reason: "OK", headers: headers, body: resource.data)
        } catch {
            logDiagnostic("ERROR", "book request failed bookId=\(bookId) title=\"\(book.title)\" file=\"\(book.url.lastPathComponent)\" error=\(error)")
            return HTTPResponse.jsonError(status: 500, message: error.localizedDescription)
        }
    }

    private func handleRawFile(_ book: LibraryBook, rangeHeader: String?, forceDownload: Bool) -> HTTPResponse {
        guard let handle = try? FileHandle(forReadingFrom: book.url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: book.filePath),
              let fileSize = (attrs[.size] as? NSNumber)?.intValue else {
            return HTTPResponse.jsonError(status: 404, message: "File not found")
        }
        defer { try? handle.close() }

        let ext = book.url.pathExtension.lowercased()
        let mime: String
        switch ext {
        case "epub": mime = "application/epub+zip"
        case "pdf": mime = "application/pdf"
        case "mobi", "prc": mime = "application/x-mobipocket-ebook"
        case "azw3", "azw": mime = "application/vnd.amazon.ebook"
        default: mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }

        let rawName = book.url.lastPathComponent
        let encodedName = Self.encodeRFC5987(rawName)
        let asciiFallback = Self.asciiFilenameFallback(rawName, ext: ext)
        let disposition = forceDownload ? "attachment" : "inline"
        var headers = Self.corsHeaders()
        headers["Content-Type"] = mime
        headers["Accept-Ranges"] = "bytes"
        headers["Content-Disposition"] = "\(disposition); filename=\"\(asciiFallback)\"; filename*=UTF-8''\(encodedName)"
        headers["Access-Control-Expose-Headers"] = "Content-Disposition, Content-Length, Content-Type"

        if let rangeHeader, rangeHeader.hasPrefix("bytes="), fileSize > 0 {
            let spec = String(rangeHeader.dropFirst("bytes=".count)).split(separator: ",", maxSplits: 1).first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if bounds.count == 2 {
                let start = Int(bounds[0]) ?? 0
                let end = bounds[1].isEmpty ? (fileSize - 1) : min(Int(bounds[1]) ?? (fileSize - 1), fileSize - 1)
                if start >= 0 && start <= end && end < fileSize {
                    try? handle.seek(toOffset: UInt64(start))
                    let data = (try? handle.read(upToCount: end - start + 1)) ?? Data()
                    headers["Content-Range"] = "bytes \(start)-\(end)/\(fileSize)"
                    return HTTPResponse(status: 206, reason: "Partial Content", headers: headers, body: data)
                }
            }
        }

        let data = (try? handle.readToEnd()) ?? Data()
        return HTTPResponse(status: 200, reason: "OK", headers: headers, body: data)
    }

    private func handleSavePosition(_ book: LibraryBook, body: Data) -> HTTPResponse {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let progress = (obj["progress"] as? NSNumber)?.doubleValue else {
            return HTTPResponse.jsonError(status: 400, message: "Invalid position payload")
        }
        let rawLastReadAt = (obj["lastReadAt"] as? NSNumber)?.doubleValue
        let validLastReadAt = rawLastReadAt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let pos = ReadingPosition(
            progress: progress,
            chapterId: obj["chapterId"] as? String,
            ratio: (obj["ratio"] as? NSNumber)?.doubleValue,
            lastReadAt: validLastReadAt ?? Date().timeIntervalSince1970 * 1000
        )
        positionStore.setPosition(pos, for: book.filePath)
        positionStore.flush()
        var responsePayload: [String: Any] = ["ok": true, "progress": pos.progress]
        if let ts = pos.lastReadAt { responsePayload["lastReadAt"] = ts }
        return jsonResponse(responsePayload)
    }

    private func handleAddHighlight(_ book: LibraryBook, body: Data) -> HTTPResponse {
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let chapterId = obj["chapterId"] as? String,
              let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return HTTPResponse.jsonError(status: 400, message: "Invalid highlight payload")
        }
        let hKey = (obj["highlightKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? HighlightStore.key(filePath: book.filePath, identifier: nil)
        let highlight = Highlight(
            id: (obj["id"] as? String) ?? UUID().uuidString,
            chapterId: chapterId,
            start: (obj["start"] as? NSNumber)?.intValue ?? 0,
            end: (obj["end"] as? NSNumber)?.intValue ?? text.count,
            text: text,
            prefix: obj["prefix"] as? String,
            suffix: obj["suffix"] as? String,
            createdAt: Date().timeIntervalSince1970 * 1000
        )
        highlightStore.add(highlight, key: hKey)
        highlightStore.flush()
        return jsonResponse(["ok": true, "highlight": Self.highlightDict(highlight)])
    }

    private func handleDeleteHighlight(_ book: LibraryBook, highlightId: String, query: [String: String]) -> HTTPResponse {
        let hKey = query["key"].flatMap { $0.isEmpty ? nil : $0 }
            ?? HighlightStore.key(filePath: book.filePath, identifier: nil)
        highlightStore.remove(highlightId, key: hKey)
        highlightStore.flush()
        return jsonResponse(["ok": true])
    }

    // MARK: - 书籍解析与静态 JSON 预序列化缓存

    private nonisolated struct ParsedStaticBook: Sendable {
        let identifier: String
        let highlightKey: String
        let resources: any BookResourceProvider
        let staticJSONPrefix: Data
    }

    private nonisolated static func parseAndSerializeStaticBook(
        url: URL,
        filePath: String,
        bookId: String,
        fallbackTitle: String,
        fileName: String,
        fileSize: Int
    ) throws -> ParsedStaticBook {
        try BookLimits.validate(url)
        let format = BookFormat(url: url)
        let token = "web-\(bookId)"
        var result = format == .epub
            ? try EPUBParser.parse(url: url, token: token)
            : try MOBIParser.parse(url: url, token: token)

        // 将 gull://app/book/<token>/res/ 重写为网页可访问的相对 API 路径
        let gullPrefix = "gull://app/book/\(token)/res/"
        let webPrefix = "/api/books/\(bookId)/res/"
        for i in result.chapters.indices {
            if result.chapters[i].html.contains(gullPrefix) {
                result.chapters[i].html = result.chapters[i].html.replacingOccurrences(of: gullPrefix, with: webPrefix)
            }
        }
        if result.css.contains(gullPrefix) {
            result.css = result.css.replacingOccurrences(of: gullPrefix, with: webPrefix)
        }

        let hKey = HighlightStore.key(filePath: filePath, identifier: result.identifier)
        let chapters: [[String: Any]] = result.chapters.map { ch in
            [
                "id": ch.id,
                "href": ch.href,
                "html": ch.html,
                "styleScope": ch.styleScope,
                "bodyClasses": ch.bodyClasses,
            ]
        }
        let toc = encodeToc(result.toc)
        let staticObj: [String: Any] = [
            "id": bookId,
            "title": result.title.isEmpty ? fallbackTitle : result.title,
            "format": format?.rawValue ?? "epub",
            "fileName": fileName,
            "fileSize": fileSize,
            "fileUrl": "/api/books/\(bookId)/file",
            "downloadUrl": "/api/books/\(bookId)/file?download=1",
            "language": result.language,
            "identifier": result.identifier,
            "highlightKey": hKey,
            "css": result.css,
            "toc": toc,
            "chapters": chapters,
        ]
        let staticJSON = try JSONSerialization.data(withJSONObject: staticObj)
        guard staticJSON.last == UInt8(ascii: "}") else {
            throw BookError.malformed("Failed to serialize static book payload")
        }
        let prefix = staticJSON.dropLast()
        return ParsedStaticBook(
            identifier: result.identifier,
            highlightKey: hKey,
            resources: result.resources,
            staticJSONPrefix: Data(prefix)
        )
    }

    private func loadCachedBook(_ book: LibraryBook, bookId: String) async throws -> CachedBook {
        let url = book.url
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let fileSize = values?.fileSize ?? cachedFileSize(for: book)
        if let diskSize = values?.fileSize, fileSizeCache[book.filePath] != diskSize {
            fileSizeCache[book.filePath] = diskSize
            libraryResponseCache = nil
        }

        if let cached = parsedCache[bookId],
           cached.filePath == book.filePath,
           cached.mtime == mtime,
           cached.fileSize == fileSize,
           cached.titleKey == book.title {
            touchParsedOrder(bookId)
            return cached
        }

        let filePath = book.filePath
        let fallbackTitle = book.title
        let fileName = book.url.lastPathComponent
        let built = try await Task.detached(priority: .userInitiated) {
            try Self.parseAndSerializeStaticBook(
                url: url,
                filePath: filePath,
                bookId: bookId,
                fallbackTitle: fallbackTitle,
                fileName: fileName,
                fileSize: fileSize
            )
        }.value

        let entry = CachedBook(
            bookId: bookId,
            filePath: filePath,
            titleKey: fallbackTitle,
            mtime: mtime,
            fileSize: fileSize,
            identifier: built.identifier,
            highlightKey: built.highlightKey,
            resources: built.resources,
            staticJSONPrefix: built.staticJSONPrefix
        )

        // 超出单本上限的巨型书籍不常驻缓存，确保 8 GB Mac mini 内存不膨胀
        if entry.estimatedBytes <= maxCachedBytes {
            parsedCache[bookId] = entry
            touchParsedOrder(bookId)
            evictParsedCacheIfNeeded(preserving: bookId)
        } else {
            parsedCache[bookId] = nil
            parsedOrder.removeAll { $0 == bookId }
        }
        return entry
    }

    private func touchParsedOrder(_ bookId: String) {
        parsedOrder.removeAll { $0 == bookId }
        parsedOrder.append(bookId)
    }

    private func evictParsedCacheIfNeeded(preserving protectedId: String) {
        while parsedOrder.count > maxCachedBooks {
            let oldest = parsedOrder.removeFirst()
            parsedCache[oldest] = nil
        }
        var total = cachedBookBytes
        while total > maxCachedBytes, parsedOrder.count > 1 {
            guard let evictIdx = parsedOrder.firstIndex(where: { $0 != protectedId }) else { break }
            let oldest = parsedOrder.remove(at: evictIdx)
            if let removed = parsedCache.removeValue(forKey: oldest) {
                total -= removed.estimatedBytes
            }
        }
        // 若单本加上 gzip 缓存仍超限，优先释放其 gzip 副本以保住字节预算
        if total > maxCachedBytes, let current = parsedCache[protectedId], current.lastGzipBody != nil {
            total -= current.lastGzipBody?.count ?? 0
            current.lastGzipBody = nil
            current.lastDynamicState = nil
        }
        if total > maxCachedBytes {
            parsedCache[protectedId] = nil
            parsedOrder.removeAll { $0 == protectedId }
        }
    }

    // MARK: - 书库索引与文件大小缓存

    private func syncBookIndexesIfNeeded() {
        let currentRevision = libraryStore.revision
        guard bookIndexRevision != currentRevision else { return }

        var validPaths = Set<String>()
        validPaths.reserveCapacity(libraryStore.books.count)
        var newById: [String: LibraryBook] = [:]
        newById.reserveCapacity(libraryStore.books.count)

        for book in libraryStore.books {
            validPaths.insert(book.filePath)
            let id = cachedBookId(for: book.filePath)
            newById[id] = book
            if let scannedSize = book.fileSize {
                fileSizeCache[book.filePath] = scannedSize
            }
        }

        // 清理已移除书籍的残留缓存项，防止内存随目录增删增长
        if fileSizeCache.count > validPaths.count {
            fileSizeCache = fileSizeCache.filter { validPaths.contains($0.key) }
        }
        if bookIdCache.count > validPaths.count {
            bookIdCache = bookIdCache.filter { validPaths.contains($0.key) }
        }

        bookByIdCache = newById
        bookIndexRevision = currentRevision
    }

    private func cachedBookId(for filePath: String) -> String {
        if let existing = bookIdCache[filePath] {
            return existing
        }
        let id = Self.bookId(for: filePath)
        bookIdCache[filePath] = id
        return id
    }

    private func cachedFileSize(for book: LibraryBook) -> Int {
        if let scanned = book.fileSize {
            fileSizeCache[book.filePath] = scanned
            return scanned
        }
        if let cached = fileSizeCache[book.filePath] {
            return cached
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: book.filePath)[.size] as? NSNumber)?.intValue ?? 0
        fileSizeCache[book.filePath] = size
        return size
    }

    // MARK: - 静态文件与工具函数

    private func serveWebFile(_ relativePath: String, acceptsGzip: Bool) -> HTTPResponse {
        guard let webRoot = Bundle.main.resourceURL?.appendingPathComponent("Web", isDirectory: true).standardizedFileURL else {
            return HTTPResponse.text(status: 500, reason: "Internal Server Error", body: "Missing Web bundle")
        }
        let target = webRoot.appendingPathComponent(relativePath).standardizedFileURL
        guard target.path.hasPrefix(webRoot.path + "/"),
              let data = try? Data(contentsOf: target) else {
            return HTTPResponse.text(status: 404, reason: "Not Found", body: "Not Found")
        }
        let mime: String
        switch target.pathExtension.lowercased() {
        case "html": mime = "text/html; charset=utf-8"
        case "css": mime = "text/css; charset=utf-8"
        case "js", "mjs": mime = "application/javascript; charset=utf-8"
        case "woff2": mime = "font/woff2"
        case "woff": mime = "font/woff"
        case "ttf": mime = "font/ttf"
        case "svg": mime = "image/svg+xml"
        case "json": mime = "application/json; charset=utf-8"
        case "webmanifest": mime = "application/manifest+json; charset=utf-8"
        default: mime = UTType(filenameExtension: target.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
        var headers = Self.corsHeaders()
        headers["Content-Type"] = mime
        headers["Cache-Control"] = target.pathExtension == "woff2" ? "public, max-age=86400" : "no-cache"
        if relativePath == "sw.js" {
            headers["Service-Worker-Allowed"] = "/"
        }
        if HTTPCompression.isCompressibleContentType(mime) {
            headers["Vary"] = "Accept-Encoding"
            if acceptsGzip, data.count >= HTTPCompression.minCompressSize, let gz = HTTPCompression.gzip(data) {
                headers["Content-Encoding"] = "gzip"
                return HTTPResponse(status: 200, reason: "OK", headers: headers, body: gz)
            }
        }
        return HTTPResponse(status: 200, reason: "OK", headers: headers, body: data)
    }

    private func findBook(byId id: String) -> LibraryBook? {
        syncBookIndexesIfNeeded()
        return bookByIdCache[id]
    }

    static func bookId(for filePath: String) -> String {
        let digest = SHA256.hash(data: Data(filePath.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// 按 RFC 5987 编码 Content-Disposition 文件名，确保中文书名与特殊字符在各手机浏览器不乱码。
    private static func encodeRFC5987(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~")
        var out = ""
        for byte in value.utf8 {
            if let scalar = UnicodeScalar(Int(byte)), allowed.contains(scalar) {
                out.append(Character(scalar))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    /// 生成兼容旧浏览器的 ASCII 回退文件名（保留扩展名）。
    private static func asciiFilenameFallback(_ name: String, ext: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        let cleaned = stem.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._- ")).contains($0) }
        let safeStem = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = safeStem.isEmpty ? "book" : safeStem
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    private func maybeHead(_ response: HTTPResponse, isHead: Bool) -> HTTPResponse {
        guard isHead else { return response }
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        return HTTPResponse(status: response.status, reason: response.reason, headers: headers, body: Data())
    }

    private func jsonDataResponse(_ data: Data, isGzipped: Bool, status: Int = 200, reason: String = "OK") -> HTTPResponse {
        var headers = Self.corsHeaders()
        headers["Content-Type"] = "application/json; charset=utf-8"
        headers["Cache-Control"] = "no-store"
        headers["Vary"] = "Accept-Encoding"
        if isGzipped {
            headers["Content-Encoding"] = "gzip"
        }
        return HTTPResponse(status: status, reason: reason, headers: headers, body: data)
    }

    private func jsonResponse(_ obj: Any, status: Int = 200, reason: String = "OK", acceptsGzip: Bool = false) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        if acceptsGzip && data.count >= HTTPCompression.minCompressSize, let gz = HTTPCompression.gzip(data) {
            return jsonDataResponse(gz, isGzipped: true, status: status, reason: reason)
        }
        return jsonDataResponse(data, isGzipped: false, status: status, reason: reason)
    }

    nonisolated private static func corsHeaders() -> [String: String] {
        [
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type",
            "Connection": "close",
        ]
    }

    private static func themeDict(_ t: ReaderTheme) -> [String: Any] {
        [
            "id": t.id,
            "name": t.name,
            "isDark": t.isDark,
            "background": t.background,
            "text": t.text,
            "secondary": t.secondary,
            "accent": t.accent,
            "border": t.border,
        ]
    }

    private static func highlightDict(_ h: Highlight) -> [String: Any] {
        var d: [String: Any] = [
            "id": h.id,
            "chapterId": h.chapterId,
            "start": h.start,
            "end": h.end,
            "text": h.text,
            "createdAt": h.createdAt,
        ]
        if let prefix = h.prefix { d["prefix"] = prefix }
        if let suffix = h.suffix { d["suffix"] = suffix }
        return d
    }

    nonisolated private static func encodeToc(_ items: [TocItem]) -> [[String: Any]] {
        items.map { item in
            [
                "title": item.title,
                "href": item.href,
                "children": encodeToc(item.children),
            ]
        }
    }

    private static func encodeFolders(_ folders: [LibraryFolder]) -> [[String: Any]] {
        folders.map { folder in
            [
                "path": folder.path,
                "name": folder.name,
                "collapsed": folder.collapsed,
                "folders": encodeFolders(folder.folders),
            ]
        }
    }

    private static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0
            if isUp, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let bytes = host.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
                    let ip = String(decoding: bytes, as: UTF8.self)
                    if !result.contains(ip) { result.append(ip) }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }
}

// MARK: - 原生 zlib Gzip 压缩支持（零第三方依赖）

nonisolated enum HTTPCompression {
    /// 超过该字节数才触发 gzip 压缩，避免极小响应反而增加体积与开销。
    static let minCompressSize = 512

    /// 按 RFC 9110 解析 `Accept-Encoding`，支持 `gzip`、`x-gzip`、`*` 与 `q=0` 显式拒绝。
    static func acceptsGzip(_ acceptEncoding: String?) -> Bool {
        guard let raw = acceptEncoding, !raw.isEmpty else { return false }
        var explicitGzipQ: Double?
        var wildcardQ: Double?
        for item in raw.split(separator: ",") {
            let parts = item.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard let coding = parts.first, !coding.isEmpty else { continue }
            var q = 1.0
            for param in parts.dropFirst() where param.hasPrefix("q=") {
                q = Double(param.dropFirst(2)) ?? 0.0
            }
            if coding == "gzip" || coding == "x-gzip" {
                explicitGzipQ = q
            } else if coding == "*" {
                wildcardQ = q
            }
        }
        if let explicitGzipQ { return explicitGzipQ > 0 }
        if let wildcardQ { return wildcardQ > 0 }
        return false
    }

    static func isCompressibleContentType(_ contentType: String?) -> Bool {
        guard let ct = contentType?.lowercased() else { return false }
        return ct.hasPrefix("application/json")
            || ct.hasPrefix("text/")
            || ct.hasPrefix("application/javascript")
            || ct.hasPrefix("image/svg+xml")
    }

    /// 使用系统原生 `zlib` 生成标准单成员 RFC 1952 gzip 字节流。
    static func gzip(_ data: Data, level: Int32 = Z_DEFAULT_COMPRESSION) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count)))
        var out = Data(count: max(bound + 32, 64))
        var status: Int32 = Z_OK

        data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
            stream.avail_in = uInt(data.count)

            repeat {
                let produced = Int(stream.total_out)
                if produced >= out.count {
                    out.count = max(out.count * 2, produced + 16_384)
                }
                let available = out.count - produced
                status = out.withUnsafeMutableBytes { dstRaw in
                    guard let dstBase = dstRaw.bindMemory(to: Bytef.self).baseAddress else { return Z_MEM_ERROR }
                    stream.next_out = dstBase.advanced(by: produced)
                    stream.avail_out = uInt(available)
                    return deflate(&stream, Z_FINISH)
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else { return nil }
        out.count = Int(stream.total_out)
        return out
    }
}

// MARK: - 轻量 HTTP/1.1 请求解析与响应序列化

nonisolated struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    enum ParseResult {
        case complete(HTTPRequest)
        case incomplete
        case invalid
    }

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    static func parse(from data: Data) -> ParseResult {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerEnd = data.range(of: separator) else {
            return data.count > 65536 ? .invalid : .incomplete
        }
        guard let headerStr = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid
        }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return .invalid }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        let bodyStart = headerEnd.upperBound
        let availableBody = data.count - bodyStart
        if availableBody < contentLength {
            return .incomplete
        }

        let body = contentLength > 0 ? Data(data[bodyStart..<(bodyStart + contentLength)]) : Data()

        let urlComponents = URLComponents(string: "http://localhost" + rawTarget)
        let path = urlComponents?.path ?? rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        var query: [String: String] = [:]
        for item in urlComponents?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        return .complete(HTTPRequest(method: method, path: path, query: query, headers: headers, body: body))
    }
}

nonisolated struct HTTPResponse: Sendable {
    let status: Int
    let reason: String
    var headers: [String: String]
    let body: Data

    static func text(status: Int, reason: String, body: String) -> HTTPResponse {
        HTTPResponse(
            status: status,
            reason: reason,
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Connection": "close",
            ],
            body: Data(body.utf8)
        )
    }

    static func jsonError(status: Int, message: String) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": message])) ?? Data("{\"ok\":false}".utf8)
        let reason: String
        switch status {
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 502: reason = "Bad Gateway"
        case 503: reason = "Service Unavailable"
        case 504: reason = "Gateway Timeout"
        default: reason = "Error"
        }
        return HTTPResponse(
            status: status,
            reason: reason,
            headers: [
                "Content-Type": "application/json; charset=utf-8",
                "Access-Control-Allow-Origin": "*",
                "Connection": "close",
            ],
            body: data
        )
    }

    func serialize() -> Data {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        var merged = headers
        if merged["Content-Length"] == nil {
            merged["Content-Length"] = String(body.count)
        }
        for (k, v) in merged {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }
}
