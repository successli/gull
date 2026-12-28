import AppKit
import Foundation
import Observation
import PDFKit

/// One table-of-contents row, flattened for the inspector list.
struct FlatTocItem: Identifiable, Hashable {
    let id: Int
    let title: String
    let level: Int
    let href: String
}

/// What the native chapter scrollbar draws: segment start offsets in document
/// units (pixels for reflowable books, page units for PDFs) plus the viewport.
struct ScrollMap: Equatable {
    struct Segment: Equatable {
        var top: Double
        var title: String
    }

    var segments: [Segment] = []
    var total: Double = 0
    var viewportTop: Double = 0
    var viewportHeight: Double = 0
}

struct FootnoteState: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var rect: CGRect
}

/// 滚动位置单独放在一个轻量可观察对象里：滚动时只有章节进度条跟随重绘，
/// `ReaderDetailView` 等读取 `ReaderModel` 的视图不受影响。
@Observable
final class ScrollMapState {
    var map = ScrollMap()
}

/// 书内跳转历史栈（目录、书内搜索、链接、进度条跳转后可一键返回／前进）。
nonisolated struct NavigationHistory: Equatable, Sendable {
    private static let limit = 50
    private var back: [ReadingPosition] = []
    private var forward: [ReadingPosition] = []

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func recordJump(from position: ReadingPosition) {
        back.append(position)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
    }

    mutating func goBack(from current: ReadingPosition) -> ReadingPosition? {
        guard let target = back.popLast() else { return nil }
        forward.append(current)
        if forward.count > Self.limit { forward.removeFirst(forward.count - Self.limit) }
        return target
    }

    mutating func goForward(from current: ReadingPosition) -> ReadingPosition? {
        guard let target = forward.popLast() else { return nil }
        back.append(current)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        return target
    }

    mutating func clear() {
        back.removeAll()
        forward.removeAll()
    }
}

enum InspectorMode: String, CaseIterable, Identifiable {
    case toc, search
    var id: String { rawValue }

    var title: String {
        switch self {
        case .toc: "目录"
        case .search: "书内搜索"
        }
    }

    var symbol: String {
        switch self {
        case .toc: "list.bullet"
        case .search: "magnifyingglass"
        }
    }
}

/// The reader state of one window: which book is open, its outline, search,
/// highlights, and the scroll map. The library window and standalone book
/// windows each own one.
@Observable
final class ReaderModel {
    enum Phase: Equatable {
        case empty
        case loading
        case reflowable
        case pdf
        case failed(String)
    }

    let isStandalone: Bool

    private(set) var filePath: String?
    private(set) var title = ""
    private(set) var phase: Phase = .empty
    private(set) var toc: [FlatTocItem] = []
    private(set) var activeTocIndex: Int?
    /// 是否有可供章节进度条绘制的段落；只在有无变化时更新。
    private(set) var hasScrollSegments = false
    private(set) var highlightKey = ""
    private(set) var searchResults: [SearchIndex.Result] = []
    private(set) var activeSearchIndex: Int?
    private(set) var isIndexing = false
    private(set) var progressPercent: Int = 0
    private(set) var pdfPageSummary: String?
    private(set) var history = NavigationHistory()
    private(set) var showsNavigationHint = false

    /// The toolbar popover showing contents, highlights, or search, if any.
    var openPanel: InspectorMode?
    var searchQuery = "" { didSet { if oldValue != searchQuery { scheduleSearch() } } }
    var footnote: FootnoteState?
    var searchFocusRequest = 0

    var isPDF: Bool { phase == .pdf }
    var hasBook: Bool { phase == .reflowable || phase == .pdf }
    var readyForReading: Bool { isPDF || (phase == .reflowable && rendered) }
    var canGoBack: Bool { hasBook && history.canGoBack }
    var canGoForward: Bool { hasBook && history.canGoForward }

    @ObservationIgnored let scrollState = ScrollMapState()
    var scrollMap: ScrollMap { scrollState.map }

    var highlights: [Highlight] {
        HighlightStore.shared.highlights(for: highlightKey).sorted { $0.createdAt > $1.createdAt }
    }

    var currentTocTitle: String? { activeTocIndex.flatMap { toc[safe: $0]?.title } }

    @ObservationIgnored private(set) lazy var web = WebReaderController(model: self)
    @ObservationIgnored private(set) lazy var pdf = PDFReaderController(model: self)
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var chapterHrefs: [String: String] = [:]
    @ObservationIgnored private var searchIndex: SearchIndex?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var tocTargets: [(index: Int, top: Double)] = []
    @ObservationIgnored private var rendered = false
    @ObservationIgnored private var currentPosition: ReadingPosition?
    @ObservationIgnored private var lastJumpWasSearch = false
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored var onReadingChange: (() -> Void)?

    init(standalone: Bool) {
        isStandalone = standalone
    }

    // MARK: Opening

    func open(_ path: String?) {
        guard path != filePath else { return }
        close()
        filePath = path
        guard let path else { phase = .empty; title = ""; return }

        let url = URL(fileURLWithPath: path)
        title = LibraryStore.shared.book(at: path)?.title ?? url.deletingPathExtension().lastPathComponent
        phase = .loading
        let isPDF = BookFormat(url: url) == .pdf

        loadTask = Task { [weak self] in
            if isPDF { await self?.openPDF(url) } else { await self?.openReflowable(url) }
        }
    }

    /// Releases the open book (its registry entry, PDF document, and index).
    func close() {
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        if let token { BookRegistry.shared.unregister(token) }
        token = nil
        rendered = false
        chapterHrefs = [:]
        toc = []
        tocTargets = []
        activeTocIndex = nil
        scrollState.map = ScrollMap()
        hasScrollSegments = false
        searchIndex = nil
        searchResults = []
        activeSearchIndex = nil
        progressPercent = 0
        pdfPageSummary = nil
        footnote = nil
        highlightKey = ""
        currentPosition = nil
        lastJumpWasSearch = false
        history.clear()
        hideNavigationHint()
        onReadingChange?()
        pdf.unload()
        PositionStore.shared.flush()
    }

    private func openReflowable(_ url: URL) async {
        let token = UUID().uuidString
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(ReflowableBook, Data), Error> in
            Result {
                try BookLimits.validate(url)
                let format = BookFormat(url: url)
                let book = format == .epub
                    ? try EPUBParser.parse(url: url, token: token)
                    : try MOBIParser.parse(url: url, token: token)
                let payload = try JSONSerialization.data(withJSONObject: [
                    "chapters": book.chapters.map {
                        [
                            "id": $0.id, "href": $0.href, "html": $0.html,
                            "styleScope": $0.styleScope, "bodyClasses": $0.bodyClasses,
                        ]
                    },
                    "css": book.css,
                    "language": book.language,
                    "tocHrefs": Self.flatten(book.toc).map(\.href),
                ])
                return (book, payload)
            }
        }.value
        guard !Task.isCancelled, url.path == filePath else { return }

        switch result {
        case .failure(let error):
            phase = .failed(error.localizedDescription)
        case .success(let (book, payload)):
            BookRegistry.shared.register(token: token, content: payload, resources: book.resources)
            self.token = token
            chapterHrefs = Dictionary(book.chapters.map { ($0.id, $0.href) }, uniquingKeysWith: { a, _ in a })
            toc = Self.flatten(book.toc)
            didLoad(title: book.title, identifier: book.identifier, path: url.path)
            phase = .reflowable
            web.load(token: token, position: PositionStore.shared.position(for: url.path), highlights: highlights,
                     searchTerms: SearchIndex.terms(for: searchQuery))
            buildSearchIndex {
                SearchIndex(chapters: book.chapters.map { ($0.id, $0.href, $0.text, nil) }, toc: book.toc)
            }
        }
    }

    private func openPDF(_ url: URL) async {
        do {
            try BookLimits.validate(url)
        } catch {
            phase = .failed(error.localizedDescription); return
        }
        guard let document = PDFDocument(url: url) else {
            phase = .failed("无法打开此 PDF 文件。"); return
        }
        if document.isLocked {
            phase = .failed("此 PDF 受密码保护，暂不支持打开。"); return
        }
        guard url.path == filePath else { return }
        let metadataTitle = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let outline = PDFReaderController.outline(of: document)
        toc = Self.flatten(outline)
        let identifier = "pdf:" + url.lastPathComponent
        didLoad(title: Self.looksIntentional(metadataTitle) ? metadataTitle! : title, identifier: identifier, path: url.path)
        phase = .pdf
        pdf.load(document: document, position: PositionStore.shared.position(for: url.path))
        onReadingChange?()

        // Page text for the search index is extracted off the main thread.
        let pageCount = document.pageCount
        let documentURL = url
        buildSearchIndex {
            guard let copy = PDFDocument(url: documentURL) else { return SearchIndex(chapters: [], toc: []) }
            let pages = (0..<pageCount).map { index in
                (id: "page-\(index)", href: "page-\(index)", text: copy.page(at: index)?.string ?? "",
                 title: Optional("第 \(index + 1) 页"))
            }
            return SearchIndex(chapters: pages, toc: outline)
        }
    }

    /// PDF titles are often junk like "Microsoft Word - draft3.doc".
    private static func looksIntentional(_ title: String?) -> Bool {
        guard let title, title.count > 2 else { return false }
        let lower = title.lowercased()
        return !lower.hasPrefix("microsoft word") && !lower.hasSuffix(".doc") && !lower.hasSuffix(".docx")
            && !lower.hasSuffix(".pdf") && lower != "untitled"
    }

    private func didLoad(title: String, identifier: String, path: String) {
        // The window shows the book's own title; the sidebar keeps the file name.
        if !title.isEmpty { self.title = title }
        let key = HighlightStore.key(filePath: path, identifier: identifier.hasPrefix("pdf:") ? nil : identifier)
        HighlightStore.shared.migrate(from: path, to: key)
        highlightKey = key
    }

    private func buildSearchIndex(_ build: @Sendable @escaping () -> SearchIndex) {
        isIndexing = true
        let path = filePath
        Task { [weak self] in
            let index = await Task.detached(priority: .utility) { build() }.value
            guard let self, self.filePath == path else { return }
            self.searchIndex = index
            self.isIndexing = false
            self.runSearch()
        }
    }

    nonisolated static func flatten(_ items: [TocItem]) -> [FlatTocItem] {
        var output: [FlatTocItem] = []
        func walk(_ items: [TocItem], level: Int) {
            for item in items {
                output.append(FlatTocItem(id: output.count, title: item.title, level: min(level, 3), href: item.href))
                walk(item.children, level: level + 1)
            }
        }
        walk(items, level: 1)
        return output
    }

    // MARK: Navigation

    func goToToc(_ item: FlatTocItem) {
        recordJump()
        switch phase {
        case .reflowable: web.scrollToHref(item.href)
        case .pdf: pdf.go(toHref: item.href)
        default: return
        }
        activeTocIndex = item.id
    }

    /// 拖动或点击章节进度条前记录原位置，支持一键返回。
    func scrollbarJumpBegan() {
        recordJump()
    }

    func turnPage(_ delta: Int) {
        switch phase {
        case .reflowable: web.turnPage(delta)
        case .pdf: pdf.turnPage(delta)
        default: break
        }
    }

    var hasPreviousChapter: Bool {
        guard !toc.isEmpty else { return false }
        let current = activeTocIndex ?? 0
        return current > 0
    }

    var hasNextChapter: Bool {
        guard !toc.isEmpty else { return false }
        let current = activeTocIndex ?? -1
        return current + 1 < toc.count
    }

    func goToPreviousChapter() {
        guard !toc.isEmpty else { return }
        let current = activeTocIndex ?? 0
        let target = max(0, current - 1)
        goToToc(toc[target])
    }

    func goToNextChapter() {
        guard !toc.isEmpty else { return }
        let current = activeTocIndex ?? -1
        let target = min(toc.count - 1, current + 1)
        goToToc(toc[target])
    }

    func scrollTo(offset: Double) {
        switch phase {
        case .reflowable: web.scrollTo(offset: offset)
        case .pdf: pdf.scrollTo(unit: offset)
        default: break
        }
    }

    // MARK: Web reader events

    func readerRendered(token: String? = nil) {
        if let token, !token.isEmpty, self.token != token { return }
        guard !rendered else { return }
        rendered = true
        onReadingChange?()
    }

    // MARK: 跳转历史（返回 / 前进）

    private func recordJump(search: Bool = false, from position: ReadingPosition? = nil) {
        defer { lastJumpWasSearch = search }
        if search && lastJumpWasSearch { return }
        guard let position = position ?? currentPosition else { return }
        history.recordJump(from: position)
        flashNavigationHint()
    }

    func readerJumped(from position: ReadingPosition) {
        recordJump(from: position)
    }

    func goBack() {
        guard let current = currentPosition, let target = history.goBack(from: current) else { return }
        lastJumpWasSearch = false
        go(to: target)
        flashNavigationHint()
    }

    func goForward() {
        guard let current = currentPosition, let target = history.goForward(from: current) else { return }
        lastJumpWasSearch = false
        go(to: target)
        flashNavigationHint()
    }

    private func go(to position: ReadingPosition) {
        switch phase {
        case .reflowable: web.go(to: position)
        case .pdf: pdf.go(to: position)
        default: break
        }
    }

    func flashNavigationHint() {
        guard history.canGoBack || history.canGoForward else {
            hideNavigationHint()
            return
        }
        showsNavigationHint = true
        scheduleHintHide()
    }

    func navigationHintHovered(_ hovering: Bool) {
        if hovering {
            hintTask?.cancel()
        } else if showsNavigationHint {
            scheduleHintHide()
        }
    }

    func hideNavigationHint() {
        hintTask?.cancel()
        if showsNavigationHint { showsNavigationHint = false }
    }

    private func scheduleHintHide() {
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.showsNavigationHint = false
        }
    }

    func readerLayout(height: Double, viewport: Double, targets: [(index: Int, top: Double)], chapters: [(id: String, top: Double)]) {
        tocTargets = targets
        var segments: [ScrollMap.Segment]
        if !targets.isEmpty {
            segments = targets.sorted { $0.top < $1.top }.map { .init(top: $0.top, title: toc[safe: $0.index]?.title ?? "") }
        } else {
            let titles = Dictionary(toc.map { (BookPath.splitFragment($0.href).path, $0.title) }, uniquingKeysWith: { a, _ in a })
            segments = chapters.map { .init(top: $0.top, title: chapterHrefs[$0.id].flatMap { titles[$0] } ?? "") }
        }
        scrollState.map.segments = segments
        scrollState.map.total = height
        scrollState.map.viewportHeight = viewport
        if hasScrollSegments != !segments.isEmpty { hasScrollSegments = !segments.isEmpty }
        updateActiveToc()
    }

    func readerScrolled(top: Double, height: Double, viewport: Double, position: ReadingPosition) {
        // 只有变化超过半像素才写回滚动图，避免同一位置反复重绘章节进度条。
        var map = scrollState.map
        if abs(map.viewportTop - top) > 0.5 || abs(map.total - height) > 0.5 || abs(map.viewportHeight - viewport) > 0.5 {
            map.viewportTop = top
            map.total = height
            map.viewportHeight = viewport
            scrollState.map = map
        }
        let newPercent = Int((min(1, max(0, position.progress)) * 100).rounded())
        if newPercent != progressPercent { progressPercent = newPercent }
        currentPosition = position
        updateActiveToc()
        if rendered, let filePath { PositionStore.shared.setPosition(position, for: filePath) }
    }

    /// The active entry is the last one (in TOC order) whose target has scrolled past the top,
    /// or, in pages, the last one on the spread showing.
    private func updateActiveToc() {
        guard let first = tocTargets.first else { return }
        let threshold = ReaderSettings.shared.paginated && phase == .reflowable
            ? scrollMap.viewportTop + scrollMap.viewportHeight - 1
            : scrollMap.viewportTop + 60
        var active = first.index
        for target in tocTargets where target.top <= threshold { active = target.index }
        if active != activeTocIndex { activeTocIndex = active }
    }

    // MARK: PDF reader events

    func pdfScrolled(map: ScrollMap, activeToc: Int?, position: ReadingPosition? = nil) {
        if map != scrollState.map {
            scrollState.map = map
            let hasSegments = !map.segments.isEmpty
            if hasScrollSegments != hasSegments { hasScrollSegments = hasSegments }
        }
        if activeToc != activeTocIndex { activeTocIndex = activeToc }
        let maxTop = max(0.0001, map.total - map.viewportHeight)
        let newPercent = Int((min(1, max(0, map.viewportTop / maxTop)) * 100).rounded())
        if newPercent != progressPercent { progressPercent = newPercent }
        let summary = pdf.currentPageSummary
        if summary != pdfPageSummary { pdfPageSummary = summary }
        if let position { currentPosition = position }
    }

    // MARK: Search

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.runSearch()
        }
    }

    private func runSearch() {
        let terms = SearchIndex.terms(for: searchQuery)
        searchResults = searchIndex?.matches(for: searchQuery) ?? []
        activeSearchIndex = nil
        switch phase {
        case .reflowable: web.setSearchTerms(terms)
        case .pdf: pdf.setSearchTerms(terms)
        default: break
        }
    }

    var searchStatus: String? {
        guard hasBook else { return "打开一本书后即可搜索内容。" }
        let normalized = SearchIndex.normalize(searchQuery)
        if normalized.isEmpty { return "输入关键词搜索当前书籍内容。" }
        if normalized.count < SearchIndex.minQueryLength { return "请至少输入 \(SearchIndex.minQueryLength) 个字符。" }
        if isIndexing { return "正在建立索引…" }
        if searchResults.isEmpty { return "未找到与“\(normalized)”相关的内容。" }
        return nil
    }

    func openSearchResult(_ result: SearchIndex.Result) {
        recordJump(search: true)
        if let idx = searchResults.firstIndex(where: { $0.id == result.id }) {
            activeSearchIndex = idx
        }
        switch phase {
        case .reflowable: web.jumpToSearchResult(result)
        case .pdf: pdf.jumpToSearchResult(result)
        default: return
        }
        if let index = toc.firstIndex(where: { $0.href == result.href }) { activeTocIndex = index }
    }

    func openNextSearchResult() {
        guard !searchResults.isEmpty else { return }
        let next = activeSearchIndex.map { ($0 + 1) % searchResults.count } ?? 0
        openSearchResult(searchResults[next])
    }

    func openPreviousSearchResult() {
        guard !searchResults.isEmpty else { return }
        let prev = activeSearchIndex.map { ($0 - 1 + searchResults.count) % searchResults.count } ?? (searchResults.count - 1)
        openSearchResult(searchResults[prev])
    }

    func focusSearch() {
        openPanel = .search
        searchFocusRequest += 1
    }

    /// Opens search with `text` (whitespace collapsed) as the query.
    func searchInBook(_ text: String) {
        let query = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !query.isEmpty else { return }
        searchQuery = query
        focusSearch()
    }

    func lookUpSelection() {
        switch phase {
        case .reflowable: web.lookUpSelection()
        case .pdf: pdf.lookUpSelection()
        default: break
        }
    }

    // MARK: Highlights

    func highlightSelection() {
        switch phase {
        case .reflowable: web.highlightSelection()
        case .pdf: pdf.highlightSelection()
        default: break
        }
    }

    func addHighlight(_ highlight: Highlight, replacing removed: [String]) {
        guard !highlightKey.isEmpty else { return }
        HighlightStore.shared.add(highlight, replacing: removed, key: highlightKey)
    }

    func repairHighlights(_ repaired: [Highlight]) {
        guard !highlightKey.isEmpty else { return }
        HighlightStore.shared.update(repaired, key: highlightKey)
    }

    func removeHighlight(_ id: String) {
        guard !highlightKey.isEmpty else { return }
        HighlightStore.shared.remove(id, key: highlightKey)
        switch phase {
        case .reflowable: web.removeHighlight(id)
        case .pdf: pdf.removeHighlight(id)
        default: break
        }
    }

    func openHighlight(_ highlight: Highlight) {
        switch phase {
        case .reflowable: web.jumpToHighlight(highlight)
        case .pdf: pdf.jumpToHighlight(highlight)
        default: break
        }
    }

    // MARK: Style

    func applySettings(_ settings: ReaderSettings, theme: ReaderTheme) {
        web.apply(style: settings.style(theme: theme), hideScrollbar: settings.chapterScrollbar)
        pdf.apply(zoom: settings.pdfZoom)
        pdf.apply(background: theme.background)
        pdf.setScrollerHidden(settings.chapterScrollbar)
    }
}
