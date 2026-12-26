import Foundation
import UIKit
import XCTest
@testable import LocalReader

final class TXTAbsoluteLocatorTests: XCTestCase {
    private func txt(_ locator: ReadingLocator?) throws -> TXTLocator {
        guard case let .txt(value)? = locator else { throw LibraryError.emptyFile }
        return value
    }

    func testLegacyDecodingAndUnsupportedVersions() throws {
        let old = #"{"chapterIndex":0,"utf16Offset":1,"progression":0.25}"#
        let legacy = try JSONDecoder().decode(TXTLocator.self, from: Data(old.utf8))
        XCTAssertTrue(legacy.isLegacy)
        XCTAssertNil(legacy.currentAbsoluteUTF16)
        let reencoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any]
        XCTAssertEqual(reencoded?.count, 3)

        let chapter = TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: 4)
        let resolver = TXTAnchorResolver(normalizedText: "甲乙丙丁", chapters: [chapter])
        XCTAssertEqual(resolver.resolve(.txt(legacy)), .verified(absoluteUTF16: 1, evidence: .chapterAndProgress))
        for extra in [#""absoluteUTF16":1,"normalizationVersion":99"#, #""absoluteUTF16":1"#,
                      #""normalizationVersion":1"#, #""absoluteUTF16":-1,"normalizationVersion":1"#] {
            let json = String(old.dropLast()) + "," + extra + "}"
            let decoded = try JSONDecoder().decode(TXTLocator.self, from: Data(json.utf8))
            XCTAssertNil(decoded.currentAbsoluteUTF16)
            XCTAssertFalse(decoded.isLegacy)
            XCTAssertEqual(resolver.resolve(.txt(decoded)), .needsConfirmation(.incompatibleLocator))
        }
    }

    func testLastPageAndHighlightEvidenceSurviveNewChapterRules() throws {
        let resolver = TXTAnchorResolver(normalizedText: "甲😀乙丙", chapters: [])
        let last = ReadingLocator.txt(TXTLocator(chapterIndex: 9, utf16Offset: 0, progression: 1, absoluteUTF16: 3))
        let restored = try ReadingLocator.decode(last.encoded())
        XCTAssertEqual(try txt(restored).normalizationVersion, 1)
        XCTAssertEqual(resolver.resolve(restored), .verified(absoluteUTF16: 3, evidence: .absolute))
        let splitPair = TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 1, absoluteUTF16: 2)
        XCTAssertEqual(resolver.resolve(.txt(splitPair)), .needsConfirmation(.invalidPosition))

        let anchor = TXTLocator(chapterIndex: 4, utf16Offset: 0, progression: 0.2, absoluteUTF16: 1)
        let highlight = Highlight(bookId: "test", locator: .txt(anchor), quote: "😀乙",
                                  txtRangeStart: 1, txtRangeEnd: 4)
        XCTAssertEqual(resolver.resolve(highlight: highlight),
                       .verified(absoluteUTF16: 1, evidence: .highlightRangeAndQuote))
        let mismatched = TXTLocator(chapterIndex: 4, utf16Offset: 0, progression: 0.2, absoluteUTF16: 3)
        let other = Highlight(bookId: "test", locator: .txt(mismatched), quote: "😀乙",
                              txtRangeStart: 1, txtRangeEnd: 4)
        XCTAssertEqual(resolver.resolve(highlight: other), .needsConfirmation(.unverifiedHighlight))
    }

    func testNewAndLegacySegmentHitsUseOriginalUTF16AcrossFTSAndLike() throws {
        let input = "作者：测试\r\n第一章 起点\r\n甲😀乙\r\n第二章 长文\r\n" +
            String(repeating: "长", count: 910) + "😀星河样本。星河样本。"
        let parsed = try TXTParser.parse(data: Data(input.utf8), fileName: "测试.txt")
        let text = parsed.text as NSString
        let expected = [text.range(of: "星河").location, text.range(of: "星河", options: .backwards).location]
        let chapter = try XCTUnwrap(parsed.chapters.last)
        XCTAssertGreaterThan(chapter.startUTF16, 0)
        XCTAssertGreaterThan(expected[0] - chapter.startUTF16, 800)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let db = try AppDatabase(url: url.appendingPathComponent("test.sqlite"))
        defer { try? db.close() }
        for id in ["legacy", "current"] {
            let segments = try parsed.segments.map { segment -> SearchSegment in
                let origin = try txt(segment.locator)
                XCTAssertEqual(origin.currentAbsoluteUTF16,
                               parsed.chapters[origin.chapterIndex].startUTF16 + origin.utf16Offset)
                guard id == "legacy" else { return segment }
                let old = TXTLocator(chapterIndex: origin.chapterIndex, utf16Offset: origin.utf16Offset,
                                     progression: origin.progression)
                return SearchSegment(title: segment.title, text: segment.text, locator: .txt(old))
            }
            let book = Book(id: id, title: id, author: "", format: .txt, fileHash: id, fileName: id + ".txt",
                            fileSize: Int64(input.utf8.count), coverPath: nil, addedAt: Date(),
                            lastOpenedAt: nil, progression: 0)
            try db.insertImportedBook(book: book, chapters: parsed.chapters, segments: segments)
            for term in ["星河", "星河样本"] {
                let hits = try db.searchContent(query: term, bookId: id)
                XCTAssertEqual(hits.count, 2)
                for (hit, offset) in zip(hits, expected) {
                    let match = try txt(hit.locator)
                    XCTAssertEqual(match.currentAbsoluteUTF16, offset)
                    XCTAssertEqual(match.utf16Offset, offset - chapter.startUTF16)
                    XCTAssertEqual(match.progression, Double(offset) / Double(text.length))
                }
                let limited = try db.searchContent(query: term, bookId: id, limit: 1)
                XCTAssertEqual(limited.count, 1)
            }
            let saved = ReadingLocator.txt(TXTLocator(chapterIndex: chapter.index, utf16Offset: 0,
                                                      progression: 1, absoluteUTF16: chapter.startUTF16))
            try db.saveProgress(bookId: id, locator: saved, progression: 1)
            try db.addBookmark(Bookmark(bookId: id, locator: saved, title: "末页"))
            XCTAssertEqual(try db.loadProgress(bookId: id)?.locator, saved)
            XCTAssertEqual(try db.bookmarks(bookId: id).first?.locator, saved)
            let first = try XCTUnwrap(try db.searchContent(query: "星河", bookId: id).first?.locator)
            try db.addHighlight(Highlight(bookId: id, locator: first, quote: "星河",
                                          txtRangeStart: expected[0], txtRangeEnd: expected[0] + 2))
            XCTAssertEqual(try db.highlights(bookId: id).first?.locator, first)
        }
    }

    @MainActor
    func testBookmarkMatchingPrefersVisibleOriginalRangeAfterRechaptering() {
        let center = ReaderCommandCenter()
        center.currentTXTChapterIndex = 4
        center.currentTXTChapterRangeUTF16 = 10..<50
        center.currentTXTAbsoluteRangeUTF16 = 210..<250
        let current = ReadingLocator.txt(TXTLocator(chapterIndex: 4, utf16Offset: 10,
                                                    progression: 0.21, absoluteUTF16: 210))
        func bookmark(_ index: Int, _ absolute: Int?) -> Bookmark {
            let value = TXTLocator(chapterIndex: index, utf16Offset: 15, progression: 0.22, absoluteUTF16: absolute)
            return Bookmark(bookId: "test", locator: .txt(value), title: "书签")
        }
        let stale = bookmark(4, 250)
        let moved = bookmark(1, 220)
        let legacy = bookmark(4, nil)
        XCTAssertEqual(center.matchingBookmark(at: current, in: [stale, moved])?.id, moved.id)
        XCTAssertEqual(center.matchingBookmark(at: current, in: [legacy])?.id, legacy.id)
    }

    @MainActor
    func testReaderUsesAbsoluteForCustomChaptersLastPageSelectionsAndScroll() throws {
        let first = "第一章 起点\n" + String(repeating: "这一行用于定位。\n", count: 220)
        let text = first + "第二章 继续\n" + String(repeating: "接下来的内容。\n", count: 150)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let chapters = TXTChapterDetector.detect(in: text, config: .default).chapters
        let center = ReaderCommandCenter()
        let target = first.utf16.count + 25
        let saved = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0,
                                                  progression: 1, absoluteUTF16: target))
        let controller = TXTReaderViewController(
            fileURL: url, chapters: chapters, initialLocator: saved, preferences: ReaderPreferences(pageTurnMode: .instant),
            center: center, onProgress: { _, _, _, _ in }, onSelection: { _ in }, onToggleChrome: {},
            chapterConfig: TXTChapterRuleConfig(mode: .fixedLength, fixedLength: 300)
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        XCTAssertTrue(NSLocationInRange(target, try XCTUnwrap(controller.debugCurrentPageRange)))
        XCTAssertGreaterThan(center.toc.count, 2)
        for entry in center.toc {
            let anchor = try txt(entry.locator)
            XCTAssertNotNil(anchor.currentAbsoluteUTF16)
        }
        controller.debugTurnPage(by: controller.debugPageCount)
        let last = try txt(center.currentLocator)
        XCTAssertEqual(last.progression, 1)
        XCTAssertEqual(last.currentAbsoluteUTF16, controller.debugCurrentPageRange?.location)
        controller.updateRules(chapterConfig: .default, renderRules: [])
        controller.debugJump(to: saved)
        XCTAssertTrue(NSLocationInRange(target, try XCTUnwrap(controller.debugCurrentPageRange)))
        controller.debugJump(to: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 1)))
        XCTAssertEqual(controller.debugCurrentPageIndex, 0)
        controller.debugBeginCrossPageSelection(fromOriginalRange: NSRange(location: 7, length: 2))
        let mark = try XCTUnwrap(controller.debugCompleteCrossPageSelection(
            toOriginalRange: NSRange(location: target, length: 2)))
        XCTAssertEqual(try txt(mark.locator).currentAbsoluteUTF16, 7)
        XCTAssertEqual(mark.txtRangeEnd, target + 2)
        var scrolling = controller.preferencesForTesting
        scrolling.pageTurnMode = .verticalScroll
        controller.update(preferences: scrolling)
        controller.view.layoutIfNeeded()
        controller.debugScrollVerticalBy(1200)
        let visible = try XCTUnwrap(controller.debugVisibleOriginalOffset)
        XCTAssertGreaterThan(visible, 0)
        XCTAssertEqual(try txt(center.currentLocator).currentAbsoluteUTF16, visible)
        controller.debugScrollVerticalBy(100000)
        let atEnd = try txt(center.currentLocator)
        XCTAssertEqual(atEnd.progression, 1)
        XCTAssertEqual(atEnd.currentAbsoluteUTF16, controller.debugVisibleOriginalOffset)
        controller.debugScrollVerticalBy(-1200)
        XCTAssertLessThan(try txt(center.currentLocator).progression, 1)
    }
}
