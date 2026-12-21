import SwiftUI

/// Per-window chrome state the menu bar can reach (sidebar visibility).
@Observable
final class WindowState {
    var showZLibSheet = false

    var columnVisibility: NavigationSplitViewVisibility {
        didSet { UserDefaults.standard.set(columnVisibility == .detailOnly, forKey: "librarySidebarHidden") }
    }

    init() {
        columnVisibility = UserDefaults.standard.bool(forKey: "librarySidebarHidden") ? .detailOnly : .all
    }

    func toggleSidebar() {
        withAnimation { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly }
    }
}

/// The main window: library sidebar, reader, and inspector.
struct LibraryWindowView: View {
    @Bindable var model: ReaderModel
    @Bindable var state: WindowState
    @Bindable private var library = LibraryStore.shared

    var body: some View {
        NavigationSplitView(columnVisibility: $state.columnVisibility) {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 440)
        } detail: {
            ReaderDetailView(model: model)
                .readerChrome(model: model, windowState: state)
        }
        .sheet(isPresented: $state.showZLibSheet) { ZLibSheetView() }
        .onChange(of: library.activePath, initial: true) { _, path in
            // A selected folder row isn't a book: show the empty reader instead.
            var isDirectory: ObjCBool = false
            let isFolder = path.map { FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) } == true
                && isDirectory.boolValue
            model.open(isFolder ? nil : path)
        }
        .frame(minWidth: 500, minHeight: 530)
    }
}

/// A window for a single book opened from Finder or File › Open. It has no
/// library sidebar and never touches library state.
struct BookWindowView: View {
    @Bindable var model: ReaderModel

    var body: some View {
        ReaderDetailView(model: model)
            .readerChrome(model: model)
            .frame(minWidth: 500, minHeight: 530)
    }
}

private struct ReaderChrome: ViewModifier {
    @Bindable var model: ReaderModel
    var windowState: WindowState? = nil

    func body(content: Content) -> some View {
        content
        .toolbar {
            if let version = AppUpdater.shared.readyVersion {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        AppUpdater.shared.restartToUpdate()
                    } label: {
                        Label("Restart to Update", systemImage: "arrow.down.circle")
                            .labelStyle(.titleAndIcon)
                    }
                    .tint(.orange)
                    .help("Gull \(version) is ready to install")
                }
            }
            // One item group so the toolbar draws the three as a single glass capsule.
            ToolbarItemGroup(placement: .primaryAction) {
                ForEach(InspectorMode.allCases) { PanelButton(model: model, mode: $0) }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if let filePath = model.filePath {
                    ShareLink(item: URL(fileURLWithPath: filePath)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .help("分享书籍到微信、隔空投送或其他 App")
                }
                if let windowState {
                    Button {
                        windowState.showZLibSheet = true
                    } label: {
                        Label("Z-Library", systemImage: "icloud.and.arrow.down")
                    }
                    .help("从 Z-Library 搜索并下载电子书（⌘⇧D）")
                }
                WebServerToolbarButton()
                ReadingSettingsMenu(model: model)
            }
        }
        .navigationTitle(model.title.isEmpty ? "Gull" : model.title)
        .navigationSubtitle(model.currentTocTitle ?? "")
    }
}

/// A toolbar button for contents, highlights, or search, opening that panel
/// in a popover anchored to it.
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

/// 工具栏一键开关内置 Web Server，弹出状态与手机访问地址。
private struct WebServerToolbarButton: View {
    @Bindable private var server = WebServer.shared
    @State private var showPopover = false
    @State private var copiedURL: String?

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Label("Web Server", systemImage: server.isRunning ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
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
                    Text("手机在局域网或 Tailscale 下打开以下地址即可阅读，进度与高亮自动同步到本机 Gull：")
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
                    Text("开启后可在手机浏览器访问当前书库，支持阅读、目录、高亮与进度同步。")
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

/// The toolbar's reading settings: typography for reflowable books, page zoom for PDFs.
struct ReadingSettingsMenu: View {
    let model: ReaderModel
    @Bindable private var settings = ReaderSettings.shared

    var body: some View {
        Menu {
            Toggle("Chapter Scrollbar", isOn: $settings.chapterScrollbar)
            Divider()
            if model.isPDF {
                Picker("Zoom", selection: $settings.pdfZoom) {
                    ForEach(PDFZoom.options, id: \.value) { Text($0.label).tag($0.value) }
                }
                .pickerStyle(.inline)
            } else {
                Toggle("Paginated", isOn: $settings.paginated)
                Toggle("Full Width", isOn: $settings.fullWidth)
                Divider()
                Picker(selection: $settings.font) {
                    ForEach(ReadingFont.allCases) { Text($0.label).tag($0) }
                } label: {
                    Label("Font", systemImage: "textformat")
                }
                Picker(selection: $settings.fontSize) {
                    ForEach(ReaderSettings.fontSizes, id: \.value) { Text($0.label).tag($0.value) }
                } label: {
                    Label("Font Size", systemImage: "textformat.size")
                }
                Picker(selection: $settings.lineHeight) {
                    ForEach(ReaderSettings.lineHeights, id: \.value) { Text($0.label).tag($0.value) }
                } label: {
                    Label("Line Height", systemImage: "arrow.up.and.down.text.horizontal")
                }
                Picker(selection: $settings.paraSpacing) {
                    ForEach(ReaderSettings.paragraphSpacings, id: \.value) { Text($0.label).tag($0.value) }
                } label: {
                    Label("Paragraphs", systemImage: "text.justify.left")
                }
            }
        } label: {
            Label("Reading Settings", systemImage: "textformat.size")
        }
        .help("Reading Settings")
    }
}
