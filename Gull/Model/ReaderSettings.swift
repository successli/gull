import AppKit
import Observation

nonisolated enum ReadingFont: String, CaseIterable, Identifiable, Codable, Sendable {
    case pingfang, songti, kaiti, hiragino, charter, inter, openSans, systemSans, monospace

    var id: String { rawValue }

    /// 桌面端外观卡片优先展示的精选中西文字体（简洁不冗杂）
    static let desktopChoices: [ReadingFont] = [.pingfang, .songti, .kaiti, .hiragino, .charter, .systemSans]

    var label: String {
        switch self {
        case .pingfang: "苹方"
        case .songti: "宋体"
        case .kaiti: "楷体"
        case .hiragino: "冬青黑"
        case .charter: "Charter"
        case .inter: "Inter"
        case .openSans: "Open Sans"
        case .systemSans: "系统默认"
        case .monospace: "等宽字体"
        }
    }

    var cssFamily: String {
        switch self {
        case .pingfang: "'PingFang SC', 'Inter', -apple-system, BlinkMacSystemFont, sans-serif"
        case .songti: "'Songti SC', 'STSong', 'Charter', Georgia, serif"
        case .kaiti: "'Kaiti SC', 'STKaiti', 'Charter', Georgia, serif"
        case .hiragino: "'Hiragino Sans GB', 'PingFang SC', -apple-system, sans-serif"
        case .charter: "'Charter', 'Songti SC', serif"
        case .inter: "'Inter', 'PingFang SC', -apple-system, BlinkMacSystemFont, sans-serif"
        case .openSans: "'Open Sans', 'PingFang SC', -apple-system, BlinkMacSystemFont, sans-serif"
        case .systemSans: "-apple-system, BlinkMacSystemFont, 'PingFang SC', sans-serif"
        case .monospace: "'Geist Mono', ui-monospace, SFMono-Regular, 'SF Mono', Menlo, monospace"
        }
    }
}

nonisolated enum ReadingWidth: String, CaseIterable, Identifiable, Codable, Sendable {
    case narrow, standard, wide, full

    var id: String { rawValue }

    var label: String {
        switch self {
        case .narrow: "窄"
        case .standard: "适中"
        case .wide: "宽"
        case .full: "铺满"
        }
    }

    var maxWidthPx: Int? {
        switch self {
        case .narrow: 640
        case .standard: 760
        case .wide: 920
        case .full: nil
        }
    }
}

nonisolated struct ReadingOption<Value: Hashable & Sendable>: Hashable, Sendable {
    let label: String
    let value: Value
}

nonisolated enum PDFZoom: Hashable, Sendable {
    case fitWidth, fitPage, scale(Double)

    static let options: [ReadingOption<PDFZoom>] = [
        .init(label: "适合宽度", value: .fitWidth),
        .init(label: "适合整页", value: .fitPage),
        .init(label: "100%", value: .scale(1)),
        .init(label: "125%", value: .scale(1.25)),
        .init(label: "150%", value: .scale(1.5)),
        .init(label: "200%", value: .scale(2)),
    ]

    var label: String {
        switch self {
        case .fitWidth: "适合宽度"
        case .fitPage: "适合整页"
        case .scale(let v): "\(Int((v * 100).rounded()))%"
        }
    }

    var storageValue: String {
        switch self {
        case .fitWidth: "fit-width"
        case .fitPage: "fit-page"
        case .scale(let value): String(value)
        }
    }

    init(storageValue: String?) {
        switch storageValue {
        case "fit-page": self = .fitPage
        case let value?: self = Double(value).flatMap { (0.1...6).contains($0) ? .scale($0) : nil } ?? .fitWidth
        default: self = .fitWidth
        }
    }
}

/// 外观模式：跟随系统、始终浅色或始终深色。
nonisolated enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case auto, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

/// 简洁雅致的阅读主题色板。
nonisolated struct ReaderTheme: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isDark: Bool
    let background: String
    let text: String
    let secondary: String
    let accent: String
    let border: String

    static let light: [ReaderTheme] = [
        .init(id: "paper", name: "纯白", isDark: false, background: "#ffffff", text: "#1c1c1e",
              secondary: "#787880", accent: "#007aff", border: "#e2e2e6"),
        .init(id: "ivory", name: "暖米", isDark: false, background: "#faf6ee", text: "#2b2620",
              secondary: "#82786b", accent: "#b06b3b", border: "#e6dfd2"),
        .init(id: "sepia", name: "羊皮纸", isDark: false, background: "#f3e9d6", text: "#433527",
              secondary: "#8a7660", accent: "#9c562c", border: "#dccbb0"),
        .init(id: "sage", name: "淡青", isDark: false, background: "#eaf3ec", text: "#213328",
              secondary: "#62786a", accent: "#2f7a55", border: "#cde0d1"),
        .init(id: "mist", name: "晨雾", isDark: false, background: "#eef3f8", text: "#1e2936",
              secondary: "#677586", accent: "#3b6fa8", border: "#d1dbe6"),
        .init(id: "blush", name: "浅樱", isDark: false, background: "#fbf4f3", text: "#342426",
              secondary: "#8a7174", accent: "#b85d6e", border: "#ead9d7"),
    ]

    static let dark: [ReaderTheme] = [
        .init(id: "night", name: "柔墨", isDark: true, background: "#1e1f22", text: "#d4d3cc",
              secondary: "#8a8a8e", accent: "#5ca4ff", border: "#383a3f"),
        .init(id: "black", name: "深炭", isDark: true, background: "#121214", text: "#c6c6c8",
              secondary: "#7c7c80", accent: "#5ca4ff", border: "#2c2c30"),
        .init(id: "forest", name: "松烟", isDark: true, background: "#17201b", text: "#c8d4c7",
              secondary: "#7b8c7f", accent: "#7cc49a", border: "#2c3a31"),
        .init(id: "midnight", name: "静夜", isDark: true, background: "#161c26", text: "#c9d3df",
              secondary: "#7a8698", accent: "#6ea8ff", border: "#2c3546"),
    ]
}

/// 传给流式阅读页面的样式快照。
nonisolated struct ReadingStyle: Equatable, Sendable {
    var font: ReadingFont
    var fontSize: Double
    var lineHeight: Double
    var paraSpacing: Double
    var readingWidth: ReadingWidth
    var firstLineIndent: Bool
    var textJustify: Bool
    var paginated: Bool
    var theme: ReaderTheme
}

/// 跨窗口共享的阅读偏好，持久化在 UserDefaults 中。
@Observable
final class ReaderSettings {
    static let shared = ReaderSettings()

    static let minFontSize: Double = 13
    static let maxFontSize: Double = 26

    static let lineHeights: [ReadingOption<Double>] = [
        .init(label: "紧凑", value: 1.5),
        .init(label: "适中", value: 1.8),
        .init(label: "宽松", value: 2.1),
    ]
    static let paragraphSpacings: [ReadingOption<Double>] = [
        .init(label: "紧凑", value: 0.4),
        .init(label: "适中", value: 0.75),
        .init(label: "宽松", value: 1.2),
    ]

    private let defaults = UserDefaults.standard

    var font: ReadingFont { didSet { defaults.set(font.rawValue, forKey: "font") } }
    var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }
    var lineHeight: Double { didSet { defaults.set(lineHeight, forKey: "lineHeight") } }
    var paraSpacing: Double { didSet { defaults.set(paraSpacing, forKey: "paraSpacing") } }
    var readingWidth: ReadingWidth {
        didSet {
            defaults.set(readingWidth.rawValue, forKey: "readingWidth")
            defaults.set(readingWidth == .full, forKey: "fullWidth")
        }
    }
    var fullWidth: Bool {
        get { readingWidth == .full }
        set { readingWidth = newValue ? .full : .standard }
    }
    var firstLineIndent: Bool { didSet { defaults.set(firstLineIndent, forKey: "firstLineIndent") } }
    var textJustify: Bool { didSet { defaults.set(textJustify, forKey: "textJustify") } }
    /// 双页翻书 vs 滚动阅读
    var paginated: Bool { didSet { defaults.set(paginated, forKey: "paginated") } }
    var chapterScrollbar: Bool { didSet { defaults.set(chapterScrollbar, forKey: "chapterScrollbar") } }
    var pdfZoom: PDFZoom { didSet { defaults.set(pdfZoom.storageValue, forKey: "pdfZoom") } }
    var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance"); applyAppearance() }
    }
    var lightThemeId: String { didSet { defaults.set(lightThemeId, forKey: "lightTheme") } }
    var darkThemeId: String { didSet { defaults.set(darkThemeId, forKey: "darkTheme") } }

    /// 极简工具栏默认隐藏高阶极客入口，可在设置里按需开启。
    var showWebServerInToolbar: Bool { didSet { defaults.set(showWebServerInToolbar, forKey: "showWebServerInToolbar") } }
    var showZLibInToolbar: Bool { didSet { defaults.set(showZLibInToolbar, forKey: "showZLibInToolbar") } }

    private init() {
        defaults.register(defaults: [
            "font": ReadingFont.pingfang.rawValue,
            "fontSize": 17.0,
            "lineHeight": 1.8,
            "paraSpacing": 0.75,
            "readingWidth": ReadingWidth.standard.rawValue,
            "fullWidth": false,
            "firstLineIndent": false,
            "textJustify": true,
            "paginated": false,
            "chapterScrollbar": true,
            "pdfZoom": "fit-width",
            "appearance": AppearanceMode.auto.rawValue,
            "lightTheme": "ivory",
            "darkTheme": "night",
            "showWebServerInToolbar": false,
            "showZLibInToolbar": false,
        ])
        font = ReadingFont(rawValue: defaults.string(forKey: "font") ?? "") ?? .pingfang
        let storedSize = defaults.double(forKey: "fontSize")
        fontSize = min(Self.maxFontSize, max(Self.minFontSize, storedSize.rounded()))
        lineHeight = Self.nearest(Self.lineHeights, defaults.double(forKey: "lineHeight"))
        paraSpacing = Self.nearest(Self.paragraphSpacings, defaults.double(forKey: "paraSpacing"))
        if let rawWidth = defaults.string(forKey: "readingWidth"), let parsedWidth = ReadingWidth(rawValue: rawWidth) {
            readingWidth = parsedWidth
        } else {
            readingWidth = defaults.bool(forKey: "fullWidth") ? .full : .standard
        }
        firstLineIndent = defaults.bool(forKey: "firstLineIndent")
        textJustify = defaults.bool(forKey: "textJustify")
        paginated = defaults.bool(forKey: "paginated")
        chapterScrollbar = defaults.bool(forKey: "chapterScrollbar")
        pdfZoom = PDFZoom(storageValue: defaults.string(forKey: "pdfZoom"))
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .auto
        lightThemeId = defaults.string(forKey: "lightTheme") ?? "ivory"
        darkThemeId = defaults.string(forKey: "darkTheme") ?? "night"
        showWebServerInToolbar = defaults.bool(forKey: "showWebServerInToolbar")
        showZLibInToolbar = defaults.bool(forKey: "showZLibInToolbar")
    }

    func applyAppearance() {
        switch appearance {
        case .auto: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func theme(dark: Bool) -> ReaderTheme {
        let themes = dark ? ReaderTheme.dark : ReaderTheme.light
        let id = dark ? darkThemeId : lightThemeId
        return themes.first { $0.id == id } ?? themes[0]
    }

    var currentTheme: ReaderTheme {
        theme(dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }

    static func nearest(_ options: [ReadingOption<Double>], _ value: Double) -> Double {
        options.min { abs($0.value - value) < abs($1.value - value) }?.value ?? options[0].value
    }

    func style(theme: ReaderTheme) -> ReadingStyle {
        ReadingStyle(
            font: font,
            fontSize: fontSize,
            lineHeight: lineHeight,
            paraSpacing: paraSpacing,
            readingWidth: readingWidth,
            firstLineIndent: firstLineIndent,
            textJustify: textJustify,
            paginated: paginated,
            theme: theme
        )
    }

    /// 每次鼠标点选或快捷键微调字号 ±1 pt。
    func stepFontSize(_ direction: Int) {
        let next = fontSize + Double(direction)
        fontSize = min(Self.maxFontSize, max(Self.minFontSize, next))
    }

    /// PDF 鼠标缩放步进。
    func stepPDFZoom(_ direction: Int) {
        let scales: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5]
        let current: Double
        switch pdfZoom {
        case .scale(let v): current = v
        case .fitWidth, .fitPage: current = 1.0
        }
        let nearestIdx = scales.indices.min { abs(scales[$0] - current) < abs(scales[$1] - current) } ?? 1
        let nextIdx = max(0, min(scales.count - 1, nearestIdx + direction))
        pdfZoom = .scale(scales[nextIdx])
    }
}
