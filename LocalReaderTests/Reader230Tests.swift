import XCTest
@testable import LocalReader

final class Reader230Tests: XCTestCase {
    func testReaderPreferencesNewDefaultsAndBackwardCompatibility() throws {
        let legacyJSON = #"{"theme":"paper","fontSize":20}"#
        let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.readerOrientation, .system)
        XCTAssertEqual(decoded.pdfDisplayLayoutMode, .fitWidthScroll)
        XCTAssertTrue(decoded.pdfWarmPaperFilter)

        var custom = decoded
        custom.readerOrientation = .landscape
        custom.pdfDisplayLayoutMode = .textReflow
        custom.pdfWarmPaperFilter = false
        let data = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(ReaderPreferences.self, from: data)
        XCTAssertEqual(roundTrip.readerOrientation, .landscape)
        XCTAssertEqual(roundTrip.pdfDisplayLayoutMode, .textReflow)
        XCTAssertFalse(roundTrip.pdfWarmPaperFilter)
    }

    func testPDFReflowExtractorJoinsSoftWrapsAndPreservesParagraphs() {
        let raw = """
        第一章 导言
        这是一段被PDF按固定列宽
        硬换行的长句子，应该拼接成
        完整段落。

        第二段开始了！下一行如果
        存在英文断词 exam-
        ple 也应自动连接。
        """
        let clean = PDFReflowExtractor.extractCleanText(from: raw)
        XCTAssertTrue(clean.contains("第一章 导言\n\n"))
        XCTAssertTrue(clean.contains("这是一段被PDF按固定列宽硬换行的长句子，应该拼接成完整段落。"))
        XCTAssertTrue(clean.contains("example"))
        XCTAssertEqual(PDFReflowExtractor.extractCleanText(from: "   \n  "), PDFReflowExtractor.emptyPlaceholder)
        XCTAssertEqual(PDFReflowExtractor.extractCleanText(from: nil), PDFReflowExtractor.emptyPlaceholder)
    }

    func testPDFViewportStepperOverlapAndBoundaries() {
        // 视口 800，总高 2000，默认 15% 重叠 -> 步长 680
        let first = PDFViewportStepper.nextScrollOffsetY(currentY: 0, contentHeight: 2000, viewportHeight: 800, delta: 1)
        XCTAssertEqual(first ?? -1, 680, accuracy: 0.001)

        // 接近底部时钳制到 maxOffset = 1200
        let clamped = PDFViewportStepper.nextScrollOffsetY(currentY: 680, contentHeight: 2000, viewportHeight: 800, delta: 1)
        XCTAssertEqual(clamped ?? -1, 1200, accuracy: 0.001)

        // 已在底部 -> 返回 nil 触发翻到下一页/完读
        XCTAssertNil(PDFViewportStepper.nextScrollOffsetY(currentY: 1196, contentHeight: 2000, viewportHeight: 800, delta: 1))

        // 反向步进
        let back = PDFViewportStepper.nextScrollOffsetY(currentY: 1000, contentHeight: 2000, viewportHeight: 800, delta: -1)
        XCTAssertEqual(back ?? -1, 320, accuracy: 0.001)

        // 已在顶部 -> 返回 nil
        XCTAssertNil(PDFViewportStepper.nextScrollOffsetY(currentY: 2, contentHeight: 2000, viewportHeight: 800, delta: -1))
    }

    @MainActor
    func testTXTReaderTriggersBookEndCallbackAtFinalPage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lr-end-\(UUID().uuidString).txt")
        try "短文本。\n\n只有这一页。".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let center = ReaderCommandCenter()
        var reachedEndCount = 0
        center.onReachBookEnd = { reachedEndCount += 1 }

        let vc = TXTReaderViewController(
            fileURL: url,
            chapters: [],
            initialLocator: nil,
            preferences: ReaderPreferences(),
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {},
            chapterConfig: TXTChapterRuleConfig(),
            renderRules: [],
            fontManager: nil,
            blockIndex: nil
        )
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        vc.view.layoutIfNeeded()

        let exp = expectation(description: "wait for TXT load")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)

        let totalPages = max(vc.debugPageCount, 1)
        for _ in 0..<(totalPages + 1) {
            vc.debugTurnPage(by: 1)
        }
        XCTAssertGreaterThanOrEqual(reachedEndCount, 1)
    }

    func testCustomPageCurlClearsScreenCompletelyAtCompletion() {
        let width: CGFloat = 393
        let fwdStart = TXTPageCurlTransitionView.layoutMetrics(width: width, progress: 0, forward: true)
        XCTAssertEqual(fwdStart.foldX, width, accuracy: 0.001)
        XCTAssertEqual(fwdStart.backWidth, 0, accuracy: 0.001)

        let fwdMid = TXTPageCurlTransitionView.layoutMetrics(width: width, progress: 0.5, forward: true)
        XCTAssertEqual(fwdMid.foldX, width * 0.5, accuracy: 0.001)
        XCTAssertGreaterThan(fwdMid.backWidth, 0)

        let fwdEnd = TXTPageCurlTransitionView.layoutMetrics(width: width, progress: 1.0, forward: true)
        XCTAssertEqual(fwdEnd.foldX, 0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(fwdEnd.backMinX + fwdEnd.backWidth, 0.001)

        let revEnd = TXTPageCurlTransitionView.layoutMetrics(width: width, progress: 1.0, forward: false)
        XCTAssertEqual(revEnd.foldX, width, accuracy: 0.001)
        XCTAssertEqual(revEnd.backWidth, 0, accuracy: 0.001)
    }

    @MainActor
    func testMarkOpenedUpdatesInMemoryRecentSortOrder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lr-recent-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AppEnvironment(paths: paths)
        let older = Book(
            id: "older-book",
            title: "旧书",
            author: "作者A",
            format: .txt,
            fileHash: "h-older",
            fileName: "older.txt",
            fileSize: 100,
            coverPath: nil,
            addedAt: Date(timeIntervalSince1970: 1_000),
            lastOpenedAt: nil,
            progression: 0.1
        )
        let newer = Book(
            id: "newer-book",
            title: "新书",
            author: "作者B",
            format: .txt,
            fileHash: "h-newer",
            fileName: "newer.txt",
            fileSize: 100,
            coverPath: nil,
            addedAt: Date(timeIntervalSince1970: 2_000),
            lastOpenedAt: nil,
            progression: 0.1
        )
        try env.database.insertImportedBook(book: older, chapters: [], segments: [])
        try env.database.insertImportedBook(book: newer, chapters: [], segments: [])
        env.reloadBooks()

        XCTAssertEqual(
            LibraryQuery.apply(books: env.books, sort: .recent, filter: .all).map(\.id),
            ["newer-book", "older-book"]
        )

        let openedAt = Date(timeIntervalSince1970: 5_000)
        env.markOpened(older, at: openedAt)

        XCTAssertEqual(env.books.first(where: { $0.id == "older-book" })?.lastOpenedAt, openedAt)
        XCTAssertEqual(
            LibraryQuery.apply(books: env.books, sort: .recent, filter: .all).map(\.id),
            ["older-book", "newer-book"]
        )
    }
}
