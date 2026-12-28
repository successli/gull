import SwiftUI

/// 单窗口界面状态（侧边栏折叠、是否停留在书架首页、弹窗开关）。
@Observable
final class WindowState {
    var showZLibSheet = false
    /// 默认未选书时停留在封面书架首页；点击任意书后自动切入阅读页，点「书架」可随时返回。
    var showingHome: Bool

    var columnVisibility: NavigationSplitViewVisibility {
        didSet { UserDefaults.standard.set(columnVisibility == .detailOnly, forKey: "librarySidebarHidden") }
    }

    init() {
        columnVisibility = UserDefaults.standard.bool(forKey: "librarySidebarHidden") ? .detailOnly : .all
        showingHome = LibraryStore.shared.activePath == nil
    }

    func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.2)) {
            columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }
}

/// 主书库窗口：左侧精简书库栏 ＋ 右侧封面书架／纯净阅读器。
struct LibraryWindowView: View {
    @Bindable var model: ReaderModel
    @Bindable var state: WindowState
    @Bindable private var library = LibraryStore.shared

    var body: some View {
        NavigationSplitView(columnVisibility: $state.columnVisibility) {
            LibrarySidebar(windowState: state)
                .navigationSplitViewColumnWidth(min: 210, ideal: 264, max: 420)
        } detail: {
            Group {
                if state.showingHome || !model.hasBook && model.phase == .empty {
                    LibraryHomeView(
                        onOpenBook: { path in
                            library.activePath = path
                            state.showingHome = false
                        },
                        onOpenZLib: {
                            state.showZLibSheet = true
                        }
                    )
                } else {
                    ReaderDetailView(model: model, windowState: state)
                }
            }
            .readerChrome(model: model, windowState: state)
        }
        .sheet(isPresented: $state.showZLibSheet) {
            ZLibSheetView(onOpenDownloadedBook: { path in
                library.activePath = path
                state.showingHome = false
            })
        }
        .onChange(of: state.showingHome) { _, _ in
            model.onReadingChange?()
        }
        .onChange(of: library.activePath, initial: true) { _, path in
            var isDirectory: ObjCBool = false
            let isFolder = path.map { FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) } == true
                && isDirectory.boolValue
            let target = isFolder ? nil : path
            model.open(target)
            if target != nil {
                state.showingHome = false
            } else {
                state.showingHome = true
            }
        }
        .frame(minWidth: 640, minHeight: 540)
    }
}

/// 从访达或「打开单本书籍」独立打开的单书窗口。
struct BookWindowView: View {
    @Bindable var model: ReaderModel

    var body: some View {
        ReaderDetailView(model: model)
            .readerChrome(model: model)
            .frame(minWidth: 560, minHeight: 530)
    }
}

private struct ReaderChrome: ViewModifier {
    @Bindable var model: ReaderModel
    var windowState: WindowState? = nil
    @Bindable private var settings = ReaderSettings.shared

    private var isReadingBook: Bool {
        model.hasBook && windowState?.showingHome != true
    }

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let version = AppUpdater.shared.readyVersion {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            AppUpdater.shared.restartToUpdate()
                        } label: {
                            Label("重启更新", systemImage: "arrow.down.circle")
                                .labelStyle(.titleAndIcon)
                        }
                        .tint(.orange)
                        .help("Folio \(version) 已准备就绪")
                    }
                }

                // 主窗口顶部常驻「书架」与「继续阅读」鼠标直达按钮
                if let windowState {
                    ToolbarItem(placement: .navigation) {
                        if windowState.showingHome {
                            if model.hasBook {
                                Button {
                                    windowState.showingHome = false
                                } label: {
                                    Label("返回阅读", systemImage: "book.pages")
                                        .labelStyle(.titleAndIcon)
                                }
                                .help("回到当前正在阅读的书籍")
                            }
                        } else {
                            Button {
                                model.openPanel = nil
                                windowState.showingHome = true
                            } label: {
                                Label("书架", systemImage: "square.grid.2x2")
                                    .labelStyle(.titleAndIcon)
                            }
                            .help("返回封面书架")
                        }
                    }
                }

                // 阅读态核心按钮：仅保留「目录」「书内搜索」与「外观主题 Aa」
                if isReadingBook {
                    ToolbarItemGroup(placement: .primaryAction) {
                        ForEach(InspectorMode.allCases) { PanelButton(model: model, mode: $0) }
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if isReadingBook, let filePath = model.filePath {
                        ShareLink(item: URL(fileURLWithPath: filePath)) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        .help("分享当前书籍文件")
                    }
                    if let windowState, settings.showZLibInToolbar {
                        Button {
                            windowState.showZLibSheet = true
                        } label: {
                            Label("找书", systemImage: "icloud.and.arrow.down")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("在线找书（Z-Library）")
                    }
                    if settings.showWebServerInToolbar {
                        WebServerToolbarButton()
                    }
                    Button {
                        ReadingActivityWindowController.shared.show(nil)
                    } label: {
                        Label("阅读统计", systemImage: "chart.bar")
                    }
                    .help("查看阅读时长统计（⌥⌘5）")
                    ReadingAppearanceButton(model: model)
                }
            }
            .navigationTitle(windowState?.showingHome == true ? "我的书架" : (model.title.isEmpty ? "Folio" : model.title))
            .navigationSubtitle(windowState?.showingHome == true ? "" : (model.currentTocTitle ?? ""))
    }
}

/// 目录 / 书内搜索弹出按钮。
private struct PanelButton: View {
    @Bindable var model: ReaderModel
    let mode: InspectorMode

    var body: some View {
        Button {
            model.openPanel = model.openPanel == mode ? nil : mode
        } label: {
            Label(mode.title, systemImage: mode.symbol)
        }
        .help(mode.title)
        .popover(isPresented: Binding(
            get: { model.openPanel == mode },
            set: { if !$0, model.openPanel == mode { model.openPanel = nil } }
        ), arrowEdge: .bottom) {
            InspectorView(model: model, mode: mode)
        }
    }
}

extension View {
    func readerChrome(model: ReaderModel, windowState: WindowState? = nil) -> some View {
        modifier(ReaderChrome(model: model, windowState: windowState))
    }
}

/// 全鼠标直调的实时「外观与排版」弹出卡片（替代旧嵌套菜单，点选实时生效不收起）。
private struct ReadingAppearanceButton: View {
    @Bindable var model: ReaderModel
    @State private var showPopover = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Label("外观与主题", systemImage: "textformat.size")
        }
        .help("调节阅读主题、字体与排版")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            ReadingAppearancePopover(model: model)
        }
    }
}

private struct ReadingAppearancePopover: View {
    @Bindable var model: ReaderModel
    @Bindable private var settings = ReaderSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    private var effectiveDark: Bool {
        switch settings.appearance {
        case .dark: true
        case .light: false
        case .auto: colorScheme == .dark
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. 外观明暗切换 + 简洁主题色卡
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("阅读主题")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("", selection: $settings.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 176)
                    .controlSize(.small)
                }

                if effectiveDark {
                    ThemeRow(
                        themes: ReaderTheme.dark,
                        selection: $settings.darkThemeId,
                        swatchWidth: 66,
                        swatchHeight: 42,
                        spacing: 10
                    )
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                        ForEach(ReaderTheme.light) { theme in
                            ThemeSwatch(
                                theme: theme,
                                isSelected: settings.lightThemeId == theme.id,
                                width: 88,
                                height: 40
                            ) {
                                settings.lightThemeId = theme.id
                            }
                        }
                    }
                }
            }

            Divider()

            if model.isPDF {
                // PDF 鼠标一键缩放
                VStack(alignment: .leading, spacing: 10) {
                    Text("页面缩放")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        Button {
                            settings.stepPDFZoom(-1)
                        } label: {
                            Image(systemName: "minus")
                                .frame(width: 34, height: 26)
                        }
                        .buttonStyle(.bordered)

                        Text(settings.pdfZoom.label)
                            .font(.callout.monospacedDigit())
                            .frame(maxWidth: .infinity)

                        Button {
                            settings.stepPDFZoom(1)
                        } label: {
                            Image(systemName: "plus")
                                .frame(width: 34, height: 26)
                        }
                        .buttonStyle(.bordered)
                    }
                    HStack(spacing: 8) {
                        Button("适合宽度") { settings.pdfZoom = .fitWidth }
                            .buttonStyle(.bordered)
                            .tint(settings.pdfZoom == .fitWidth ? .accentColor : nil)
                            .frame(maxWidth: .infinity)
                        Button("适合整页") { settings.pdfZoom = .fitPage }
                            .buttonStyle(.bordered)
                            .tint(settings.pdfZoom == .fitPage ? .accentColor : nil)
                            .frame(maxWidth: .infinity)
                    }
                    Toggle("显示右侧章节进度条", isOn: $settings.chapterScrollbar)
                        .font(.callout)
                }
            } else {
                // 2. 字号微调（全鼠标 A- / A+）
                HStack(spacing: 10) {
                    Text("字号")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, alignment: .leading)
                    Button {
                        settings.stepFontSize(-1)
                    } label: {
                        Text("A-")
                            .font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 26)
                    }
                    .buttonStyle(.bordered)
                    .disabled(settings.fontSize <= ReaderSettings.minFontSize)

                    Text("\(Int(settings.fontSize))")
                        .font(.callout.weight(.medium).monospacedDigit())
                        .frame(width: 34)

                    Button {
                        settings.stepFontSize(1)
                    } label: {
                        Text("A+")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 26)
                    }
                    .buttonStyle(.bordered)
                    .disabled(settings.fontSize >= ReaderSettings.maxFontSize)
                }

                // 3. 精选中文字体网格
                VStack(alignment: .leading, spacing: 6) {
                    Text("字体")
                        .font(.subheadline.weight(.semibold))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(ReadingFont.desktopChoices) { font in
                            let selected = settings.font == font
                            Button {
                                settings.font = font
                            } label: {
                                Text(font.label)
                                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7)
                                            .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.2)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 4. 行距、版心宽度、阅读方式（鼠标一键切换）
                HStack(spacing: 10) {
                    Text("行距")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, alignment: .leading)
                    Picker("", selection: $settings.lineHeight) {
                        ForEach(ReaderSettings.lineHeights, id: \.value) { Text($0.label).tag($0.value) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                HStack(spacing: 10) {
                    Text("版宽")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, alignment: .leading)
                    Picker("", selection: $settings.readingWidth) {
                        ForEach(ReadingWidth.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                HStack(spacing: 10) {
                    Text("翻页")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, alignment: .leading)
                    Picker("", selection: $settings.paginated) {
                        Text("上下滚动").tag(false)
                        Text("双页翻书").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Divider()

                // 5. 中文排版细节开关
                HStack(spacing: 14) {
                    Toggle("首行缩进", isOn: $settings.firstLineIndent)
                    Toggle("两端对齐", isOn: $settings.textJustify)
                    Spacer()
                }
                .font(.callout)

                Toggle("显示右侧章节进度条", isOn: $settings.chapterScrollbar)
                    .font(.callout)
            }
        }
        .padding(16)
        .frame(width: 312)
    }
}

/// 可选高阶工具栏入口：内置网页阅读服务（默认隐藏，在设置「高级选项」中按需开启）。
private struct WebServerToolbarButton: View {
    @Bindable private var server = WebServer.shared
    @State private var showPopover = false
    @State private var copiedURL: String?

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Label("网页阅读服务", systemImage: server.isRunning ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle(server.isRunning ? Color.green : Color.primary)
        }
        .help(server.isRunning ? "网页阅读服务运行中（:\(server.activePort)）" : "网页阅读服务已关闭")
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(server.isRunning ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)
                        Text("网页阅读服务")
                            .font(.headline)
                    }
                    Spacer()
                    Toggle("", isOn: $server.enabled)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }

                if let err = server.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if server.isRunning {
                    Text("手机在局域网或 Tailscale 下打开以下地址即可阅读，进度自动同步到本机 Folio：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(server.accessURLs(), id: \.url) { item in
                            HStack(spacing: 6) {
                                Text(item.label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .leading)
                                Text(item.url)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Button(copiedURL == item.url ? "已复制" : "复制") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(item.url, forType: .string)
                                    copiedURL = item.url
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                    HStack {
                        Button("在浏览器打开") {
                            if let url = URL(string: "http://localhost:\(server.activePort)") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Spacer()
                        Button("设置端口…") {
                            showPopover = false
                            SettingsWindowController.shared.show(nil)
                        }
                    }
                    .controlSize(.small)
                } else {
                    Text("开启后可在手机浏览器访问当前书库，支持阅读、目录与进度同步。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(width: 310)
        }
    }
}
