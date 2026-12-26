import XCTest
@testable import LocalReader

final class Reader240Tests: XCTestCase {
    func testReaderChapterScrubberNavigationAndPreview() {
        let toc = [
            TOCEntry(id: "c1", title: "第一章 起", depth: 0, locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0.0, absoluteUTF16: 0))),
            TOCEntry(id: "c2", title: "第二章 承", depth: 0, locator: .txt(TXTLocator(chapterIndex: 1, utf16Offset: 0, progression: 0.35, absoluteUTF16: 350))),
            TOCEntry(id: "c3", title: "第三章 转", depth: 0, locator: .txt(TXTLocator(chapterIndex: 2, utf16Offset: 0, progression: 0.72, absoluteUTF16: 720))),
        ]
        XCTAssertEqual(ReaderChapterScrubber.currentChapterIndex(in: toc, progression: 0.4), 1)
        XCTAssertEqual(ReaderChapterScrubber.previewTitle(in: toc, progression: 0.4), "第二章 承")
        XCTAssertEqual(ReaderChapterScrubber.adjacentChapter(in: toc, progression: 0.4, delta: 1)?.id, "c3")
        XCTAssertEqual(ReaderChapterScrubber.adjacentChapter(in: toc, progression: 0.4, delta: -1)?.id, "c1")
        XCTAssertNil(ReaderChapterScrubber.adjacentChapter(in: toc, progression: 0.0, delta: -1))
        XCTAssertNil(ReaderChapterScrubber.adjacentChapter(in: toc, progression: 0.95, delta: 1))
    }

    func testPDFColumnStepperFourQuadrantSequence() {
        let crop = CGRect(x: 0, y: 0, width: 600, height: 800)
        let q0 = PDFColumnStepper.rect(in: crop, quadrant: 0)
        let q1 = PDFColumnStepper.rect(in: crop, quadrant: 1)
        let q2 = PDFColumnStepper.rect(in: crop, quadrant: 2)
        let q3 = PDFColumnStepper.rect(in: crop, quadrant: 3)

        XCTAssertEqual(q0.minX, 0, accuracy: 0.001)
        XCTAssertGreaterThan(q2.minX, crop.midX * 0.7)
        XCTAssertGreaterThan(q0.minY, q1.minY)
        XCTAssertGreaterThan(q2.minY, q3.minY)

        XCTAssertEqual(PDFColumnStepper.step(currentQuadrant: 0, delta: 1).quadrant, 1)
        XCTAssertEqual(PDFColumnStepper.step(currentQuadrant: 0, delta: 1).pageDelta, 0)
        XCTAssertEqual(PDFColumnStepper.step(currentQuadrant: 3, delta: 1).quadrant, 0)
        XCTAssertEqual(PDFColumnStepper.step(currentQuadrant: 3, delta: 1).pageDelta, 1)
        XCTAssertEqual(PDFColumnStepper.step(currentQuadrant: 0, delta: -1).quadrant, 3)
        XCTAssertEqual(PDFColumnStepper.step(currentQuadrant: 0, delta: -1).pageDelta, -1)
    }

    func testQuoteCardRendererProducesValidImagesAcrossStyles() throws {
        for style in QuoteCardStyle.allCases {
            let image = try XCTUnwrap(QuoteCardRenderer.renderCard(
                quote: "阅读是在别人的思想里走一遭，再带着自己的光走出来。",
                note: "很好的摘录",
                bookTitle: "测试之书",
                author: "某作者",
                style: style
            ))
            XCTAssertEqual(image.size.width, QuoteCardRenderer.cardWidth, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(image.size.height, 1080)
        }
    }

    func testShelfAppearanceAndAutoScrollBackwardCompatibility() throws {
        let legacyShelf = #"{"mode":"grid","styles":{}}"#
        let decodedShelf = ShelfAppearance.decode(Data(legacyShelf.utf8))
        XCTAssertTrue(decodedShelf.showContinueReadingCard)

        let legacyPrefs = #"{"theme":"dark","fontSize":18}"#
        var prefs = try JSONDecoder().decode(ReaderPreferences.self, from: Data(legacyPrefs.utf8))
        XCTAssertEqual(prefs.autoScrollSpeed, 36, accuracy: 0.001)
        prefs.autoScrollSpeed = 500
        XCTAssertEqual(prefs.clamped().autoScrollSpeed, 140, accuracy: 0.001)
        prefs.autoScrollSpeed = 2
        XCTAssertEqual(prefs.clamped().autoScrollSpeed, 12, accuracy: 0.001)
    }
}
