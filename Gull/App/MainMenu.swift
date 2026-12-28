import AppKit
import Sparkle

/// 桌面端菜单栏（简体中文精简版：移除高亮项，保留全部阅读、搜索与书库管理入口）。
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        let help = NSMenu(title: "帮助")
        main.addItem(submenu(help))
        NSApp.helpMenu = help
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Folio")
        menu.addItem(item("关于 Folio", #selector(AboutWindowController.show(_:)), target: AboutWindowController.shared))
        menu.addItem(item("检查更新…", #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                          target: AppUpdater.shared.menuTarget))
        menu.addItem(.separator())
        menu.addItem(item("设置…", #selector(SettingsWindowController.show(_:)), ",",
                          target: SettingsWindowController.shared))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "服务")
        NSApp.servicesMenu = services.submenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("隐藏 Folio", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("全部显示", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("退出 Folio", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "文件")
        menu.addItem(item("导入书籍到书库…", #selector(ReaderWindowController.importBooksCommand(_:)), "i"))
        menu.addItem(item("添加书库文件夹…", #selector(ReaderWindowController.addBookFolder(_:)), "o", [.command, .shift]))
        menu.addItem(item("在线找书（Z-Library）…", #selector(AppDelegate.showZLibSearch(_:)), "k", [.command, .shift],
                          target: AppDelegate.shared))
        menu.addItem(.separator())
        menu.addItem(item("打开单本书籍…", #selector(AppDelegate.openDocument(_:)), "o", target: AppDelegate.shared))
        let recent = NSMenu(title: "最近打开")
        recent.delegate = RecentBooksMenu.shared
        menu.addItem(submenu(recent))
        menu.addItem(.separator())
        menu.addItem(item("显示主书库窗口", #selector(AppDelegate.showLibrary(_:)), "l", [.command, .shift],
                          target: AppDelegate.shared))
        menu.addItem(.separator())
        menu.addItem(item("关闭窗口", #selector(NSWindow.performClose(_:)), "w"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "编辑")
        menu.addItem(item("撤销", Selector(("undo:")), "z"))
        menu.addItem(item("重做", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("剪切", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("拷贝", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("粘贴", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("全选", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())
        menu.addItem(item("查询词典", #selector(ReaderWindowController.lookUpSelectionCommand(_:)), "d", [.command, .control]))
        menu.addItem(item("在书中搜索", #selector(ReaderWindowController.findInBook(_:)), "f"))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "显示")
        menu.addItem(item("返回书架", #selector(ReaderWindowController.showBookShelf(_:)), "b", [.command, .shift]))
        menu.addItem(item("隐藏书库栏", #selector(ReaderWindowController.toggleLibrarySidebar(_:)), "s", [.command, .control]))
        menu.addItem(.separator())
        menu.addItem(item("目录", #selector(ReaderWindowController.showContents(_:)), "1", [.command, .option]))
        menu.addItem(item("书内搜索", #selector(ReaderWindowController.findInBook(_:)), "2", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("返回刚才位置", #selector(ReaderWindowController.goBackCommand(_:)), "["))
        menu.addItem(item("前进到跳转位置", #selector(ReaderWindowController.goForwardCommand(_:)), "]"))
        menu.addItem(.separator())
        menu.addItem(item("阅读统计…", #selector(ReadingActivityWindowController.show(_:)), "5",
                          [.command, .option], target: ReadingActivityWindowController.shared))
        menu.addItem(.separator())
        menu.addItem(item("增大字号", #selector(ReaderWindowController.biggerText(_:)), "+"))
        menu.addItem(item("减小字号", #selector(ReaderWindowController.smallerText(_:)), "-"))
        menu.addItem(item("双页翻书模式", #selector(ReaderWindowController.togglePaginated(_:)), "p", [.command, .control]))
        menu.addItem(item("铺满宽屏", #selector(ReaderWindowController.toggleFullWidth(_:))))
        menu.addItem(item("右侧章节进度条", #selector(ReaderWindowController.toggleChapterScrollbar(_:))))
        menu.addItem(.separator())
        menu.addItem(item("进入全屏", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "窗口")
        menu.addItem(item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("缩放", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("前置全部窗口", #selector(NSApplication.arrangeInFront(_:)), target: NSApp))
        return menu
    }
}

/// 文件 › 最近打开：由系统最近文档记录动态生成。
final class RecentBooksMenu: NSObject, NSMenuDelegate {
    static let shared = RecentBooksMenu()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        for url in urls {
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path),
                                  action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "清除菜单", action: urls.isEmpty ? nil : #selector(clear(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        AppDelegate.shared.openBook(url)
    }

    @objc private func clear(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
    }
}
