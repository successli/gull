import Foundation
import Observation

/// A persistent text highlight. Offsets are character offsets into the
/// chapter's text (DOM `textContent` for reflowable books, `PDFPage.string`
/// for PDF pages), with quote context so it can be relocated if they drift.
nonisolated struct Highlight: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var chapterId: String
    var start: Int
    var end: Int
    var text: String
    var prefix: String?
    var suffix: String?
    var createdAt: Double
}

/// Highlights for every book, keyed by publication identifier when the book
/// has one (so they survive a renamed file), else by file path.
@Observable
final class HighlightStore {
    static let shared = HighlightStore()

    private(set) var byBook: [String: [Highlight]] = [:]
    @ObservationIgnored private(set) var revision: UInt64 = 0
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private lazy var saver = DebouncedSaver { [weak self] in
        guard let self, persists else { return }
        Storage.save(byBook, to: "highlights.json")
    }

    private init() {
        self.persists = true
        byBook = Storage.load([String: [Highlight]].self, from: "highlights.json") ?? [:]
    }

    /// 供单测构建纯内存实例，不读写磁盘 `highlights.json`。
    init(ephemeralByBook: [String: [Highlight]] = [:]) {
        self.persists = false
        self.byBook = ephemeralByBook
    }

    private func scheduleSave() {
        revision &+= 1
        if persists { saver.schedule() }
    }

    nonisolated static func key(filePath: String, identifier: String?) -> String {
        let trimmed = identifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? filePath : "publication:\(trimmed)"
    }

    func highlights(for key: String) -> [Highlight] { byBook[key] ?? [] }

    /// Moves highlights saved under the file path to the publication key.
    func migrate(from filePath: String, to key: String) {
        guard key != filePath, let legacy = byBook[filePath] else { return }
        var existing = byBook[key] ?? []
        let known = Set(existing.map(\.id))
        existing += legacy.filter { !known.contains($0.id) }
        byBook[key] = existing
        byBook[filePath] = nil
        scheduleSave()
    }

    func add(_ highlight: Highlight, replacing removedIds: [String] = [], key: String) {
        var list = (byBook[key] ?? []).filter { !removedIds.contains($0.id) }
        list.append(highlight)
        byBook[key] = list
        scheduleSave()
    }

    func remove(_ id: String, key: String) {
        byBook[key]?.removeAll { $0.id == id }
        scheduleSave()
    }

    /// Applies offsets the reader relocated using the quote context.
    func update(_ repaired: [Highlight], key: String) {
        guard var list = byBook[key] else { return }
        let byId = Dictionary(repaired.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for index in list.indices {
            if let fixed = byId[list[index].id] {
                list[index].start = fixed.start
                list[index].end = fixed.end
                list[index].text = fixed.text
            }
        }
        byBook[key] = list
        scheduleSave()
    }

    func flush() {
        guard persists else { return }
        saver.flush()
    }
}

/// Where the reader was in a book. Reflowable books anchor to a chapter and a
/// fraction of it, which survives font and window changes better than a raw
/// scroll ratio; `progress` is the fallback (and the PDF position).
nonisolated struct ReadingPosition: Codable, Hashable, Sendable {
    var progress: Double
    var chapterId: String?
    var ratio: Double?
    /// 最近阅读时间（Unix 毫秒时间戳，可选以兼容旧版 positions.json）。
    var lastReadAt: Double? = nil
}

/// Reading positions for every book, library or standalone.
@Observable
final class PositionStore {
    static let shared = PositionStore()

    @ObservationIgnored private var positions: [String: ReadingPosition]
    /// 每次进度更新单调递增，供 WebServer `/api/library` 与桌面书架自动刷新。
    @ObservationIgnored private(set) var revision: UInt64 = 0
    /// 仅供 SwiftUI 追踪：整数百分比变化、换书或 flush 时才递增，避免滚动每帧重绘侧栏。
    private(set) var uiRevision: UInt64 = 0
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private var lastRecordedPath: String?
    @ObservationIgnored private var hasPendingUIUpdate = false
    @ObservationIgnored private lazy var saver = DebouncedSaver(delay: .seconds(1)) { [weak self] in
        guard let self, persists else { return }
        Storage.save(positions, to: "positions.json")
    }

    private init() {
        self.persists = true
        positions = Storage.load([String: ReadingPosition].self, from: "positions.json") ?? [:]
    }

    /// 供单测构建纯内存实例，不读写磁盘 `positions.json`。
    init(ephemeralPositions: [String: ReadingPosition] = [:]) {
        self.persists = false
        self.positions = ephemeralPositions
    }

    func position(for path: String) -> ReadingPosition? {
        _ = uiRevision
        return positions[path]
    }

    func lastReadAt(for path: String) -> Double {
        _ = uiRevision
        return positions[path]?.lastReadAt ?? 0
    }

    func setPosition(_ position: ReadingPosition, for path: String) {
        guard position.progress.isFinite else { return }
        var clamped = position
        clamped.progress = min(1, max(0, position.progress))
        if let ts = clamped.lastReadAt, ts.isFinite, ts > 0 {
            clamped.lastReadAt = ts
        } else {
            clamped.lastReadAt = Date().timeIntervalSince1970 * 1000
        }
        let oldPercent = positions[path].map { Int((min(1, max(0, $0.progress)) * 100).rounded()) }
        let newPercent = Int((clamped.progress * 100).rounded())
        positions[path] = clamped
        revision &+= 1
        // 同一本书在同一整数百分比内的滚动只记为待刷新，留到 flush() 再通知界面。
        if oldPercent == nil || oldPercent != newPercent || lastRecordedPath != path {
            uiRevision &+= 1
            hasPendingUIUpdate = false
        } else {
            hasPendingUIUpdate = true
        }
        lastRecordedPath = path
        if persists { saver.schedule() }
    }

    func flush() {
        if hasPendingUIUpdate {
            hasPendingUIUpdate = false
            uiRevision &+= 1
        }
        guard persists else { return }
        saver.flush()
    }
}
