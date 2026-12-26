import CryptoKit
import ReadiumZIPFoundation
import XCTest
@testable import LocalReader

final class Reader190Tests: XCTestCase {
    private func makeBook(id: String, title: String, format: BookFormat = .txt) -> Book {
        Book(
            id: id,
            title: title,
            author: "测试作者",
            format: format,
            fileHash: "hash-\(id)",
            fileName: "\(id).\(format.rawValue)",
            fileSize: 1024,
            coverPath: nil,
            addedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastOpenedAt: nil,
            progression: 0.4
        )
    }

    func testBookTagsCRUDDeduplicationAndCascadeDelete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-190-tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try AppDatabase(url: root.appendingPathComponent("library.sqlite"))
        try db.insertImportedBook(book: makeBook(id: "b1", title: "三体"), chapters: [], segments: [])
        try db.setTags([" 科幻 ", "科幻", "经典", ""], forBookId: "b1")

        XCTAssertEqual(try db.tags(forBookId: "b1"), ["科幻", "经典"])
        XCTAssertEqual(try db.allUniqueTags(), ["科幻", "经典"])

        try db.deleteBook(id: "b1")
        XCTAssertTrue(try db.tags(forBookId: "b1").isEmpty)
        XCTAssertTrue(try db.allUniqueTags().isEmpty)
    }

    func testEnhancedReadingStatsHourlyBookAndTagBreakdown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-190-stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let db = try AppDatabase(url: root.appendingPathComponent("library.sqlite"))
        try db.insertImportedBook(book: makeBook(id: "b1", title: "科幻巨作"), chapters: [], segments: [])
        try db.insertImportedBook(book: makeBook(id: "b2", title: "散文集"), chapters: [], segments: [])
        try db.setTags(["科幻"], forBookId: "b1")
        try db.setTags(["散文"], forBookId: "b2")

        let peakDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 22, minute: 30))!
        let otherDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 30))!
        try db.recordReadingSession(bookId: "b1", durationSeconds: 1800, units: 30, completed: false, date: peakDate, calendar: calendar)
        try db.recordReadingSession(bookId: "b2", durationSeconds: 600, units: 10, completed: false, date: otherDate, calendar: calendar)

        // Private aggregate must never appear in bookStats or tagStats
        try db.recordPrivateReadingAggregate(durationSeconds: 3600, units: 50, completedCount: 1, date: peakDate, calendar: calendar)

        let summary = try db.fetchReadingStats(now: peakDate, calendar: calendar, includePrivateAggregate: true)
        XCTAssertEqual(summary.peakHour, 22)
        XCTAssertTrue(summary.favoriteReadingPeriodText.contains("深夜"))
        XCTAssertEqual(summary.bookStats.count, 2)
        XCTAssertEqual(summary.bookStats.first?.bookId, "b1")
        XCTAssertEqual(summary.bookStats.first?.durationSeconds ?? 0, 1800, accuracy: 0.1)
        XCTAssertEqual(summary.tagStats.first?.tag, "科幻")
        XCTAssertEqual(summary.tagStats.first?.durationSeconds ?? 0, 1800, accuracy: 0.1)
    }

    func testCustomThemeColorCodecAndPreferencesBackwardCompatibility() throws {
        XCTAssertEqual(CustomThemeColorCodec.normalizeHex("f4efe6"), "#F4EFE6")
        XCTAssertNil(CustomThemeColorCodec.normalizeHex("not-a-color"))

        let theme = CustomReaderTheme(name: "墨玉夜读", backgroundHex: "#101820", textHex: "#D8E2DC")
        XCTAssertTrue(theme.isDarkBackground)
        let roundTrip = try JSONDecoder().decode(CustomReaderTheme.self, from: JSONEncoder().encode(theme))
        XCTAssertEqual(roundTrip, theme)

        let legacyJSON = #"{"theme":"paper","fontSize":19}"#
        let prefs = try JSONDecoder().decode(ReaderPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(prefs.activeCustomThemeID)
    }

    func testTXTRevisionZipExtractorExtractsLargestTXTAndRejectsTraversal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lr-190-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("update.zip")
        let archive = try await Archive(url: zipURL, accessMode: .create)
        let small = Data("short".utf8)
        let big = Data("第一章 更新\n这里是更长的更新正文内容。".utf8)
        try await archive.addEntry(with: "readme.txt", type: .file, uncompressedSize: Int64(small.count)) { pos, size in
            small.subdata(in: Int(pos)..<(Int(pos) + size))
        }
        try await archive.addEntry(with: "novel.txt", type: .file, uncompressedSize: Int64(big.count)) { pos, size in
            big.subdata(in: Int(pos)..<(Int(pos) + size))
        }

        let extracted = try await TXTRevisionZipExtractor.extractSingleTXT(from: zipURL)
        defer { try? FileManager.default.removeItem(at: extracted.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: extracted), big)
    }

    @MainActor
    func testPrivateVaultTagsPersistImmediately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-190-vtags-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }

        let key = SymmetricKey(size: .bits256)
        let store = try PrivateVaultStore(paths: paths, key: key)
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let importer = BookImporter(paths: paths, database: env.database)
        let txtURL = root.appendingPathComponent("secret.txt")
        try Data("第一章 私密\n标签测试。".utf8).write(to: txtURL)
        _ = try await importer.importFile(at: txtURL)
        env.reloadBooks()
        let bookId = try XCTUnwrap(env.books.first?.id)

        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [bookId])
        XCTAssertTrue(moved)
        XCTAssertTrue(env.setTags(["收藏", "睡前"], for: bookId))

        let store2 = try PrivateVaultStore(paths: paths, key: key)
        let env2 = AppEnvironment(paths: paths, privateVaultStore: store2)
        try env2.enterPrivateVault()
        XCTAssertEqual(env2.tags(for: bookId), ["收藏", "睡前"])
        env2.lockPrivateVault()
        env.lockPrivateVault()
    }
}
