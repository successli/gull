import CryptoKit
import Darwin
import Foundation
import Network
import Observation
import UniformTypeIdentifiers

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
            UserDefaults.standard.set(Int(port), forKey: Self.portKey)
            if isRunning && oldValue != port {
                restart()
            }
        }
    }

    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            if enabled {
                start()
            } else {
                stop()
            }
        }
    }

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "me.limboy.gull.webserver", qos: .userInitiated)
    @ObservationIgnored private var parsedCache: [String: CachedBook] = [:]
    @ObservationIgnored private var parsedOrder: [String] = []
    @ObservationIgnored private let maxCachedBooks = 3

    private struct CachedBook {
        let mtime: TimeInterval
        let book: ReflowableBook
    }

    private init() {
        let savedPort = UserDefaults.standard.integer(forKey: Self.portKey)
        let resolvedPort: UInt16 = (1024...65535).contains(savedPort) ? UInt16(savedPort) : Self.defaultPort
        self.port = resolvedPort
        self.activePort = resolvedPort
        self.enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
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

    // MARK: - 路由分发

    private func handle(_ req: HTTPRequest) async -> HTTPResponse {
        if req.method == "OPTIONS" {
            return HTTPResponse(status: 204, reason: "No Content", headers: Self.corsHeaders(), body: Data())
        }

        let path = req.path

        // 1. 静态资源与网页壳（同时支持 GET 与 HEAD，便于北辰等探活检查）
        if req.method == "GET" || req.method == "HEAD" {
            let isHead = req.method == "HEAD"
            if path == "/" || path == "/index.html" {
                return maybeHead(serveWebFile("mobile.html"), isHead: isHead)
            }
            if path == "/mobile.css" || path == "/mobile.js" || path == "/reader.css" {
                return maybeHead(serveWebFile(String(path.dropFirst())), isHead: isHead)
            }
            if path.hasPrefix("/fonts/") {
                return maybeHead(serveWebFile(String(path.dropFirst())), isHead: isHead)
            }
        }

        // 2. 健康检查
        if (req.method == "GET" || req.method == "HEAD") && path == "/api/health" {
            return maybeHead(jsonResponse([
                "ok": true,
                "app": "Gull",
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.4.3",
                "booksCount": LibraryStore.shared.books.count,
                "port": Int(activePort),
            ]), isHead: req.method == "HEAD")
        }

        // 3. 书库列表
        if req.method == "GET" && path == "/api/library" {
            return handleLibrary()
        }

        // 4. 书籍接口 /api/books/<id>/...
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
                return await handleContent(book, bookId: bookId)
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
                LibraryStore.shared.togglePin(book.filePath)
                LibraryStore.shared.flush()
                let updated = LibraryStore.shared.book(at: book.filePath)
                return jsonResponse(["ok": true, "pinned": updated?.pinned ?? false])
            case ("POST", "finish"):
                LibraryStore.shared.toggleFinished(book.filePath)
                LibraryStore.shared.flush()
                let updated = LibraryStore.shared.book(at: book.filePath)
                return jsonResponse(["ok": true, "finished": updated?.finished ?? false])
            default:
                return HTTPResponse.jsonError(status: 404, message: "Endpoint not found")
            }
        }

        return HTTPResponse.jsonError(status: 404, message: "Not Found")
    }

    // MARK: - API 处理函数

    private func handleLibrary() -> HTTPResponse {
        let store = LibraryStore.shared
        let items: [[String: Any]] = store.books.map { book in
            let id = Self.bookId(for: book.filePath)
            let pos = PositionStore.shared.position(for: book.filePath)
            let ext = book.url.pathExtension.lowercased()
            let folderName = book.folderPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: book.filePath)[.size] as? NSNumber)?.intValue ?? 0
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
            return item
        }

        let folders = Self.encodeFolders(store.folders)
        let activeBookId = store.activePath.map { Self.bookId(for: $0) }

        let themes: [String: Any] = [
            "light": ReaderTheme.light.map { Self.themeDict($0) },
            "dark": ReaderTheme.dark.map { Self.themeDict($0) },
            "defaultLight": ReaderSettings.shared.lightThemeId,
            "defaultDark": ReaderSettings.shared.darkThemeId,
        ]

        var payload: [String: Any] = [
            "books": items,
            "folders": folders,
            "count": items.count,
            "themes": themes,
        ]
        if let activeBookId { payload["activeBookId"] = activeBookId }
        return jsonResponse(payload)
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

    private func handleContent(_ book: LibraryBook, bookId: String) async -> HTTPResponse {
        let format = BookFormat(url: book.url)
        let pos = PositionStore.shared.position(for: book.filePath)
        let posDict: [String: Any] = [
            "progress": pos?.progress ?? 0,
            "chapterId": pos?.chapterId as Any,
            "ratio": pos?.ratio as Any,
        ]

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: book.filePath)[.size] as? NSNumber)?.intValue ?? 0
        let fileName = book.url.lastPathComponent

        if format == .pdf {
            let hKey = HighlightStore.key(filePath: book.filePath, identifier: nil)
            let highlights = HighlightStore.shared.highlights(for: hKey).map { Self.highlightDict($0) }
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
            ])
        }

        do {
            let parsed = try await loadReflowableBook(book, bookId: bookId)
            let hKey = HighlightStore.key(filePath: book.filePath, identifier: parsed.identifier)
            HighlightStore.shared.migrate(from: book.filePath, to: hKey)
            let highlights = HighlightStore.shared.highlights(for: hKey).map { Self.highlightDict($0) }

            let chapters: [[String: Any]] = parsed.chapters.map { ch in
                [
                    "id": ch.id,
                    "href": ch.href,
                    "html": ch.html,
                    "styleScope": ch.styleScope,
                    "bodyClasses": ch.bodyClasses,
                ]
            }

            let toc = Self.encodeToc(parsed.toc)

            return jsonResponse([
                "id": bookId,
                "title": parsed.title.isEmpty ? book.title : parsed.title,
                "format": format?.rawValue ?? "epub",
                "fileName": fileName,
                "fileSize": fileSize,
                "fileUrl": "/api/books/\(bookId)/file",
                "downloadUrl": "/api/books/\(bookId)/file?download=1",
                "language": parsed.language,
                "identifier": parsed.identifier,
                "highlightKey": hKey,
                "css": parsed.css,
                "toc": toc,
                "chapters": chapters,
                "pinned": book.pinned,
                "finished": book.finished,
                "position": posDict,
                "highlights": highlights,
            ])
        } catch {
            return HTTPResponse.jsonError(status: 500, message: error.localizedDescription)
        }
    }

    private func handleResource(_ book: LibraryBook, bookId: String, resourcePath: String) async -> HTTPResponse {
        guard !resourcePath.isEmpty else {
            return HTTPResponse.jsonError(status: 404, message: "Resource not found")
        }
        do {
            let parsed = try await loadReflowableBook(book, bookId: bookId)
            let provider = parsed.resources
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
        let pos = ReadingPosition(
            progress: progress,
            chapterId: obj["chapterId"] as? String,
            ratio: (obj["ratio"] as? NSNumber)?.doubleValue
        )
        PositionStore.shared.setPosition(pos, for: book.filePath)
        PositionStore.shared.flush()
        return jsonResponse(["ok": true, "progress": pos.progress])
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
        HighlightStore.shared.add(highlight, key: hKey)
        HighlightStore.shared.flush()
        return jsonResponse(["ok": true, "highlight": Self.highlightDict(highlight)])
    }

    private func handleDeleteHighlight(_ book: LibraryBook, highlightId: String, query: [String: String]) -> HTTPResponse {
        let hKey = query["key"].flatMap { $0.isEmpty ? nil : $0 }
            ?? HighlightStore.key(filePath: book.filePath, identifier: nil)
        HighlightStore.shared.remove(highlightId, key: hKey)
        HighlightStore.shared.flush()
        return jsonResponse(["ok": true])
    }

    // MARK: - 书籍解析缓存

    private func loadReflowableBook(_ book: LibraryBook, bookId: String) async throws -> ReflowableBook {
        let url = book.url
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        if let cached = parsedCache[bookId], cached.mtime == mtime {
            return cached.book
        }

        let token = "web-\(bookId)"
        let parsed = try await Task.detached(priority: .userInitiated) { () -> ReflowableBook in
            try BookLimits.validate(url)
            let format = BookFormat(url: url)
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
            return result
        }.value

        parsedCache[bookId] = CachedBook(mtime: mtime, book: parsed)
        parsedOrder.removeAll { $0 == bookId }
        parsedOrder.append(bookId)
        while parsedOrder.count > maxCachedBooks {
            let oldest = parsedOrder.removeFirst()
            parsedCache[oldest] = nil
        }
        return parsed
    }

    // MARK: - 静态文件与工具函数

    private func serveWebFile(_ relativePath: String) -> HTTPResponse {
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
        default: mime = UTType(filenameExtension: target.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
        var headers = Self.corsHeaders()
        headers["Content-Type"] = mime
        headers["Cache-Control"] = target.pathExtension == "woff2" ? "public, max-age=86400" : "no-cache"
        return HTTPResponse(status: 200, reason: "OK", headers: headers, body: data)
    }

    private func findBook(byId id: String) -> LibraryBook? {
        LibraryStore.shared.books.first { Self.bookId(for: $0.filePath) == id }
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

    private func jsonResponse(_ obj: Any, status: Int = 200, reason: String = "OK") -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        var headers = Self.corsHeaders()
        headers["Content-Type"] = "application/json; charset=utf-8"
        headers["Cache-Control"] = "no-store"
        return HTTPResponse(status: status, reason: reason, headers: headers, body: data)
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

    private static func encodeToc(_ items: [TocItem]) -> [[String: Any]] {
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

// MARK: - 轻量 HTTP/1.1 请求解析与响应序列化

nonisolated private struct HTTPRequest: Sendable {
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

nonisolated private struct HTTPResponse: Sendable {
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
        return HTTPResponse(
            status: status,
            reason: status == 404 ? "Not Found" : (status == 400 ? "Bad Request" : "Error"),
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
