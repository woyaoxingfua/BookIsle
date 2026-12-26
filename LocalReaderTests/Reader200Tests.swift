import XCTest
@testable import LocalReader

final class Reader200Tests: XCTestCase {
    func testGenericExternalProgressJSONKeys() throws {
        let legacyJSON = #"{"P":0.42,"CI":3,"CL":120,"CP":0.5}"#
        let p1 = try JSONDecoder().decode(PureLibroReadProgress.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(p1.overallProgression, 0.42)
        XCTAssertEqual(p1.chapterIndex, 3)
        XCTAssertEqual(p1.chapterLocation, 120)

        let genericJSON = #"{"progress":0.75,"chapterIndex":8,"charOffset":240,"chapterProgress":0.6}"#
        let p2 = try JSONDecoder().decode(PureLibroReadProgress.self, from: Data(genericJSON.utf8))
        XCTAssertEqual(p2.overallProgression, 0.75)
        XCTAssertEqual(p2.chapterIndex, 8)
        XCTAssertEqual(p2.chapterLocation, 240)
        XCTAssertEqual(p2.chapterProgression, 0.6)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lr-200-prog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let genericFile = dir.appendingPathComponent("progress.json")
        try Data(genericJSON.utf8).write(to: genericFile)
        XCTAssertTrue(PureLibroImportService.looksLikeReadProgressFile(url: genericFile))
    }

    func testGlobalNotesHubReturnsHighlightsAndBookmarks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-200-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try AppDatabase(url: root.appendingPathComponent("library.sqlite"))
        let book = Book(
            id: "b1", title: "测试之书", author: "作者", format: .txt,
            fileHash: "h1", fileName: "b1.txt", fileSize: 100,
            coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0.2
        )
        try db.insertImportedBook(book: book, chapters: [], segments: [])
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0.2, absoluteUTF16: 0))
        try db.addBookmark(Bookmark(bookId: "b1", locator: locator, title: "第一章", excerpt: "书签摘录"))
        try db.addHighlight(
            Highlight(
                bookId: "b1", locator: locator, quote: "划线原文",
                color: .yellow, note: "我的想法",
                txtRangeStart: 0, txtRangeEnd: 4, pdfRects: nil, style: .highlight
            )
        )

        let items = try db.fetchAllGlobalNotes()
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items.contains(where: { $0.kind == .highlight && $0.quote == "划线原文" && $0.note == "我的想法" }))
        XCTAssertTrue(items.contains(where: { $0.kind == .bookmark && $0.quote == "书签摘录" }))
    }

    @MainActor
    func testPermanentTXTBatchReplaceUpdatesFileAndPreservesMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-200-rw-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = AppEnvironment(paths: paths)
        let importer = BookImporter(paths: paths, database: env.database)
        let txtURL = root.appendingPathComponent("replace.txt")
        try Data("第一章 启程\n【广告水印】你好世界。【广告水印】再见。".utf8).write(to: txtURL)
        let book = try await importer.importFile(at: txtURL)
        env.reloadBooks()
        XCTAssertTrue(env.setTags(["净化测试"], for: book.id))
        XCTAssertTrue(env.setBookPinned(bookId: book.id, pinned: true))

        let preview = try env.previewPermanentTXTReplace(book: book, find: "【广告水印】", replace: "", isRegex: false)
        XCTAssertEqual(preview.matchCount, 2)

        let count = await env.commitPermanentTXTReplace(book: book, find: "【广告水印】", replace: "", isRegex: false)
        XCTAssertEqual(count, 2)

        let updated = try XCTUnwrap(env.books.first(where: { $0.id == book.id }))
        XCTAssertTrue(updated.isPinned)
        XCTAssertEqual(env.tags(for: book.id), ["净化测试"])
        let onDisk = try String(contentsOf: try env.readerFileURL(for: updated), encoding: .utf8)
        XCTAssertFalse(onDisk.contains("【广告水印】"))
        XCTAssertTrue(onDisk.contains("你好世界。再见。"))
    }

    func testReadingGoalAndStreakCalculations() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
        let dMinus1 = ReadingStatsClock.dayKey(for: calendar.date(byAdding: .day, value: -1, to: today)!, calendar: calendar)
        let dMinus2 = ReadingStatsClock.dayKey(for: calendar.date(byAdding: .day, value: -2, to: today)!, calendar: calendar)
        let dMinus5 = ReadingStatsClock.dayKey(for: calendar.date(byAdding: .day, value: -5, to: today)!, calendar: calendar)
        let dMinus6 = ReadingStatsClock.dayKey(for: calendar.date(byAdding: .day, value: -6, to: today)!, calendar: calendar)
        let dMinus7 = ReadingStatsClock.dayKey(for: calendar.date(byAdding: .day, value: -7, to: today)!, calendar: calendar)
        let dMinus8 = ReadingStatsClock.dayKey(for: calendar.date(byAdding: .day, value: -8, to: today)!, calendar: calendar)

        var summary = ReadingStatsSummary()
        summary.todayDurationSeconds = 900 // 15 min
        summary.dailyDurationSeconds = [
            dMinus1: 1800,
            dMinus2: 2400,
            dMinus5: 1800,
            dMinus6: 1800,
            dMinus7: 1800,
            dMinus8: 600,
        ]
        // Today unread, yesterday & day-2 read -> current streak = 2
        XCTAssertEqual(summary.currentStreakDays(now: today, calendar: calendar), 2)
        // Longest run: d-8, d-7, d-6, d-5 = 4
        XCTAssertEqual(summary.longestStreakDays(calendar: calendar), 4)
        XCTAssertEqual(summary.todayGoalProgress(goalMinutes: 30), 0.5, accuracy: 0.001)
        XCTAssertEqual(summary.goalAchievedDays(goalMinutes: 30), 5)

        let todayKey = ReadingStatsClock.dayKey(for: today, calendar: calendar)
        summary.dailyDurationSeconds[todayKey] = 1800
        XCTAssertEqual(summary.currentStreakDays(now: today, calendar: calendar), 3)
    }
}
