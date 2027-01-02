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
            if case let .txt(mark) = locator { offsets.append(mark.absoluteUTF16!) }
        }
        XCTAssertEqual(offsets, [32767])
        offsets = []
        try await source.scan(matcher: SearchMatcher("春江潮"), limit: 20) { _, _, locator in
            if case let .txt(mark) = locator { offsets.append(mark.utf16Offset) }
        }
        XCTAssertEqual(offsets, Array(stride(from: 0, to: 30, by: 3)))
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
