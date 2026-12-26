import CoreFoundation
import CryptoKit
import Foundation
import XCTest
@testable import LocalReader

final class TXTAppendReviewTests: XCTestCase {
    private func review(_ original: Data) throws -> TXTAppendReview {
        let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        return try TXTAppendReview(original: original, expectedOriginalHash: hash, chapters: [])
    }

    private func chapter(_ index: Int, _ start: Int, _ length: Int) -> TXTChapter {
        TXTChapter(index: index, title: "测试", startUTF16: start, lengthUTF16: length)
    }

    private func legacy(_ index: Int, _ offset: Int, _ progression: Double) -> ReadingLocator {
        .txt(TXTLocator(chapterIndex: index, utf16Offset: offset, progression: progression))
    }

    func testNormalizedTextIsDistinctFromFileIdentity() throws {
        let original = Data("\u{FEFF}甲\r\n乙\r丙\u{0000}😀".utf8)
        let comparison = try review(original)
        let normalized = "甲\n乙\n丙😀"
        let utf16 = Data([0xFF, 0xFE]) + (try XCTUnwrap(normalized.data(using: .utf16LittleEndian)))
        XCTAssertEqual(try comparison.compare(incoming: original).outcome, .identicalFile)
        let same = try comparison.compare(incoming: utf16)
        XCTAssertNotEqual(same.originalHash, same.incomingHash)
        XCTAssertEqual(same.outcome, .identicalText)
        XCTAssertEqual(same.originalUTF16, 7)
        XCTAssertNil(same.appendedUTF16)
        let more = try comparison.compare(incoming: Data((normalized + "续😀").utf8))
        XCTAssertEqual(more.outcome, .appendCandidate)
        XCTAssertEqual(more.appendedUTF16, 7..<10)
    }

    func testLegacyEncodingsUseExistingTXTDecoder() throws {
        let simplified = """
        作者：测试作者

        第一章 开始
        春江潮水连海平，海上明月共潮生。

        第二章 继续
        这里是第二章的内容，包含独特词语：星河样本。
        """
        let traditional = "第一章 開始\n這是繁體中文測試。"
        for (text, encoding) in [(simplified, TXTParser.chineseEncoding(.GB_18030_2000)),
                                 (traditional, TXTParser.chineseEncoding(.big5))] {
            let data = try XCTUnwrap(text.data(using: encoding))
            let comparison = try review(data)
            XCTAssertEqual(try comparison.compare(incoming: Data(text.utf8)).outcome, .identicalText)
            let update = try comparison.compare(incoming: Data((text + "新").utf8))
            XCTAssertEqual(update.appendedUTF16?.lowerBound, text.utf16.count)
        }
    }

    func testPartialMatchesAndEmptyAdditionsDoNotQualify() throws {
        let comparison = try review(Data("第一章\n甲，乙。".utf8))
        XCTAssertEqual(try comparison.compare(incoming: Data("第一章\n甲".utf8)).outcome, .shorter)
        let changed = try comparison.compare(incoming: Data("第一章\n甲，乙！补充。".utf8))
        XCTAssertEqual(changed.outcome, .changedPrefix(firstDifferenceUTF16: 7))
        XCTAssertNil(changed.appendedUTF16)
        let whitespace = try comparison.compare(incoming: Data("第一章\n甲，乙。\r\n\t　 ".utf8))
        XCTAssertEqual(whitespace.outcome, .whitespaceOnly)
        XCTAssertNil(whitespace.appendedUTF16)
        XCTAssertEqual(try comparison.compare(incoming: Data("第一章\n甲，乙。续".utf8)).outcome,
                       .appendCandidate)
    }

    func testUTF16NotCanonicalStringEqualityAndNoGraphemeRounding() throws {
        let composed = "😀\u{00E9}"
        let decomposed = "😀e\u{0301}"
        XCTAssertEqual(composed, decomposed)
        let comparison = try review(Data(composed.utf8))
        XCTAssertEqual(try comparison.compare(incoming: Data((decomposed + "续").utf8)).outcome,
                       .changedPrefix(firstDifferenceUTF16: 2))
        XCTAssertEqual(try comparison.compare(incoming: Data("😁é续".utf8)).outcome,
                       .changedPrefix(firstDifferenceUTF16: 1))
        let combining = try review(Data("甲e".utf8))
        XCTAssertEqual(try combining.compare(incoming: Data("甲e\u{0301}续".utf8)).appendedUTF16, 2..<4)
    }

    func testCrossesBlockIndexThresholdWithoutChangingTheOldCoordinate() throws {
        let old = String(repeating: "甲", count: 32766) + "e\u{0301}"
        let new = old + "😀"
        let oldData = Data(old.utf8), newData = Data(new.utf8)
        XCTAssertLessThan(oldData.count, 96 * 1024)
        XCTAssertGreaterThan(newData.count, 96 * 1024)
        XCTAssertNil(TXTBlockIndex.build(data: oldData, normalized: old))
        let index = try XCTUnwrap(TXTBlockIndex.build(data: newData, normalized: new))
        let comparison = try review(oldData).compare(incoming: newData)
        let range = try XCTUnwrap(comparison.appendedUTF16)
        XCTAssertEqual(range, 32768..<32770)
        XCTAssertEqual(index.cuts.last?.utf16, range.upperBound)
        XCTAssertEqual((new as NSString).substring(from: range.lowerBound), "😀")
    }

    func testRefusesDamagedOriginalAndUnusableInput() throws {
        XCTAssertThrowsError(try TXTAppendReview(original: Data("甲".utf8), expectedOriginalHash: "bad",
                                                 chapters: [])) { error in
            guard case TXTAppendReview.ReviewError.originalHashMismatch = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertThrowsError(try review(Data()))
        XCTAssertThrowsError(try review(Data("\n\t ".utf8)))
        let comparison = try review(Data("甲".utf8))
        XCTAssertThrowsError(try comparison.compare(incoming: Data()))
        XCTAssertThrowsError(try comparison.compare(incoming: Data([0, 1, 2, 3, 255, 254, 253, 252])))
    }

    func testOldLocationRebasesByCodeUnitEvenIfChaptersChange() throws {
        let original = String(repeating: "甲", count: 10000)
        let old = TXTAnchorResolver(normalizedText: original,
                                    chapters: [chapter(0, 0, 6000), chapter(1, 6000, 4000)])
        let saved = try ReadingLocator.decode(legacy(1, 800, 0.68).encoded())
        XCTAssertEqual(old.resolve(saved), .verified(absoluteUTF16: 6800, evidence: .chapterAndProgress))
        XCTAssertEqual(old.resolve(legacy(1, 3999, 0.9999)),
                       .verified(absoluteUTF16: 9999, evidence: .chapterAndProgress))
        let incoming = TXTAnchorResolver(normalizedText: original + String(repeating: "乙", count: 2500),
                                         chapters: [chapter(0, 0, 6500), chapter(1, 6500, 6000)])
        let remapped = try XCTUnwrap(incoming.locator(at: 6800))
        XCTAssertEqual(remapped, TXTLocator(chapterIndex: 1, utf16Offset: 300, progression: 0.544,
                                            absoluteUTF16: 6800))
        XCTAssertEqual(incoming.locator(at: 6500)?.chapterIndex, 1)
        XCTAssertEqual(incoming.locator(at: 10000)?.utf16Offset, 3500)
        XCTAssertNil(incoming.locator(at: 12500))
    }

    func testAmbiguousOldLocatorsNeverFallBackToPercentage() {
        let resolver = TXTAnchorResolver(normalizedText: "甲乙丙丁", chapters: [chapter(0, 0, 4)])
        XCTAssertEqual(resolver.resolve(nil), .unread)
        XCTAssertEqual(resolver.resolve(.pdf(PDFLocator(pageIndex: 0, progression: 0))),
                       .needsConfirmation(.incompatibleLocator))
        XCTAssertEqual(resolver.resolve(legacy(0, 2, 1)), .needsConfirmation(.possibleLastPage))
        XCTAssertEqual(resolver.resolve(legacy(0, 2, 1), absoluteUTF16: 2),
                       .verified(absoluteUTF16: 2, evidence: .absolute))
        XCTAssertEqual(resolver.resolve(legacy(0, 2, 0.25)), .needsConfirmation(.inconsistentProgress))
        XCTAssertEqual(resolver.resolve(legacy(0, 2, 0.5.nextUp)), .needsConfirmation(.inconsistentProgress))
        XCTAssertEqual(resolver.resolve(legacy(1, 0, 0.5)), .needsConfirmation(.unverifiedChapter))
        XCTAssertEqual(resolver.resolve(legacy(0, .max, 0.5)), .needsConfirmation(.unverifiedChapter))
        XCTAssertEqual(resolver.resolve(legacy(0, 0, .nan)), .needsConfirmation(.invalidPosition))
    }

    func testInvalidTablesMetadataAndSurrogateBoundaries() {
        let text = "序😀甲乙"
        let resolver = TXTAnchorResolver(normalizedText: text, chapters: [chapter(0, 1, 4)])
        XCTAssertNil(resolver.locator(at: 0))
        XCTAssertNil(resolver.locator(at: 2))
        XCTAssertEqual(resolver.resolve(legacy(0, 1, 0.4)), .needsConfirmation(.invalidPosition))
        XCTAssertEqual(resolver.resolve(legacy(0, 0, 0.2), absoluteUTF16: .max),
                       .needsConfirmation(.invalidPosition))
        XCTAssertEqual(resolver.resolve(legacy(0, 0, 0.2)),
                       .verified(absoluteUTF16: 1, evidence: .chapterAndProgress))
        for table in [[chapter(0, 1, .max)], [chapter(0, -1, 6)], [chapter(0, 0, 2), chapter(1, 2, 3)],
                      [chapter(0, 0, 3), chapter(1, 1, 4)], [chapter(0, 0, 3), chapter(0, 3, 2)]] {
            let bad = TXTAnchorResolver(normalizedText: text, chapters: table)
            XCTAssertNil(bad.locator(at: 1))
            XCTAssertEqual(bad.resolve(legacy(0, 1, 0.2)), .needsConfirmation(.unverifiedChapter))
        }
    }

    func testCrossChapterHighlightNeedsExactQuoteAndRange() {
        let resolver = TXTAnchorResolver(normalizedText: "前😀甲乙后",
                                         chapters: [chapter(0, 0, 3), chapter(1, 3, 3)])
        var mark = Highlight(bookId: "test", locator: legacy(0, 1, 1.0 / 6.0),
                             quote: "😀甲乙", txtRangeStart: 1, txtRangeEnd: 5)
        XCTAssertEqual(resolver.resolve(highlight: mark),
                       .verified(absoluteUTF16: 1, evidence: .highlightRangeAndQuote))
        mark.quote = "😀甲丙"
        XCTAssertEqual(resolver.resolve(highlight: mark), .needsConfirmation(.unverifiedHighlight))
        mark.quote = "😀甲乙"
        mark.txtRangeEnd = Int.max
        XCTAssertEqual(resolver.resolve(highlight: mark), .needsConfirmation(.unverifiedHighlight))
    }
}
