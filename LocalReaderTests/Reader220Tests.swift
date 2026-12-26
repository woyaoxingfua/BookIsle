import XCTest
@testable import LocalReader

final class Reader220Tests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReader220Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeDatabase() throws -> AppDatabase {
        let dbURL = tempDir.appendingPathComponent("library.sqlite")
        return try AppDatabase(url: dbURL)
    }

    private func insertBook(_ db: AppDatabase, id: String, title: String, format: BookFormat = .txt) throws {
        let book = Book(
            id: id,
            title: title,
            author: "测试作者",
            format: format,
            fileHash: UUID().uuidString,
            fileName: "\(id).\(format.rawValue)",
            fileSize: 1024,
            coverPath: nil,
            addedAt: Date(),
            lastOpenedAt: nil,
            progression: 0.25
        )
        try db.insertImportedBook(book: book, chapters: [], segments: [])
    }

    func testActiveReadingTimerNormalAndBackgroundGapIgnored() {
        var timer = ActiveReadingTimer()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        timer.startOrResume(at: start)
        // 正常前台阅读 120 秒后切后台
        timer.pause(at: start.addingTimeInterval(120))
        // 模拟后台锁屏 5 小时（18000 秒）后回到前台
        timer.startOrResume(at: start.addingTimeInterval(18_120))
        // 再阅读 90 秒后退出
        let total = timer.finish(at: start.addingTimeInterval(18_210))

        XCTAssertEqual(total, 210, accuracy: 0.001)
    }

    func testActiveReadingTimerUnattendedCapAndInteractionRefresh() {
        var unattended = ActiveReadingTimer()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        unattended.startOrResume(at: start)
        // 无任何翻页/交互，挂机 2 小时，应封顶在 600 秒
        let capped = unattended.finish(at: start.addingTimeInterval(7_200))
        XCTAssertEqual(capped, ActiveReadingTimer.maxUnattendedSegmentSeconds, accuracy: 0.001)

        var interactive = ActiveReadingTimer()
        interactive.startOrResume(at: start)
        interactive.recordInteraction(at: start.addingTimeInterval(300))
        interactive.recordInteraction(at: start.addingTimeInterval(600))
        interactive.recordInteraction(at: start.addingTimeInterval(900))
        let total = interactive.finish(at: start.addingTimeInterval(1_050))
        XCTAssertEqual(total, 1_050, accuracy: 0.001)
    }

    func testDailyReadingDetailsAndResetStats() throws {
        let db = try makeDatabase()
        try insertBook(db, id: "book-a", title: "甲书", format: .txt)
        try insertBook(db, id: "book-b", title: "乙书", format: .epub)

        let calendar = Calendar(identifier: .gregorian)
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 10))!
        let day2 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 21))!
        let day1Key = ReadingStatsClock.dayKey(for: day1, calendar: calendar)

        try db.recordReadingSession(bookId: "book-a", durationSeconds: 300, units: 10, completed: false, date: day1, calendar: calendar)
        try db.recordReadingSession(bookId: "book-a", durationSeconds: 600, units: 20, completed: true, date: day1, calendar: calendar)
        try db.recordReadingSession(bookId: "book-b", durationSeconds: 1200, units: 30, completed: false, date: day1, calendar: calendar)
        try db.recordReadingSession(bookId: "book-b", durationSeconds: 180, units: 5, completed: false, date: day2, calendar: calendar)
        try db.recordPrivateReadingAggregate(durationSeconds: 240, units: 8, completedCount: 1, date: day1, calendar: calendar)

        let details = try db.fetchDailyReadingDetails(dayKey: day1Key)
        XCTAssertEqual(details.count, 2)
        XCTAssertEqual(details[0].bookId, "book-b")
        XCTAssertEqual(details[0].durationSeconds, 1200, accuracy: 0.001)
        XCTAssertEqual(details[0].sessionCount, 1)
        XCTAssertEqual(details[1].bookId, "book-a")
        XCTAssertEqual(details[1].durationSeconds, 900, accuracy: 0.001)
        XCTAssertEqual(details[1].sessionCount, 2)

        try db.resetReadingStats()
        let summaryAfter = try db.fetchReadingStats(now: day1, calendar: calendar, includePrivateAggregate: true)
        XCTAssertEqual(summaryAfter.totalDurationSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(summaryAfter.todayDurationSeconds, 0, accuracy: 0.001)
        XCTAssertEqual(summaryAfter.privateDurationSeconds, 0, accuracy: 0.001)
        XCTAssertTrue(summaryAfter.completedBooks.isEmpty)
        XCTAssertTrue(try db.fetchDailyReadingDetails(dayKey: day1Key).isEmpty)
    }
}
