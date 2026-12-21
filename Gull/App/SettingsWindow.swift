import AppKit
import SwiftUI

/// Gull › Settings: the app's appearance (Auto, Light, Dark) and the reading
/// theme used for each. There is one of it, and it is never restored at launch.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable],
            backing: .buffered, defer: true
        )
        window.title = "Settings"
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
    @State private var zlibCheckResult: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            section("Appearance") {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            section("Light Theme") {
                ThemeRow(themes: ReaderTheme.light, selection: $settings.lightThemeId)
            }
            section("Dark Theme") {
                ThemeRow(themes: ReaderTheme.dark, selection: $settings.darkThemeId)
            }
            Divider()
            section("Web Server（手机网页阅读）") {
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
            Divider()
            section("Z-Library CLI") { zlibSection }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Z-Library

    private var zlibSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("CLI 路径")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("留空自动探测（如 ~/.local/bin/zlib）", text: $zlib.cliPath)
                    .textFieldStyle(.roundedBorder)
                Button(isCheckingZLib ? "检测中…" : "检测") { Task { await checkZLib() } }
                    .disabled(isCheckingZLib)
            }
            if let result = zlibCheckResult {
                Text(result.text)
                    .font(.caption)
                    .foregroundStyle(result.ok ? Color.green : Color.red)
            }
            HStack(spacing: 8) {
                Text("代理地址")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("留空自动跟随系统代理", text: $zlib.proxyURL)
                    .textFieldStyle(.roundedBorder)
            }
            Text("当前生效：\(zlib.effectiveProxyDisplay())")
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
        do {
            let profile = try await ZLibService.shared.checkProfile()
            zlibCheckResult = (true, "已就绪 · 今日剩余 \(profile.remaining) / \(profile.total)")
        } catch {
            zlibCheckResult = (false, error.localizedDescription)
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

/// The six themes for one appearance, as swatches showing their page and text colors.
private struct ThemeRow: View {
    let themes: [ReaderTheme]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 14) {
            ForEach(themes) { theme in
                ThemeSwatch(theme: theme, isSelected: theme.id == selection) { selection = theme.id }
            }
        }
    }
}

private struct ThemeSwatch: View {
    let theme: ReaderTheme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: theme.background))
                    .frame(width: 68, height: 50)
                    .overlay {
                        Text("Aa")
                            .font(.custom("Charter", size: 20))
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
