import AppKit
import SwiftUI

/// Folio 设置窗口：外观与简洁阅读主题优先展示，高阶网络工具默认折叠，保持界面零压迫感。
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable],
            backing: .buffered, defer: true
        )
        window.title = "设置"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentViewController = NSHostingController(rootView: SettingsView())
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func show(_ sender: Any?) {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @Bindable private var settings = ReaderSettings.shared
    @Bindable private var server = WebServer.shared
    @State private var portText = String(WebServer.shared.port)
    @Bindable private var zlib = ZLibService.shared
    @State private var isCheckingZLib = false
    @State private var isProbingMirror = false
    @State private var domainInput = ZLibService.shared.domain
    @State private var zlibCheckResult: (ok: Bool, text: String)?
    @State private var showAdvanced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("外观模式") {
                    Picker("外观模式", selection: $settings.appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                section("浅色简洁主题") {
                    ThemeRow(themes: ReaderTheme.light, selection: $settings.lightThemeId)
                }
                section("深色柔和主题") {
                    ThemeRow(themes: ReaderTheme.dark, selection: $settings.darkThemeId)
                }

                Divider()

                section("在线找书（Z-Library）") {
                    zlibSection
                }

                Divider()

                DisclosureGroup("高级选项（网页阅读服务）", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 16) {
                        Toggle("在顶部工具栏显示「网页阅读服务」入口", isOn: $settings.showWebServerInToolbar)
                            .padding(.top, 8)

                        Divider()

                        section("网页阅读服务") {
                            HStack(spacing: 12) {
                                Toggle(server.isRunning ? "运行中（端口 \(server.activePort)）" : "已关闭", isOn: $server.enabled)
                                    .toggleStyle(.switch)
                                Spacer()
                                Text("端口")
                                    .foregroundStyle(.secondary)
                                TextField("8789", text: $portText)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 72)
                                    .onSubmit { applyPort() }
                                Button("应用") { applyPort() }
                                    .disabled(UInt16(portText) == nil || UInt16(portText) == server.port)
                            }
                            if let err = server.lastError {
                                Text(err).font(.caption).foregroundStyle(.red)
                            }
                            if server.isRunning {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(server.accessURLs(), id: \.url) { item in
                                        HStack(spacing: 8) {
                                            Text(item.label)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 58, alignment: .leading)
                                            Text(item.url)
                                                .font(.system(.caption, design: .monospaced))
                                                .textSelection(.enabled)
                                            Spacer()
                                            Button("复制") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(item.url, forType: .string)
                                            }
                                            .controlSize(.small)
                                        }
                                    }
                                }
                                .padding(10)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(24)
        }
        .frame(width: 540)
        .frame(minHeight: 460, maxHeight: showAdvanced ? 720 : 600)
    }

    // MARK: Z-Library

    private var zlibSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    AppDelegate.shared.showZLibSearch(nil)
                } label: {
                    Label("打开在线找书与配置向导", systemImage: "icloud.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    if let res = ZLibConfigPanelHelper.exportBundle(includeProxy: false) {
                        zlibCheckResult = (res.ok, res.message)
                    }
                } label: {
                    Label("导出配置包…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)

                Button {
                    if let res = ZLibConfigPanelHelper.importBundle() {
                        zlibCheckResult = (res.ok, res.message)
                        if res.ok { Task { await checkZLib() } }
                    }
                } label: {
                    Label("导入配置包…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }

            Toggle("在顶部工具栏显示「找书」入口", isOn: $settings.showZLibInToolbar)

            HStack(spacing: 8) {
                Text("找书引擎")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                Text("Folio 原生内置（无需外部 CLI）")
                    .font(.callout)
                Spacer()
                Button(isCheckingZLib ? "检测中…" : "检测连接") { Task { await checkZLib() } }
                    .disabled(isCheckingZLib)
            }
            if let result = zlibCheckResult {
                Text(result.text)
                    .font(.caption)
                    .foregroundStyle(result.ok ? Color.green : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text("站点域名")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("https://z-lib.gd", text: $domainInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await probeAndUseDomain() } }
                Menu {
                    ForEach(zlib.allKnownDomains, id: \.self) { candidate in
                        Button(candidate) {
                            domainInput = candidate
                            zlib.setAndSaveDomain(candidate)
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .help("从候选镜像列表选择")
                Button(isProbingMirror ? "检测中…" : "检测并使用") {
                    Task { await probeAndUseDomain() }
                }
                .disabled(isProbingMirror || domainInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .onChange(of: zlib.domain) { _, newValue in
                if domainInput != newValue { domainInput = newValue }
            }
            HStack(spacing: 8) {
                Text("代理地址")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("留空自动跟随系统代理", text: $zlib.proxyURL)
                    .textFieldStyle(.roundedBorder)
            }
            Text("当前生效代理：\(zlib.effectiveProxyDisplay())")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text("下载目录")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                Text(zlib.downloadDirectory.isEmpty ? "自动选择书库目录" : zlib.downloadDirectory)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(zlib.downloadDirectory)
                Spacer()
                Button("选择…") { chooseZLibDirectory() }
                Button("重置") { zlib.downloadDirectory = "" }
                    .disabled(zlib.downloadDirectory.isEmpty)
            }
        }
    }

    private func checkZLib() async {
        isCheckingZLib = true
        defer { isCheckingZLib = false }
        let status = await ZLibService.shared.diagnose()
        zlibCheckResult = (status.isReady, status.advice)
    }

    private func probeAndUseDomain() async {
        let candidate = domainInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        isProbingMirror = true
        defer { isProbingMirror = false }
        let result = await ZLibService.shared.probeMirror(candidate)
        if result.status == .healthy {
            zlib.setAndSaveDomain(result.domain)
            domainInput = zlib.domain
            zlibCheckResult = (true, "镜像可用并已切换至 \(zlib.domain)")
        } else {
            zlibCheckResult = (false, "\(result.domain)：\(result.detail)")
        }
    }

    private func chooseZLibDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if !zlib.downloadDirectory.isEmpty { panel.directoryURL = URL(fileURLWithPath: zlib.downloadDirectory) }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            zlib.downloadDirectory = url.path
        }
    }

    private func applyPort() {
        if let parsed = UInt16(portText), parsed >= 1024 {
            server.port = parsed
        } else {
            portText = String(server.port)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }
}

/// 主题色卡行，复用于设置窗口与工具栏外观弹出卡片。
struct ThemeRow: View {
    let themes: [ReaderTheme]
    @Binding var selection: String
    var swatchWidth: CGFloat = 68
    var swatchHeight: CGFloat = 48
    var spacing: CGFloat = 12

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(themes) { theme in
                ThemeSwatch(
                    theme: theme,
                    isSelected: theme.id == selection,
                    width: swatchWidth,
                    height: swatchHeight
                ) { selection = theme.id }
            }
        }
    }
}

struct ThemeSwatch: View {
    let theme: ReaderTheme
    let isSelected: Bool
    var width: CGFloat = 68
    var height: CGFloat = 48
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: theme.background))
                    .frame(width: width, height: height)
                    .overlay {
                        Text("文")
                            .font(.system(size: width > 56 ? 18 : 15, weight: .medium, design: .serif))
                            .foregroundStyle(Color(hex: theme.text))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                                          lineWidth: isSelected ? 2.5 : 1)
                    }
                Text(theme.name)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension NSColor {
    /// A color from a `#rrggbb` string, as the reader themes are written.
    convenience init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                  blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: String) { self.init(nsColor: NSColor(hex: hex)) }
}
