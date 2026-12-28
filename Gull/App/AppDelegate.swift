import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// AppKit owns the lifecycle: one library window, plus a standalone window per
/// book opened from Finder or File › Open (re-opening a book focuses it).
@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!

    private var libraryWindow: ReaderWindowController?
    private var bookWindows: [String: ReaderWindowController] = [:]
    private var openedBookAtLaunch = false

    /// 无头纯后台模式：`--headless` 启动参数或 `GULL_HEADLESS=1` 环境变量开启，
    /// 不建窗口、不占 Dock 图标，只常驻提供内置网页阅读服务。
    let isHeadless: Bool = CommandLine.arguments.contains("--headless")
        || ProcessInfo.processInfo.environment["GULL_HEADLESS"] == "1"

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        shared = delegate
        app.delegate = delegate
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSWindow.allowsAutomaticWindowTabbing = false
        // 无头模式降级为附属应用：不显示 Dock 图标，也不在启动时抢焦点
        if isHeadless { NSApp.setActivationPolicy(.accessory) }
        ReaderSettings.shared.applyAppearance()
        #if DEBUG
        // `-GullAppearance dark|light` previews a theme without changing the system's.
        switch UserDefaults.standard.string(forKey: "GullAppearance") {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isHeadless {
            // 无头常驻：不建书库窗口，也不启动 Sparkle（避免弹更新窗口）；
            // 网页服务无视「启用网页服务」偏好直接拉起，保证 :8789 立即可用。
            WebServer.shared.start()
        } else {
            let workspace = NSWorkspace.shared.notificationCenter
            for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                          NSWorkspace.sessionDidResignActiveNotification] {
                workspace.addObserver(self, selector: #selector(suspendReading(_:)), name: event, object: nil)
            }
            for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                workspace.addObserver(self, selector: #selector(resumeReading(_:)), name: event, object: nil)
            }
            if !openedBookAtLaunch { showLibrary() }
            AppUpdater.shared.start()
            WebServer.shared.startIfEnabled()
        }
        Task { await LibraryStore.shared.refreshAll() }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { LibraryStore.shared.refreshOnActivation() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 无头模式下点击 Dock／重新打开应用不弹书库窗口
        if isHeadless { return false }
        if !flag { showLibrary() }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc private func suspendReading(_ notification: Notification) {
        ReadingTracker.shared.suspend()
    }

    @objc private func resumeReading(_ notification: Notification) {
        (NSApp.keyWindow?.windowController as? ReaderWindowController)?.updateReading()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !isHeadless { resumeReading(notification) }
    }

    func applicationWillResignActive(_ notification: Notification) {
        if !isHeadless { ReadingTracker.shared.stop() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !isHeadless {
            ReadingTracker.shared.stop()
            ReadingActivityWindowController.shared.saveFrameIfOpen()
        }
        WebServer.shared.stop()
        LibraryStore.shared.flush()
        HighlightStore.shared.flush()
        PositionStore.shared.flush()
    }

    @objc func toggleWebServer(_ sender: Any?) {
        WebServer.shared.toggle()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL && BookFormat.isSupported(url) {
            openedBookAtLaunch = true
            openBook(url)
        }
    }

    // MARK: Windows

    @objc func showLibrary(_ sender: Any? = nil) {
        if libraryWindow == nil {
            libraryWindow = ReaderWindowController(kind: .library)
        }
        libraryWindow?.showWindow(nil)
        libraryWindow?.window?.makeKeyAndOrderFront(nil)
    }

    func openBook(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        // Feeds File › Open Recent, the Dock menu, and the system's Recent Items.
        NSDocumentController.shared.noteNewRecentDocumentURL(URL(fileURLWithPath: path))
        if let existing = bookWindows[path] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = ReaderWindowController(kind: .book(path))
        bookWindows[path] = controller
        controller.onClose = { [weak self] in self?.bookWindows[path] = nil }
        controller.showWindow(nil)
    }

    /// 书籍在书库内移动分类时，同步更新已打开的独立窗口路径，防止继续写入旧路径进度。
    func retargetBookWindow(from oldPath: String, to newPath: String) {
        guard let controller = bookWindows.removeValue(forKey: oldPath) else { return }
        bookWindows[newPath] = controller
        controller.onClose = { [weak self] in self?.bookWindows[newPath] = nil }
        controller.model.open(newPath)
    }

    /// File 菜单入口：先确保书库窗口在前，再弹出 Z-Library 搜索面板。
    @objc func showZLibSearch(_ sender: Any?) {
        showLibrary(sender)
        libraryWindow?.state.showZLibSheet = true
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = BookFormat.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            for url in panel.urls { self?.openBook(url) }
        }
    }
}

/// A library or standalone book window. It sits in the responder chain, so it
/// answers the reader commands in the menu bar for its own model.
final class ReaderWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    enum Kind: Equatable {
        case library
        case book(String)
    }

    let kind: Kind
    let model: ReaderModel
    let state = WindowState()
    var onClose: (() -> Void)?

    init(kind: Kind) {
        self.kind = kind
        model = ReaderModel(standalone: kind != .library)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.minSize = NSSize(width: 500, height: 530)
        window.tabbingMode = .disallowed

        let root: AnyView
        switch kind {
        case .library:
            root = AnyView(LibraryWindowView(model: model, state: state))
        case .book(let path):
            root = AnyView(BookWindowView(model: model))
            window.title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        let hosting = NSHostingController(rootView: root)
        hosting.applyAdaptiveSceneBridging()
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 1100, height: 780))

        super.init(window: window)
        window.delegate = self
        model.onReadingChange = { [weak self] in self?.updateReading() }

        switch kind {
        case .library:
            window.setFrameAutosaveName("LibraryWindow")
            if !window.setFrameUsingName("LibraryWindow") { window.center() }
        case .book(let path):
            window.setFrameAutosaveName("BookWindow")
            if NSApp.windows.contains(where: { $0.isVisible && $0 !== window }) {
                window.setFrameUsingName("BookWindow")
                window.cascadeTopLeft(from: NSPoint(x: window.frame.minX + 24, y: window.frame.maxY - 24))
            } else if !window.setFrameUsingName("BookWindow") {
                window.center()
            }
            model.open(path)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateReading() {
        guard !AppDelegate.shared.isHeadless, window?.isKeyWindow == true, NSApp.isActive else { return }
        let isViewingBook = (kind != .library || !state.showingHome) && model.readyForReading && !model.highlightKey.isEmpty
        guard isViewingBook else {
            ReadingTracker.shared.stop()
            return
        }
        ReadingTracker.shared.start(key: model.highlightKey, title: model.title)
    }

    func windowDidBecomeKey(_ notification: Notification) { updateReading() }
    func windowDidResignKey(_ notification: Notification) { ReadingTracker.shared.stop() }

    func windowWillClose(_ notification: Notification) {
        if case .book = kind {
            model.close()
            onClose?()
        }
        ReadingTracker.shared.stop()
        PositionStore.shared.flush()
    }

    // MARK: Commands

    @objc func toggleLibrarySidebar(_ sender: Any?) { state.toggleSidebar() }
    @objc func showBookShelf(_ sender: Any?) {
        model.openPanel = nil
        state.showingHome = true
    }

    @objc func showContents(_ sender: Any?) {
        state.showingHome = false
        model.openPanel = .toc
    }
    @objc func findInBook(_ sender: Any?) {
        state.showingHome = false
        model.focusSearch()
    }
    @objc func goBackCommand(_ sender: Any?) { model.goBack() }
    @objc func goForwardCommand(_ sender: Any?) { model.goForward() }
    @objc func lookUpSelectionCommand(_ sender: Any?) { model.lookUpSelection() }

    @objc func importBooksCommand(_ sender: Any?) { LibraryStore.shared.importBooksFromPanel(window: window) }
    @objc func addBookFolder(_ sender: Any?) { LibraryStore.shared.addFolderFromPanel(window: window) }

    @objc func biggerText(_ sender: Any?) { ReaderSettings.shared.stepFontSize(1) }
    @objc func smallerText(_ sender: Any?) { ReaderSettings.shared.stepFontSize(-1) }
    @objc func toggleChapterScrollbar(_ sender: Any?) { ReaderSettings.shared.chapterScrollbar.toggle() }
    @objc func toggleFullWidth(_ sender: Any?) { ReaderSettings.shared.fullWidth.toggle() }
    @objc func togglePaginated(_ sender: Any?) { ReaderSettings.shared.paginated.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let settings = ReaderSettings.shared
        switch item.action {
        case #selector(toggleLibrarySidebar(_:)):
            item.title = state.columnVisibility == .detailOnly ? "显示书库栏" : "隐藏书库栏"
            return kind == .library
        case #selector(showBookShelf(_:)):
            return kind == .library && !state.showingHome
        case #selector(addBookFolder(_:)), #selector(importBooksCommand(_:)):
            return kind == .library
        case #selector(lookUpSelectionCommand(_:)), #selector(findInBook(_:)), #selector(showContents(_:)):
            return model.hasBook && !state.showingHome
        case #selector(goBackCommand(_:)):
            return model.canGoBack && !state.showingHome
        case #selector(goForwardCommand(_:)):
            return model.canGoForward && !state.showingHome
        case #selector(biggerText(_:)), #selector(smallerText(_:)):
            return model.hasBook && !model.isPDF
        case #selector(toggleChapterScrollbar(_:)):
            item.state = settings.chapterScrollbar ? .on : .off
            return true
        case #selector(toggleFullWidth(_:)):
            item.state = settings.fullWidth ? .on : .off
            return !model.isPDF
        case #selector(togglePaginated(_:)):
            item.state = settings.paginated ? .on : .off
            return !model.isPDF
        default:
            return true
        }
    }
}
