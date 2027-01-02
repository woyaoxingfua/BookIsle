import PDFKit
import UIKit
import XCTest
@testable import LocalReader

final class Reader180Tests: XCTestCase {
    func testLooksLikeReadProgressFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lr-180-prog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let validURL = dir.appendingPathComponent("readProgress")
        try Data(#"{"P":0.5,"CI":12,"CL":88,"CP":0.25}"#.utf8).write(to: validURL)
        XCTAssertTrue(PureLibroImportService.looksLikeReadProgressFile(url: validURL))

        let txtURL = dir.appendingPathComponent("novel.txt")
        try Data(#"{"P":0.5,"CI":12}"#.utf8).write(to: txtURL)
        XCTAssertFalse(PureLibroImportService.looksLikeReadProgressFile(url: txtURL))

        let emptyJSON = dir.appendingPathComponent("readProgress.json")
        try Data("{}".utf8).write(to: emptyJSON)
        XCTAssertFalse(PureLibroImportService.looksLikeReadProgressFile(url: emptyJSON))

        let garbage = dir.appendingPathComponent("unknown")
        try Data("hello world".utf8).write(to: garbage)
        XCTAssertFalse(PureLibroImportService.looksLikeReadProgressFile(url: garbage))
    }

    func testPullDownBookmarkPolicy() {
        let size = CGSize(width: 390, height: 844)
        // Paged mode accepts upper half downward swipe outside left brightness edge
        XCTAssertTrue(ReaderPullDownBookmarkPolicy.accepts(
            start: CGPoint(x: 180, y: 180),
            size: size,
            velocity: CGPoint(x: 10, y: 400),
            scrolling: false
        ))
        // Rejects left brightness edge
        XCTAssertFalse(ReaderPullDownBookmarkPolicy.accepts(
            start: CGPoint(x: 10, y: 180),
            size: size,
            velocity: CGPoint(x: 0, y: 400),
            scrolling: false
        ))
        // Rejects lower half (reserved for swipe-up exit)
        XCTAssertFalse(ReaderPullDownBookmarkPolicy.accepts(
            start: CGPoint(x: 180, y: 500),
            size: size,
            velocity: CGPoint(x: 0, y: 400),
            scrolling: false
        ))
        // Scrolling mode only accepts top strip
        XCTAssertTrue(ReaderPullDownBookmarkPolicy.accepts(
            start: CGPoint(x: 180, y: 90),
            size: size,
            velocity: CGPoint(x: 0, y: 400),
            scrolling: true
        ))
        XCTAssertFalse(ReaderPullDownBookmarkPolicy.accepts(
            start: CGPoint(x: 180, y: 220),
            size: size,
            velocity: CGPoint(x: 0, y: 400),
            scrolling: true
        ))
        XCTAssertTrue(ReaderPullDownBookmarkPolicy.shouldToggle(translation: CGSize(width: 12, height: 64)))
        XCTAssertFalse(ReaderPullDownBookmarkPolicy.shouldToggle(translation: CGSize(width: 12, height: 30)))
    }

    func testLegacySearchTablesRetireAtomically() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-180-idx-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try AppDatabase(url: root.appendingPathComponent("library.sqlite"))
        let importer = BookImporter(paths: paths, database: db)
        let txtURL = root.appendingPathComponent("索引测试.txt")
        try Data("第一章 启程\n这是一段用来验证清除和重建全文索引的测试内容。".utf8).write(to: txtURL)
        let book = try await importer.importFile(at: txtURL)
        let saved = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 1, progression: 0.1))
        try db.saveProgress(bookId: book.id, locator: saved, progression: 0.1)
        try await db.dbQueue.write { connection in
            try connection.execute(sql: """
                CREATE TABLE search_segments(id INTEGER PRIMARY KEY, text TEXT);
                CREATE VIRTUAL TABLE search_fts USING fts5(text, content='search_segments', tokenize='trigram');
                CREATE TRIGGER search_segments_ai AFTER INSERT ON search_segments BEGIN
                    INSERT INTO search_fts(rowid,text) VALUES (new.id,new.text);
                END;
                INSERT INTO search_segments VALUES (1,'旧版副本');
                """)
        }
        try db.close()
        for _ in 0..<2 {
            let reopened = try AppDatabase(url: root.appendingPathComponent("library.sqlite"))
            try reopened.assertNoSearchCorpus()
            XCTAssertEqual(try reopened.book(id: book.id)?.title, book.title)
            XCTAssertEqual(try reopened.loadProgress(bookId: book.id)?.locator, saved)
            let hits = try await reopened.scanFile(paths.fileURL(named: book.fileName), book: book, query: "验证清除")
            XCTAssertEqual(hits.count, 1)
            try reopened.close()
        }

    }

    func testImportKeepsChaptersWithoutStoringCorpus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lr-180-noindex-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try AppDatabase(url: root.appendingPathComponent("library.sqlite"))
        let importer = BookImporter(paths: paths, database: db)
        let txtURL = root.appendingPathComponent("跳过索引.txt")
        try Data("第一章\n正文内容。".utf8).write(to: txtURL)
        let imported = try await importer.importFile(at: txtURL)
        try db.assertNoSearchCorpus()
        XCTAssertFalse(try db.chapters(bookId: imported.id).isEmpty)

        XCTAssertEqual(try db.bookCount(), 1)
    }

    func testExtractEmbeddedCoverFromPDF() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lr-180-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("sample.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 300))
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
        try data.write(to: pdfURL)

        let cover = await BookImporter.extractEmbeddedCover(for: .pdf, at: pdfURL)
        XCTAssertNotNil(cover)
    }
}
