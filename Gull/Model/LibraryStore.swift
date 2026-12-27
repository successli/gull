import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// The library sidebar's state: folders added from disk, the books found in
/// them, sort order, and which book is being read. The disk is the source of
/// truth; folders are rescanned at launch, on FSEvents, and on app activation.
@Observable
final class LibraryStore {
    static let shared = LibraryStore()

    private(set) var books: [LibraryBook] = []
    private(set) var folders: [LibraryFolder] = []
    var sort = SortOptions() { didSet { scheduleSave() } }
    var activePath: String? {
        didSet {
            if oldValue != activePath {
                revision &+= 1
                scheduleSave()
            }
        }
    }

    /// 每次书库列表、文件夹树或当前选中书籍变更时单调递增，供 WebServer 缓存自动失效。
    @ObservationIgnored private(set) var revision: UInt64 = 0
    @ObservationIgnored private let persists: Bool

    private struct Snapshot: Codable {
        var books: [LibraryBook]
        var folders: [LibraryFolder]
        var sort: SortOptions
        var activePath: String?
    }

    @ObservationIgnored private lazy var saver = DebouncedSaver { [weak self] in self?.save() }
    @ObservationIgnored private lazy var watcher = FolderWatcher { [weak self] root in
        Task { await self?.refreshFolder(root) }
    }
    @ObservationIgnored private var refreshChain: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast

    private init() {
        self.persists = true
        if let snapshot = Storage.load(Snapshot.self, from: "library.json") {
            folders = snapshot.folders
            books = LibraryRules.groupPinned(snapshot.books)
            sort = snapshot.sort
            activePath = snapshot.activePath
        }
        // Folder rows are reconciled by the rescan; only drop the selection if its
        // file is gone (iCloud placeholders count as present).
        if let path = activePath, !FolderScanner.existsOrPlaceholder(path) {
            activePath = books.first(where: { FolderScanner.existsOrPlaceholder($0.filePath) })?.filePath
        }
    }

    /// 供单测构建纯内存实例，不读写磁盘 `library.json`，避免污染用户书库。
    init(ephemeralBooks: [LibraryBook], folders: [LibraryFolder] = [], activePath: String? = nil) {
        self.persists = false
        self.books = LibraryRules.groupPinned(ephemeralBooks)
        self.folders = folders
        self.activePath = activePath
    }

    private func scheduleSave() {
        if persists { saver.schedule() }
    }

    private func save() {
        guard persists else { return }
        Storage.save(Snapshot(books: books, folders: folders, sort: sort, activePath: activePath), to: "library.json")
    }

    func flush() {
        guard persists else { return }
        saver.flush()
    }

    func replaceEphemeralSnapshot(books: [LibraryBook], folders: [LibraryFolder]? = nil, activePath: String? = nil) {
        guard !persists else { return }
        self.books = LibraryRules.groupPinned(books)
        if let folders { self.folders = folders }
        if let activePath { self.activePath = activePath }
        revision &+= 1
    }

    func sections(filter: String = "") -> (pinned: [LibraryBook], folders: [SidebarFolderSection], unfiled: [LibraryBook]) {
        LibraryRules.sections(books: books, folders: folders, sort: sort,
                              filter: filter.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func book(at path: String) -> LibraryBook? { books.first { $0.filePath == path } }

    // MARK: Book state

    func togglePin(_ path: String) {
        LibraryRules.togglePin(&books, path)
        revision &+= 1
        scheduleSave()
    }

    func toggleFinished(_ path: String) {
        LibraryRules.toggleFinished(&books, path)
        revision &+= 1
        scheduleSave()
    }

    /// 修改书籍的显示标题（传空字符串恢复默认书名）。
    func renameBook(_ path: String, displayTitle: String) {
        guard let index = books.firstIndex(where: { $0.filePath == path }) else { return }
        let trimmed = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        books[index].customTitle = trimmed.isEmpty ? nil : trimmed
        revision &+= 1
        scheduleSave()
    }

    /// 返回最近阅读过的书籍（按最近阅读时间倒序）。
    func recentBooks(limit: Int = 6) -> [LibraryBook] {
        let positions = PositionStore.shared
        return books
            .compactMap { book -> (LibraryBook, Double)? in
                let ts = positions.lastReadAt(for: book.filePath)
                guard ts > 0 else { return nil }
                return (book, ts)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    /// 列出书库中所有可用的分类文件夹（展平为（显示名, 完整路径）列表）。
    var availableCategories: [(name: String, path: String, depth: Int)] {
        var result: [(String, String, Int)] = []
        func walk(_ list: [LibraryFolder], depth: Int) {
            for folder in list {
                result.append((folder.name, folder.path, depth))
                walk(folder.folders, depth: depth + 1)
            }
        }
        walk(folders, depth: 0)
        return result
    }

    /// 获取或创建默认托管书库目录（已有挂载书库时优先复首个根目录，否则自动建 `~/Documents/Folio 书库`）。
    func ensureDefaultLibraryDirectory() -> URL? {
        if let first = folders.first {
            let url = URL(fileURLWithPath: first.path, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let target = docs.appendingPathComponent("Folio 书库", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            return target
        } catch {
            NSLog("Folio: failed to create default library folder: \(error)")
            return nil
        }
    }

    /// 弹出文件选择器，支持直接导入单本／多本电子书文件（自动拷入书库并立刻显示）。
    func importBooksFromPanel(window: NSWindow?, destinationFolder: String? = nil) {
        let panel = NSOpenPanel()
        panel.title = "导入电子书到书库"
        panel.message = "选择 EPUB、Kindle（MOBI/AZW3）或 PDF 电子书，可多选导入"
        panel.prompt = "导入"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = BookFormat.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            Task { await self?.importBookFiles(panel.urls, intoFolder: destinationFolder) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { handler(panel.runModal()) }
    }

    /// 统一处理拖拽进窗口的 URL：文件夹直接挂载，电子书文件自动导入书库。
    func importDroppedURLs(_ urls: [URL]) async {
        var folderURLs: [URL] = []
        var bookURLs: [URL] = []
        for url in urls where url.isFileURL {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    folderURLs.append(url)
                } else if BookFormat.isSupported(url) {
                    bookURLs.append(url)
                }
            }
        }
        if !folderURLs.isEmpty { await addFolders(folderURLs) }
        if !bookURLs.isEmpty { await importBookFiles(bookURLs) }
    }

    /// 将电子书文件安全复制到书库目录（自动避重名），并刷新书库。
    @discardableResult
    func importBookFiles(_ urls: [URL], intoFolder destinationFolder: String? = nil) async -> [String] {
        let valid = urls.filter { $0.isFileURL && BookFormat.isSupported($0) }
        guard !valid.isEmpty else { return [] }
        let destDir: URL
        if let destinationFolder, FileManager.default.fileExists(atPath: destinationFolder) {
            destDir = URL(fileURLWithPath: destinationFolder, isDirectory: true)
        } else if let ensured = ensureDefaultLibraryDirectory() {
            destDir = ensured
        } else {
            return []
        }

        // 确保根目录已挂载到书库
        if LibraryRules.findFolder(folders, destDir.path) == nil {
            let rootURL = folders.first.map { URL(fileURLWithPath: $0.path, isDirectory: true) } ?? destDir
            await addFolders([rootURL])
        }

        let importedPaths = await Task.detached { () -> [String] in
            let fm = FileManager.default
            var copied: [String] = []
            for source in valid {
                let sourceStd = source.standardizedFileURL
                if sourceStd.deletingLastPathComponent().path == destDir.standardizedFileURL.path {
                    copied.append(sourceStd.path)
                    continue
                }
                let target = Self.uniqueDestinationURL(for: sourceStd.lastPathComponent, in: destDir)
                do {
                    try fm.copyItem(at: sourceStd, to: target)
                    copied.append(target.path)
                } catch {
                    NSLog("Folio: import book failed for \(source.lastPathComponent): \(error)")
                }
            }
            return copied
        }.value

        await refreshAll()
        return importedPaths
    }

    /// 在指定根目录（或默认书库根目录）下新建一个分类子文件夹。
    @discardableResult
    func createCategory(name: String, parentFolder: String? = nil) async -> String? {
        let cleaned = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        guard !cleaned.isEmpty else { return nil }

        let parentURL: URL
        if let parentFolder, FileManager.default.fileExists(atPath: parentFolder) {
            parentURL = URL(fileURLWithPath: parentFolder, isDirectory: true)
        } else if let ensured = ensureDefaultLibraryDirectory() {
            parentURL = ensured
        } else {
            return nil
        }

        let newDir = parentURL.appendingPathComponent(cleaned, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: newDir, withIntermediateDirectories: true)
            if LibraryRules.findFolder(folders, parentURL.path) == nil {
                await addFolders([parentURL])
            } else {
                await refreshAll()
            }
            return newDir.path
        } catch {
            NSLog("Folio: create category failed: \(error)")
            return nil
        }
    }

    /// 将书籍移动到指定分类文件夹，并无缝迁移阅读进度、收藏、已读与自定义标题。
    @discardableResult
    func moveBook(_ sourcePath: String, toFolder targetFolderPath: String) async -> Bool {
        guard let existing = book(at: sourcePath) else { return false }
        let sourceURL = URL(fileURLWithPath: sourcePath).standardizedFileURL
        let destDir = URL(fileURLWithPath: targetFolderPath, isDirectory: true).standardizedFileURL
        guard sourceURL.deletingLastPathComponent().path != destDir.path else { return true }

        let destURL = Self.uniqueDestinationURL(for: sourceURL.lastPathComponent, in: destDir)
        do {
            try FileManager.default.moveItem(at: sourceURL, to: destURL)
        } catch {
            NSLog("Folio: move book failed: \(error)")
            return false
        }

        // 迁移进度、高亮与元信息，避免换分类后丢失阅读记录或主窗口闪切
        if let pos = PositionStore.shared.position(for: sourcePath) {
            PositionStore.shared.setPosition(pos, for: destURL.path)
        }
        HighlightStore.shared.migrate(from: sourcePath, to: destURL.path)
        let wasActive = activePath == sourcePath
        if wasActive {
            activePath = destURL.path
        }
        AppDelegate.shared.retargetBookWindow(from: sourcePath, to: destURL.path)
        await refreshAll()
        if let idx = books.firstIndex(where: { $0.filePath == destURL.path }) {
            books[idx].pinned = existing.pinned
            books[idx].finished = existing.finished
            books[idx].customTitle = existing.customTitle
            books = LibraryRules.groupPinned(books)
            revision &+= 1
            scheduleSave()
        }
        if wasActive, activePath != destURL.path {
            activePath = destURL.path
        }
        return true
    }

    /// 安全将书籍移至系统废纸篓（可随时从废纸篓恢复，不永久硬删）。
    @discardableResult
    func moveBookToTrash(_ path: String) async -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            if activePath == path { activePath = nil }
            await refreshAll()
            return true
        } catch {
            NSLog("Folio: trash book failed: \(error)")
            return false
        }
    }

    private nonisolated static func uniqueDestinationURL(for fileName: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            suffix += 1
        }
        return candidate
    }

    // MARK: Folders

    func setCollapsed(_ path: String, _ collapsed: Bool) {
        _ = LibraryRules.updateFolder(&folders, path) { $0.collapsed = collapsed }
        revision &+= 1
        scheduleSave()
    }

    func setTreeCollapsed(_ path: String, _ collapsed: Bool) {
        _ = LibraryRules.updateFolder(&folders, path) { LibraryRules.setTreeCollapsed(&$0, collapsed) }
        revision &+= 1
        scheduleSave()
    }

    func removeFolder(_ path: String) {
        let removed = LibraryRules.removeFolder(&folders, &books, path)
        forget(removed)
        revision &+= 1
        scheduleSave()
        if persists { updateWatchers() }
    }

    private func forget(_ paths: [String]) {
        guard let active = activePath, paths.contains(active) else { return }
        activePath = books.first?.filePath
    }

    private func apply(_ scan: FolderScan) {
        LibraryRules.addFolder(&folders, scan)
        forget(LibraryRules.syncFolderBooks(&books, root: scan.path, scanned: LibraryRules.flattenScannedBooks(scan)))
        revision &+= 1
    }

    /// 弹出文件夹选择器，添加已有书籍文件夹。
    func addFolderFromPanel(window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.title = "添加书籍文件夹"
        panel.prompt = "添加文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            Task { await self?.addFolders(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { handler(panel.runModal()) }
    }

    /// Adds folders (from the picker or a Finder drop). Non-folders are ignored.
    func addFolders(_ urls: [URL]) async {
        let scans = await Task.detached { urls.compactMap { FolderScanner.scan($0) } }.value
        guard !scans.isEmpty else { return }
        scans.forEach(apply)
        scheduleSave()
        if persists { updateWatchers() }
    }

    private func enqueue(_ work: @escaping () async -> Void) async {
        let previous = refreshChain
        let task = Task { await previous?.value; await work() }
        refreshChain = task
        await task.value
    }

    /// Re-reads one folder after FSEvents reports a change under it.
    func refreshFolder(_ root: String) async {
        await enqueue { [weak self] in
            guard let self, LibraryRules.findFolder(folders, root) != nil else { return }
            lastRefresh = .now
            let url = URL(fileURLWithPath: root)
            guard let scan = await Task.detached(operation: { FolderScanner.scan(url) }).value else { return }
            apply(scan)
            scheduleSave()
        }
    }

    /// Re-reads every folder. A folder whose scan fails (unmounted drive) keeps its saved listing.
    func refreshAll() async {
        await enqueue { [weak self] in
            guard let self else { return }
            lastRefresh = .now
            if persists { updateWatchers() }
            let urls = folders.map { URL(fileURLWithPath: $0.path) }
            let scans = await Task.detached { urls.compactMap { FolderScanner.scan($0) } }.value
            scans.forEach(apply)
            scheduleSave()
        }
    }

    /// Fallback for changes no watcher saw (a folder missing at launch, or deleted and recreated).
    func refreshOnActivation() {
        guard Date.now.timeIntervalSince(lastRefresh) > 2 else { return }
        Task { await refreshAll() }
    }

    private func updateWatchers() {
        watcher.watch(folders.map(\.path))
    }
}
