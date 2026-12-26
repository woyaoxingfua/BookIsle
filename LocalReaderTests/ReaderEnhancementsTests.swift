import CryptoKit
import XCTest
@testable import LocalReader

final class ReaderEnhancementsTests: XCTestCase {
    private func makeBook(
        id: String,
        title: String,
        author: String = "测试作者",
        format: BookFormat = .txt,
        fileSize: Int64 = 1024,
        addedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        lastOpenedAt: Date? = nil,
        progression: Double = 0,
        isPinned: Bool = false
    ) -> Book {
        Book(
            id: id,
            title: title,
            author: author,
            format: format,
            fileHash: "hash-\(id)",
            fileName: "\(id).\(format.rawValue)",
            fileSize: fileSize,
            coverPath: nil,
            addedAt: addedAt,
            lastOpenedAt: lastOpenedAt,
            progression: progression,
            isPinned: isPinned
        )
    }

    func testReaderPreferencesNewFieldsDefaultsAndClamping() {
        var prefs = ReaderPreferences()
        XCTAssertTrue(prefs.showReaderHeader)
        XCTAssertTrue(prefs.showReaderFooter)
        XCTAssertEqual(prefs.nightDimOpacity, 0, accuracy: 0.0001)
        XCTAssertFalse(prefs.nightWarmFilter)
        XCTAssertEqual(prefs.autoTurnIntervalSeconds, 8, accuracy: 0.0001)

        prefs.nightDimOpacity = 0.95
        prefs.autoTurnIntervalSeconds = 120
        var clamped = prefs.clamped()
        XCTAssertEqual(clamped.nightDimOpacity, 0.65, accuracy: 0.0001)
        XCTAssertEqual(clamped.autoTurnIntervalSeconds, 60, accuracy: 0.0001)

        prefs.nightDimOpacity = -0.3
        prefs.autoTurnIntervalSeconds = 0.5
        clamped = prefs.clamped()
        XCTAssertEqual(clamped.nightDimOpacity, 0, accuracy: 0.0001)
        XCTAssertEqual(clamped.autoTurnIntervalSeconds, 2, accuracy: 0.0001)
    }

    func testReaderPreferencesBackwardCompatibleDecode() throws {
        let legacyJSON = """
        {
          "theme": "sepia",
          "fontSize": 20,
          "lineSpacing": 8,
          "horizontalPadding": 22,
          "paragraphSpacing": 6,
          "firstLineIndent": true,
          "textAlignment": "justify",
          "fontFamily": "serif",
          "epubEnhancedLayout": true,
          "pageTurnTapPreset": "classic",
          "pageTurnMode": "coverSmooth",
          "chineseConversion": "none",
          "pdfAutoCropWhitespace": false,
          "pdfNightInvertFilter": false
        }
        """
        let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.theme, .sepia)
        XCTAssertEqual(decoded.fontSize, 20, accuracy: 0.0001)
        XCTAssertTrue(decoded.showReaderHeader)
        XCTAssertTrue(decoded.showReaderFooter)
        XCTAssertEqual(decoded.nightDimOpacity, 0, accuracy: 0.0001)
        XCTAssertFalse(decoded.nightWarmFilter)
        XCTAssertEqual(decoded.autoTurnIntervalSeconds, 8, accuracy: 0.0001)
    }

    func testBookBackwardCompatibleDecodeDefaultsIsPinnedFalse() throws {
        let legacyBook = makeBook(id: "legacy", title: "旧书")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyBook)) as! [String: Any]
        object.removeValue(forKey: "isPinned")
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(Book.self, from: data)
        XCTAssertEqual(decoded.id, "legacy")
        XCTAssertFalse(decoded.isPinned)
    }

    func testDatabaseMigrationAndMetadataAndPinPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lr-enhance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.sqlite")
        let db = try AppDatabase(url: dbURL)
        let book = makeBook(id: "b1", title: "原始书名", author: "原作者", isPinned: false)
        try db.insertImportedBook(book: book, chapters: [], segments: [])

        try db.updateBookMetadata(id: "b1", title: "  新书名  ", author: "  新作者 ")
        try db.setBookPinned(id: "b1", pinned: true)

        let reloaded = try db.book(id: "b1")
        XCTAssertEqual(reloaded?.title, "新书名")
        XCTAssertEqual(reloaded?.author, "新作者")
        XCTAssertEqual(reloaded?.isPinned, true)

        XCTAssertThrowsError(try db.updateBookMetadata(id: "b1", title: "   ", author: "作者"))
    }

    @MainActor
    func testLibraryQueryPinnedBooksAlwaysFirst() {
        let olderPinned = makeBook(
            id: "pinned",
            title: "Z置顶旧书",
            addedAt: Date(timeIntervalSince1970: 100),
            lastOpenedAt: Date(timeIntervalSince1970: 100),
            progression: 0.1,
            isPinned: true
        )
        let newerNormal = makeBook(
            id: "normal",
            title: "A最新普通书",
            addedAt: Date(timeIntervalSince1970: 999),
            lastOpenedAt: Date(timeIntervalSince1970: 999),
            progression: 0.9,
            isPinned: false
        )
        let books = [newerNormal, olderPinned]

        for sort in LibrarySortOption.allCases {
            let sorted = LibraryQuery.apply(books: books, sort: sort, filter: .all)
            XCTAssertEqual(sorted.first?.id, "pinned", "置顶书籍在 \(sort.rawValue) 排序下必须排第一")
        }
    }

    func testDuplicateBookDetectorGroupsTitleAndSize() {
        let t1 = makeBook(id: "t1", title: "《三体》.txt", fileSize: 1000)
        let t2 = makeBook(id: "t2", title: "三体", fileSize: 2048)
        let s1 = makeBook(id: "s1", title: "甲书", format: .epub, fileSize: 50_000)
        let s2 = makeBook(id: "s2", title: "乙书", format: .epub, fileSize: 50_000)
        let unique = makeBook(id: "u1", title: "独立书", format: .pdf, fileSize: 77_777)

        let groups = DuplicateBookDetector.detect(in: [t1, t2, s1, s2, unique])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first(where: { $0.reason == "同名书籍" })?.books.map(\.id), ["t1", "t2"])
        XCTAssertEqual(groups.first(where: { $0.reason == "相同格式与大小" })?.books.map(\.id), ["s1", "s2"])

        XCTAssertTrue(DuplicateBookDetector.detect(in: [t1, unique]).isEmpty)
    }

    func testTOCFilterHelperFilteringOrderAndCurrentChapter() {
        let entries = [
            TOCEntry(id: "c0", title: "序章", depth: 0, locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0))),
            TOCEntry(id: "c1", title: "第一章 启程", depth: 0, locator: .txt(TXTLocator(chapterIndex: 1, utf16Offset: 0, progression: 0.3, absoluteUTF16: 100))),
            TOCEntry(id: "c2", title: "第二章 远航", depth: 0, locator: .txt(TXTLocator(chapterIndex: 2, utf16Offset: 0, progression: 0.7, absoluteUTF16: 200))),
        ]

        XCTAssertEqual(TOCFilterHelper.filterAndOrder(entries: entries, query: "", reversed: true).map(\.id), ["c2", "c1", "c0"])
        XCTAssertEqual(TOCFilterHelper.filterAndOrder(entries: entries, query: "启程", reversed: false).map(\.id), ["c1"])
        XCTAssertEqual(TOCFilterHelper.currentEntryID(in: entries, chapterIndex: 2, currentTitle: "不匹配标题"), "c2")
        XCTAssertEqual(TOCFilterHelper.currentEntryID(in: entries, chapterIndex: nil, currentTitle: "第一章 启程"), "c1")
    }

    @MainActor
    func testPrivateVaultPinAndMetadataPersistImmediately() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-vault-meta-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }

        let key = SymmetricKey(size: .bits256)
        let store = try PrivateVaultStore(paths: paths, key: key)
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let importer = BookImporter(paths: paths, database: env.database)
        let txtURL = root.appendingPathComponent("private-sample.txt")
        try Data("第一章 测试\n你好世界。".utf8).write(to: txtURL)
        _ = try await importer.importFile(at: txtURL)
        env.reloadBooks()
        let importedID = try XCTUnwrap(env.books.first?.id)

        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [importedID])
        XCTAssertTrue(moved)

        XCTAssertTrue(env.updateBookMetadata(bookId: importedID, title: "私密新名", author: "私密作者"))
        XCTAssertTrue(env.setBookPinned(bookId: importedID, pinned: true))

        // 重新实例化并解锁私密库，验证置顶与改名已立即加密落盘（无需先锁库）
        let store2 = try PrivateVaultStore(paths: paths, key: key)
        let env2 = AppEnvironment(paths: paths, privateVaultStore: store2)
        try env2.enterPrivateVault()
        let reopened = env2.books.first(where: { $0.id == importedID })
        XCTAssertEqual(reopened?.title, "私密新名")
        XCTAssertEqual(reopened?.author, "私密作者")
        XCTAssertEqual(reopened?.isPinned, true)
        env2.lockPrivateVault()
        env.lockPrivateVault()
    }
}
