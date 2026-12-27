import CryptoKit
import Foundation
import SQLite3
import XCTest
@testable import LocalReader

final class TXTAppendDatabaseTests: XCTestCase {
    private struct Fixture {
        let db: AppDatabase
        let url: URL
        let book: Book
        let original: Data
        let text: String

        @discardableResult
        func apply(_ data: Data) throws -> Book {
            try db.applyTXTAppend(book: book, original: original, incoming: data,
                                  fileName: "updated.txt", coverPath: "retained.jpg")
        }

        func preview(_ data: Data) throws -> TXTAppendPreview {
            try db.validateTXTAppend(book: book, original: original, incoming: data)
        }

        func snapshot() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(XCTUnwrap(db.exportBookBundle(id: book.id)))
        }
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func fixture(_ text: String, chapters: [TXTChapter]? = nil) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppendDB-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let url = root.appendingPathComponent("db.sqlite")
        let db = try AppDatabase(url: url)
        addTeardownBlock {
            try? db.close()
            try? FileManager.default.removeItem(at: root)
        }
        let bytes = Data(text.utf8)
        let parsed = try TXTParser.parse(data: bytes, fileName: "书.txt")
        let hash = digest(bytes)
        let book = Book(
            id: "target", title: "保留原名", author: "原作者", format: .txt,
            fileHash: hash, fileName: "\(hash).txt", fileSize: Int64(bytes.count),
            coverPath: "\(hash).jpg", coverRecipe: .generated(hash: hash),
            addedAt: Date(timeIntervalSince1970: 100), lastOpenedAt: nil, progression: 0
        )
        try db.insertImportedBook(book: book, chapters: chapters ?? parsed.chapters, segments: parsed.segments,
                                  txtIndex: TXTBlockIndex.build(data: bytes, normalized: parsed.text))
        return Fixture(db: db, url: url, book: book, original: bytes, text: parsed.text)
    }

    private func txt(_ locator: ReadingLocator?, file: StaticString = #filePath, line: UInt = #line) throws -> TXTLocator {
        guard case .txt(let target)? = locator else {
            XCTFail("Missing TXT locator", file: file, line: line)
            throw TXTAppendDatabaseError.uncertainProgress
        }
        return target
    }

    private func verifyFailure(
        _ fixture: Fixture, _ incoming: Data, _ expected: TXTAppendDatabaseError,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let before = try fixture.snapshot()
        XCTAssertThrowsError(try fixture.preview(incoming), file: file, line: line) {
            XCTAssertEqual($0 as? TXTAppendDatabaseError, expected, file: file, line: line)
        }
        XCTAssertThrowsError(try fixture.apply(incoming), file: file, line: line) {
            XCTAssertEqual($0 as? TXTAppendDatabaseError, expected, file: file, line: line)
        }
        XCTAssertEqual(try fixture.snapshot(), before, file: file, line: line)
    }

    func testRebasesAcrossChapterChangesAndKeepsIdentityHistoryAndAnnotations() throws {
        let prefix = String(repeating: "甲", count: 6499) + "\n第二章 雨\n"
        let old = prefix + String(repeating: "乙", count: 10000 - prefix.utf16.count)
        let tail = "\n第三章 晴\n新增检索样本"
        let new = old + tail + String(repeating: "丙", count: 2500 - tail.utf16.count)
        let bytes = Data(new.utf8)
        let f = try fixture(old, chapters: [
            TXTChapter(index: 0, title: "旧章一", startUTF16: 0, lengthUTF16: 6000),
            TXTChapter(index: 1, title: "旧章二", startUTF16: 6000, lengthUTF16: 4000)
        ])
        let db = f.db, id = f.book.id
        let collection = try db.createCollection(name: "连载")
        try db.addBooks([id], toCollection: collection.id)
        try db.recordReadingSession(bookId: id, durationSeconds: 90, units: 100, completed: true)
        let progress = ReadingLocator.txt(TXTLocator(chapterIndex: 1, utf16Offset: 800, progression: 0.68))
        try db.saveProgress(bookId: id, locator: progress, progression: progress.progression, markOpened: true)
        let mark = Bookmark(bookId: id, locator: progress, title: "雨", excerpt: "乙乙")
        try db.addBookmark(mark)
        let range = NSRange(location: 5998, length: 510)
        let quote = (old as NSString).substring(with: range)
        let highlight = Highlight(
            bookId: id, locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 5998, progression: 0.5998)),
            quote: quote, color: .green, note: "跨章笔记", txtRangeStart: 5998, txtRangeEnd: 6508, style: .underline
        )
        try db.addHighlight(highlight)

        let saved = try XCTUnwrap(db.exportBookBundle(id: id))
        let before = try f.snapshot()
        let preview = try f.preview(bytes)
        XCTAssertEqual(try f.snapshot(), before)
        XCTAssertEqual(preview.currentAbsoluteUTF16, 6800)
        XCTAssertEqual(preview.appendedLocator.currentAbsoluteUTF16, 10000)
        XCTAssertEqual(preview.previousChapterCount, 2)
        XCTAssertEqual(preview.incomingChapterCount, 3)
        let result = try f.apply(bytes)
        XCTAssertEqual(result.id, id)
        XCTAssertEqual(result.title, f.book.title)
        XCTAssertEqual(result.author, f.book.author)
        XCTAssertEqual(result.addedAt, saved.book.addedAt)
        XCTAssertEqual(result.lastOpenedAt, saved.book.lastOpenedAt)
        XCTAssertEqual(result.coverRecipe, f.book.coverRecipe)
        XCTAssertEqual(result.coverPath, "retained.jpg")
        XCTAssertEqual(result.fileName, "updated.txt")
        XCTAssertEqual(result.fileHash, digest(bytes))
        XCTAssertNil(try db.book(hash: f.book.fileHash))
        XCTAssertEqual(result.fileSize, Int64(bytes.count))
        XCTAssertEqual(result.txtAppendStartUTF16, 10000)
        XCTAssertEqual(result.progression, 0.544)
        XCTAssertEqual(try db.bookIDs(inCollection: collection.id), [id])
        let stats = try db.fetchReadingStats()
        XCTAssertEqual(stats.totalDurationSeconds, 90)
        XCTAssertEqual(stats.completedBooks.map(\.bookId), [id])
        let expected = TXTLocator(chapterIndex: 1, utf16Offset: 300, progression: 0.544, absoluteUTF16: 6800)
        let restored = try XCTUnwrap(db.loadProgress(bookId: id))
        XCTAssertEqual(try txt(restored.locator), expected)
        XCTAssertEqual(restored.progression, 0.544)
        let updated = try XCTUnwrap(db.exportBookBundle(id: id))
        XCTAssertEqual(updated.progress?.updatedAt, saved.progress?.updatedAt)
        XCTAssertEqual(updated.chapters.map(\.startUTF16), [0, 6500, 10001])
        let newMark = try XCTUnwrap(db.bookmarks(bookId: id).first)
        XCTAssertEqual(newMark.id, mark.id)
        XCTAssertEqual(newMark.excerpt, mark.excerpt)
        XCTAssertEqual(try txt(newMark.locator), expected)
        let newHighlight = try XCTUnwrap(db.highlights(bookId: id).first)
        XCTAssertEqual(newHighlight.id, highlight.id)
        XCTAssertEqual(newHighlight.txtRangeStart, 5998)
        XCTAssertEqual(newHighlight.txtRangeEnd, 6508)
        XCTAssertEqual(newHighlight.quote, quote)
        XCTAssertEqual(newHighlight.note, highlight.note)
        XCTAssertEqual(newHighlight.style, .underline)
        XCTAssertEqual(newHighlight.color, .green)
        XCTAssertEqual(try txt(newHighlight.locator).currentAbsoluteUTF16, 5998)
        XCTAssertEqual(try txt(newHighlight.locator).progression, 5998.0 / 12500)
        for query in ["新增检索样本", "检索"] {
            let match = try XCTUnwrap(db.searchContent(query: query, bookId: id).first)
            let location = (new as NSString).range(of: query).location
            XCTAssertEqual(try txt(match.locator).currentAbsoluteUTF16, location)
            XCTAssertEqual(try txt(match.locator).progression, Double(location) / 12500)
        }
        if db.ftsEnabled {
            XCTAssertEqual(try ftsCount(f.url, term: "新增检索样本"), 1)
        }
    }

    func testAppendKeepsClearedIndexOff() throws {
        let f = try fixture("第一章 春\n山谷里的旧文字")
        try f.db.clearSearchIndex()
        let result = try f.apply(Data((f.text + "同章续写").utf8))
        XCTAssertFalse(try f.db.shouldIndex(result.id))
        XCTAssertEqual(try f.db.searchSegmentCount(), 0)
    }

    func testSameChapterDifferentEncodingAndUnreadBookHaveNoInventedProgress() throws {
        let f = try fixture("\u{FEFF}第一章 春\r\n甲😀乙")
        let new = f.text + "同章续写"
        let bytes = Data([0xFF, 0xFE]) + (try XCTUnwrap(new.data(using: .utf16LittleEndian)))
        let preview = try f.preview(bytes)
        XCTAssertNil(preview.currentAbsoluteUTF16)
        XCTAssertEqual(preview.previousChapterCount, preview.incomingChapterCount)
        XCTAssertEqual(preview.comparison.originalUTF16, f.text.utf16.count)
        let result = try f.apply(bytes)
        XCTAssertEqual(result.progression, 0)
        XCTAssertNil(result.lastOpenedAt)
        XCTAssertNil(try f.db.loadProgress(bookId: result.id))
        XCTAssertEqual(result.txtAppendStartUTF16, f.text.utf16.count)
        XCTAssertEqual(try f.db.chapters(bookId: result.id).last?.endUTF16, new.utf16.count)
        XCTAssertNil(try f.db.txtIndex(bookId: result.id))
        XCTAssertFalse(try f.db.searchContent(query: "同章续写", bookId: result.id).isEmpty)
    }

    func testCommitRechecksProgressAndRebuildsIndexAcrossThreshold() throws {
        let f = try fixture(String(repeating: "甲", count: 32766) + "\ne")
        let new = f.text + "😀新"
        let incoming = Data(new.utf8)
        XCTAssertNil(try f.db.txtIndex(bookId: f.book.id))
        XCTAssertNil(try f.preview(incoming).currentAbsoluteUTF16)
        let position = f.text.utf16.count - 1
        let page = TXTLocator(chapterIndex: 87, utf16Offset: 0, progression: 1, absoluteUTF16: position)
        try f.db.saveProgress(bookId: f.book.id, locator: .txt(page), progression: 1)
        let result = try f.apply(incoming)
        XCTAssertGreaterThan(result.progression, 0.999)
        XCTAssertLessThan(result.progression, 1)
        XCTAssertEqual(result.txtAppendStartUTF16, position + 1)
        let persisted = try txt(f.db.loadProgress(bookId: result.id)?.locator)
        XCTAssertEqual(persisted.currentAbsoluteUTF16, position)
        XCTAssertEqual(persisted.progression, Double(position) / Double(new.utf16.count))
        let index = try XCTUnwrap(f.db.txtIndex(bookId: result.id))
        XCTAssertTrue(index.valid(for: incoming.count))
        XCTAssertEqual(index.cuts.last?.utf16, new.utf16.count)
        let hit = try XCTUnwrap(f.db.searchContent(query: "新").first)
        XCTAssertEqual(try txt(hit.locator).currentAbsoluteUTF16, position + 3)
    }

    func testUncertainLegacyPageBookmarkAndDamagedHighlightAbortWholeUpdate() throws {
        let f = try fixture("甲😀乙丙丁")
        let incoming = Data((f.text + "追加").utf8)
        let lastPage = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 3, progression: 1))
        try f.db.saveProgress(bookId: f.book.id, locator: lastPage, progression: 1)
        try verifyFailure(f, incoming, .uncertainProgress)
        try f.db.resetProgress(bookId: f.book.id)
        let invalid = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 2, progression: 2.0 / 6.0))
        let mark = Bookmark(bookId: f.book.id, locator: invalid, title: "半个代理对")
        try f.db.addBookmark(mark)
        try verifyFailure(f, incoming, .uncertainBookmark)
        try f.db.deleteBookmark(id: mark.id)
        _ = try f.preview(incoming)
        let start = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 1, progression: 1.0 / 6))
        let mismatched = Highlight(bookId: f.book.id, locator: start, quote: "😀丙", note: "保留原注",
                                   txtRangeStart: 1, txtRangeEnd: 4)
        try f.db.addHighlight(mismatched)
        try verifyFailure(f, incoming, .uncertainHighlight)
    }

    func testRejectsChangedPrefixWhitespaceConflictingBookAndStaleHash() throws {
        let f = try fixture("第一章 春\n甲，乙")
        for text in [f.text, f.text + "\n　", "第一章 春\n甲。乙续", "第一章 春"] {
            try verifyFailure(f, Data(text.utf8), .invalidAppend)
        }
        let incoming = Data((f.text + "下一段").utf8)
        let hash = digest(incoming)
        let duplicate = Book(id: "other", title: "其他书", author: "", format: .txt, fileHash: hash,
                             fileName: "other.txt", fileSize: Int64(incoming.count), coverPath: nil,
                             addedAt: Date(), lastOpenedAt: nil, progression: 0)
        try f.db.insertImportedBook(book: duplicate, chapters: [], segments: [])
        try verifyFailure(f, incoming, .duplicate)
        try f.db.deleteBook(id: duplicate.id)
        XCTAssertThrowsError(try f.db.applyTXTAppend(
            book: f.book, original: f.original, incoming: incoming, fileName: "../outside.txt", coverPath: f.book.coverPath
        ))
        var corrupted = f.original
        corrupted[0] ^= 0x01
        XCTAssertThrowsError(try f.db.validateTXTAppend(book: f.book, original: corrupted, incoming: incoming)) {
            XCTAssertEqual($0 as? TXTAppendDatabaseError, .staleBook)
        }
        try f.apply(incoming)
        try verifyFailure(f, Data((f.text + "另一份续写").utf8), .staleBook)
    }

    func testLateSearchInsertFailureRollsBackBookProgressAnnotationsAndFTS() throws {
        let f = try fixture("第一章 春\n旧文检索片段")
        let anchor = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0))
        try f.db.saveProgress(bookId: f.book.id, locator: anchor, progression: 0)
        try f.db.addBookmark(Bookmark(bookId: f.book.id, locator: anchor, title: "开头"))
        let incoming = Data((f.text + "\n第二章 夏\n后续检索片段").utf8)
        let before = try f.snapshot()
        try withSQLite(f.url) { handle in
            let trigger = """
                CREATE TRIGGER fail_append_test BEFORE INSERT ON search_segments
                WHEN NEW.segment_index = 1 BEGIN SELECT RAISE(ABORT, 'controlled insert failure'); END
                """
            XCTAssertEqual(sqlite3_exec(handle, trigger, nil, nil, nil), SQLITE_OK)
        }
        XCTAssertThrowsError(try f.apply(incoming))
        XCTAssertEqual(try f.snapshot(), before)
        XCTAssertTrue(try f.db.searchContent(query: "后续检索片段").isEmpty)
        XCTAssertFalse(try f.db.searchContent(query: "旧文检索片段").isEmpty)
        if f.db.ftsEnabled {
            XCTAssertEqual(try ftsCount(f.url, term: "旧文检索片段"), 1)
            XCTAssertEqual(try ftsCount(f.url, term: "后续检索片段"), 0)
        }
    }

    private func withSQLite<T>(_ url: URL, run: (OpaquePointer) throws -> T) throws -> T {
        var pointer: OpaquePointer?
        let status = sqlite3_open(url.path, &pointer)
        defer { sqlite3_close(pointer) }
        XCTAssertEqual(status, SQLITE_OK)
        return try run(XCTUnwrap(pointer))
    }

    private func ftsCount(_ url: URL, term: String) throws -> Int {
        try withSQLite(url) { handle in
            var query: OpaquePointer?
            let sql = "SELECT count(*) FROM search_fts WHERE search_fts MATCH ?"
            XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &query, nil), SQLITE_OK)
            defer { sqlite3_finalize(query) }
            return try term.withCString { ptr in
                let statement = try XCTUnwrap(query)
                XCTAssertEqual(sqlite3_bind_text(statement, 1, ptr, -1, nil), SQLITE_OK)
                XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
                return Int(sqlite3_column_int(statement, 0))
            }
        }
    }
}
