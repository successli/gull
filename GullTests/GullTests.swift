import Foundation
import Testing
import zlib
@testable import Gull

// Ports of the Electron app's book-content, book-order, and highlight tests,
// plus parser round-trips over synthetic books.

@Suite struct ContentSanitizerTests {
    @Test func stripsTypographyButKeepsLayout() {
        let filtered = ContentSanitizer.filterInlineStyle("font-family: Georgia; margin: 1em; color: red; text-indent: 2em")
        #expect(filtered == "margin: 1em; text-indent: 2em")
    }

    @Test func dropCapsKeepMetrics() {
        #expect(ContentSanitizer.filterInlineStyle("font-size: 3em; line-height: 1", preserveMetrics: true)
            == "font-size: 3em; line-height: 1")
    }

    @Test func rejectsActiveCSS() {
        #expect(ContentSanitizer.filterInlineStyle("background-image: url(http://x); margin: 0") == "margin: 0")
        #expect(ContentSanitizer.filterStylesheet("@import url(x.css); p { margin: 0 }").contains("@import") == false)
    }

    @Test func scopesSelectorsIncludingMedia() {
        let css = ContentSanitizer.filterStylesheet("body { margin: 0 } p, li { text-indent: 1em } @media (min-width: 1px) { h1 { margin: 0 } } @font-face { src: x }")
        #expect(css.contains(".book-content { margin: 0; }"))
        #expect(css.contains(".book-content p, .book-content li { text-indent: 1em; }"))
        #expect(css.contains("@media (min-width: 1px) {\n.book-content h1 { margin: 0; }"))
        #expect(!css.contains("font-face"))
    }

    @Test func keepsBodyQualifiersWhenScoping() {
        let css = ContentSanitizer.filterStylesheet(
            "body.Copyright p { border-left: solid 0.2em } html body { margin: 0 }", scope: ".book-content :where(.s)")
        #expect(css.contains(".book-content :where(.s).Copyright p { border-left: solid 0.2em; }"))
        let document = ContentSanitizer.parseDocument(
            Data(#"<html><body class="Copyright  gull-x bad\"x"><p>x</p></body></html>"#.utf8))!
        #expect(ContentSanitizer.bodyClasses(of: document) == "Copyright")
    }

    @Test func urlSafety() {
        #expect(ContentSanitizer.isSafePublicationURL("chapter.xhtml#x", tag: "a", attribute: "href"))
        #expect(ContentSanitizer.isSafePublicationURL("https://example.com", tag: "a", attribute: "href"))
        #expect(!ContentSanitizer.isSafePublicationURL("javascript:alert(1)", tag: "a", attribute: "href"))
        #expect(!ContentSanitizer.isSafePublicationURL("java\nscript:alert(1)", tag: "a", attribute: "href"))
        #expect(!ContentSanitizer.isSafePublicationURL("//evil.com/x.png", tag: "img", attribute: "src"))
        #expect(!ContentSanitizer.isSafePublicationURL("https://evil.com/x.png", tag: "img", attribute: "src"))
        #expect(ContentSanitizer.isSafePublicationURL("data:image/png;base64,AAAA", tag: "img", attribute: "src"))
        #expect(!ContentSanitizer.isSafePublicationURL("data:text/html;base64,AAAA", tag: "img", attribute: "src"))
    }

    @Test func expandsSelfClosingNonVoidTags() {
        #expect(ContentSanitizer.normalizeXHTMLFragment("<div class=\"a\"/><br/><a id=\"x\"/>")
            == "<div class=\"a\"></div><br><a id=\"x\"></a>")
        #expect(ContentSanitizer.normalizeXHTMLFragment("<br class=\"a\"></br>") == "<br class=\"a\">")
    }

    @Test func sanitizeRemovesExecutableContent() throws {
        let html = """
        <html xmlns="http://www.w3.org/1999/xhtml"><body>
        <p onclick="evil()" style="color: red; margin: 0">Hi&nbsp;there</p>
        <script>evil()</script><iframe src="x"></iframe>
        <a href="javascript:evil()" target="_blank">x</a>
        </body></html>
        """
        let document = try #require(ContentSanitizer.parseDocument(Data(html.utf8)))
        ContentSanitizer.sanitize(document)
        ContentSanitizer.filterStyleAttributes(document)
        let (body, text) = ContentSanitizer.bodyHTML(of: document)
        #expect(!body.contains("script"))
        #expect(!body.contains("iframe"))
        #expect(!body.contains("onclick"))
        #expect(!body.contains("javascript"))
        #expect(!body.contains("target"))
        #expect(body.contains("style=\"margin: 0\""))
        #expect(text.contains("Hi\u{00A0}there"))
    }
}

@Suite struct LibraryRulesTests {
    private func book(_ path: String, pinned: Bool = false, folder: String? = nil) -> LibraryBook {
        LibraryBook(filePath: path, title: (path as NSString).lastPathComponent, pinned: pinned, folderPath: folder)
    }

    @Test func pinningMovesToTopAndUnpinningAfterPinnedGroup() {
        var books = [book("/a"), book("/b", pinned: true), book("/c")]
        LibraryRules.togglePin(&books, "/c")
        #expect(books.map(\.filePath) == ["/c", "/b", "/a"])
        LibraryRules.togglePin(&books, "/c")
        #expect(books.map(\.filePath) == ["/b", "/c", "/a"])
    }

    @Test func syncDropsMissingAndAddsNew() {
        var books = [book("/lib/a.epub", folder: "/lib"), book("/lib/sub/b.epub", folder: "/lib/sub"), book("/other/c.epub")]
        let removed = LibraryRules.syncFolderBooks(&books, root: "/lib", scanned: [
            book("/lib/a.epub", folder: "/lib"), book("/lib/d.epub", folder: "/lib"),
        ])
        #expect(removed == ["/lib/sub/b.epub"])
        #expect(Set(books.map(\.filePath)) == ["/lib/a.epub", "/other/c.epub", "/lib/d.epub"])
    }

    @Test func sectionsSortWithFoldersFirst() {
        let folders = [LibraryFolder(path: "/lib", name: "lib", folders: [LibraryFolder(path: "/lib/z", name: "z")])]
        let books = [book("/lib/b.epub", folder: "/lib"), book("/lib/a.epub", folder: "/lib"),
                     book("/lib/z/c.epub", folder: "/lib/z"), book("/p.epub", pinned: true)]
        let sections = LibraryRules.sections(books: books, folders: folders, sort: SortOptions())
        #expect(sections.pinned.map(\.filePath) == ["/p.epub"])
        let ids = sections.folders[0].items.map(\.id)
        #expect(ids == ["folder:/lib/z", "book:/lib/a.epub", "book:/lib/b.epub"])

        let interleaved = LibraryRules.sections(books: books, folders: folders,
                                                sort: SortOptions(key: .name, direction: .desc, foldersFirst: false))
        #expect(interleaved.folders[0].items.map(\.id) == ["folder:/lib/z", "book:/lib/b.epub", "book:/lib/a.epub"])
    }

    @Test func filterKeepsMatchingFileNamesAndExpandsTheirFolders() {
        let folders = [LibraryFolder(path: "/lib", name: "lib", collapsed: true,
                                     folders: [LibraryFolder(path: "/lib/z", name: "z", collapsed: true),
                                               LibraryFolder(path: "/lib/y", name: "y")])]
        let books = [book("/lib/Animal Farm.epub", folder: "/lib"), book("/lib/z/1984.epub", folder: "/lib/z"),
                     book("/lib/y/Dune.epub", folder: "/lib/y"), book("/farm-notes.pdf")]
        let sections = LibraryRules.sections(books: books, folders: folders, sort: SortOptions(), filter: "farm")
        #expect(sections.unfiled.map(\.filePath) == ["/farm-notes.pdf"])
        #expect(sections.folders.count == 1)
        #expect(!sections.folders[0].collapsed)
        #expect(sections.folders[0].items.map(\.id) == ["book:/lib/Animal Farm.epub"])

        let nested = LibraryRules.sections(books: books, folders: folders, sort: SortOptions(), filter: "1984")
        #expect(nested.folders[0].items.map(\.id) == ["folder:/lib/z"])
    }

    @Test func mergeKeepsCollapsedState() {
        let existing = LibraryFolder(path: "/lib", name: "lib", collapsed: true,
                                     folders: [LibraryFolder(path: "/lib/a", name: "a", collapsed: true)])
        let scan = FolderScan(path: "/lib", name: "lib", createdAt: 0,
                              folders: [FolderScan(path: "/lib/a", name: "a", createdAt: 0), FolderScan(path: "/lib/b", name: "b", createdAt: 0)])
        let merged = LibraryRules.mergeFolderTree(existing, scan)
        #expect(merged.collapsed)
        #expect(merged.folders.map(\.collapsed) == [true, false])
    }
}

@Suite struct SearchIndexTests {
    /// 与优化前完全一致的参考实现，用于验证各种边界输入下的逐条结果一致性与性能基线对比。
    private static func legacyMatches(in index: SearchIndex, query: String) -> [SearchIndex.Result] {
        let terms = SearchIndex.terms(for: query)
        guard let first = terms.first else { return [] }
        var results: [SearchIndex.Result] = []
        for entry in index.entries {
            guard terms.allSatisfy({ entry.lower.contains($0) }) else { continue }
            var from = entry.lower.startIndex
            var hits = 0
            while results.count < SearchIndex.maxResults, hits < 3,
                  let range = entry.lower.range(of: first, range: from..<entry.lower.endIndex) {
                let offset = entry.lower.distance(from: entry.lower.startIndex, to: range.lowerBound)
                results.append(SearchIndex.Result(
                    chapterId: entry.chapterId, href: entry.href, title: entry.title,
                    snippet: legacySnippet(entry.text, around: offset), matchIndex: hits, term: first))
                from = range.upperBound
                hits += 1
            }
            if results.count >= SearchIndex.maxResults { break }
        }
        return results
    }

    private static func legacySnippet(_ text: String, around offset: Int, radius: Int = 46) -> String {
        let characters = Array(text)
        let start = max(0, min(offset, characters.count) - radius)
        let end = min(characters.count, offset + radius)
        return (start > 0 ? "…" : "") + String(characters[start..<end]) + (end < characters.count ? "…" : "")
    }

    @Test func findsAllTermsAndTitles() {
        let toc = [TocItem(title: "One", href: "c1.xhtml"), TocItem(title: "Two", href: "c2.xhtml#x")]
        let index = SearchIndex(chapters: [
            ("c1", "c1.xhtml", "The quick brown fox", nil),
            ("c1b", "c1b.xhtml", "jumps over the lazy fox", nil),
            ("c2", "c2.xhtml", "nothing   here", nil),
        ], toc: toc)
        let results = index.matches(for: "the FOX")
        #expect(results.map(\.chapterId) == ["c1", "c1b"])
        #expect(results.map(\.title) == ["One", "One"])
        #expect(index.matches(for: "x").isEmpty)
    }

    @Test func matchesChineseEnglishAndEmojiIdenticallyToLegacy() {
        let prefix = String(repeating: "北辰与伏羲知识库协同测试段落，包含 English tokens 与标点。", count: 5)
        let suffix = String(repeating: "后续正文内容用于验证左右 46 字符摘要窗口以及省略号。", count: 5)
        let chapters: [(String, String, String, String?)] = [
            ("c1", "c1.xhtml", "\(prefix) 电子书阅读器 Gull 极速检索第一处，中间夹杂家庭表情👨‍👩‍👧‍👦和国旗🇺🇸，再出现一次 Gull 极速检索第二处 \(suffix)", "第一章"),
            ("c2", "c2.xhtml", "开头直接命中关键词Gull 极速检索，以及结尾处再次命中 Gull 极速检索", "第二章"),
            ("c3", "c3.xhtml", "仅含中文关键词：人工智能与软件工程架构设计，重复四次：架构设计、架构设计、架构设计、架构设计。", "第三章"),
        ]
        let index = SearchIndex(chapters: chapters, toc: [])

        for query in ["gull 极速", "极速检索", "架构设计", "english tokens", "表情👨‍👩‍👧‍👦"] {
            let actual = index.matches(for: query)
            let expected = Self.legacyMatches(in: index, query: query)
            #expect(actual == expected, "Query mismatch for: \(query)")
            #expect(!actual.isEmpty, "Expected hits for: \(query)")
        }

        // 单个 emoji 字素簇长度 < minQueryLength (2) 返回空；带前缀的半个 ZWJ 也不得劈开字素簇
        #expect(index.matches(for: "👨‍👩‍👧‍👦").isEmpty)
        #expect(index.matches(for: "表情👨").isEmpty)
        // 每章最多 3 条命中
        #expect(index.matches(for: "架构设计").count == 3)
    }

    @Test func handlesVariableLengthLowercaseCharactersSafely() {
        // 包含多种 UTF-8 变长小写字符：İ (2→3 字节)、Ⱥ (2→3 字节)、ẞ (3→2 字节)、K (3→1 字节)
        let padA = String(repeating: "甲乙丙丁戊己庚辛", count: 8)
        let padB = String(repeating: "abcdefgh", count: 8)
        let text = "\(padA) AlphaBefore İSTANBUL MiddleOne ẞTRAẞE MiddleTwo KELVIN ȺfterAll \(padB) TailTarget"
        let index = SearchIndex(chapters: [("tr", "tr.xhtml", text, "Unicode")], toc: [])

        for query in ["alphabefore", "İstanbul", "stanbul", "middleone", "ßtraße", "middletwo", "kelvin", "tailtarget"] {
            let actual = index.matches(for: query)
            let expected = Self.legacyMatches(in: index, query: query)
            #expect(actual == expected, "Mismatch for variable-length lowercase query: \(query)")
            #expect(actual.count == 1, "Expected 1 hit for query: \(query)")
        }

        // 额外验证 NFD / NFC 组合附加符规范等价匹配
        let nfdIndex = SearchIndex(chapters: [("c1", "c1.xhtml", "Welcome to Cafe\u{0301} Paris in summer", "NFD")], toc: [])
        let nfcHits = nfdIndex.matches(for: "café")
        #expect(nfcHits == Self.legacyMatches(in: nfdIndex, query: "café"))
        #expect(nfcHits.count == 1)
    }

    @Test func snippetOffsetOverloadMatchesLegacyBoundaries() {
        let sample = "零一二三四五六七八九十ABCDEFGHIJ甲乙丙丁戊己庚辛壬癸"
        for offset in [0, 1, 5, 15, sample.count - 1, sample.count, sample.count + 20] {
            for radius in [4, 10, 46] {
                #expect(
                    SearchIndex.snippet(sample, around: offset, radius: radius)
                        == Self.legacySnippet(sample, around: offset, radius: radius)
                )
            }
        }
        // 负偏移不崩溃
        #expect(SearchIndex.snippet(sample, around: -100, radius: 10).isEmpty)
    }

    @Test func searchIndexLongChapterBenchmarkExceeds100x() {
        let filler = String(repeating: "这是一个用于性能基准测试的中文长段落，包含一些 English narrative text 和常规标点符号。", count: 250)
        let chapters: [(String, String, String, String?)] = (0..<40).map { i in
            let body = filler + " 关键目标TargetAlpha第一处 " + filler + " 关键目标TargetAlpha第二处 " + filler + " 关键目标TargetAlpha第三处 "
            return ("c\(i)", "c\(i).xhtml", body, "第\(i + 1)章")
        }
        let index = SearchIndex(chapters: chapters, toc: [])

        // 先断言结果与旧实现 100% 完全一致
        let newResults = index.matches(for: "targetalpha")
        let oldResults = Self.legacyMatches(in: index, query: "targetalpha")
        #expect(newResults.count == SearchIndex.maxResults)
        #expect(newResults == oldResults)

        let cnNew = index.matches(for: "关键目标")
        let cnOld = Self.legacyMatches(in: index, query: "关键目标")
        #expect(cnNew.count == SearchIndex.maxResults)
        #expect(cnNew == cnOld)

        // 计时对比（单次旧实现 vs 多次新实现取均值）
        let oldStart = CFAbsoluteTimeGetCurrent()
        _ = Self.legacyMatches(in: index, query: "targetalpha")
        let oldMs = (CFAbsoluteTimeGetCurrent() - oldStart) * 1000.0

        let newRuns = 20
        let newStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<newRuns {
            _ = index.matches(for: "targetalpha")
        }
        let newMs = (CFAbsoluteTimeGetCurrent() - newStart) * 1000.0 / Double(newRuns)
        let speedup = oldMs / max(newMs, 0.0001)

        print(String(format: "[BENCH][SearchIndex] 40ch x %d chars (120 hits): legacy=%.2f ms, optimized=%.3f ms, speedup=%.1fx",
                     index.entries[0].text.count, oldMs, newMs, speedup))
        #expect(speedup >= 100.0, "Expected >= 100x speedup, got \(speedup)x (legacy=\(oldMs)ms, new=\(newMs)ms)")
    }
}

@Suite struct ParserTests {
    private func makeEPUB(extra: [(String, String)] = []) throws -> URL {
        let files: [(String, String)] = extra + [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
             <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
             <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
             """),
            ("OEBPS/content.opf", """
             <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0">
             <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Test Book</dc:title><dc:identifier>id-1</dc:identifier><dc:language>en</dc:language></metadata>
             <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
             <item id="cover" href="titlepage.xhtml" media-type="application/xhtml+xml"/>
             <item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/>
             <item id="css" href="style.css" media-type="text/css"/>
             <item id="img" href="images/cover.png" media-type="image/png" properties="cover-image"/></manifest>
             <spine><itemref idref="cover"/><itemref idref="c1"/></spine></package>
             """),
            ("OEBPS/nav.xhtml", """
             <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
             <nav epub:type="toc"><ol><li><a href="text/c1.xhtml#start">Chapter One</a></li></ol></nav></body></html>
             """),
            ("OEBPS/titlepage.xhtml", """
             <html xmlns="http://www.w3.org/1999/xhtml"><head><style>body { text-align: center }</style></head>
             <body><div>Cover</div></body></html>
             """),
            ("OEBPS/style.css", "p { color: red; text-indent: 1em }"),
            ("OEBPS/text/c1.xhtml", """
             <html xmlns="http://www.w3.org/1999/xhtml"><head><link rel="stylesheet" type="text/css" href="../style.css"/></head>
             <body><h1 id="start">One</h1><p>Hello&nbsp;world <img src="../images/cover.png"/></p><div/></body></html>
             """),
            ("OEBPS/images/cover.png", "\u{89}PNG"),
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, content) in files {
            let url = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        let output = directory.appendingPathComponent("book.epub")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-q", "-r", output.path, "mimetype", "META-INF", "OEBPS"]
        try process.run()
        process.waitUntilExit()
        return output
    }

    private func encryption(_ uri: String) -> (String, String) {
        ("META-INF/encryption.xml", """
         <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
         <enc:EncryptedData><enc:CipherData><enc:CipherReference URI="\(uri)"/></enc:CipherData></enc:EncryptedData></encryption>
         """)
    }

    @Test func encryptionOnlyCountsEntriesThatExist() throws {
        // DuoKan lists an encrypted `dkagent.css` that isn't in the archive.
        let missing = try makeEPUB(extra: [encryption("OEBPS/Styles/dkagent.css")])
        #expect(try EPUBParser.parse(url: missing, token: "tok").chapters.count == 2)
        let present = try makeEPUB(extra: [encryption("OEBPS/text/c1.xhtml")])
        #expect(throws: BookError.self) { try EPUBParser.parse(url: present, token: "tok") }
    }

    @Test func parsesEPUB() throws {
        let url = try makeEPUB()
        let book = try EPUBParser.parse(url: url, token: "tok")
        #expect(book.title == "Test Book")
        #expect(book.identifier == "id-1")
        #expect(book.chapters.count == 2)
        #expect(book.chapters[1].href == "text/c1.xhtml")
        #expect(book.toc.first?.title == "Chapter One")
        #expect(book.toc.first?.href == "text/c1.xhtml#start")
        let html = book.chapters[1].html
        #expect(html.contains("gull://app/book/tok/res/OEBPS/images/cover.png"))
        #expect(html.contains("<div></div>"))
        // Each page's styles apply only to the chapters that use them.
        let cover = book.chapters[0].styleScope, chapter = book.chapters[1].styleScope
        #expect(!cover.isEmpty && !chapter.isEmpty && cover != chapter)
        #expect(book.css.contains(".book-content :where(.\(cover)) { text-align: center; }"))
        #expect(book.css.contains(".book-content :where(.\(chapter)) p { text-indent: 1em; }"))
        #expect(book.resources.resource(at: "OEBPS/images/cover.png") != nil)
        #expect(try EPUBParser.cover(url: url) != nil)
    }

    @Test func palmDOCDecompression() {
        // Literal bytes, a back-reference ("abc" repeated), and a space+char pair.
        let compressed: [UInt8] = [0x61, 0x62, 0x63, 0x80, 0x18, 0xE1]
        #expect(MobiFile.decompressPalmDOC(compressed) == Array("abcabc a".utf8))
    }

    @Test func tagSoupKeepsUTF8() throws {
        // MOBI6 text always goes through the tidy-HTML parser, which once read UTF-8 as Latin-1.
        let html = "<html><body><p>中文测试 &nbsp; café<br></p></body></html>"
        let document = try #require(ContentSanitizer.parseDocument(Data(html.utf8), preferHTML: true))
        let text = try #require(document.rootElement()?.stringValue)
        #expect(text.contains("中文测试"))
        #expect(text.contains("café"))
    }
}

@Suite @MainActor struct WebServerTests {
    /// 使用 zlib 解压单成员 RFC 1952 gzip 字节流，验证服务端 gzip 输出可被标准客户端无损解压。
    private static func gunzip(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw NSError(domain: "WebServerTests", code: Int(initStatus), userInfo: [NSLocalizedDescriptionKey: "inflateInit2 failed"])
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 32_768
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var status: Int32 = Z_OK

        data.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
            stream.avail_in = uInt(data.count)

            repeat {
                status = buffer.withUnsafeMutableBufferPointer { dst in
                    stream.next_out = dst.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: buffer[0..<produced])
                }
            } while status == Z_OK
        }

        guard status == Z_STREAM_END else {
            throw NSError(domain: "WebServerTests", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "inflate failed with \(status)"])
        }
        return output
    }

    /// 构造指定章节数与每章段落数的合成 EPUB，默认生成约 760 KB 以上正文以还原真实开书负载。
    private static func makeLargeEPUB(
        in directory: URL,
        fileName: String = "sample.epub",
        title: String = "测试电子书",
        identifier: String = "bench-book-1",
        chapterCount: Int = 20,
        paragraphsPerChapter: Int = 180,
        marker: String = "v1"
    ) throws -> URL {
        let stage = directory.appendingPathComponent("stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }

        var manifestItems = [
            #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            #"<item id="css" href="style.css" media-type="text/css"/>"#,
            #"<item id="img" href="images/cover.png" media-type="image/png" properties="cover-image"/>"#,
        ]
        var spineItems: [String] = []
        var navItems: [String] = []
        var files: [(String, String)] = [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
             <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
             <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
             """),
            ("OEBPS/style.css", "p { text-indent: 2em; margin: 0.6em 0; }"),
            ("OEBPS/images/cover.png", "\u{89}PNG\r\n\u{1A}\nMOCKIMAGE"),
        ]

        for ch in 1...chapterCount {
            manifestItems.append(#"<item id="c\#(ch)" href="text/c\#(ch).xhtml" media-type="application/xhtml+xml"/>"#)
            spineItems.append(#"<itemref idref="c\#(ch)"/>"#)
            navItems.append(#"<li><a href="text/c\#(ch).xhtml">第 \#(ch) 章</a></li>"#)

            var body = "<h1>第 \(ch) 章 (\(marker))</h1>"
            if ch == 1 {
                body += #"<p><img src="../images/cover.png"/></p>"#
            }
            for p in 1...paragraphsPerChapter {
                body += "<p>第\(ch)章第\(p)段（\(marker)）：这是用于验证 Gull WebServer 预序列化静态缓存、动态字段拼接与 gzip 压缩性能的真实长度中英文混合段落。Performance verification paragraph #\(ch)-\(p) with unique token \((ch * 131 + p * 17) % 9973).</p>\n"
            }
            files.append(("OEBPS/text/c\(ch).xhtml", """
             <html xmlns="http://www.w3.org/1999/xhtml"><head><link rel="stylesheet" type="text/css" href="../style.css"/></head>
             <body>\(body)</body></html>
             """))
        }

        files.append(("OEBPS/content.opf", """
         <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0">
         <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(title)</dc:title><dc:identifier>\(identifier)</dc:identifier><dc:language>zh</dc:language></metadata>
         <manifest>\(manifestItems.joined(separator: "\n"))</manifest>
         <spine>\(spineItems.joined(separator: "\n"))</spine></package>
         """))
        files.append(("OEBPS/nav.xhtml", """
         <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
         <nav epub:type="toc"><ol>\(navItems.joined(separator: "\n"))</ol></nav></body></html>
         """))

        for (name, content) in files {
            let url = stage.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }

        let output = directory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = stage
        process.arguments = ["-q", "-r", output.path, "mimetype", "META-INF", "OEBPS"]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "WebServerTests", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "zip failed"])
        }
        return output
    }

    private static func jsonDict(from response: HTTPResponse) throws -> [String: Any] {
        let raw: Data
        if response.headers["Content-Encoding"] == "gzip" {
            raw = try gunzip(response.body)
        } else {
            raw = response.body
        }
        return try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
    }

    @Test func httpCompressionParsesAcceptEncodingAndRoundTripsGzip() throws {
        #expect(HTTPCompression.acceptsGzip("gzip, deflate, br"))
        #expect(HTTPCompression.acceptsGzip("deflate, gzip;q=0.8"))
        #expect(HTTPCompression.acceptsGzip("x-gzip"))
        #expect(HTTPCompression.acceptsGzip("*"))
        #expect(!HTTPCompression.acceptsGzip("gzip;q=0"))
        #expect(!HTTPCompression.acceptsGzip("gzip; q=0.0, *;q=1.0"))
        #expect(!HTTPCompression.acceptsGzip("br, deflate"))
        #expect(!HTTPCompression.acceptsGzip(nil))
        #expect(!HTTPCompression.acceptsGzip(""))

        let sample = Data(String(repeating: #"{"title":"三体","text":"不要回答！Do not answer!"} "#, count: 300).utf8)
        let compressed = try #require(HTTPCompression.gzip(sample))
        #expect(compressed.count < sample.count / 5)
        #expect(compressed.prefix(2) == Data([0x1F, 0x8B]))
        let restored = try Self.gunzip(compressed)
        #expect(restored == sample)
    }

    @Test func libraryCacheInvalidatesOnAllMutationsAndSupportsGzip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gull-lib-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var books: [LibraryBook] = []
        for i in 0..<12 {
            let file = dir.appendingPathComponent("book-\(i).epub")
            let content = Data(repeating: UInt8(i & 0xFF), count: 1024 + i * 137)
            try content.write(to: file)
            books.append(LibraryBook(filePath: file.path, title: "书籍 \(i)", folderPath: dir.path, createdAt: Double(i * 1000)))
        }
        let firstBook = books[0]
        let firstId = WebServer.bookId(for: firstBook.filePath)

        var currentThemes = (light: "paper", dark: "night")
        let libStore = LibraryStore(ephemeralBooks: books, folders: [LibraryFolder(path: dir.path, name: "Books")])
        let posStore = PositionStore(ephemeralPositions: [:])
        let hlStore = HighlightStore(ephemeralByBook: [:])
        let server = WebServer(
            libraryStore: libStore,
            positionStore: posStore,
            highlightStore: hlStore,
            defaultThemeIds: { currentThemes }
        )

        // 1. 首次请求（未压缩与 gzip 应返回完全一致的 JSON）
        let plainRes = await server.handle(HTTPRequest(method: "GET", path: "/api/library", query: [:], headers: [:], body: Data()))
        #expect(plainRes.status == 200)
        #expect(plainRes.headers["Content-Encoding"] == nil)
        #expect(plainRes.headers["Vary"] == "Accept-Encoding")

        let gzRes = await server.handle(HTTPRequest(method: "GET", path: "/api/library", query: [:], headers: ["accept-encoding": "gzip, br"], body: Data()))
        #expect(gzRes.status == 200)
        #expect(gzRes.headers["Content-Encoding"] == "gzip")
        #expect(gzRes.headers["Vary"] == "Accept-Encoding")
        #expect(gzRes.body.count < plainRes.body.count)
        let unzipped = try Self.gunzip(gzRes.body)
        #expect(unzipped == plainRes.body)

        let initialJSON = try Self.jsonDict(from: plainRes)
        let initialBooks = try #require(initialJSON["books"] as? [[String: Any]])
        #expect(initialBooks.count == 12)
        let firstEntry = try #require(initialBooks.first { ($0["id"] as? String) == firstId })
        #expect((firstEntry["fileSize"] as? Int) == 1024)
        #expect((firstEntry["pinned"] as? Bool) == false)
        #expect((firstEntry["finished"] as? Bool) == false)
        #expect((firstEntry["progress"] as? Double) == 0)

        // 2. 通过 API 修改 pin / finish / position，缓存必须即时失效并反映最新值
        let pinRes = await server.handle(HTTPRequest(method: "POST", path: "/api/books/\(firstId)/pin", query: [:], headers: [:], body: Data()))
        #expect(pinRes.status == 200)
        let finRes = await server.handle(HTTPRequest(method: "POST", path: "/api/books/\(firstId)/finish", query: [:], headers: [:], body: Data()))
        #expect(finRes.status == 200)
        let posBody = try JSONSerialization.data(withJSONObject: ["progress": 0.68, "chapterId": "c7", "ratio": 0.42])
        let posRes = await server.handle(HTTPRequest(method: "PUT", path: "/api/books/\(firstId)/position", query: [:], headers: [:], body: posBody))
        #expect(posRes.status == 200)

        let afterApiRes = await server.handle(HTTPRequest(method: "GET", path: "/api/library", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
        let afterApiJSON = try Self.jsonDict(from: afterApiRes)
        let updatedBooks = try #require(afterApiJSON["books"] as? [[String: Any]])
        let updatedFirst = try #require(updatedBooks.first { ($0["id"] as? String) == firstId })
        #expect((updatedFirst["pinned"] as? Bool) == true)
        #expect((updatedFirst["finished"] as? Bool) == true)
        #expect((updatedFirst["progress"] as? Double) == 0.68)
        #expect((updatedFirst["chapterId"] as? String) == "c7")

        // 3. 原生侧修改 activePath 与主题设置，缓存同样即时失效
        libStore.activePath = firstBook.filePath
        currentThemes = (light: "sepia", dark: "midnight")
        let afterNativeRes = await server.handle(HTTPRequest(method: "GET", path: "/api/library", query: [:], headers: [:], body: Data()))
        let afterNativeJSON = try Self.jsonDict(from: afterNativeRes)
        #expect((afterNativeJSON["activeBookId"] as? String) == firstId)
        let themes = try #require(afterNativeJSON["themes"] as? [String: Any])
        #expect((themes["defaultLight"] as? String) == "sepia")
        #expect((themes["defaultDark"] as? String) == "midnight")

        // 4. 校验 HTTPRequest.parse + handle + HTTPResponse.serialize 完整报文层（含 Content-Length 与 gzip 魔数）
        let rawHTTP = Data("GET /api/library HTTP/1.1\r\nHost: localhost\r\nAccept-Encoding: gzip, deflate\r\n\r\n".utf8)
        guard case .complete(let parsedReq) = HTTPRequest.parse(from: rawHTTP) else {
            Issue.record("Failed to parse valid HTTP/1.1 request")
            return
        }
        let wireResp = await server.handle(parsedReq)
        let wireBytes = wireResp.serialize()
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let headerSplit = try #require(wireBytes.range(of: sep))
        let headerText = try #require(String(data: wireBytes[..<headerSplit.lowerBound], encoding: .utf8))
        let bodyBytes = Data(wireBytes[headerSplit.upperBound...])
        #expect(headerText.contains("HTTP/1.1 200 OK"))
        #expect(headerText.contains("Content-Encoding: gzip"))
        #expect(headerText.contains("Vary: Accept-Encoding"))
        #expect(headerText.contains("Content-Length: \(bodyBytes.count)"))
        #expect(bodyBytes.prefix(2) == Data([0x1F, 0x8B]))
        let wireJSON = try #require(JSONSerialization.jsonObject(with: try Self.gunzip(bodyBytes)) as? [String: Any])
        #expect((wireJSON["count"] as? Int) == 12)
    }

    @Test func contentStaticCacheKeepsDynamicFieldsAccurateAndEnforcesMemoryCap() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gull-content-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let epubURL = try Self.makeLargeEPUB(in: dir, fileName: "book1.epub", title: "测试书一", identifier: "id-book-1", chapterCount: 4, paragraphsPerChapter: 30, marker: "v1")
        let book = LibraryBook(filePath: epubURL.path, title: "测试书一", folderPath: dir.path)
        let bookId = WebServer.bookId(for: book.filePath)

        let libStore = LibraryStore(ephemeralBooks: [book])
        let posStore = PositionStore(ephemeralPositions: [:])
        let hlStore = HighlightStore(ephemeralByBook: [:])
        let server = WebServer(libraryStore: libStore, positionStore: posStore, highlightStore: hlStore)

        // 1. 首次未压缩与 gzip 响应 JSON 完全一致
        let plainRes = await server.handle(HTTPRequest(method: "GET", path: "/api/books/\(bookId)/content", query: [:], headers: [:], body: Data()))
        let gzRes = await server.handle(HTTPRequest(method: "GET", path: "/api/books/\(bookId)/content", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
        #expect(plainRes.status == 200)
        #expect(gzRes.status == 200)
        #expect(gzRes.headers["Content-Encoding"] == "gzip")
        #expect(gzRes.body.count < plainRes.body.count / 3)

        let plainJSON = try Self.jsonDict(from: plainRes)
        let gzJSON = try Self.jsonDict(from: gzRes)
        #expect((plainJSON["id"] as? String) == bookId)
        #expect((gzJSON["id"] as? String) == bookId)
        #expect((gzJSON["title"] as? String) == "测试书一")
        #expect((gzJSON["highlightKey"] as? String) == "publication:id-book-1")
        let chapters = try #require(gzJSON["chapters"] as? [[String: Any]])
        #expect(chapters.count == 4)
        #expect(((chapters[0]["html"] as? String) ?? "").contains("/api/books/\(bookId)/res/OEBPS/images/cover.png"))

        // 验证图片资源仍可通过 CachedBook.resources 正常提供且不额外 gzip
        let imgRes = await server.handle(HTTPRequest(method: "GET", path: "/api/books/\(bookId)/res/OEBPS/images/cover.png", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
        #expect(imgRes.status == 200)
        #expect(imgRes.headers["Content-Type"] == "image/png")
        #expect(imgRes.headers["Content-Encoding"] == nil)

        // 2. 更新进度、高亮、置顶、已读状态后，热缓存下的 gzip content 响应必须 100% 实时反映
        let posBody = try JSONSerialization.data(withJSONObject: ["progress": 0.35, "chapterId": "c2", "ratio": 0.5])
        _ = await server.handle(HTTPRequest(method: "PUT", path: "/api/books/\(bookId)/position", query: [:], headers: [:], body: posBody))
        let hlBody = try JSONSerialization.data(withJSONObject: [
            "id": "hl-1",
            "highlightKey": "publication:id-book-1",
            "chapterId": "c2",
            "start": 10,
            "end": 22,
            "text": "重要摘录片段",
        ])
        _ = await server.handle(HTTPRequest(method: "POST", path: "/api/books/\(bookId)/highlights", query: [:], headers: [:], body: hlBody))
        _ = await server.handle(HTTPRequest(method: "POST", path: "/api/books/\(bookId)/pin", query: [:], headers: [:], body: Data()))
        _ = await server.handle(HTTPRequest(method: "POST", path: "/api/books/\(bookId)/finish", query: [:], headers: [:], body: Data()))

        let updatedRes = await server.handle(HTTPRequest(method: "GET", path: "/api/books/\(bookId)/content", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
        let updatedJSON = try Self.jsonDict(from: updatedRes)
        #expect((updatedJSON["pinned"] as? Bool) == true)
        #expect((updatedJSON["finished"] as? Bool) == true)
        let posDict = try #require(updatedJSON["position"] as? [String: Any])
        #expect((posDict["progress"] as? Double) == 0.35)
        #expect((posDict["chapterId"] as? String) == "c2")
        #expect((posDict["ratio"] as? Double) == 0.5)
        let highlights = try #require(updatedJSON["highlights"] as? [[String: Any]])
        #expect(highlights.count == 1)
        #expect((highlights[0]["id"] as? String) == "hl-1")
        #expect((highlights[0]["text"] as? String) == "重要摘录片段")

        // 删除高亮后即时消失
        _ = await server.handle(HTTPRequest(method: "DELETE", path: "/api/books/\(bookId)/highlights/hl-1", query: ["key": "publication:id-book-1"], headers: [:], body: Data()))
        let afterDelRes = await server.handle(HTTPRequest(method: "GET", path: "/api/books/\(bookId)/content", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
        let afterDelJSON = try Self.jsonDict(from: afterDelRes)
        #expect(((afterDelJSON["highlights"] as? [[String: Any]]) ?? []).isEmpty)

        // 3. 磁盘文件更新（mtime / 内容变更）后自动重新解析
        let updatedEPUB = try Self.makeLargeEPUB(in: dir, fileName: "book1.epub", title: "测试书一", identifier: "id-book-1", chapterCount: 4, paragraphsPerChapter: 32, marker: "v2-updated")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: updatedEPUB.path)
        let refreshedRes = await server.handle(HTTPRequest(method: "GET", path: "/api/books/\(bookId)/content", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
        let refreshedJSON = try Self.jsonDict(from: refreshedRes)
        let refreshedChapters = try #require(refreshedJSON["chapters"] as? [[String: Any]])
        #expect(((refreshedChapters[0]["html"] as? String) ?? "").contains("v2-updated"))

        // 4. 严格验证字节上限与 LRU 淘汰（8 GB Mac mini 内存保护）
        let epub2 = try Self.makeLargeEPUB(in: dir, fileName: "book2.epub", title: "书二", identifier: "id-book-2", chapterCount: 4, paragraphsPerChapter: 30)
        let epub3 = try Self.makeLargeEPUB(in: dir, fileName: "book3.epub", title: "书三", identifier: "id-book-3", chapterCount: 4, paragraphsPerChapter: 30)
        let b2 = LibraryBook(filePath: epub2.path, title: "书二")
        let b3 = LibraryBook(filePath: epub3.path, title: "书三")
        let tightCapBytes = 120_000
        let cappedLib = LibraryStore(ephemeralBooks: [book, b2, b3])
        let cappedServer = WebServer(
            libraryStore: cappedLib,
            positionStore: PositionStore(ephemeralPositions: [:]),
            highlightStore: HighlightStore(ephemeralByBook: [:]),
            maxCachedBooks: 2,
            maxCachedBytes: tightCapBytes
        )
        for b in [book, b2, b3] {
            let id = WebServer.bookId(for: b.filePath)
            let res = await cappedServer.handle(HTTPRequest(method: "GET", path: "/api/books/\(id)/content", query: [:], headers: ["accept-encoding": "gzip"], body: Data()))
            #expect(res.status == 200)
            #expect(cappedServer.cachedBookCount <= 2)
            #expect(cappedServer.cachedBookBytes <= tightCapBytes)
        }
    }

    @Test func webServerLibraryAndContentBenchmarks() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gull-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 模拟 mac-mini 真实书库规模：41 本书 + 1 本 ~800 KB JSON 的多章节 EPUB
        let largeEPUB = try Self.makeLargeEPUB(in: dir, fileName: "book-00.epub", title: "长篇电子书基准", identifier: "bench-large", chapterCount: 20, paragraphsPerChapter: 160)
        var books: [LibraryBook] = [LibraryBook(filePath: largeEPUB.path, title: "长篇电子书基准", folderPath: dir.path)]
        for i in 1..<41 {
            let file = dir.appendingPathComponent(String(format: "book-%02d.epub", i))
            try Data(repeating: UInt8(i), count: 4096 + i * 256).write(to: file)
            books.append(LibraryBook(filePath: file.path, title: "测试书目 \(i)", folderPath: dir.path, createdAt: Double(i * 1000)))
        }

        let libStore = LibraryStore(ephemeralBooks: books, folders: [LibraryFolder(path: dir.path, name: "Library")])
        let posStore = PositionStore(ephemeralPositions: [:])
        let hlStore = HighlightStore(ephemeralByBook: [:])
        let server = WebServer(libraryStore: libStore, positionStore: posStore, highlightStore: hlStore)

        // --- 基准 1：/api/library（旧实现：每次 41 次 stat + SHA256 + JSONSerialization）---
        let legacyLibRuns = 50
        let legacyLibStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<legacyLibRuns {
            let items: [[String: Any]] = books.map { book in
                let id = WebServer.bookId(for: book.filePath)
                let pos = posStore.position(for: book.filePath)
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: book.filePath)[.size] as? NSNumber)?.intValue ?? 0
                return [
                    "id": id, "title": book.title, "format": "epub",
                    "fileName": book.url.lastPathComponent, "fileSize": fileSize,
                    "fileUrl": "/api/books/\(id)/file", "downloadUrl": "/api/books/\(id)/file?download=1",
                    "folder": "Library", "folderPath": dir.path, "pinned": book.pinned,
                    "finished": book.finished, "createdAt": book.createdAt,
                    "progress": pos?.progress ?? 0, "coverUrl": "/api/books/\(id)/cover",
                ]
            }
            _ = try JSONSerialization.data(withJSONObject: ["books": items, "count": items.count])
        }
        let legacyLibMs = (CFAbsoluteTimeGetCurrent() - legacyLibStart) * 1000.0 / Double(legacyLibRuns)

        // 预热缓存
        let warmLibReq = HTTPRequest(method: "GET", path: "/api/library", query: [:], headers: ["accept-encoding": "gzip"], body: Data())
        _ = await server.handle(warmLibReq)

        let newLibRuns = 200
        let newLibStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<newLibRuns {
            let res = await server.handle(warmLibReq)
            #expect(res.status == 200)
        }
        let newLibMs = (CFAbsoluteTimeGetCurrent() - newLibStart) * 1000.0 / Double(newLibRuns)
        let libSpeedup = legacyLibMs / max(newLibMs, 0.0001)
        print(String(format: "[BENCH][WebServer /api/library] 41 books: legacy=%.3f ms, cached-gzip=%.4f ms, speedup=%.1fx",
                     legacyLibMs, newLibMs, libSpeedup))
        #expect(newLibMs < 0.5, "Expected cached /api/library < 0.5 ms, got \(newLibMs) ms")

        // --- 基准 2：/api/books/<id>/content（热开 ~800 KB JSON EPUB）---
        let largeBookId = WebServer.bookId(for: largeEPUB.path)
        let parsedForBaseline = try EPUBParser.parse(url: largeEPUB, token: "web-\(largeBookId)")

        // 旧实现热路径：每次重新组装 chapters 字典 + JSONSerialization（无 gzip）
        let legacyContentRuns = 10
        var legacyByteCount = 0
        let legacyContentStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<legacyContentRuns {
            let chapters: [[String: Any]] = parsedForBaseline.chapters.map { ch in
                ["id": ch.id, "href": ch.href, "html": ch.html, "styleScope": ch.styleScope, "bodyClasses": ch.bodyClasses]
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "id": largeBookId, "title": parsedForBaseline.title, "format": "epub",
                "css": parsedForBaseline.css, "chapters": chapters, "pinned": false, "finished": false,
                "position": ["progress": 0.0], "highlights": [],
            ])
            legacyByteCount = data.count
        }
        let legacyContentMs = (CFAbsoluteTimeGetCurrent() - legacyContentStart) * 1000.0 / Double(legacyContentRuns)

        // 新实现：冷开 + 热开（同状态 gzip）+ 动态变更后热开（拼接 + gzip）
        let contentReq = HTTPRequest(method: "GET", path: "/api/books/\(largeBookId)/content", query: [:], headers: ["accept-encoding": "gzip"], body: Data())
        let coldStart = CFAbsoluteTimeGetCurrent()
        let coldRes = await server.handle(contentReq)
        let coldMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000.0
        #expect(coldRes.status == 200)
        #expect(coldRes.headers["Content-Encoding"] == "gzip")

        let hotRuns = 50
        let hotStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<hotRuns {
            let res = await server.handle(contentReq)
            #expect(res.status == 200)
        }
        let hotMs = (CFAbsoluteTimeGetCurrent() - hotStart) * 1000.0 / Double(hotRuns)

        let changedRuns = 10
        let changedStart = CFAbsoluteTimeGetCurrent()
        for i in 0..<changedRuns {
            posStore.setPosition(ReadingPosition(progress: Double(i + 1) / 100.0, chapterId: "c1", ratio: 0.1), for: largeEPUB.path)
            let res = await server.handle(contentReq)
            #expect(res.status == 200)
        }
        let changedMs = (CFAbsoluteTimeGetCurrent() - changedStart) * 1000.0 / Double(changedRuns)

        let hotSpeedup = legacyContentMs / max(hotMs, 0.0001)
        let wireRatio = Double(coldRes.body.count) * 100.0 / Double(max(legacyByteCount, 1))
        print(String(format: "[BENCH][WebServer /api/books/content] raw=%d B -> gzip=%d B (%.1f%%); legacy-hot=%.2f ms, cold=%.2f ms, hot-same=%.4f ms (%.1fx), hot-dynamic-changed=%.2f ms",
                     legacyByteCount, coldRes.body.count, wireRatio, legacyContentMs, coldMs, hotMs, hotSpeedup, changedMs))
        #expect(coldRes.body.count < legacyByteCount / 3)
        #expect(hotMs < legacyContentMs / 10.0)
    }

    @Test func zlibCoverProxyRejectsPrivateAndNonHTTPHosts() {
        #expect(WebServer.validatedExternalCoverURL("https://covers.example.com/book.jpg") != nil)
        #expect(WebServer.validatedExternalCoverURL(nil) == nil)
        #expect(WebServer.validatedExternalCoverURL("") == nil)
        // 内网、回环、链路本地与非 http(s) 协议一律拒绝，防 SSRF
        let blocked = [
            "file:///etc/passwd",
            "http://127.0.0.1:8789/",
            "http://localhost/a.png",
            "http://192.168.1.100/a.png",
            "http://10.0.0.1/a.png",
            "http://172.16.0.1/a.png",
            "http://[::1]/a.png",
        ]
        for raw in blocked {
            #expect(WebServer.validatedExternalCoverURL(raw) == nil, "应拒绝的地址：\(raw)")
        }
    }

    @Test func zlibRoutesValidateInputWithoutNetworkOrCLI() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gull-zlib-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let libStore = LibraryStore(ephemeralBooks: [], folders: [LibraryFolder(path: dir.path, name: "Library")])
        let server = WebServer(
            libraryStore: libStore,
            positionStore: PositionStore(ephemeralPositions: [:]),
            highlightStore: HighlightStore(ephemeralByBook: [:])
        )
        func request(_ method: String, _ path: String, query: [String: String] = [:], body: Data = Data()) -> HTTPRequest {
            HTTPRequest(method: method, path: path, query: query, headers: [:], body: body)
        }

        // 1. 健康检查带 headless 布尔字段
        let healthRes = await server.handle(request("GET", "/api/health"))
        #expect(healthRes.status == 200)
        let health = try Self.jsonDict(from: healthRes)
        #expect(health["headless"] is Bool)

        // 2. 状态接口纯本地返回，不联网
        let statusRes = await server.handle(request("GET", "/api/zlib/status"))
        #expect(statusRes.status == 200)
        let status = try Self.jsonDict(from: statusRes)
        #expect(status["ok"] as? Bool == true)
        #expect(status["available"] is Bool)
        let directories = try #require(status["directories"] as? [[String: Any]])
        #expect(directories.contains { ($0["path"] as? String) == dir.path })

        // 3. 搜索缺关键词返回 400
        let emptySearchRes = await server.handle(request("GET", "/api/zlib/search"))
        #expect(emptySearchRes.status == 400)
        let blankSearchRes = await server.handle(request("GET", "/api/zlib/search", query: ["q": "   "]))
        #expect(blankSearchRes.status == 400)
        let blankSearch = try Self.jsonDict(from: blankSearchRes)
        #expect((blankSearch["error"] as? String) == "请输入搜索关键词")

        // 4. 封面代理拒绝指向内网的地址
        let coverRes = await server.handle(request("GET", "/api/zlib/cover", query: ["url": "http://127.0.0.1/x.jpg"]))
        #expect(coverRes.status == 400)

        // 5. 下载缺 ID 返回 400；书库白名单外目录返回 403
        let noIdRes = await server.handle(request("POST", "/api/zlib/download", body: Data()))
        #expect(noIdRes.status == 400)
        let noId = try Self.jsonDict(from: noIdRes)
        #expect((noId["error"] as? String) == "缺少书籍 ID")
        let outsideBody = try JSONSerialization.data(withJSONObject: ["id": "1234567", "name": "测试书", "directory": "/etc"])
        let outsideRes = await server.handle(request("POST", "/api/zlib/download", body: outsideBody))
        #expect(outsideRes.status == 403)
        let outside = try Self.jsonDict(from: outsideRes)
        #expect((outside["ok"] as? Bool) == false)
        #expect((outside["error"] as? String) == "不允许下载到书库以外的目录")
    }

    @Test func positionLastReadAtAndOfflineRoutes() async throws {
        // 1. 旧版 positions.json（无 lastReadAt 字段）可兼容解码
        let legacyJSON = Data("{\"progress\":0.35,\"chapterId\":\"c1\",\"ratio\":0.2}".utf8)
        let decoded = try JSONDecoder().decode(ReadingPosition.self, from: legacyJSON)
        #expect(decoded.progress == 0.35)
        #expect(decoded.lastReadAt == nil)

        // 2. 保存阅读位置后自动补齐或保留 lastReadAt，并随 /api/library 下发
        let path = "/tmp/gull-test-recent.epub"
        let book = LibraryBook(filePath: path, title: "测试最近阅读", folderPath: "/tmp", createdAt: 100)
        let libStore = LibraryStore(ephemeralBooks: [book])
        let posStore = PositionStore(ephemeralPositions: [:])
        let server = WebServer(libraryStore: libStore, positionStore: posStore, highlightStore: HighlightStore(ephemeralByBook: [:]))
        let bookId = WebServer.bookId(for: path)

        let explicitTs: Double = 1_760_000_000_000
        let putBody = try JSONSerialization.data(withJSONObject: [
            "progress": 0.42,
            "chapterId": "ch2",
            "ratio": 0.5,
            "lastReadAt": explicitTs,
        ])
        let saveRes = await server.handle(HTTPRequest(method: "PUT", path: "/api/books/\(bookId)/position", query: [:], headers: [:], body: putBody))
        #expect(saveRes.status == 200)
        let saveObj = try Self.jsonDict(from: saveRes)
        #expect((saveObj["lastReadAt"] as? Double) == explicitTs)

        let libRes = await server.handle(HTTPRequest(method: "GET", path: "/api/library", query: [:], headers: [:], body: Data()))
        #expect(libRes.status == 200)
        let libObj = try Self.jsonDict(from: libRes)
        let books = libObj["books"] as? [[String: Any]] ?? []
        #expect((books.first?["lastReadAt"] as? Double) == explicitTs)

        // 3. 静态路由放行 /sw.js、/manifest.webmanifest、/icon.svg 并附带正确响应头
        let swRes = await server.handle(HTTPRequest(method: "GET", path: "/sw.js", query: [:], headers: [:], body: Data()))
        #expect(swRes.status == 200)
        #expect(swRes.headers["Service-Worker-Allowed"] == "/")
        let manifestRes = await server.handle(HTTPRequest(method: "GET", path: "/manifest.webmanifest", query: [:], headers: [:], body: Data()))
        #expect(manifestRes.status == 200)
        #expect((manifestRes.headers["Content-Type"] ?? "").contains("manifest+json"))
        let iconRes = await server.handle(HTTPRequest(method: "GET", path: "/icon.svg", query: [:], headers: [:], body: Data()))
        #expect(iconRes.status == 200)
    }
}

// zlib CLI 封装的纯函数部分：参数拼装、输出解析、代理与目录快照对比。
// 不启动真实子进程，也不访问网络。

@Suite("ZLibService") struct ZLibServiceTests {
    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    // MARK: 搜索结果解析

    @Test func decodesCompleteSearchResponse() throws {
        let json = """
        {"books":[{"id":"1234567","name":"Swift&nbsp;Book","hash":"abc","isbn":"9780000000000","url":"https://example.com/book/1234567","cover":"https://example.com/c.jpg","authors":["A","B"],"publisher":"Pub","year":"2024","language":"english","extension":"epub","size":"1.2 MB","rating":"4.5","quality":"2","description":"<p>Great <b>book</b> &amp; more</p>","download_url":"https://example.com/dl/1234567"}],"page":2,"total_pages":9}
        """
        let response = try ZLibHelpers.decodeSearchResponse(from: Data(json.utf8))
        #expect(response.page == 2)
        #expect(response.totalPages == 9)
        let book = try #require(response.books.first)
        #expect(book.id == "1234567")
        #expect(book.fileExtension == "epub")
        #expect(book.downloadURL == "https://example.com/dl/1234567")
        #expect(book.authorDisplay == "A、B")
        #expect(book.formatLabel == "EPUB")
        #expect(book.plainDescription == "Great book & more")
    }

    @Test func decodesSearchResponseWithMissingOptionalFields() throws {
        let json = #"{"books":[{"id":"1","name":"Only Name"}],"page":1,"total_pages":1}"#
        let response = try ZLibHelpers.decodeSearchResponse(from: Data(json.utf8))
        let book = try #require(response.books.first)
        #expect(book.cover == nil)
        #expect(book.fileExtension == nil)
        #expect(book.authorDisplay == "未知作者")
        #expect(book.formatLabel == "未知格式")
        #expect(book.plainDescription == nil)
    }

    @Test func decodesSearchResponseWithoutBooks() throws {
        let response = try ZLibHelpers.decodeSearchResponse(from: Data(#"{"books":null}"#.utf8))
        #expect(response.books.isEmpty)
        #expect(response.page == 1)
        #expect(response.totalPages == 1)
    }

    @Test func decodesSearchResponseSurroundedByNoise() throws {
        let noisy = "Checking mirror...\n" + #"{"books":[{"id":"42","name":"Noisy","extension":"pdf"}],"total_pages":1}"# + "\nDone.\n"
        let response = try ZLibHelpers.decodeSearchResponse(from: Data(noisy.utf8))
        #expect(response.books.map(\.id) == ["42"])
    }

    @Test func throwsInvalidOutputForGarbage() {
        #expect(throws: ZLibError.self) {
            _ = try ZLibHelpers.decodeSearchResponse(from: Data("not json at all".utf8))
        }
        #expect(throws: ZLibError.self) {
            _ = try ZLibHelpers.decodeSearchResponse(from: Data(#"{"books":[{"id":"1"}]}"#.utf8))
        }
    }

    // MARK: 额度解析

    @Test func parsesProfileWithANSICodesAndBoxDrawing() {
        // 模拟 `zlib profile` 的终端输出：方框字符 + 颜色转义码
        let output = "\u{1B}[1m┌──────────────────────┐\u{1B}[0m\n"
            + "\u{1B}[1m│  \u{1B}[0m\u{1B}[36mDaily Limit\u{1B}[0m\u{1B}[1m    \u{1B}[32m3 / 20\u{1B}[0m\u{1B}[1m  │\u{1B}[0m\n"
            + "\u{1B}[1m│  \u{1B}[0m\u{1B}[36mDownloads\u{1B}[0m\u{1B}[1m     \u{1B}[33mRemaining 17\u{1B}[0m\u{1B}[1m  │\u{1B}[0m\n"
            + "\u{1B}[1m└──────────────────────┘\u{1B}[0m\n"
        #expect(ZLibHelpers.parseProfile(output: output) == ZLibProfile(used: 3, total: 20, remaining: 17))
    }

    @Test func parsesProfileWithoutRemainingLine() {
        #expect(ZLibHelpers.parseProfile(output: "Download limit: 5/10") == ZLibProfile(used: 5, total: 10, remaining: 5))
        #expect(ZLibHelpers.parseProfile(output: "Quota 12 / 10") == ZLibProfile(used: 12, total: 10, remaining: 0))
        #expect(ZLibHelpers.parseProfile(output: "8 / 10\nremaining 2") == ZLibProfile(used: 8, total: 10, remaining: 2))
    }

    @Test func parseProfileReturnsNilWithoutQuota() {
        #expect(ZLibHelpers.parseProfile(output: "Nothing useful here") == nil)
    }

    // MARK: 参数拼装

    @Test func buildsSearchArguments() {
        #expect(ZLibHelpers.buildSearchArguments(query: "  swift  ", page: 2, count: 20, format: .all) == ["search", "swift", "--json", "-n", "20", "-p", "2"])
        #expect(ZLibHelpers.buildSearchArguments(query: "kafka", page: 1, count: 20, format: .epub) == ["search", "kafka", "--json", "-n", "20", "-p", "1", "--ext", "epub"])
        #expect(ZLibHelpers.buildSearchArguments(query: "kafka", page: 0, count: 0, format: .pdf) == ["search", "kafka", "--json", "-n", "1", "-p", "1", "--ext", "pdf"])
        #expect(ZLibFormatFilter.allCases.map(\.title) == ["全部", "EPUB", "PDF", "MOBI"])
        #expect(ZLibFormatFilter.allCases.map(\.cliExtension) == [nil, "epub", "pdf", "mobi"])
    }

    @Test func buildsDownloadArguments() {
        #expect(ZLibHelpers.buildDownloadArguments(bookId: "1234567", directory: "/Users/me/Downloads") == ["download", "1234567", "-d", "/Users/me/Downloads"])
    }

    // MARK: 代理与环境变量

    @Test func readsSystemProxyPreferringHTTPS() {
        #expect(ZLibHelpers.systemProxyURL(from: [
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: 7890,
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "10.0.0.2",
            kCFNetworkProxiesHTTPPort as String: 8080,
        ]) == "http://127.0.0.1:7890")
        #expect(ZLibHelpers.systemProxyURL(from: [
            kCFNetworkProxiesHTTPSEnable as String: 0,
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "10.0.0.2",
            kCFNetworkProxiesHTTPPort as String: 8080,
        ]) == "http://10.0.0.2:8080")
    }

    @Test func systemProxyIsNilWhenDisabledOrIncomplete() {
        #expect(ZLibHelpers.systemProxyURL(from: nil) == nil)
        #expect(ZLibHelpers.systemProxyURL(from: [:]) == nil)
        #expect(ZLibHelpers.systemProxyURL(from: [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPProxy as String: "10.0.0.2",
            kCFNetworkProxiesHTTPPort as String: 8080,
        ]) == nil)
        #expect(ZLibHelpers.systemProxyURL(from: [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "",
            kCFNetworkProxiesHTTPPort as String: 8080,
        ]) == nil)
    }

    @Test func buildsEnvironmentWithCustomProxy() {
        let environment = ZLibHelpers.buildEnvironment(base: ["PATH": "/usr/bin:/bin"], customProxy: " http://127.0.0.1:7890 ", systemProxy: "http://10.0.0.2:8080")
        let path = environment["PATH"] ?? ""
        #expect(path.hasPrefix(NSHomeDirectory() + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"))
        #expect(environment["HTTP_PROXY"] == "http://127.0.0.1:7890")
        #expect(environment["HTTPS_PROXY"] == "http://127.0.0.1:7890")
        #expect(environment["http_proxy"] == "http://127.0.0.1:7890")
        #expect(environment["https_proxy"] == "http://127.0.0.1:7890")
        #expect(environment["NO_PROXY"] == "127.0.0.1,localhost")
        #expect(environment["NO_COLOR"] == "1")
    }

    @Test func buildsEnvironmentFallingBackToSystemProxy() {
        let environment = ZLibHelpers.buildEnvironment(base: ["NO_PROXY": "example.com"], customProxy: "", systemProxy: "http://10.0.0.2:8080")
        #expect(environment["HTTPS_PROXY"] == "http://10.0.0.2:8080")
        #expect(environment["NO_PROXY"] == "example.com")
    }

    @Test func buildsEnvironmentWithoutAnyProxy() {
        let environment = ZLibHelpers.buildEnvironment(base: [:], customProxy: "  ", systemProxy: nil)
        #expect(environment["HTTP_PROXY"] == nil)
        #expect(environment["NO_PROXY"] == nil)
        #expect(environment["NO_COLOR"] == "1")
    }

    // MARK: 下载文件识别

    @Test func detectsAddedBookFile() {
        let before = ["old.epub": date(10)]
        let after = ["old.epub": date(10), "new.epub": date(20)]
        #expect(ZLibHelpers.detectNewBookFile(before: before, after: after, directory: "/tmp/dl") == "/tmp/dl/new.epub")
    }

    @Test func prefersBookExtensionAndNewestAmongAddedFiles() {
        let before: [String: Date] = [:]
        let after = ["notes.json": date(50), "b.pdf": date(20), "a.epub": date(30)]
        #expect(ZLibHelpers.detectNewBookFile(before: before, after: after, directory: "/tmp/dl") == "/tmp/dl/a.epub")
    }

    @Test func detectsUpdatedBookFile() {
        let before = ["book.epub": date(10)]
        let after = ["book.epub": date(30)]
        #expect(ZLibHelpers.detectNewBookFile(before: before, after: after, directory: "/tmp/dl") == "/tmp/dl/book.epub")
    }

    @Test func ignoresHiddenFiles() {
        let before = ["book.epub": date(10)]
        let after = ["book.epub": date(10), ".DS_Store": date(40)]
        #expect(ZLibHelpers.detectNewBookFile(before: before, after: after, directory: "/tmp/dl") == nil)

        let mixedBefore: [String: Date] = [:]
        let mixedAfter = [".DS_Store": date(90), "book.mobi": date(20)]
        #expect(ZLibHelpers.detectNewBookFile(before: mixedBefore, after: mixedAfter, directory: "/tmp/dl") == "/tmp/dl/book.mobi")
    }

    @Test func detectsNothingWhenDirectoryUnchanged() {
        let snapshot = ["book.epub": date(10)]
        #expect(ZLibHelpers.detectNewBookFile(before: snapshot, after: snapshot, directory: "/tmp/dl") == nil)
    }

    // MARK: 文本清理与失败归类

    @Test func stripsHTMLAndEntities() {
        #expect(ZLibHelpers.stripHTML("<p>Hello&nbsp;<b>World</b></p>\n  Next &amp; &lt;more&gt; &quot;q&quot; &#39;a&#39;") == "Hello World Next & <more> \"q\" 'a'")
        #expect(ZLibHelpers.stripHTML("plain text") == "plain text")
        #expect(ZLibHelpers.stripHTML("   ") == "")
    }

    @Test func stripsANSI() {
        #expect(ZLibHelpers.stripANSI("\u{1B}[31mError\u{1B}[0m \u{1B}[2Kdone") == "Error done")
        #expect(ZLibHelpers.stripANSI("no codes") == "no codes")
    }

    @Test func classifiesFailures() {
        #expect(ZLibHelpers.classifyFailure(exitCode: 1, stdout: "Request timed out", stderr: "") == .timeout)
        #expect(ZLibHelpers.classifyFailure(exitCode: 1, stdout: "", stderr: "ERROR: Timeout while connecting") == .timeout)
        #expect(ZLibHelpers.classifyFailure(exitCode: 1, stdout: "", stderr: "Not logged in. Run: zlib login") == .notLoggedIn)
        #expect(ZLibHelpers.classifyFailure(exitCode: 1, stdout: "401 Unauthorized", stderr: "") == .notLoggedIn)
        #expect(ZLibHelpers.classifyFailure(exitCode: 2, stdout: "", stderr: "\u{1B}[31mBook not found\u{1B}[0m\n") == .commandFailed(exitCode: 2, message: "Book not found"))
        #expect(ZLibHelpers.classifyFailure(exitCode: 3, stdout: "", stderr: "") == .commandFailed(exitCode: 3, message: "命令执行失败（退出码 3）"))
    }

    // MARK: 零终端配置包、登录脱敏与内置引擎路径

    @Test func buildsLoginArgumentsAndSanitizesSecrets() {
        #expect(
            ZLibHelpers.buildLoginArguments(email: " a@b.com ", password: "s3cr3t!", domain: " https://z-lib.sk ", useEAPI: true)
                == ["login", "--email", "a@b.com", "--password", "s3cr3t!", "--domain", "https://z-lib.sk", "--eapi"]
        )
        #expect(
            ZLibHelpers.buildLoginArguments(email: "a@b.com", password: "pw", domain: "   ", useEAPI: false)
                == ["login", "--email", "a@b.com", "--password", "pw"]
        )
        let redacted = ZLibHelpers.sanitizeSensitiveText("login failed for s3cr3t! on server", secrets: ["s3cr3t!", ""])
        #expect(redacted == "login failed for *** on server")
    }

    @Test func exportsAndImportsConfigBundleSafely() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("zlib-bundle-\(UUID().uuidString)", isDirectory: true)
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let dstDir = root.appendingPathComponent("dst", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try "{\"domain\":\"https://z-lib.sk\"}".write(to: srcDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{\"token\":\"abc\"}".write(to: srcDir.appendingPathComponent("session.json"), atomically: true, encoding: .utf8)
        try "ignored".write(to: srcDir.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)

        let data = try ZLibHelpers.exportConfigBundle(from: srcDir, proxyURL: " http://127.0.0.1:1082 ")
        let imported = try ZLibHelpers.importConfigBundle(data, to: dstDir)
        #expect(imported.importedFiles == ["config.json", "session.json"])
        #expect(imported.proxyURL == "http://127.0.0.1:1082")
        #expect(fm.fileExists(atPath: dstDir.appendingPathComponent("session.json").path))
        #expect(!fm.fileExists(atPath: dstDir.appendingPathComponent("secret.txt").path))

        // 拦截路径穿越与非白名单文件名
        let malicious = ZLibConfigBundle(version: 1, exportedAt: "", files: ["../evil.txt": "bad", "other.json": "bad"], proxyURL: nil)
        let maliciousData = try JSONEncoder().encode(malicious)
        #expect(throws: ZLibError.self) {
            _ = try ZLibHelpers.importConfigBundle(maliciousData, to: dstDir)
        }
    }

    @Test func resolvesBundledCLIPath() {
        let appURL = URL(fileURLWithPath: "/Applications/Gull.app")
        #expect(ZLibService.bundledCLIPath(bundleURL: appURL) == "/Applications/Gull.app/Contents/Helpers/zlib")
    }

    @Test @MainActor func throttlesPositionStoreUIRevisionDuringSubPercentScroll() {
        let store = PositionStore(ephemeralPositions: [:])
        let book = "/tmp/test-book.epub"

        // 首次记录必触发 uiRevision
        store.setPosition(ReadingPosition(progress: 0.101, chapterId: "c1", ratio: 0.1), for: book)
        #expect(store.revision == 1)
        #expect(store.uiRevision == 1)

        // 同一 10% 整数区间内微滚：revision 仍递增（供 WebServer），uiRevision 不变（避免侧栏 60fps 重绘）
        store.setPosition(ReadingPosition(progress: 0.102, chapterId: "c1", ratio: 0.12), for: book)
        store.setPosition(ReadingPosition(progress: 0.104, chapterId: "c1", ratio: 0.14), for: book)
        #expect(store.revision == 3)
        #expect(store.uiRevision == 1)

        // 跨过 11% 时触发 uiRevision
        store.setPosition(ReadingPosition(progress: 0.111, chapterId: "c1", ratio: 0.2), for: book)
        #expect(store.revision == 4)
        #expect(store.uiRevision == 2)

        // flush 同步未通知的微调
        store.setPosition(ReadingPosition(progress: 0.112, chapterId: "c1", ratio: 0.21), for: book)
        #expect(store.uiRevision == 2)
        store.flush()
        #expect(store.uiRevision == 3)
    }
}
