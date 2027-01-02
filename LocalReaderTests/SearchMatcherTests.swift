import XCTest
@testable import LocalReader

final class SearchMatcherTests: XCTestCase {
    func testUnicodeAndLiteralTerms() throws {
        for (text, term, location, length) in [
            ("A😀中文B", "😀中", 1, 3), ("👨‍👩‍👧‍👦全家福", "全家福", 11, 3),
            ("Hi 😀 你好 world", "你好", 6, 2), ("AbC", "bc", 1, 2), ("a%_*", "%_", 1, 2)
        ] {
            XCTAssertEqual(try SearchMatcher(term).matches(in: text as NSString, limit: 10),
                           [NSRange(location: location, length: length)])
        }
        XCTAssertTrue(try SearchMatcher(" ").matches(in: "abc", limit: 1).isEmpty)
    }

    func testWindowOwnershipAndChapterOffsets() async throws {
        let text = String(repeating: "甲", count: 32767) + "😀春江潮" + String(repeating: "春江潮", count: 9)
        let source = TXTSearchSource(source: TXTSource(text: text), chapters: [
            TXTChapter(index: 0, title: "前", startUTF16: 0, lengthUTF16: 32769),
            TXTChapter(index: 1, title: "后", startUTF16: 32769, lengthUTF16: 30)
        ])
        var offsets: [Int] = []
        try await source.scan(matcher: SearchMatcher("😀春江潮"), limit: 20) { _, _, locator in
            if case let .txt(mark) = locator { offsets.append(try XCTUnwrap(mark.currentAbsoluteUTF16)) }
        }
        XCTAssertEqual(offsets, [32767])
        offsets = []
        try await source.scan(matcher: SearchMatcher("春江潮"), limit: 20) { _, _, locator in
            if case let .txt(mark) = locator { offsets.append(mark.utf16Offset) }
        }
        XCTAssertEqual(offsets, Array(stride(from: 0, to: 30, by: 3)))
    }

    func testMappedTXTFirstHitAndNoMatch() async throws {
        let prefix = String(repeating: "甲", count: 32767)
        let text = prefix + "春江潮" + String(repeating: "乙", count: 320000)
        let bytes = Data(text.utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let index = try XCTUnwrap(TXTBlockIndex.build(data: bytes, normalized: text))
        let source = try TXTSource(url: file, index: index)
        XCTAssertNotNil(source.index)
        let scan = TXTSearchSource(source: source, chapters: [])
        for term in ["春江潮", "江", "不存在"] {
            let start = ContinuousClock.now
            var hits: [Int] = []
            try await scan.scan(matcher: SearchMatcher(term), limit: 100) { _, _, locator in
                if case let .txt(target) = locator {
                    hits.append(try XCTUnwrap(target.currentAbsoluteUTF16))
                    print("MappedTXT bytes=\(bytes.count) first=\(start.duration(to: .now))")
                }
            }
            XCTAssertEqual(hits, term == "不存在" ? [] : [term == "江" ? 32768 : 32767])
            print("MappedTXT hits=\(hits.count) complete=\(start.duration(to: .now))")
        }
    }

    func testCancellationStopsAfterFirstBatch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(String(repeating: "春江潮", count: 30000).utf8).write(to: file)
        let book = Book(id: "cancel", title: "样本", author: "", format: .txt, fileHash: "",
                        fileName: file.lastPathComponent, fileSize: 0, coverPath: nil, addedAt: Date(),
                        lastOpenedAt: nil, progression: 0)
        let task = Task {
            var received = 0
            do {
                _ = try await SearchEngine.scan(SearchDocument(book: book, url: file),
                                                matcher: SearchMatcher("春"), limit: 500) { batch in
                    received += batch.count
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                XCTFail("已取消的搜索不应继续完成")
            } catch is CancellationError {}
            return received
        }
        let received = try await task.value
        XCTAssertEqual(received, 1)
    }

    func testSourceScanStartsWithoutStoredText() async throws {
        let urls = try await DemoFixtureBuilder.buildAll()
        for (ext, term) in [("txt", "灯塔"), ("pdf", "北极星"), ("epub", "石板路")] {
            let url = try XCTUnwrap(urls.first { $0.pathExtension == ext })
            let book = Book(id: ext, title: "合成", author: "", format: try XCTUnwrap(BookFormat(rawValue: ext)),
                            fileHash: "test", fileName: url.lastPathComponent, fileSize: 0,
                            coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0)
            var batches: [[SearchHit]] = []
            let result = try await SearchEngine.scan(SearchDocument(book: book, url: url),
                                                     matcher: SearchMatcher(term), limit: 5) { batches.append($0) }
            XCTAssertTrue(result.hasText)
            XCTAssertEqual(batches.first?.count, 1)
            XCTAssertNotNil(batches.first?.first?.locator)
        }
    }
}

extension AppDatabase {
    func assertNoSearchCorpus(file: StaticString = #filePath, line: UInt = #line) throws {
        try dbQueue.read { db in
            for table in ["search_segments", "search_fts"] {
                XCTAssertFalse(try db.tableExists(table), file: file, line: line)
            }
        }
    }

    func scanFile(_ url: URL, book: Book, query: String, limit: Int = 500) async throws -> [SearchHit] {
        var hits: [SearchHit] = []
        _ = try await SearchEngine.scan(searchDocument(for: book, url: url),
                                        matcher: SearchMatcher(query), limit: limit) { hits += $0 }
        return hits
    }
}

@MainActor
extension AppEnvironment {
    func scanBooks(_ query: String, bookId: String? = nil) async throws -> [SearchHit] {
        var hits: [SearchHit] = []
        for book in books where bookId == nil || book.id == bookId {
            _ = try await searchLibrary.scan(book, matcher: SearchMatcher(query), limit: 500) { hits += $0 }
        }
        return hits
    }
}
