import AppKit
import SwiftUI

/// 左侧书库栏：顶部直达「我的书架」、最近阅读、已收藏、分类文件夹与底部全鼠标导入／排序／筛选工具条。
struct LibrarySidebar: View {
    var windowState: WindowState? = nil
    @Bindable private var library = LibraryStore.shared
    @Bindable private var positions = PositionStore.shared
    @State private var filter = ""
    @State private var refocusAfterPin = false
    @FocusState private var listFocused: Bool

    var body: some View {
        let _ = positions.uiRevision
        let sections = library.sections(filter: filter)
        let recents = filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? library.recentBooks(limit: 4)
            : []

        VStack(spacing: 0) {
            // 顶部显眼「我的书架」与「在线找书」直达入口
            if let windowState {
                VStack(spacing: 4) {
                    Button {
                        windowState.showingHome = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "square.grid.2x2")
                                .foregroundStyle(windowState.showingHome ? Color.accentColor : .secondary)
                            Text("我的书架")
                                .font(.callout.weight(windowState.showingHome ? .semibold : .medium))
                            Spacer()
                            Text("\(library.books.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(windowState.showingHome ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        windowState.showZLibSheet = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "icloud.and.arrow.down")
                                .foregroundStyle(Color.accentColor)
                            Text("在线找书")
                                .font(.callout.weight(.medium))
                            Spacer()
                            Text("Z-Library")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.accentColor.opacity(0.08))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("打开 Z-Library 在线搜书与配置向导")
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }

            List(selection: $library.activePath) {
                if !recents.isEmpty {
                    Section("最近阅读") {
                        ForEach(recents) { book in
                            BookRow(book: book, onSelect: { windowState?.showingHome = false })
                        }
                    }
                }
                if !sections.pinned.isEmpty {
                    Section("已收藏") {
                        ForEach(sections.pinned) { book in
                            BookRow(book: book, onSelect: { windowState?.showingHome = false })
                        }
                    }
                }
                if !sections.folders.isEmpty || !sections.unfiled.isEmpty {
                    Section("我的书库") {
                        ForEach(sections.folders) { SubfolderRow(section: $0, onSelect: { windowState?.showingHome = false }) }
                        ForEach(sections.unfiled) { book in
                            BookRow(book: book, onSelect: { windowState?.showingHome = false })
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .id(sections.pinned.isEmpty)
            .focused($listFocused)
            .onChange(of: sections.pinned.isEmpty) {
                guard refocusAfterPin else { return }
                refocusAfterPin = false
                Task { listFocused = true }
            }
            .environment(\.togglePin) { path in
                refocusAfterPin = true
                library.togglePin(path)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { SidebarBottomBar(filter: $filter) }
            .overlay {
                if library.folders.isEmpty, library.books.isEmpty {
                    ContentUnavailableView {
                        Label("书库暂无书籍", systemImage: "books.vertical")
                    } description: {
                        Text("点击下方按钮导入电子书，或直接把书拖进来。")
                    } actions: {
                        Button("导入电子书…") { library.importBooksFromPanel(window: NSApp.keyWindow) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                Task { await library.importDroppedURLs(urls) }
                return true
            }
        }
    }
}

private struct FolderItems: View {
    let items: [SidebarEntry]
    var onSelect: () -> Void = {}
    private let inset: CGFloat = 4

    var body: some View {
        if items.isEmpty {
            Text("此分类暂无书籍")
                .font(.callout)
                .foregroundStyle(.secondary)
                .selectionDisabled()
                .padding(.leading, inset)
        }
        ForEach(items) { entry in
            switch entry {
            case .book(let book):
                BookRow(book: book, onSelect: onSelect)
                    .padding(.leading, inset)
            case .folder(let section):
                SubfolderRow(section: section, onSelect: onSelect)
            }
        }
    }
}

private struct SubfolderRow: View {
    let section: SidebarFolderSection
    var onSelect: () -> Void = {}
    @Bindable private var library = LibraryStore.shared

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { !section.collapsed },
            set: { library.setCollapsed(section.path, !$0) }
        )) {
            AnyView(FolderItems(items: section.items, onSelect: onSelect))
        } label: {
            FolderLabel(section: section)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    withAnimation { library.setCollapsed(section.path, !section.collapsed) }
                })
        }
    }
}

private struct FolderLabel: View {
    let section: SidebarFolderSection
    private var library: LibraryStore { .shared }

    var body: some View {
        Label {
            Text(section.title)
        } icon: {
            ZStack {
                Image(systemName: "folder").opacity(section.collapsed ? 1 : 0)
                Image("folder.open").opacity(section.collapsed ? 0 : 1)
            }
        }
        .lineLimit(1)
        .contextMenu {
            Button("导入书籍到此分类…") {
                library.importBooksFromPanel(window: NSApp.keyWindow, destinationFolder: section.path)
            }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: section.path)])
            }
            Divider()
            Button("全部展开") { library.setTreeCollapsed(section.path, false) }
            Button("全部收起") { library.setTreeCollapsed(section.path, true) }
            if section.depth == 0 {
                Divider()
                Button("从书库栏移除") { library.removeFolder(section.path) }
            }
        }
    }
}

private struct TogglePinKey: EnvironmentKey {
    static let defaultValue: (String) -> Void = { LibraryStore.shared.togglePin($0) }
}

private extension EnvironmentValues {
    var togglePin: (String) -> Void {
        get { self[TogglePinKey.self] }
        set { self[TogglePinKey.self] = newValue }
    }
}

struct BookRow: View {
    let book: LibraryBook
    var onSelect: () -> Void = {}
    private var library: LibraryStore { .shared }
    @Bindable private var positions = PositionStore.shared
    @Environment(\.togglePin) private var togglePin
    @State private var hovered = false

    private var progressPercent: Int {
        let p = positions.position(for: book.filePath)?.progress ?? 0
        return Int((min(1, max(0, p)) * 100).rounded())
    }

    var body: some View {
        HStack(spacing: 8) {
            CoverThumbnail(path: book.filePath)
            Text(book.displayTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if hovered {
                Menu {
                    rowMenuItems
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("书籍操作")
            } else if book.finished {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green.opacity(0.85))
                    .accessibilityLabel("已读完")
            } else if progressPercent > 0 {
                Text("\(progressPercent)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(book.filePath)
        .onHover { hovered = $0 }
        .simultaneousGesture(TapGesture().onEnded { onSelect() })
        .contextMenu { rowMenuItems }
    }

    @ViewBuilder
    private var rowMenuItems: some View {
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([book.url]) }
        Button("在新窗口打开") { AppDelegate.shared.openBook(book.url) }
        ShareLink(item: book.url) {
            Label("分享…", systemImage: "square.and.arrow.up")
        }
        let apps = BookAppLauncher.availableApps(for: book.url)
        if !apps.isEmpty {
            Menu("打开方式") {
                ForEach(apps, id: \.appURL) { app in
                    Button(app.name) {
                        BookAppLauncher.open(book.url, with: app.appURL)
                    }
                }
            }
        }
        Divider()
        Toggle("收藏置顶", isOn: Binding(get: { book.pinned }, set: { _ in togglePin(book.filePath) }))
        Toggle("标为已读完", isOn: Binding(get: { book.finished }, set: { _ in library.toggleFinished(book.filePath) }))
    }
}

/// 侧边栏精致缩略封面。
struct CoverThumbnail: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 16, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 2.5))
                    .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            } else {
                Image(systemName: path.lowercased().hasSuffix(".pdf") ? "doc.richtext" : "book.closed")
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 22)
            }
        }
        .task(id: path) { image = await CoverService.shared.cover(for: path) }
    }
}

/// 侧边栏底部工具条：全鼠标导入菜单、排序与即时找书框。
private struct SidebarBottomBar: View {
    @Binding var filter: String
    private var library: LibraryStore { .shared }
    static let controlHeight: CGFloat = 32

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    library.importBooksFromPanel(window: NSApp.keyWindow)
                } label: {
                    Label("导入电子书…", systemImage: "doc.badge.plus")
                }
                Button {
                    library.addFolderFromPanel(window: NSApp.keyWindow)
                } label: {
                    Label("添加书籍文件夹…", systemImage: "folder.badge.plus")
                }
            } label: {
                Image(systemName: "plus")
                    .frame(width: Self.controlHeight, height: Self.controlHeight)
                    .contentShape(.circle)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .adaptiveGlassCircle(interactive: true)
            .help("导入书籍或添加文件夹")

            SortMenu()

            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("找书…", text: $filter)
                    .textFieldStyle(.plain)
                if !filter.isEmpty {
                    Button {
                        filter = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("清空筛选")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.controlHeight)
            .adaptiveGlassCapsule(interactive: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

private struct SortMenu: View {
    @Bindable private var library = LibraryStore.shared

    var body: some View {
        Menu {
            Picker("排序方式", selection: $library.sort.key) {
                Text("按书名").tag(SortOptions.Key.name)
                Text("按添加时间").tag(SortOptions.Key.created)
            }
            .pickerStyle(.inline)
            Picker("顺序", selection: $library.sort.direction) {
                Text("升序").tag(SortOptions.Direction.asc)
                Text("降序").tag(SortOptions.Direction.desc)
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("文件夹优先", isOn: $library.sort.foldersFirst)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .frame(width: SidebarBottomBar.controlHeight, height: SidebarBottomBar.controlHeight)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .adaptiveGlassCircle(interactive: true)
        .help("排序方式")
    }
}

/// 枚举本机可用于打开电子书的外部应用（含微信读书、微信等常见目标 App）。
enum BookAppLauncher {
    struct TargetApp {
        let name: String
        let appURL: URL
    }

    static func availableApps(for bookURL: URL) -> [TargetApp] {
        let selfURL = Bundle.main.bundleURL.standardizedFileURL
        var seen = Set<URL>([selfURL])
        var result: [TargetApp] = []

        let preferredPaths = [
            "/Applications/WeRead.app",
            "/Applications/微信读书.app",
            "/Applications/WeChat.app",
            "/Applications/微信.app",
        ]
        for path in preferredPaths where FileManager.default.fileExists(atPath: path) {
            let appURL = URL(fileURLWithPath: path).standardizedFileURL
            if seen.insert(appURL).inserted {
                let name = FileManager.default.displayName(atPath: appURL.path)
                result.append(TargetApp(name: name, appURL: appURL))
            }
        }

        for rawURL in NSWorkspace.shared.urlsForApplications(toOpen: bookURL) {
            let appURL = rawURL.standardizedFileURL
            if seen.insert(appURL).inserted {
                let name = FileManager.default.displayName(atPath: appURL.path)
                result.append(TargetApp(name: name, appURL: appURL))
            }
        }
        return result
    }

    static func open(_ bookURL: URL, with appURL: URL) {
        NSWorkspace.shared.open([bookURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
}
