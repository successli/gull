import Darwin
import Foundation

/// A flat full-text index of one book: one entry per chapter (or PDF page),
/// ported from `indexBookForSearch` / `findSearchMatches`.
nonisolated struct SearchIndex: Sendable {
    /// 记录 `lower` 与 `text` 之间发生 UTF-8 字节长度变化的锚点（如 `İ` 2→3、`ẞ` 3→2、`K` 3→1）。
    /// 绝大多数章节（ASCII、中文、常规拉丁文）为空数组，零额外堆分配。
    fileprivate struct UTF8Anchor: Sendable {
        let lowerStart: Int
        let lowerEnd: Int
        let textStart: Int
        let textEnd: Int
    }

    struct Entry: Sendable {
        let chapterId: String
        let href: String
        let title: String
        let text: String
        let lower: String
        fileprivate let utf8Anchors: [UTF8Anchor]
        fileprivate let hasCombiningMarks: Bool

        init(chapterId: String, href: String, title: String, text: String, lower: String) {
            var contiguousLower = lower
            contiguousLower.makeContiguousUTF8()
            let analysis = SearchIndex.analyzeUTF8Mapping(text: text, lower: contiguousLower)
            self.chapterId = chapterId
            self.href = href
            self.title = title
            self.text = text
            self.lower = contiguousLower
            self.utf8Anchors = analysis.anchors
            self.hasCombiningMarks = analysis.hasCombiningMarks
        }

        /// 将 `lower` 中的 `String.Index` 映射回 `text` 中安全对齐的 `String.Index`（O(1) 或 O(log K)）。
        fileprivate func textIndex(forLowerIndex lowerIndex: String.Index) -> String.Index {
            let lowerByte = lower.utf8.distance(from: lower.startIndex, to: lowerIndex)
            let textByte: Int
            if utf8Anchors.isEmpty {
                textByte = lowerByte
            } else {
                // 二分查找最后一个 `lowerStart <= lowerByte` 的锚点
                var lo = 0
                var hi = utf8Anchors.count
                while lo < hi {
                    let mid = (lo + hi) >> 1
                    if utf8Anchors[mid].lowerStart <= lowerByte {
                        lo = mid + 1
                    } else {
                        hi = mid
                    }
                }
                if lo == 0 {
                    textByte = lowerByte
                } else {
                    let anchor = utf8Anchors[lo - 1]
                    if lowerByte < anchor.lowerEnd {
                        // 命中点落在变长小写扩展字符内部（如 `İ` 展开的 `i\u{0307}`），对齐到原字符起点
                        textByte = anchor.textStart
                    } else {
                        textByte = anchor.textEnd + (lowerByte - anchor.lowerEnd)
                    }
                }
            }

            let clampedByte = max(0, min(textByte, text.utf8.count))
            var utf8Idx = text.utf8.index(text.utf8.startIndex, offsetBy: clampedByte)
            if let aligned = utf8Idx.samePosition(in: text) {
                return aligned
            }
            // 防御性兜底：若字节偏移落在多字节字符或扩展字素簇内部，回退至最近的合法 Character 边界
            while utf8Idx > text.utf8.startIndex {
                utf8Idx = text.utf8.index(before: utf8Idx)
                if let aligned = utf8Idx.samePosition(in: text) {
                    return aligned
                }
            }
            return text.startIndex
        }
    }

    struct Result: Identifiable, Hashable, Sendable {
        let chapterId: String
        let href: String
        let title: String
        let snippet: String
        let matchIndex: Int
        let term: String
        var id: String { "\(chapterId)#\(matchIndex)#\(term)" }
    }

    static let minQueryLength = 2
    static let maxResults = 120

    let entries: [Entry]

    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Chapter titles come from the TOC entry for their file; untitled
    /// chapters inherit the last title seen (a chapter split across files).
    init(chapters: [(id: String, href: String, text: String, title: String?)], toc: [TocItem]) {
        var titleMap: [String: String] = [:]
        var tocFiles = Set<String>()
        func walk(_ items: [TocItem]) {
            for item in items {
                let file = Self.fileName(item.href)
                if !file.isEmpty {
                    tocFiles.insert(file)
                    if titleMap[file] == nil, !item.title.isEmpty { titleMap[file] = item.title }
                }
                walk(item.children)
            }
        }
        walk(toc)

        var inherited = ""
        var entries: [Entry] = []
        entries.reserveCapacity(chapters.count)
        for chapter in chapters {
            let text = Self.normalize(chapter.text)
            guard !text.isEmpty else { continue }
            let file = Self.fileName(chapter.href)
            if tocFiles.contains(file), let title = titleMap[file] { inherited = title }
            let title = titleMap[file] ?? (inherited.isEmpty ? (chapter.title ?? "") : inherited)
            entries.append(Entry(chapterId: chapter.id, href: chapter.href, title: title, text: text, lower: text.lowercased()))
        }
        self.entries = entries
    }

    private static func fileName(_ href: String) -> String {
        let path = BookPath.splitFragment(href).path
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    static func terms(for query: String) -> [String] {
        let normalized = normalize(query).lowercased()
        guard normalized.count >= minQueryLength else { return [] }
        return normalized.split(separator: " ").map(String.init)
    }

    /// Chapters containing every term; up to three snippets per chapter for the first term.
    func matches(for query: String) -> [Result] {
        let terms = Self.terms(for: query)
        guard let first = terms.first else { return [] }

        let firstBytes = Array(first.utf8)
        let firstAnchor = Self.pickAnchorIndex(firstBytes)
        let firstHasCombining = Self.containsCombiningMarks(first)
        let extraTerms = terms.dropFirst().map { term -> (term: String, bytes: [UInt8], anchor: Int, hasCombining: Bool) in
            let bytes = Array(term.utf8)
            return (term: term, bytes: bytes, anchor: Self.pickAnchorIndex(bytes), hasCombining: Self.containsCombiningMarks(term))
        }

        var results: [Result] = []
        for entry in entries {
            // 先查首词首次命中：未命中直接跳过，避免先 contains 再 range(of:) 扫描两次
            guard let firstHit = Self.findNextMatch(
                term: first,
                termBytes: firstBytes,
                anchorIdx: firstAnchor,
                termHasCombining: firstHasCombining,
                in: entry,
                from: entry.lower.startIndex,
                fromByte: 0
            ) else { continue }

            // 多词查询验证剩余关键词是否存在
            if !extraTerms.isEmpty {
                var allMatched = true
                for extra in extraTerms {
                    if Self.findNextMatch(
                        term: extra.term,
                        termBytes: extra.bytes,
                        anchorIdx: extra.anchor,
                        termHasCombining: extra.hasCombining,
                        in: entry,
                        from: entry.lower.startIndex,
                        fromByte: 0
                    ) == nil {
                        allMatched = false
                        break
                    }
                }
                guard allMatched else { continue }
            }

            // 最多采集当前章节的 3 条命中，O(1) 基于 String.Index 局部截取摘要
            var currentHit: (range: Range<String.Index>, nextByte: Int)? = firstHit
            var hits = 0
            while results.count < Self.maxResults, hits < 3, let hit = currentHit {
                let textCenter = entry.textIndex(forLowerIndex: hit.range.lowerBound)
                results.append(Result(
                    chapterId: entry.chapterId, href: entry.href, title: entry.title,
                    snippet: Self.snippet(entry.text, around: textCenter), matchIndex: hits, term: first))
                hits += 1
                if results.count < Self.maxResults, hits < 3 {
                    currentHit = Self.findNextMatch(
                        term: first,
                        termBytes: firstBytes,
                        anchorIdx: firstAnchor,
                        termHasCombining: firstHasCombining,
                        in: entry,
                        from: hit.range.upperBound,
                        fromByte: hit.nextByte
                    )
                }
            }
            if results.count >= Self.maxResults { break }
        }
        return results
    }

    /// O(1) 基于 `String.Index` 在原字符串上局部前进/后退 `radius` 个字符截取摘要，避免整章拷贝 `[Character]`。
    static func snippet(_ text: String, around center: String.Index, radius: Int = 46) -> String {
        var start = center
        var back = 0
        while back < radius, start > text.startIndex {
            start = text.index(before: start)
            back += 1
        }
        var end = center
        var forward = 0
        while forward < radius, end < text.endIndex {
            end = text.index(after: end)
            forward += 1
        }
        return (start > text.startIndex ? "…" : "") + String(text[start..<end]) + (end < text.endIndex ? "…" : "")
    }

    /// 兼容按字符偏移截取摘要的公开入口，同样使用 `String.Index` 避免分配整章 `[Character]` 数组。
    static func snippet(_ text: String, around offset: Int, radius: Int = 46) -> String {
        if offset < 0 {
            let endOffset = max(0, offset + radius)
            guard endOffset > 0 else { return "" }
            let end = text.index(text.startIndex, offsetBy: endOffset, limitedBy: text.endIndex) ?? text.endIndex
            return String(text[text.startIndex..<end]) + (end < text.endIndex ? "…" : "")
        }
        let center = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) ?? text.endIndex
        return snippet(text, around: center, radius: radius)
    }

    // MARK: - 内部加速与索引映射

    /// 为 SIMD `memchr` 选择命中率最低的锚点字节（避开空格、英文高频字母与 UTF-8 CJK 公共首字节 0xE4..0xE9）。
    private static func pickAnchorIndex(_ needle: [UInt8]) -> Int {
        guard needle.count > 1 else { return 0 }
        var bestIdx = needle.count - 1
        var bestScore = Int.max
        for (i, b) in needle.enumerated() {
            let score: Int
            switch b {
            case 0x20: score = 100
            case 0xE4...0xE9: score = 95
            case 0x65, 0x74, 0x61, 0x6F, 0x69, 0x6E, 0x73, 0x72, 0x68: score = 50
            case 0x80...0xBF: score = 15
            default: score = 10
            }
            if score < bestScore {
                bestScore = score
                bestIdx = i
            }
        }
        return bestIdx
    }

    private static func containsCombiningMarks(_ string: String) -> Bool {
        for scalar in string.unicodeScalars where scalar.value >= 0x0300 {
            if scalar.properties.isGraphemeExtend || scalar.properties.canonicalCombiningClass != .notReordered {
                return true
            }
        }
        return false
    }

    private static func analyzeUTF8Mapping(text: String, lower: String) -> (anchors: [UTF8Anchor], hasCombiningMarks: Bool) {
        var hasNonASCIICased = false
        var hasCombining = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 { continue }
            // 常见 CJK 区块既无大小写转换也无组合附加符，快速跳过
            if (v >= 0x2E80 && v <= 0x9FFF) || (v >= 0xF900 && v <= 0xFAFF) { continue }
            if v >= 0x0300 && (scalar.properties.isGraphemeExtend || scalar.properties.canonicalCombiningClass != .notReordered) {
                hasCombining = true
            }
            if scalar.properties.isUppercase || scalar.properties.generalCategory == .titlecaseLetter {
                hasNonASCIICased = true
            }
        }

        let needsDriftScan = hasNonASCIICased || text.utf8.count != lower.utf8.count
        guard needsDriftScan else {
            return ([], hasCombining)
        }

        // 含非 ASCII 大写字母时，顺便检查 `lower` 是否引入了新的组合附加符（如 `İ` -> `i\u{0307}`）
        if !hasCombining {
            hasCombining = containsCombiningMarks(lower)
        }

        var anchors: [UTF8Anchor] = []
        var tIdx = text.startIndex
        var lIdx = lower.startIndex
        var tByte = 0
        var lByte = 0
        while tIdx < text.endIndex && lIdx < lower.endIndex {
            let tNext = text.index(after: tIdx)
            let lNext = lower.index(after: lIdx)
            let tLen = text.utf8.distance(from: tIdx, to: tNext)
            let lLen = lower.utf8.distance(from: lIdx, to: lNext)
            if tLen != lLen {
                anchors.append(UTF8Anchor(
                    lowerStart: lByte,
                    lowerEnd: lByte + lLen,
                    textStart: tByte,
                    textEnd: tByte + tLen
                ))
            }
            tByte += tLen
            lByte += lLen
            tIdx = tNext
            lIdx = lNext
        }
        return (anchors, hasCombining)
    }

    private static func findNextMatch(
        term: String,
        termBytes: [UInt8],
        anchorIdx: Int,
        termHasCombining: Bool,
        in entry: Entry,
        from: String.Index,
        fromByte: Int
    ) -> (range: Range<String.Index>, nextByte: Int)? {
        let nLen = termBytes.count
        guard nLen > 0 else { return nil }

        // 当章节小写正文与查询词均不含组合附加符时，使用 NEON SIMD `memchr`（稀有字节锚点）+ `memcmp` 零拷贝扫描
        if !entry.hasCombiningMarks && !termHasCombining {
            var searchByte = fromByte
            var usedContiguousStorage = false
            let anchorByte = Int32(termBytes[anchorIdx])
            let firstByte = termBytes[0]
            let lastByte = termBytes[nLen - 1]
            while true {
                let searchResult: Int?? = entry.lower.utf8.withContiguousStorageIfAvailable { buf -> Int? in
                    usedContiguousStorage = true
                    guard let base = buf.baseAddress, searchByte >= 0 else { return nil }
                    let lastValidStart = buf.count - nLen
                    guard searchByte <= lastValidStart else { return nil }
                    return termBytes.withUnsafeBufferPointer { needle -> Int? in
                        guard let needleBase = needle.baseAddress else { return nil }
                        var pos = searchByte
                        while pos <= lastValidStart {
                            let scanStart = pos + anchorIdx
                            let scanLen = (lastValidStart - pos) + 1
                            guard let found = memchr(base + scanStart, anchorByte, scanLen) else {
                                return nil
                            }
                            let hitPos = (UnsafeRawPointer(found) - UnsafeRawPointer(base)) - anchorIdx
                            if base[hitPos] == firstByte,
                               base[hitPos + nLen - 1] == lastByte,
                               nLen <= 2 || memcmp(base + hitPos, needleBase, nLen) == 0 {
                                return hitPos
                            }
                            pos = hitPos + 1
                        }
                        return nil
                    }
                }
                let hitOffset: Int? = searchResult ?? nil

                if !usedContiguousStorage {
                    break
                }
                guard let offset = hitOffset else { return nil }
                let endOffset = offset + nLen
                let lowerIdx = entry.lower.utf8.index(entry.lower.utf8.startIndex, offsetBy: offset)
                let upperIdx = entry.lower.utf8.index(entry.lower.utf8.startIndex, offsetBy: endOffset)
                if let validLower = lowerIdx.samePosition(in: entry.lower),
                   let validUpper = upperIdx.samePosition(in: entry.lower) {
                    return (validLower..<validUpper, endOffset)
                }
                searchByte = offset + 1
            }
        }

        // 含组合附加符（如 NFD/NFC 规范等价或 `İ` -> `i\u{0307}`）时回退至 Foundation 规范匹配
        guard let range = entry.lower.range(of: term, range: from..<entry.lower.endIndex) else {
            return nil
        }
        let nextByte = entry.lower.utf8.distance(from: entry.lower.startIndex, to: range.upperBound)
        return (range, nextByte)
    }
}
