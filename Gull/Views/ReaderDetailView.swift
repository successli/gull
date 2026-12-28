import AppKit
import PDFKit
import SwiftUI
import WebKit

/// 纯净阅读区域：正文画布 ＋ 右侧章节进度条 ＋ 全鼠标悬浮翻页与底部轻控条 ＋ 脚注弹窗。
struct ReaderDetailView: View {
    @Bindable var model: ReaderModel
    var windowState: WindowState? = nil
    @Bindable private var settings = ReaderSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var toolbarHeight: CGFloat = 0
    @State private var hoverLeftEdge = false
    @State private var hoverRightEdge = false
    @State private var hoverBottomBar = false

    private struct SettingsKey: Equatable {
        var style: ReadingStyle
        var chapterScrollbar: Bool
        var zoom: PDFZoom
    }

    private var theme: ReaderTheme { settings.theme(dark: colorScheme == .dark) }

    private var settingsKey: SettingsKey {
        SettingsKey(style: settings.style(theme: theme), chapterScrollbar: settings.chapterScrollbar, zoom: settings.pdfZoom)
    }

    private var showsScrollbar: Bool {
        settings.chapterScrollbar && model.hasBook && model.hasScrollSegments
    }

    private var showsEdgePageButtons: Bool {
        model.hasBook && (settings.paginated || model.isPDF)
    }

    private static let scrollbarWidth: CGFloat = 18

    var body: some View {
        surface
            .adaptiveTopSafeAreaInset { toolbarHeight = $0 }
            .overlay { FootnoteOverlay(model: model) }
            // 全鼠标左右翻页热区：鼠标移近左右边缘时浮现轻巧翻页圆钮
            .overlay(alignment: .leading) {
                if showsEdgePageButtons {
                    EdgePageButton(direction: -1, hovered: $hoverLeftEdge) {
                        model.turnPage(-1)
                    }
                }
            }
            .overlay(alignment: .trailing) {
                HStack(spacing: 0) {
                    if showsEdgePageButtons {
                        EdgePageButton(direction: 1, hovered: $hoverRightEdge) {
                            model.turnPage(1)
                        }
                    }
                    if showsScrollbar {
                        ChapterScrollbarContainer(
                            scrollState: model.scrollState,
                            onJumpBegan: { model.scrollbarJumpBegan() },
                            onJump: { model.scrollTo(offset: $0) }
                        )
                            .padding(.vertical, 12)
                            .padding(.trailing, 8)
                    }
                }
            }
            // 跳转后浮现的「返回 / 前进」轻胶囊，位于底部控制条上方且不遮挡
            .overlay(alignment: .bottom) {
                if model.hasBook, model.showsNavigationHint {
                    NavigationHint(model: model)
                        .padding(.bottom, hoverBottomBar ? 62 : 34)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .onHover { model.navigationHintHovered($0) }
                }
            }
            .animation(.easeOut(duration: 0.18), value: model.showsNavigationHint)
            // 底部柔和鼠标控制条：靠近底部浮现，移开自动淡出，全程鼠标点击即可切章/切模式/收侧栏
            .overlay(alignment: .bottom) {
                if model.hasBook {
                    ReaderBottomMouseBar(
                        model: model,
                        windowState: windowState,
                        hovered: $hoverBottomBar
                    )
                }
            }
            .background(Color(hex: theme.background))
            .onChange(of: settingsKey, initial: true) { model.applySettings(settings, theme: theme) }
    }

    @ViewBuilder private var surface: some View {
        switch model.phase {
        case .empty:
            Placeholder {
                Message(title: "尚未打开书籍", systemImage: "book.closed",
                        description: model.isStandalone
                            ? "该书籍文件已不存在或已被移动。"
                            : "点击左侧或书架中的任意书籍即可开始阅读。")
            }
        case .loading:
            Placeholder {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                    Text("正在打开书籍…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        case .reflowable:
            HostedNSView(view: model.web.webView)
                .ignoresSafeArea(.container, edges: .top)
                .onChange(of: toolbarHeight, initial: true) { _, top in model.web.setTopInset(top) }
        case .pdf:
            HostedNSView(view: model.pdf.pdfView)
                .ignoresSafeArea(.container, edges: .top)
                .onChange(of: coveredInsets, initial: true) { _, insets in
                    model.pdf.setInsets(top: insets.top, trailing: insets.trailing)
                }
        case .failed(let message):
            Placeholder {
                Message(title: "无法打开此书籍", systemImage: "exclamationmark.triangle", description: message)
            }
        }
    }

    private var coveredInsets: EdgeInsets {
        EdgeInsets(top: toolbarHeight, leading: 0, bottom: 0,
                   trailing: settings.chapterScrollbar ? Self.scrollbarWidth : 0)
    }
}

/// 翻页 / PDF 模式下，鼠标移近阅读区左右两侧中部时显现柔和翻页按钮；
/// 仅占中部 180pt 高度且点击透明区直接翻页，避免遮挡上下边缘文字与滚轮交互。
private struct EdgePageButton: View {
    let direction: Int
    @Binding var hovered: Bool
    let action: () -> Void

    var body: some View {
        ZStack(alignment: direction < 0 ? .leading : .trailing) {
            Color.clear
                .frame(width: 52, height: 180)
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
            Button(action: action) {
                Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .adaptiveGlassCircle(interactive: true)
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
            }
            .buttonStyle(.plain)
            .padding(direction < 0 ? .leading : .trailing, 10)
            .opacity(hovered ? 1 : 0)
            .scaleEffect(hovered ? 1 : 0.9)
            .animation(.easeOut(duration: 0.16), value: hovered)
            .help(direction < 0 ? "上一页" : "下一页")
        }
        .onHover { hovered = $0 }
    }
}

/// 底部轻巧鼠标控制条：移近底部显示，移开淡出为极细进度提示，不打扰沉浸阅读。
private struct ReaderBottomMouseBar: View {
    @Bindable var model: ReaderModel
    var windowState: WindowState?
    @Bindable private var settings = ReaderSettings.shared
    @Binding var hovered: Bool

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if hovered {
                HStack(spacing: 10) {
                    if model.isPDF {
                        barButton("chevron.left", help: "上一页") { model.turnPage(-1) }
                        Text(model.pdfPageSummary ?? "\(model.progressPercent)%")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 72)
                        barButton("chevron.right", help: "下一页") { model.turnPage(1) }

                        Divider().frame(height: 14)

                        barButton("minus.magnifyingglass", help: "缩小") { settings.stepPDFZoom(-1) }
                        barButton("arrow.left.and.right.square", help: "适合宽度") { settings.pdfZoom = .fitWidth }
                        barButton("plus.magnifyingglass", help: "放大") { settings.stepPDFZoom(1) }
                    } else {
                        barButton("chevron.left", help: "上一章", disabled: !model.hasPreviousChapter) {
                            model.goToPreviousChapter()
                        }

                        Button {
                            model.openPanel = model.openPanel == .toc ? nil : .toc
                        } label: {
                            HStack(spacing: 6) {
                                Text(model.currentTocTitle ?? model.title)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("· \(model.progressPercent)%")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: 260)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("点击打开目录")

                        barButton("chevron.right", help: "下一章", disabled: !model.hasNextChapter) {
                            model.goToNextChapter()
                        }

                        Divider().frame(height: 14)

                        barButton(
                            settings.paginated ? "book.pages" : "scroll",
                            help: settings.paginated ? "当前为双页翻书，点击切换上下滚动" : "当前为上下滚动，点击切换双页翻书"
                        ) {
                            settings.paginated.toggle()
                        }
                    }

                    if let windowState {
                        barButton(
                            windowState.columnVisibility == .detailOnly ? "sidebar.left" : "arrow.up.left.and.arrow.down.right",
                            help: windowState.columnVisibility == .detailOnly ? "显示书库栏" : "收起书库栏专注阅读"
                        ) {
                            windowState.toggleSidebar()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .adaptiveGlassCapsule(interactive: true)
                .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                // 非悬停态只显示极淡的一行章节与百分比，零打扰
                HStack(spacing: 6) {
                    if let chapter = model.currentTocTitle, !chapter.isEmpty {
                        Text(chapter)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 220)
                        Text("·")
                    }
                    Text(model.isPDF ? (model.pdfPageSummary ?? "\(model.progressPercent)%") : "\(model.progressPercent)%")
                        .monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary.opacity(0.65))
                .padding(.bottom, 8)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: hovered ? 56 : 28)
        .contentShape(Rectangle())
        .onHover { isHover in
            withAnimation(.easeOut(duration: 0.18)) {
                hovered = isHover
            }
        }
    }

    private func barButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 0.9)
        .help(help)
    }
}

private struct Placeholder<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content.frame(width: proxy.size.width, height: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .adaptiveScrollEdgeHiddenTop()
        }
    }
}

private struct Message: View {
    let title: String
    let systemImage: String
    let description: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .padding(.bottom, 8)
            Text(title).font(.title3.bold())
            Text(description)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
    }
}

/// Hosts an AppKit view the reader controllers own and keep across renders.
struct HostedNSView: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - 脚注弹窗

private struct FootnoteOverlay: View {
    @Bindable var model: ReaderModel

    var body: some View {
        GeometryReader { _ in
            if let footnote = model.footnote {
                Color.clear
                    .frame(width: max(footnote.rect.width, 1), height: max(footnote.rect.height, 1))
                    .popover(isPresented: Binding(
                        get: { model.footnote?.id == footnote.id },
                        set: { if !$0 { model.footnote = nil } }
                    ), arrowEdge: .top) {
                        ScrollView {
                            Text(footnote.text)
                                .font(.system(size: 13))
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                        }
                        .frame(width: 360)
                        .frame(maxHeight: 320)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .position(x: footnote.rect.midX, y: footnote.rect.midY)
            }
        }
        .allowsHitTesting(model.footnote != nil)
    }
}

// MARK: - 跳转历史返回 / 前进胶囊

/// 目录、搜索、文内链接或进度条跳转后短暂浮现的胶囊，全鼠标一键返回刚才的位置（⌘[ / ⌘]）。
private struct NavigationHint: View {
    @Bindable var model: ReaderModel

    var body: some View {
        HStack(spacing: 2) {
            Button { model.goBack() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.backward")
                    Text("返回刚才位置")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Capsule())
            }
            .disabled(!model.canGoBack)
            .opacity(model.canGoBack ? 1 : 0.35)
            .help("返回刚才阅读位置（⌘[）")

            Divider().frame(height: 14)

            Button { model.goForward() } label: {
                HStack(spacing: 4) {
                    Text("前进")
                    Image(systemName: "chevron.forward")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Capsule())
            }
            .disabled(!model.canGoForward)
            .opacity(model.canGoForward ? 1 : 0.35)
            .help("前进到跳转后位置（⌘]）")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 4)
        .adaptiveGlassCapsule(interactive: true)
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}

// MARK: - 右侧章节进度条

/// 章节进度条的隔离层：只有它读取滚动图，滚动时就只有这一小块重绘，
/// 外层的 `ReaderDetailView` 与阅读区不跟着刷新。
private struct ChapterScrollbarContainer: View {
    let scrollState: ScrollMapState
    let onJumpBegan: () -> Void
    let onJump: (Double) -> Void

    var body: some View {
        ChapterScrollbar(map: scrollState.map, onJumpBegan: onJumpBegan, onJump: onJump)
    }
}

struct ChapterScrollbar: View {
    let map: ScrollMap
    var onJumpBegan: () -> Void = {}
    let onJump: (Double) -> Void

    @State private var hover: (title: String, y: CGFloat)?
    @State private var isDragging = false

    private struct Bar {
        var y: CGFloat
        var height: CGFloat
        var fill: CGFloat
        var top: Double
        var span: Double
        var title: String
    }

    private static let minSegment: CGFloat = 2

    private func layout(height: CGFloat) -> [Bar] {
        let count = map.segments.count
        guard count > 0, map.total > 0 else { return [] }
        var gap: CGFloat = 3
        if CGFloat(count) * 6 + CGFloat(count) * gap > height { gap = 1 }
        if CGFloat(count) * 3 + CGFloat(count) * gap > height { gap = 0 }
        let available = max(1, height - CGFloat(count - 1) * gap)

        let spans: [Double] = map.segments.indices.map { index in
            let end = index + 1 < count ? map.segments[index + 1].top : map.total
            return max(1e-6, end - map.segments[index].top)
        }
        let total = spans.reduce(0, +)
        var heights = spans.map { CGFloat($0 / total) * available }
        var deficit: CGFloat = 0
        var flexible: CGFloat = 0
        for index in heights.indices {
            if heights[index] < Self.minSegment {
                deficit += Self.minSegment - heights[index]
                heights[index] = Self.minSegment
            } else {
                flexible += heights[index]
            }
        }
        if deficit > 0, flexible > 0 {
            let scale = max(0, (flexible - deficit) / flexible)
            for index in heights.indices where heights[index] > Self.minSegment { heights[index] *= scale }
        }

        let viewportEnd = map.viewportTop + map.viewportHeight
        var y: CGFloat = 0
        return map.segments.indices.map { index in
            let segment = map.segments[index]
            let span = spans[index]
            var ratio = 0.0
            if viewportEnd >= segment.top + span { ratio = 1 } else if viewportEnd > segment.top { ratio = (viewportEnd - segment.top) / span }
            let bar = Bar(y: y, height: heights[index], fill: CGFloat(max(0, min(1, ratio))) * heights[index],
                          top: segment.top, span: span, title: segment.title)
            y += heights[index] + gap
            return bar
        }
    }

    private func bar(at y: CGFloat, in bars: [Bar]) -> Bar? {
        bars.first { y >= $0.y && y < $0.y + $0.height + 3 } ?? (y < 0 ? bars.first : bars.last)
    }

    var body: some View {
        GeometryReader { proxy in
            let bars = layout(height: proxy.size.height)
            Canvas { context, size in
                let track = Color.primary.opacity(0.13)
                for bar in bars {
                    let rect = CGRect(x: 0, y: bar.y, width: size.width, height: bar.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: min(2, bar.height / 2)), with: .color(track))
                    if bar.fill > 0 {
                        let fill = CGRect(x: 0, y: bar.y, width: size.width, height: bar.fill)
                        context.fill(Path(roundedRect: fill, cornerRadius: min(2, bar.height / 2)), with: .color(.accentColor))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                if !isDragging {
                    isDragging = true
                    onJumpBegan()
                }
                guard let target = bar(at: value.location.y, in: bars) else { return }
                let within = max(0, min(1, Double((value.location.y - target.y) / max(target.height, 1))))
                onJump(target.top + target.span * within)
            }.onEnded { _ in
                isDragging = false
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    if let target = bar(at: location.y, in: bars), !target.title.isEmpty {
                        hover = (target.title, location.y)
                    } else {
                        hover = nil
                    }
                case .ended:
                    hover = nil
                }
            }
            .overlay(alignment: .topTrailing) {
                if let hover {
                    Text(hover.title)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .adaptiveGlassRect(cornerRadius: 6)
                        .fixedSize()
                        .offset(x: -16, y: hover.y - 12)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: 8)
        .accessibilityElement()
        .accessibilityLabel("章节进度条")
        .accessibilityValue(Text("\(Int(min(1, (map.viewportTop + map.viewportHeight) / max(map.total, 1)) * 100))%"))
    }
}
