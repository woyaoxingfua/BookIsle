import Foundation
import GRDB

struct GlobalNoteItem: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case highlight
        case bookmark
    }

    let id: String
    let kind: Kind
    let bookId: String
    let bookTitle: String
    let bookFormat: BookFormat
    let quote: String
    let note: String
    let color: HighlightColor?
    let createdAt: Date
}

final class AppDatabase: @unchecked Sendable {
    let dbQueue: DatabaseQueue
    let databaseURL: URL
    let ftsEnabled: Bool

    init(url: URL) throws {
        databaseURL = url.standardizedFileURL
        dbQueue = try DatabaseQueue(path: url.path)
        ftsEnabled = try Self.bootstrap(dbQueue)
    }

    func close() throws {
        try dbQueue.close()
    }

    private static func bootstrap(_ dbQueue: DatabaseQueue) throws -> Bool {
        try dbQueue.write { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            for statement in schemaStatements {
                try db.execute(sql: statement)
            }
            try ensureColumn(db, table: "books", column: "chapter_rule", definition: "BLOB")
            try ensureColumn(db, table: "books", column: "private_rules", definition: "BLOB")
            try ensureColumn(db, table: "books", column: "index_enabled", definition: "INTEGER")
            try db.execute(sql: """
                UPDATE books SET index_enabled = EXISTS(
                    SELECT 1 FROM search_segments WHERE book_id = books.id
                ) WHERE index_enabled IS NULL
                """)
            try ensureColumn(db, table: "books", column: "txt_index_v1", definition: "BLOB")
            try ensureColumn(db, table: "books", column: "cover_recipe_v1", definition: "BLOB")
            try ensureColumn(db, table: "books", column: "txt_append_start_utf16", definition: "INTEGER")
            try ensureColumn(db, table: "books", column: "import_note", definition: "TEXT")
            try ensureColumn(db, table: "books", column: "is_pinned", definition: "INTEGER NOT NULL DEFAULT 0")
            try ensureColumn(
                db,
                table: "highlights",
                column: "style",
                definition: "TEXT NOT NULL DEFAULT 'highlight'"
            )
            try ensureColumn(db, table: "highlights", column: "pdf_start_page", definition: "INTEGER")
            try ensureColumn(db, table: "highlights", column: "pdf_start_char", definition: "INTEGER")
            try ensureColumn(db, table: "highlights", column: "pdf_end_page", definition: "INTEGER")
            try ensureColumn(db, table: "highlights", column: "pdf_end_char", definition: "INTEGER")
            try ensureColumn(db, table: "highlights", column: "pdf_page_rects_json", definition: "BLOB")
        }

        var enabled = false
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: """
                    CREATE VIRTUAL TABLE IF NOT EXISTS search_fts
                    USING fts5(text, content='search_segments', content_rowid='id', tokenize='trigram')
                    """
                )
                try db.execute(
                    sql: """
                    CREATE TRIGGER IF NOT EXISTS search_segments_ai AFTER INSERT ON search_segments BEGIN
                        INSERT INTO search_fts(rowid, text) VALUES (new.id, new.text);
                    END
                    """
                )
                try db.execute(
                    sql: """
                    CREATE TRIGGER IF NOT EXISTS search_segments_ad AFTER DELETE ON search_segments BEGIN
                        INSERT INTO search_fts(search_fts, rowid, text) VALUES ('delete', old.id, old.text);
                    END
                    """
                )
                try db.execute(
                    sql: """
                    CREATE TRIGGER IF NOT EXISTS search_segments_au AFTER UPDATE ON search_segments BEGIN
                        INSERT INTO search_fts(search_fts, rowid, text) VALUES ('delete', old.id, old.text);
                        INSERT INTO search_fts(rowid, text) VALUES (new.id, new.text);
                    END
                    """
                )
            }
            enabled = true
        } catch {
            enabled = false
        }
        return enabled
    }

    private static func ensureColumn(
        _ db: Database,
        table: String,
        column: String,
        definition: String
    ) throws {
        let rows = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
        let names = Set(rows.map { $0["name"] as String })
        guard !names.contains(column) else { return }
        try db.execute(sql: "ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    private static let schemaStatements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS books (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            author TEXT NOT NULL DEFAULT '',
            format TEXT NOT NULL,
            file_hash TEXT NOT NULL UNIQUE,
            file_name TEXT NOT NULL,
            file_size INTEGER NOT NULL DEFAULT 0,
            cover_path TEXT,
            added_at REAL NOT NULL,
            last_opened_at REAL,
            progression REAL NOT NULL DEFAULT 0,
            is_pinned INTEGER NOT NULL DEFAULT 0
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS merged_books (
            source TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
            target TEXT NOT NULL,
            CHECK (source <> target)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS reading_progress (
            book_id TEXT PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
            locator_json BLOB NOT NULL,
            progression REAL NOT NULL,
            updated_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS chapters (
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            chapter_index INTEGER NOT NULL,
            title TEXT NOT NULL,
            start_utf16 INTEGER NOT NULL,
            length_utf16 INTEGER NOT NULL,
            PRIMARY KEY (book_id, chapter_index)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS bookmarks (
            id TEXT PRIMARY KEY,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            locator_json BLOB NOT NULL,
            title TEXT NOT NULL,
            excerpt TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS highlights (
            id TEXT PRIMARY KEY,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            locator_json BLOB NOT NULL,
            quote TEXT NOT NULL,
            color TEXT NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            txt_range_start INTEGER,
            txt_range_end INTEGER,
            pdf_rects_json BLOB,
            style TEXT NOT NULL DEFAULT 'highlight',
            pdf_start_page INTEGER,
            pdf_start_char INTEGER,
            pdf_end_page INTEGER,
            pdf_end_char INTEGER,
            pdf_page_rects_json BLOB,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS collections (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS collection_books (
            collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            added_at REAL NOT NULL,
            PRIMARY KEY (collection_id, book_id)
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS reading_sessions (
            id TEXT PRIMARY KEY,
            book_id TEXT NOT NULL,
            day TEXT NOT NULL,
            started_at REAL NOT NULL,
            ended_at REAL NOT NULL,
            duration_seconds REAL NOT NULL,
            units INTEGER NOT NULL DEFAULT 0,
            completed INTEGER NOT NULL DEFAULT 0
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS reading_completions (
            book_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            format TEXT NOT NULL DEFAULT '',
            completed_at REAL NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS reading_private_daily (
            day TEXT PRIMARY KEY,
            duration_seconds REAL NOT NULL DEFAULT 0,
            units INTEGER NOT NULL DEFAULT 0,
            completions INTEGER NOT NULL DEFAULT 0
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS search_segments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
            segment_index INTEGER NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            text TEXT NOT NULL,
            locator_json BLOB NOT NULL
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_search_segments_book ON search_segments(book_id, segment_index)",
        "CREATE INDEX IF NOT EXISTS idx_bookmarks_book ON bookmarks(book_id, created_at)",
        "CREATE INDEX IF NOT EXISTS idx_highlights_book ON highlights(book_id, created_at)",
        "CREATE INDEX IF NOT EXISTS idx_collection_books_book ON collection_books(book_id)",
        """
        CREATE TABLE IF NOT EXISTS book_tags (
            book_id TEXT NOT NULL,
            tag TEXT NOT NULL,
            created_at REAL NOT NULL,
            PRIMARY KEY (book_id, tag),
            FOREIGN KEY (book_id) REFERENCES books(id) ON DELETE CASCADE
        )
        """,
        "CREATE INDEX IF NOT EXISTS idx_book_tags_tag ON book_tags(tag)",
        "CREATE INDEX IF NOT EXISTS idx_reading_sessions_day ON reading_sessions(day)",
    ]

    // MARK: - Books

    func fetchBooks() throws -> [Book] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM books ORDER BY COALESCE(last_opened_at, added_at) DESC, added_at DESC"
            )
            return rows.map(Self.mapBook)
        }
    }

    func book(id: String) throws -> Book? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM books WHERE id = ?", arguments: [id]) else {
                return nil
            }
            return Self.mapBook(row)
        }
    }

    func book(hash: String) throws -> Book? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM books WHERE file_hash = ?", arguments: [hash]) else {
                return nil
            }
            return Self.mapBook(row)
        }
    }

    func txtAppendHasOtherReferences(excluding id: String, fileName: String, coverPath: String?) throws -> Bool {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT 1 FROM books WHERE id <> ? AND
                    (file_name = ? COLLATE NOCASE OR cover_path = ? COLLATE NOCASE) LIMIT 1
                """, arguments: [id, fileName, coverPath]) != nil
        }
    }

    func bookCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM books") ?? 0
        }
    }

    func buildMissingIndex(book: Book, url: URL, chapters: [TXTChapter]) throws -> TXTBlockIndex? {
        guard let last = chapters.last, book.format == .txt,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count > 96 * 1024, data.count == book.fileSize,
              try BookImporter.sha256Hex(of: url) == book.fileHash else { return nil }
        // A long ASCII preface cannot distinguish GB18030 from Big5. Match
        // the first non-ASCII search segment at its exact original coordinates.
        let probe = try dbQueue.read { db -> (NSRange, NSString)? in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT text, locator_json FROM search_segments
                WHERE book_id = ? AND length(CAST(text AS BLOB)) > length(text)
                ORDER BY segment_index LIMIT 1
                """, arguments: [book.id]) else { return nil }
            let bytes: Data = row["locator_json"]
            let text: String = row["text"]
            guard case let .txt(loc) = try JSONDecoder().decode(ReadingLocator.self, from: bytes),
                  let chapter = chapters.first(where: { $0.index == loc.chapterIndex }) else { return nil }
            return (NSRange(location: chapter.startUTF16 + loc.utf16Offset, length: text.utf16.count), text as NSString)
        }
        let length = last.startUTF16 + last.lengthUTF16
        return TXTBlockIndex.scan(data: data, length: length) { offset, chunk in
            guard let (range, sample) = probe else { return true }
            let shared = NSIntersectionRange(range, NSRange(location: offset, length: chunk.utf16.count))
            guard shared.length > 0 else { return true }
            let a = sample.substring(with: NSRange(location: shared.location - range.location, length: shared.length))
            let b = (chunk as NSString).substring(with: NSRange(location: shared.location - offset, length: shared.length))
            return a.utf16.elementsEqual(b.utf16)
        }
    }

    func cacheIndex(_ index: TXTBlockIndex, for book: Book) throws {
        let blob = try JSONEncoder().encode(index)
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE books SET txt_index_v1 = ? WHERE id = ? AND file_hash = ? AND file_name = ?",
                           arguments: [blob, book.id, book.fileHash, book.fileName])
        }
    }

    func txtIndex(bookId: String) throws -> TXTBlockIndex? {
        try dbQueue.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT txt_index_v1 FROM books WHERE id = ?", arguments: [bookId])
            else { return nil }
            return try JSONDecoder().decode(TXTBlockIndex.self, from: data)
        }
    }

    func privateRulesByBook() throws -> [String: [TXTRenderRule]] {
        try dbQueue.read { db in
            var result = [String: [TXTRenderRule]]()
            for row in try Row.fetchAll(db, sql: "SELECT id, private_rules FROM books WHERE private_rules IS NOT NULL") {
                result[row["id"]] = try JSONDecoder().decode([TXTRenderRule].self, from: row["private_rules"])
            }
            return result
        }
    }

    func savePrivateRules(_ rules: [TXTRenderRule], for id: String) throws {
        let data = rules.isEmpty ? nil : try JSONEncoder().encode(rules)
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE books SET private_rules = ? WHERE id = ?", arguments: [data, id])
            guard db.changesCount == 1 else { throw LibraryError.privateVault("书籍不存在") }
        }
    }

    func shouldIndex(_ id: String) throws -> Bool {
        try dbQueue.read { db in
            try Bool.fetchOne(db, sql: "SELECT index_enabled FROM books WHERE id = ?", arguments: [id]) ?? false
        }
    }

    func insertImportedBook(book: Book, chapters: [TXTChapter], segments: [SearchSegment], txtIndex: TXTBlockIndex? = nil, indexEnabled: Bool? = nil) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                INSERT INTO books
                (id, title, author, format, file_hash, file_name, file_size, cover_path, cover_recipe_v1, txt_append_start_utf16, added_at, last_opened_at, progression, is_pinned, import_note)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    book.id, book.title, book.author, book.format.rawValue, book.fileHash, book.fileName,
                    book.fileSize, book.coverPath, try book.coverRecipe?.encoded(), book.txtAppendStartUTF16, book.addedAt.timeIntervalSince1970,
                    book.lastOpenedAt?.timeIntervalSince1970, book.progression, book.isPinned ? 1 : 0, book.importNote,
                ]
            )

            try db.execute(sql: "UPDATE books SET index_enabled = ? WHERE id = ?",
                           arguments: [indexEnabled ?? !segments.isEmpty, book.id])
            if let txtIndex {
                let blob = try JSONEncoder().encode(txtIndex)
                try db.execute(sql: "UPDATE books SET txt_index_v1 = ? WHERE id = ?", arguments: [blob, book.id])
            }
            let chaptersInsert = try db.makeStatement(
                sql: """
                INSERT INTO chapters(book_id, chapter_index, title, start_utf16, length_utf16)
                VALUES (?, ?, ?, ?, ?)
                """
            )
            for chapter in chapters {
                try chaptersInsert.execute(
                    arguments: [
                        book.id, chapter.index, chapter.title, chapter.startUTF16, chapter.lengthUTF16,
                    ]
                )
            }

            let encoder = JSONEncoder()
            let segmentInsert = try db.makeStatement(
                sql: """
                INSERT INTO search_segments(book_id, segment_index, title, text, locator_json)
                VALUES (?, ?, ?, ?, ?)
                """
            )
            for (index, segment) in segments.enumerated() {
                let locatorData = try encoder.encode(segment.locator)
                try segmentInsert.execute(
                    arguments: [book.id, index, segment.title, segment.text, locatorData]
                )
            }
        }
    }

    /// All rows change together. An obsolete preview must not replace a newer image.
    func replaceCovers(_ changes: [LibraryCoverChange]) throws -> Set<String> {
        try dbQueue.write { db in
            let update = try db.makeStatement(sql: """
                UPDATE books SET cover_path = ?, cover_recipe_v1 = ?
                WHERE id = ? AND file_hash = ? AND file_name = ? AND cover_path IS ?
                """)
            for change in changes {
                let book = change.book
                try update.execute(arguments: [
                    change.newName, try change.recipe.encoded(), book.id, book.fileHash, book.fileName, book.coverPath
                ])
                guard db.changesCount == 1 else { throw LibraryCoverError.expired }
            }
            let inUse = try String.fetchAll(db, sql: "SELECT cover_path FROM books WHERE cover_path IS NOT NULL")
            return Set(changes.compactMap { $0.book.coverPath }).subtracting(inUse)
        }
    }

    func deleteBook(id: String, movingToVault: Bool = false) throws {
        try deleteBooks(ids: [id], movingToVault: movingToVault)
    }

    func deleteBooks(ids: [String], movingToVault: Bool = false, expected: [String: Book]? = nil) throws {
        guard !ids.isEmpty else { return }
        try dbQueue.write { db in
            if movingToVault { try db.execute(sql: "PRAGMA secure_delete = ON") }
            for id in ids {
                if let expected {
                    guard let row = try Row.fetchOne(db, sql: "SELECT * FROM books WHERE id = ?", arguments: [id]),
                          expected[id] == Self.mapBook(row) else { throw LibraryError.privateVault("原书已变化") }
                }
                if movingToVault {
                    try db.execute(sql: "DELETE FROM reading_completions WHERE book_id = ?", arguments: [id])
                    try db.execute(sql: "UPDATE reading_sessions SET book_id = '' WHERE book_id = ?", arguments: [id])
                }
                try db.execute(sql: "DELETE FROM search_segments WHERE book_id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM collection_books WHERE book_id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM book_tags WHERE book_id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM books WHERE id = ?", arguments: [id])
            }
            // Remove stale tokens once, inside the same transaction as every source deletion.
            if movingToVault && ftsEnabled {
                try db.execute(sql: "INSERT INTO search_fts(search_fts) VALUES ('rebuild')")
            }
        }
    }

    func markOpened(bookId: String, at date: Date = Date()) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE books SET last_opened_at = ? WHERE id = ?",
                arguments: [date.timeIntervalSince1970, bookId]
            )
        }
    }

    func updateBookMetadata(id: String, title: String, author: String) throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw LibraryError.importFailed("书名不能为空") }
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE books SET title = ?, author = ? WHERE id = ?",
                arguments: [trimmedTitle, trimmedAuthor, id]
            )
        }
    }

    func applyPermanentTXTRewrite(
        bookId: String,
        newFileName: String,
        newFileHash: String,
        newFileSize: Int64,
        chapters: [TXTChapter],
        segments: [SearchSegment],
        txtIndex: TXTBlockIndex?,
        newLocator: ReadingLocator?,
        newProgression: Double,
        newText: String? = nil,
        offsetMap: ((Int) -> Int)? = nil
    ) throws {
        try dbQueue.write { db in
            // 旧版书签/划线可能没有 absoluteUTF16，必须在覆盖章节表之前读取旧章节起点来还原旧绝对偏移。
            var oldChapterStarts: [Int: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT chapter_index, start_utf16 FROM chapters WHERE book_id = ?", arguments: [bookId]) {
                let idx: Int = row["chapter_index"]
                let start: Int = row["start_utf16"]
                oldChapterStarts[idx] = start
            }
            let indexBlob: Data? = try txtIndex.map { try JSONEncoder().encode($0) }
            try db.execute(
                sql: """
                UPDATE books
                SET file_name = ?, file_hash = ?, file_size = ?, txt_index_v1 = ?,
                    txt_append_start_utf16 = NULL, progression = ?
                WHERE id = ?
                """,
                arguments: [newFileName, newFileHash, newFileSize, indexBlob, newProgression, bookId]
            )
            try db.execute(sql: "DELETE FROM chapters WHERE book_id = ?", arguments: [bookId])
            let chStmt = try db.makeStatement(
                sql: """
                INSERT INTO chapters(book_id, chapter_index, title, start_utf16, length_utf16)
                VALUES (?, ?, ?, ?, ?)
                """
            )
            for chapter in chapters {
                try chStmt.execute(arguments: [bookId, chapter.index, chapter.title, chapter.startUTF16, chapter.lengthUTF16])
            }
            try db.execute(sql: "DELETE FROM search_segments WHERE book_id = ?", arguments: [bookId])
            if !segments.isEmpty {
                let encoder = JSONEncoder()
                let segStmt = try db.makeStatement(
                    sql: """
                    INSERT INTO search_segments(book_id, segment_index, title, text, locator_json)
                    VALUES (?, ?, ?, ?, ?)
                    """
                )
                for (index, segment) in segments.enumerated() {
                    let locatorData = try encoder.encode(segment.locator)
                    try segStmt.execute(arguments: [bookId, index, segment.title, segment.text, locatorData])
                }
            }
            if let offsetMap, let newText {
                let newNS = newText as NSString
                let totalLen = max(newNS.length, 1)
                func relocatedLocator(oldAbsolute: Int) -> ReadingLocator {
                    var clamped = min(max(offsetMap(oldAbsolute), 0), totalLen - 1)
                    if clamped > 0, (0xDC00...0xDFFF).contains(newNS.character(at: clamped)) { clamped -= 1 }
                    let ch = chapters.last(where: { $0.startUTF16 <= clamped }) ?? chapters.first
                    let chIdx = ch?.index ?? 0
                    let chOffset = max(0, clamped - (ch?.startUTF16 ?? 0))
                    let prog = Double(clamped) / Double(totalLen)
                    return .txt(TXTLocator(
                        chapterIndex: chIdx,
                        utf16Offset: chOffset,
                        progression: prog,
                        absoluteUTF16: clamped
                    ))
                }
                let bmRows = try Row.fetchAll(db, sql: "SELECT id, locator_json FROM bookmarks WHERE book_id = ?", arguments: [bookId])
                for row in bmRows {
                    guard let id: String = row["id"],
                          let data: Data = row["locator_json"],
                          let loc = try? ReadingLocator.decode(data),
                          case let .txt(txtLoc) = loc else { continue }
                    let oldAbs = txtLoc.currentAbsoluteUTF16 ?? {
                        if let start = oldChapterStarts[txtLoc.chapterIndex] {
                            return start + txtLoc.utf16Offset
                        }
                        return Int((txtLoc.progression * Double(totalLen)).rounded())
                    }()
                    let updatedData = try relocatedLocator(oldAbsolute: oldAbs).encoded()
                    try db.execute(sql: "UPDATE bookmarks SET locator_json = ? WHERE id = ?", arguments: [updatedData, id])
                }
                let hlRows = try Row.fetchAll(db, sql: "SELECT id, locator_json, txt_range_start, txt_range_end, quote FROM highlights WHERE book_id = ?", arguments: [bookId])
                for row in hlRows {
                    guard let id: String = row["id"],
                          let data: Data = row["locator_json"],
                          let loc = try? ReadingLocator.decode(data),
                          case let .txt(txtLoc) = loc else { continue }
                    let legacyAbs: Int = txtLoc.currentAbsoluteUTF16
                        ?? (oldChapterStarts[txtLoc.chapterIndex].map { $0 + txtLoc.utf16Offset } ?? 0)
                    let oldStart: Int = (row["txt_range_start"] as Int?) ?? legacyAbs
                    let quote: String = row["quote"]
                    let oldEnd: Int = (row["txt_range_end"] as Int?) ?? (oldStart + quote.utf16.count)
                    let mappedStart = offsetMap(oldStart), mappedEnd = offsetMap(oldEnd)
                    guard mappedStart >= 0, mappedStart < mappedEnd, mappedEnd <= newNS.length,
                          !(0xDC00...0xDFFF).contains(newNS.character(at: mappedStart)),
                          mappedEnd == newNS.length || !(0xDC00...0xDFFF).contains(newNS.character(at: mappedEnd)) else {
                        throw LibraryError.importFailed("替换会删除整条划线或截断字符，已取消。请先调整划线或替换范围。")
                    }
                    let newQuote = newNS.substring(with: NSRange(location: mappedStart, length: mappedEnd - mappedStart))
                    let updatedData = try relocatedLocator(oldAbsolute: oldStart).encoded()
                    try db.execute(
                        sql: "UPDATE highlights SET locator_json = ?, txt_range_start = ?, txt_range_end = ?, quote = ? WHERE id = ?",
                        arguments: [updatedData, mappedStart, mappedEnd, newQuote, id]
                    )
                }
            }
            if let newLocator {
                let data = try newLocator.encoded()
                try db.execute(
                    sql: """
                    INSERT INTO reading_progress(book_id, locator_json, progression, updated_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(book_id) DO UPDATE SET
                        locator_json = excluded.locator_json,
                        progression = excluded.progression,
                        updated_at = excluded.updated_at
                    """,
                    arguments: [bookId, data, newProgression, Date().timeIntervalSince1970]
                )
            }
            if ftsEnabled {
                try db.execute(sql: "INSERT INTO search_fts(search_fts) VALUES ('rebuild')")
            }
        }
    }

    func setBookPinned(id: String, pinned: Bool) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE books SET is_pinned = ? WHERE id = ?",
                arguments: [pinned ? 1 : 0, id]
            )
        }
    }

    // MARK: - Progress

    func saveProgress(
        bookId: String,
        locator: ReadingLocator,
        progression: Double,
        markOpened: Bool = false
    ) throws {
        let clamped = min(max(progression, 0), 1)
        let locatorData = try JSONEncoder().encode(locator)
        let now = Date().timeIntervalSince1970
        try dbQueue.write { db in
            try Self.writeProgress(db, bookId: bookId, data: locatorData, value: clamped,
                                   locator: locator, now: now, markOpened: markOpened)
        }
    }

    // Enqueue on the same serial writer as the final synchronous save. No detached
    // task can arrive after the exit save and restore an older position.
    func checkpointTXTScroll(bookId: String, locator: ReadingLocator, progression: Double) {
        let now = Date().timeIntervalSince1970
        dbQueue.asyncWrite({ db in
            try Self.writeProgress(db, bookId: bookId, data: JSONEncoder().encode(locator),
                                   value: min(max(progression, 0), 1), locator: locator,
                                   now: now, markOpened: false)
        }, completion: { _, _ in
            // The pending position remains available for the next explicit flush.
        })
    }

    private static func writeProgress(_ db: Database, bookId: String, data locatorData: Data,
                                      value clamped: Double, locator: ReadingLocator,
                                      now: Double, markOpened: Bool) throws {
        try db.execute(
            sql: """
            INSERT INTO reading_progress(book_id, locator_json, progression, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(book_id) DO UPDATE SET
                locator_json = excluded.locator_json,
                progression = excluded.progression,
                updated_at = excluded.updated_at
            """,
            arguments: [bookId, locatorData, clamped, now]
        )
        if clamped == 1, case .txt = locator {
            try db.execute(sql: "UPDATE books SET txt_append_start_utf16 = NULL WHERE id = ? AND txt_append_start_utf16 IS NOT NULL",
                           arguments: [bookId])
        }
        if markOpened {
            try db.execute(
                sql: "UPDATE books SET progression = ?, last_opened_at = ? WHERE id = ?",
                arguments: [clamped, now, bookId]
            )
        } else {
            try db.execute(
                sql: "UPDATE books SET progression = ? WHERE id = ?",
                arguments: [clamped, bookId]
            )
        }
    }

    func loadProgress(bookId: String) throws -> (locator: ReadingLocator, progression: Double)? {
        try dbQueue.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT locator_json, progression FROM reading_progress WHERE book_id = ?",
                arguments: [bookId]
            ) else {
                return nil
            }
            let data: Data = row["locator_json"]
            let locator = try JSONDecoder().decode(ReadingLocator.self, from: data)
            let progression: Double = row["progression"]
            return (locator, progression)
        }
    }

    func resetProgress(bookId: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "DELETE FROM reading_progress WHERE book_id = ?",
                arguments: [bookId]
            )
            try db.execute(
                sql: "UPDATE books SET progression = 0, last_opened_at = NULL WHERE id = ?",
                arguments: [bookId]
            )
        }
    }

    // MARK: - TXT chapters

    func chapterRule(for id: String) throws -> TXTChapterRuleConfig? {
        try dbQueue.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT chapter_rule FROM books WHERE id = ?", arguments: [id])
            else { return nil }
            return try JSONDecoder().decode(TXTChapterRuleConfig.self, from: data).clamped()
        }
    }

    func replaceChapterRule(_ config: TXTChapterRuleConfig, book: Book, text: String) throws {
        let previous = try chapters(bookId: book.id)
        let old = TXTAnchorResolver(normalizedText: text, chapters: previous)
        let chapters = TXTChapterDetector.detect(in: text, config: config).chapters
        guard !chapters.isEmpty else { throw TXTAppendDatabaseError.invalidChapters }
        let next = TXTAnchorResolver(normalizedText: text, chapters: chapters)
        let segments = try shouldIndex(book.id) ? TXTParser.makeSearchSegments(text: text, chapters: chapters) : []
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE books SET chapter_rule = ? WHERE id = ? AND file_hash = ? AND format = 'txt'",
                           arguments: [try JSONEncoder().encode(config), book.id, book.fileHash])
            guard db.changesCount == 1 else { throw TXTAppendDatabaseError.staleBook }
            for table in ["reading_progress", "bookmarks", "highlights"] {
                let rows = try Row.fetchAll(db, sql: "SELECT rowid AS rid, locator_json FROM \(table) WHERE book_id = ?",
                                            arguments: [book.id])
                for row in rows {
                    let locator = try ReadingLocator.decode(row["locator_json"])
                    guard case .txt(let position) = locator else { throw TXTAppendDatabaseError.invalidChapters }
                    let absolute: Int
                    if let value = position.currentAbsoluteUTF16 { absolute = value }
                    else if case .verified(let value, _) = old.resolve(locator) { absolute = value }
                    else { throw TXTAppendDatabaseError.invalidChapters }
                    guard var updated = next.locator(at: absolute) else { throw TXTAppendDatabaseError.invalidChapters }
                    updated.progression = position.progression
                    let id: Int64 = row["rid"]
                    try db.execute(sql: "UPDATE \(table) SET locator_json = ? WHERE rowid = ?",
                                   arguments: [try ReadingLocator.txt(updated).encoded(), id])
                }
            }
            try db.execute(sql: "DELETE FROM chapters WHERE book_id = ?", arguments: [book.id])
            let insert = try db.makeStatement(sql: """
                INSERT INTO chapters(book_id, chapter_index, title, start_utf16, length_utf16) VALUES (?, ?, ?, ?, ?)
                """)
            for c in chapters {
                try insert.execute(arguments: [book.id, c.index, c.title, c.startUTF16, c.lengthUTF16])
            }
            try db.execute(sql: "DELETE FROM search_segments WHERE book_id = ?", arguments: [book.id])
            let add = try db.makeStatement(sql: """
                INSERT INTO search_segments(book_id, segment_index, title, text, locator_json) VALUES (?, ?, ?, ?, ?)
                """)
            for (i, segment) in segments.enumerated() {
                try add.execute(arguments: [book.id, i, segment.title, segment.text, try segment.locator.encoded()])
            }
        }
    }

    func chapters(bookId: String) throws -> [TXTChapter] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT chapter_index, title, start_utf16, length_utf16
                FROM chapters WHERE book_id = ? ORDER BY chapter_index
                """,
                arguments: [bookId]
            )
            return rows.map { row in
                TXTChapter(
                    index: row["chapter_index"],
                    title: row["title"],
                    startUTF16: row["start_utf16"],
                    lengthUTF16: row["length_utf16"]
                )
            }
        }
    }

    // MARK: - Bookmarks

    func addBookmark(_ bookmark: Bookmark) throws {
        let locatorData = try JSONEncoder().encode(bookmark.locator)
        try dbQueue.write { db in
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO bookmarks(id, book_id, locator_json, title, excerpt, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    bookmark.id, bookmark.bookId, locatorData, bookmark.title, bookmark.excerpt,
                    bookmark.createdAt.timeIntervalSince1970,
                ]
            )
        }
    }

    func bookmarks(bookId: String) throws -> [Bookmark] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM bookmarks WHERE book_id = ? ORDER BY created_at DESC",
                arguments: [bookId]
            )
            return try rows.map { row in
                let locatorData: Data = row["locator_json"]
                return Bookmark(
                    id: row["id"],
                    bookId: row["book_id"],
                    locator: try JSONDecoder().decode(ReadingLocator.self, from: locatorData),
                    title: row["title"],
                    excerpt: row["excerpt"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"])
                )
            }
        }
    }

    func deleteBookmark(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM bookmarks WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Highlights

    func addHighlight(_ highlight: Highlight) throws {
        let locatorData = try JSONEncoder().encode(highlight.locator)
        let rectsData: Data? = try highlight.pdfRects.map { try JSONEncoder().encode($0) }
        let pageRectsData: Data? = try highlight.pdfPageRects.map { try JSONEncoder().encode($0) }
        try dbQueue.write { db in
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO highlights
                (id, book_id, locator_json, quote, color, note, txt_range_start, txt_range_end,
                 pdf_rects_json, style, pdf_start_page, pdf_start_char, pdf_end_page, pdf_end_char,
                 pdf_page_rects_json, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    highlight.id, highlight.bookId, locatorData, highlight.quote,
                    highlight.color.rawValue, highlight.note, highlight.txtRangeStart,
                    highlight.txtRangeEnd, rectsData, highlight.style.rawValue,
                    highlight.pdfStartPage, highlight.pdfStartCharOffset,
                    highlight.pdfEndPage, highlight.pdfEndCharOffset, pageRectsData,
                    highlight.createdAt.timeIntervalSince1970,
                    highlight.updatedAt.timeIntervalSince1970,
                ]
            )
        }
    }

    func updateHighlight(_ highlight: Highlight) throws {
        let locatorData = try JSONEncoder().encode(highlight.locator)
        let rectsData: Data? = try highlight.pdfRects.map { try JSONEncoder().encode($0) }
        let pageRectsData: Data? = try highlight.pdfPageRects.map { try JSONEncoder().encode($0) }
        try dbQueue.write { db in
            try db.execute(
                sql: """
                UPDATE highlights SET
                    locator_json = ?, quote = ?, color = ?, note = ?, txt_range_start = ?,
                    txt_range_end = ?, pdf_rects_json = ?, style = ?, pdf_start_page = ?,
                    pdf_start_char = ?, pdf_end_page = ?, pdf_end_char = ?,
                    pdf_page_rects_json = ?, updated_at = ?
                WHERE id = ?
                """,
                arguments: [
                    locatorData, highlight.quote, highlight.color.rawValue, highlight.note,
                    highlight.txtRangeStart, highlight.txtRangeEnd, rectsData,
                    highlight.style.rawValue, highlight.pdfStartPage,
                    highlight.pdfStartCharOffset, highlight.pdfEndPage,
                    highlight.pdfEndCharOffset, pageRectsData,
                    highlight.updatedAt.timeIntervalSince1970, highlight.id,
                ]
            )
        }
    }

    func highlights(bookId: String) throws -> [Highlight] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM highlights WHERE book_id = ? ORDER BY created_at DESC",
                arguments: [bookId]
            )
            return try rows.map { row in
                let locatorData: Data = row["locator_json"]
                let rectsData: Data? = row["pdf_rects_json"]
                let pageRectsData: Data? = row["pdf_page_rects_json"]
                let rects: [PDFRect]? = try rectsData.map { try JSONDecoder().decode([PDFRect].self, from: $0) }
                let pageRects: [PDFPageRect]? = try pageRectsData.map { try JSONDecoder().decode([PDFPageRect].self, from: $0) }
                let colorRaw: String = row["color"]
                let styleRaw: String = row["style"]
                let txtStart: Int64? = row["txt_range_start"]
                let txtEnd: Int64? = row["txt_range_end"]
                let pdfStartPage: Int64? = row["pdf_start_page"]
                let pdfStartChar: Int64? = row["pdf_start_char"]
                let pdfEndPage: Int64? = row["pdf_end_page"]
                let pdfEndChar: Int64? = row["pdf_end_char"]
                return Highlight(
                    id: row["id"],
                    bookId: row["book_id"],
                    locator: try JSONDecoder().decode(ReadingLocator.self, from: locatorData),
                    quote: row["quote"],
                    color: HighlightColor(rawValue: colorRaw) ?? .yellow,
                    note: row["note"],
                    txtRangeStart: txtStart.map { Int($0) },
                    txtRangeEnd: txtEnd.map { Int($0) },
                    pdfRects: rects,
                    style: HighlightStyle(rawValue: styleRaw) ?? .highlight,
                    pdfStartPage: pdfStartPage.map { Int($0) },
                    pdfStartCharOffset: pdfStartChar.map { Int($0) },
                    pdfEndPage: pdfEndPage.map { Int($0) },
                    pdfEndCharOffset: pdfEndChar.map { Int($0) },
                    pdfPageRects: pageRects,
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"])
                )
            }
        }
    }

    func deleteHighlight(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM highlights WHERE id = ?", arguments: [id])
        }
    }

    func totalAnnotationCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(
                db,
                sql: """
                SELECT
                    (SELECT COUNT(*) FROM bookmarks WHERE book_id NOT IN (SELECT source FROM merged_books)) +
                    (SELECT COUNT(*) FROM highlights WHERE book_id NOT IN (SELECT source FROM merged_books))
                """
            ) ?? 0
        }
    }

    // MARK: - Search

    func searchBooks(query: String, limit: Int = 20) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let pattern = Self.likePattern(trimmed)
        return try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT id, title, author, format FROM (SELECT * FROM books WHERE id NOT IN (SELECT source FROM merged_books))
                WHERE title LIKE ? ESCAPE '\\' OR author LIKE ? ESCAPE '\\'
                ORDER BY COALESCE(last_opened_at, added_at) DESC
                LIMIT ?
                """,
                arguments: [pattern, pattern, limit]
            )
            return rows.map { row in
                let id: String = row["id"]
                let title: String = row["title"]
                let author: String = row["author"]
                let rawFormat: String = row["format"]
                let titleMatches = (title as NSString).range(
                    of: trimmed,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ).location != NSNotFound
                return SearchHit(
                    id: "title-\(id)",
                    bookId: id,
                    bookTitle: title,
                    format: BookFormat(rawValue: rawFormat) ?? .txt,
                    title: "书名 / 作者",
                    snippet: titleMatches ? title : author,
                    locator: nil
                )
            }
        }
    }

    func searchContent(
        query: String,
        bookId: String? = nil,
        limit: Int = 60
    ) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        var hits: [SearchHit] = []
        if ftsEnabled && trimmed.count >= 3 {
            hits = try searchContentFTS(query: trimmed, bookId: bookId, limit: limit)
        }
        if hits.isEmpty {
            hits = try searchContentLike(query: trimmed, bookId: bookId, limit: limit)
        }
        return hits
    }

    private func searchContentFTS(query: String, bookId: String?, limit: Int) throws -> [SearchHit] {
        let escaped = query.replacingOccurrences(of: "\"", with: "\"\"")
        let match = "\"\(escaped)\""
        return try dbQueue.read { db in
            var arguments: StatementArguments = [match]
            var sql = """
                SELECT s.book_id, s.segment_index, s.title AS segment_title, s.text,
                       s.locator_json, b.title AS book_title, b.format
                FROM search_fts f
                JOIN search_segments s ON s.id = f.rowid
                JOIN books b ON b.id = s.book_id
                WHERE search_fts MATCH ? AND b.id NOT IN (SELECT source FROM merged_books)
                """
            if let bookId {
                sql += " AND s.book_id = ?"
                arguments += [bookId]
            }
            sql += " ORDER BY b.last_opened_at DESC, s.segment_index ASC LIMIT ?"
            arguments += [limit]
            let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
            return try Self.searchHits(rows: rows, query: query, limit: limit, db: db)
        }
    }

    private func searchContentLike(query: String, bookId: String?, limit: Int) throws -> [SearchHit] {
        let pattern = Self.likePattern(query)
        return try dbQueue.read { db in
            var arguments: StatementArguments = [pattern]
            var sql = """
                SELECT s.book_id, s.segment_index, s.title AS segment_title, s.text,
                       s.locator_json, b.title AS book_title, b.format
                FROM search_segments s
                JOIN books b ON b.id = s.book_id
                WHERE b.id NOT IN (SELECT source FROM merged_books) AND s.text LIKE ? ESCAPE '\\'
                """
            if let bookId {
                sql += " AND s.book_id = ?"
                arguments += [bookId]
            }
            sql += " ORDER BY b.last_opened_at DESC, s.segment_index ASC LIMIT ?"
            arguments += [limit]
            let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
            return try Self.searchHits(rows: rows, query: query, limit: limit, db: db)
        }
    }

    func searchSegmentCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_segments") ?? 0
        }
    }

    func searchSegmentCount(bookId: String) throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM search_segments WHERE book_id = ?", arguments: [bookId]
            ) ?? 0
        }
    }

    func replaceSearchSegments(bookId: String, segments: [SearchSegment], expectedFile: Book? = nil) throws {
        try dbQueue.write { db in
            if let expectedFile {
                guard try Row.fetchOne(db, sql: """
                    SELECT id FROM books
                    WHERE id = ? AND file_hash = ? AND file_name = ? AND file_size = ? AND format = ?
                    """, arguments: [
                        expectedFile.id, expectedFile.fileHash, expectedFile.fileName,
                        expectedFile.fileSize, expectedFile.format.rawValue
                    ]) != nil else { throw TXTRevisionError.expired }
            }
            try db.execute(sql: "DELETE FROM search_segments WHERE book_id = ?", arguments: [bookId])
            guard !segments.isEmpty else {
                try db.execute(sql: "UPDATE books SET index_enabled = 0 WHERE id = ?", arguments: [bookId])
                return
            }
            try db.execute(sql: "UPDATE books SET index_enabled = 1 WHERE id = ?", arguments: [bookId])
            let encoder = JSONEncoder()
            let stmt = try db.makeStatement(
                sql: """
                INSERT INTO search_segments(book_id, segment_index, title, text, locator_json)
                VALUES (?, ?, ?, ?, ?)
                """
            )
            for (index, segment) in segments.enumerated() {
                let locatorData = try encoder.encode(segment.locator)
                try stmt.execute(arguments: [bookId, index, segment.title, segment.text, locatorData])
            }
        }
    }

    func clearSearchIndex(bookId: String) throws {
        try dbQueue.write { db in
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM books WHERE id = ?", arguments: [bookId]) != nil else {
                throw TXTRevisionError.expired
            }
            try db.execute(sql: "UPDATE books SET index_enabled = 0 WHERE id = ?", arguments: [bookId])
            try db.execute(sql: "DELETE FROM search_segments WHERE book_id = ?", arguments: [bookId])
        }
    }

    func clearSearchIndex() throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE books SET index_enabled = 0")
            try db.execute(sql: "DELETE FROM search_segments")
            if ftsEnabled {
                try db.execute(sql: "INSERT INTO search_fts(search_fts) VALUES ('rebuild')")
            }
        }
        try dbQueue.vacuum()
    }

    func rebuildSearchIndex() throws -> Int {
        try dbQueue.write { db in
            if ftsEnabled {
                try db.execute(sql: "INSERT INTO search_fts(search_fts) VALUES ('rebuild')")
                try db.execute(sql: "INSERT INTO search_fts(search_fts) VALUES ('optimize')")
            }
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM search_segments") ?? 0
        }
    }

    // MARK: - Book bundles (moving between the normal and private libraries)

    func exportBookBundle(id: String) throws -> BookBundle? {
        try dbQueue.read { db in
            guard let bookRow = try Row.fetchOne(
                db,
                sql: "SELECT * FROM books WHERE id = ?",
                arguments: [id]
            ) else {
                return nil
            }
            let book = Self.mapBook(bookRow)

            let chapterRows = try Row.fetchAll(
                db,
                sql: """
                SELECT chapter_index, title, start_utf16, length_utf16
                FROM chapters WHERE book_id = ? ORDER BY chapter_index
                """,
                arguments: [id]
            )
            let chapters = chapterRows.map { row in
                TXTChapter(
                    index: row["chapter_index"],
                    title: row["title"],
                    startUTF16: row["start_utf16"],
                    lengthUTF16: row["length_utf16"]
                )
            }

            let progressRow = try Row.fetchOne(
                db,
                sql: "SELECT locator_json, progression, updated_at FROM reading_progress WHERE book_id = ?",
                arguments: [id]
            )
            let progress: StoredProgress? = progressRow.map { row in
                let locatorData: Data = row["locator_json"]
                let progression: Double = row["progression"]
                let updatedAt: Double = row["updated_at"]
                return StoredProgress(
                    locatorData: locatorData,
                    progression: progression,
                    updatedAt: Date(timeIntervalSince1970: updatedAt)
                )
            }

            let bookmarkRows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM bookmarks WHERE book_id = ? ORDER BY created_at DESC",
                arguments: [id]
            )
            let bookmarks = bookmarkRows.map { row in
                let locatorData: Data = row["locator_json"]
                let createdAt: Double = row["created_at"]
                return StoredBookmark(
                    id: row["id"],
                    bookId: row["book_id"],
                    locatorData: locatorData,
                    title: row["title"],
                    excerpt: row["excerpt"],
                    createdAt: Date(timeIntervalSince1970: createdAt)
                )
            }

            let highlightRows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM highlights WHERE book_id = ? ORDER BY created_at DESC",
                arguments: [id]
            )
            let highlights = highlightRows.map { row in
                let locatorData: Data = row["locator_json"]
                let rectsData: Data? = row["pdf_rects_json"]
                let pageRectsData: Data? = row["pdf_page_rects_json"]
                let styleRaw: String = row["style"]
                let txtStart: Int64? = row["txt_range_start"]
                let txtEnd: Int64? = row["txt_range_end"]
                let pdfStartPage: Int64? = row["pdf_start_page"]
                let pdfStartChar: Int64? = row["pdf_start_char"]
                let pdfEndPage: Int64? = row["pdf_end_page"]
                let pdfEndChar: Int64? = row["pdf_end_char"]
                let createdAt: Double = row["created_at"]
                let updatedAt: Double = row["updated_at"]
                return StoredHighlight(
                    id: row["id"],
                    bookId: row["book_id"],
                    locatorData: locatorData,
                    quote: row["quote"],
                    color: row["color"],
                    note: row["note"],
                    txtRangeStart: txtStart.map { Int($0) },
                    txtRangeEnd: txtEnd.map { Int($0) },
                    pdfRectsData: rectsData,
                    style: styleRaw,
                    pdfStartPage: pdfStartPage.map { Int($0) },
                    pdfStartCharOffset: pdfStartChar.map { Int($0) },
                    pdfEndPage: pdfEndPage.map { Int($0) },
                    pdfEndCharOffset: pdfEndChar.map { Int($0) },
                    pdfPageRectsData: pageRectsData,
                    createdAt: Date(timeIntervalSince1970: createdAt),
                    updatedAt: Date(timeIntervalSince1970: updatedAt)
                )
            }

            let segmentRows = try Row.fetchAll(
                db,
                sql: """
                SELECT segment_index, title, text, locator_json
                FROM search_segments WHERE book_id = ? ORDER BY segment_index
                """,
                arguments: [id]
            )
            let segments = segmentRows.map { row in
                let locatorData: Data = row["locator_json"]
                return StoredSearchSegment(
                    segmentIndex: row["segment_index"],
                    title: row["title"],
                    text: row["text"],
                    locatorData: locatorData
                )
            }

            let privateData: Data? = bookRow["private_rules"]
            return BookBundle(
                book: book,
                chapters: chapters,
                progress: progress,
                bookmarks: bookmarks,
                highlights: highlights,
                segments: segments,
                txtIndexData: bookRow["txt_index_v1"],
                tags: try String.fetchAll(db, sql: "SELECT tag FROM book_tags WHERE book_id = ? ORDER BY created_at, tag",
                                          arguments: [id]),
                chapterRule: bookRow["chapter_rule"], indexEnabled: bookRow["index_enabled"],
                privateRules: try privateData.map { try JSONDecoder().decode([TXTRenderRule].self, from: $0) }
            )
        }
    }

    func insertBookBundle(_ bundle: BookBundle) throws {
        try dbQueue.write { db in
            let book = bundle.book
            try db.execute(
                sql: """
                INSERT INTO books
                (id, title, author, format, file_hash, file_name, file_size, cover_path, cover_recipe_v1, txt_append_start_utf16, added_at, last_opened_at, progression, is_pinned, import_note)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    book.id, book.title, book.author, book.format.rawValue, book.fileHash, book.fileName,
                    book.fileSize, book.coverPath, try book.coverRecipe?.encoded(), book.txtAppendStartUTF16, book.addedAt.timeIntervalSince1970,
                    book.lastOpenedAt?.timeIntervalSince1970, book.progression, book.isPinned ? 1 : 0, book.importNote,
                ]
            )
            let ruleData = try bundle.privateRules.map { try JSONEncoder().encode($0) }
            try db.execute(sql: "UPDATE books SET chapter_rule = ?, index_enabled = ?, private_rules = ? WHERE id = ?",
                           arguments: [bundle.chapterRule, bundle.indexEnabled ?? !bundle.segments.isEmpty, ruleData, book.id])
            for (index, tag) in (bundle.tags ?? []).enumerated() {
                try db.execute(sql: "INSERT INTO book_tags(book_id, tag, created_at) VALUES (?, ?, ?)",
                               arguments: [book.id, tag, book.addedAt.timeIntervalSince1970 + Double(index) / 1000])
            }
            if let blob = bundle.txtIndexData {
                try db.execute(sql: "UPDATE books SET txt_index_v1 = ? WHERE id = ?", arguments: [blob, book.id])
            }
            if let progress = bundle.progress {
                try db.execute(
                    sql: """
                    INSERT INTO reading_progress(book_id, locator_json, progression, updated_at)
                    VALUES (?, ?, ?, ?)
                    """,
                    arguments: [
                        book.id, progress.locatorData, progress.progression,
                        progress.updatedAt.timeIntervalSince1970,
                    ]
                )
            }
            for chapter in bundle.chapters {
                try db.execute(
                    sql: """
                    INSERT INTO chapters(book_id, chapter_index, title, start_utf16, length_utf16)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        book.id, chapter.index, chapter.title, chapter.startUTF16, chapter.lengthUTF16,
                    ]
                )
            }
            for bookmark in bundle.bookmarks {
                try db.execute(
                    sql: """
                    INSERT INTO bookmarks(id, book_id, locator_json, title, excerpt, created_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        bookmark.id, book.id, bookmark.locatorData, bookmark.title,
                        bookmark.excerpt, bookmark.createdAt.timeIntervalSince1970,
                    ]
                )
            }
            for highlight in bundle.highlights {
                try db.execute(
                    sql: """
                    INSERT INTO highlights
                    (id, book_id, locator_json, quote, color, note, txt_range_start, txt_range_end,
                     pdf_rects_json, style, pdf_start_page, pdf_start_char, pdf_end_page, pdf_end_char,
                     pdf_page_rects_json, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        highlight.id, book.id, highlight.locatorData, highlight.quote,
                        highlight.color, highlight.note, highlight.txtRangeStart,
                        highlight.txtRangeEnd, highlight.pdfRectsData, highlight.style,
                        highlight.pdfStartPage, highlight.pdfStartCharOffset,
                        highlight.pdfEndPage, highlight.pdfEndCharOffset,
                        highlight.pdfPageRectsData,
                        highlight.createdAt.timeIntervalSince1970,
                        highlight.updatedAt.timeIntervalSince1970,
                    ]
                )
            }
            for segment in bundle.segments {
                try db.execute(
                    sql: """
                    INSERT INTO search_segments(book_id, segment_index, title, text, locator_json)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        book.id, segment.segmentIndex, segment.title, segment.text, segment.locatorData,
                    ]
                )
            }
        }
    }

    // MARK: - Snapshot

    // MARK: - Collections

    func collections() throws -> [BookCollection] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM collections ORDER BY created_at ASC, id ASC"
            )
            return rows.map { row in
                BookCollection(
                    id: row["id"],
                    name: row["name"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"])
                )
            }
        }
    }

    func createCollection(name: String, at date: Date = Date()) throws -> BookCollection {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.collection("合集名称不能为空") }
        guard trimmed.count <= 60 else { throw LibraryError.collection("合集名称过长") }
        let collection = BookCollection(
            id: UUID().uuidString,
            name: trimmed,
            createdAt: date,
            updatedAt: date
        )
        try dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO collections(id, name, created_at, updated_at) VALUES (?, ?, ?, ?)",
                arguments: [
                    collection.id,
                    collection.name,
                    collection.createdAt.timeIntervalSince1970,
                    collection.updatedAt.timeIntervalSince1970,
                ]
            )
        }
        return collection
    }

    func renameCollection(id: String, name: String, at date: Date = Date()) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.collection("合集名称不能为空") }
        guard trimmed.count <= 60 else { throw LibraryError.collection("合集名称过长") }
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE collections SET name = ?, updated_at = ? WHERE id = ?",
                arguments: [trimmed, date.timeIntervalSince1970, id]
            )
            guard db.changesCount > 0 else {
                throw LibraryError.collection("合集不存在")
            }
        }
    }

    func deleteCollection(id: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM collection_books WHERE collection_id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM collections WHERE id = ?", arguments: [id])
        }
    }

    func addBooks(_ bookIds: [String], toCollection id: String, at date: Date = Date()) throws {
        guard !bookIds.isEmpty else { return }
        try dbQueue.write { db in
            guard (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM collections WHERE id = ?", arguments: [id]) ?? 0) > 0 else {
                throw LibraryError.collection("合集不存在")
            }
            for bookId in Set(bookIds) {
                guard (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM books WHERE id = ?", arguments: [bookId]) ?? 0) > 0 else {
                    continue
                }
                try db.execute(
                    sql: "INSERT OR IGNORE INTO collection_books(collection_id, book_id, added_at) VALUES (?, ?, ?)",
                    arguments: [id, bookId, date.timeIntervalSince1970]
                )
            }
            try db.execute(
                sql: "UPDATE collections SET updated_at = ? WHERE id = ?",
                arguments: [date.timeIntervalSince1970, id]
            )
        }
    }

    func removeBooks(_ bookIds: [String], fromCollection id: String, at date: Date = Date()) throws {
        guard !bookIds.isEmpty else { return }
        try dbQueue.write { db in
            for bookId in Set(bookIds) {
                try db.execute(
                    sql: "DELETE FROM collection_books WHERE collection_id = ? AND book_id = ?",
                    arguments: [id, bookId]
                )
            }
            try db.execute(
                sql: "UPDATE collections SET updated_at = ? WHERE id = ?",
                arguments: [date.timeIntervalSince1970, id]
            )
        }
    }

    func bookIDs(inCollection id: String) throws -> Set<String> {
        try dbQueue.read { db in
            let ids = try String.fetchAll(
                db,
                sql: "SELECT book_id FROM collection_books WHERE collection_id = ? AND book_id NOT IN (SELECT source FROM merged_books)",
                arguments: [id]
            )
            return Set(ids)
        }
    }

    // MARK: - Book tags

    func tags(forBookId bookId: String) throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT tag FROM book_tags WHERE book_id = ? ORDER BY created_at ASC, tag ASC",
                arguments: [bookId]
            )
        }
    }

    func allBookTags() throws -> [String: [String]] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT book_id, tag FROM book_tags ORDER BY created_at ASC, tag ASC"
            )
            var result: [String: [String]] = [:]
            for row in rows {
                let bookId: String = row["book_id"]
                let tag: String = row["tag"]
                result[bookId, default: []].append(tag)
            }
            return result
        }
    }

    func allUniqueTags() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT tag FROM book_tags WHERE book_id NOT IN (SELECT source FROM merged_books) GROUP BY tag ORDER BY COUNT(*) DESC, tag ASC"
            )
        }
    }

    func setTags(_ rawTags: [String], forBookId bookId: String, at date: Date = Date()) throws {
        var normalized: [String] = []
        var seen = Set<String>()
        for raw in rawTags {
            let trimmed = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            normalized.append(trimmed)
            if normalized.count >= 12 { break }
        }
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM book_tags WHERE book_id = ?", arguments: [bookId])
            let base = date.timeIntervalSince1970
            for (index, tag) in normalized.enumerated() {
                try db.execute(
                    sql: "INSERT INTO book_tags(book_id, tag, created_at) VALUES (?, ?, ?)",
                    arguments: [bookId, tag, base + Double(index) * 0.001]
                )
            }
        }
    }

    // MARK: - Global notes hub

    func fetchAllGlobalNotes() throws -> [GlobalNoteItem] {
        try dbQueue.read { db in
            var items: [GlobalNoteItem] = []
            let highlightRows = try Row.fetchAll(
                db,
                sql: """
                SELECT h.id, h.book_id, b.title, b.format, h.quote, h.note, h.color, h.created_at
                FROM highlights h
                JOIN books b ON b.id = h.book_id AND b.id NOT IN (SELECT source FROM merged_books)
                """
            )
            for row in highlightRows {
                items.append(
                    GlobalNoteItem(
                        id: "hl-\(row["id"] as String)",
                        kind: .highlight,
                        bookId: row["book_id"],
                        bookTitle: row["title"],
                        bookFormat: BookFormat(rawValue: row["format"]) ?? .txt,
                        quote: row["quote"] ?? "",
                        note: row["note"] ?? "",
                        color: HighlightColor(rawValue: row["color"] ?? "yellow") ?? .yellow,
                        createdAt: Date(timeIntervalSince1970: row["created_at"] ?? 0)
                    )
                )
            }
            let bookmarkRows = try Row.fetchAll(
                db,
                sql: """
                SELECT m.id, m.book_id, b.title, b.format, m.title AS bm_title, m.excerpt, m.created_at
                FROM bookmarks m
                JOIN books b ON b.id = m.book_id AND b.id NOT IN (SELECT source FROM merged_books)
                """
            )
            for row in bookmarkRows {
                let bmTitle: String = row["bm_title"] ?? ""
                let excerpt: String = row["excerpt"] ?? ""
                items.append(
                    GlobalNoteItem(
                        id: "bm-\(row["id"] as String)",
                        kind: .bookmark,
                        bookId: row["book_id"],
                        bookTitle: row["title"],
                        bookFormat: BookFormat(rawValue: row["format"]) ?? .txt,
                        quote: excerpt.isEmpty ? bmTitle : excerpt,
                        note: excerpt.isEmpty ? "" : bmTitle,
                        color: nil,
                        createdAt: Date(timeIntervalSince1970: row["created_at"] ?? 0)
                    )
                )
            }
            return items.sorted { $0.createdAt > $1.createdAt }
        }
    }

    // MARK: - Reading statistics

    func recordReadingSession(
        bookId: String,
        durationSeconds: Double,
        units: Int,
        completed: Bool,
        date: Date = Date(),
        calendar: Calendar = .current,
        active: [DateInterval] = []
    ) throws {
        let duration = max(0, durationSeconds)
        let unitCount = max(0, units)
        guard duration > 0 || unitCount > 0 || completed else { return }
        let slices = ReadingStatsClock.slices(ending: date, duration: duration, units: unitCount, active: active, calendar: calendar)
        let endedAt = date.timeIntervalSince1970
        let session = UUID().uuidString
        try dbQueue.write { db in
            for (i, slice) in slices.enumerated() {
                let day = ReadingStatsClock.dayKey(for: slice.start, calendar: calendar)
                let id = i == 0 ? session : "\(session)/\(i)"
                try db.execute(sql: """
                    INSERT INTO reading_sessions
                    (id, book_id, day, started_at, ended_at, duration_seconds, units, completed)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [id, bookId, day, slice.start.timeIntervalSince1970, slice.end.timeIntervalSince1970,
                                     slice.seconds, slice.units, completed && i == slices.count - 1 ? 1 : 0])
            }
            if completed {
                let row = try Row.fetchOne(
                    db,
                    sql: "SELECT title, format FROM books WHERE id = ?",
                    arguments: [bookId]
                )
                let title: String = row?["title"] ?? ""
                let format: String = row?["format"] ?? BookFormat.txt.rawValue
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO reading_completions(book_id, title, format, completed_at)
                    VALUES (?, ?, ?, ?)
                    """,
                    arguments: [bookId, title, format, endedAt]
                )
            }
        }
    }

    func recordPrivateReadingAggregate(
        durationSeconds: Double,
        units: Int,
        completedCount: Int,
        date: Date = Date(),
        calendar: Calendar = .current,
        active: [DateInterval] = []
    ) throws {
        let duration = max(0, durationSeconds)
        let unitCount = max(0, units)
        let completions = max(0, completedCount)
        guard duration > 0 || unitCount > 0 || completions > 0 else { return }
        let slices = ReadingStatsClock.slices(ending: date, duration: duration, units: unitCount, active: active, calendar: calendar)
        try dbQueue.write { db in
            for (i, slice) in slices.enumerated() {
                let day = ReadingStatsClock.dayKey(for: slice.start, calendar: calendar)
                try db.execute(sql: """
                    INSERT INTO reading_private_daily(day, duration_seconds, units, completions)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(day) DO UPDATE SET
                        duration_seconds = duration_seconds + excluded.duration_seconds,
                        units = units + excluded.units,
                        completions = completions + excluded.completions
                    """, arguments: [day, slice.seconds, slice.units, i == slices.count - 1 ? completions : 0])
            }
        }
    }

    func fetchReadingStats(
        now: Date = Date(),
        calendar: Calendar = .current,
        includePrivateAggregate: Bool = true
    ) throws -> ReadingStatsSummary {
        try dbQueue.read { db in
            var summary = ReadingStatsSummary()
            let sessionRows = try Row.fetchAll(
                db,
                sql: """
                SELECT day, SUM(duration_seconds) AS seconds, SUM(units) AS units
                FROM reading_sessions GROUP BY day
                """
            )
            for row in sessionRows {
                let day: String = row["day"]
                let seconds: Double = row["seconds"] ?? 0
                let units: Int = row["units"] ?? 0
                summary.dailyDurationSeconds[day, default: 0] += seconds
                summary.totalDurationSeconds += seconds
                summary.totalUnits += units
            }
            if includePrivateAggregate {
                let privateRows = try Row.fetchAll(
                    db,
                    sql: "SELECT day, duration_seconds, units, completions FROM reading_private_daily"
                )
                for row in privateRows {
                    let day: String = row["day"]
                    let seconds: Double = row["duration_seconds"] ?? 0
                    let units: Int = row["units"] ?? 0
                    let completions: Int = row["completions"] ?? 0
                    summary.dailyDurationSeconds[day, default: 0] += seconds
                    summary.totalDurationSeconds += seconds
                    summary.totalUnits += units
                    summary.privateDurationSeconds += seconds
                    summary.privateUnits += units
                    summary.privateCompletionCount += completions
                }
            }
            let todayKey = ReadingStatsClock.dayKey(for: now, calendar: calendar)
            summary.todayDurationSeconds = summary.dailyDurationSeconds[todayKey] ?? 0

            let hourlyRows = try Row.fetchAll(
                db,
                sql: "SELECT started_at, duration_seconds FROM reading_sessions WHERE duration_seconds > 0"
            )
            for row in hourlyRows {
                let startedAt: Double = row["started_at"] ?? 0
                let duration: Double = row["duration_seconds"] ?? 0
                let hour = calendar.component(.hour, from: Date(timeIntervalSince1970: startedAt))
                summary.hourlyDurationSeconds[hour, default: 0] += duration
            }

            let bookRows = try Row.fetchAll(
                db,
                sql: """
                SELECT s.book_id, b.title, b.format, b.progression,
                       SUM(s.duration_seconds) AS seconds, COUNT(DISTINCT substr(s.id, 1, 36)) AS sessions
                FROM reading_sessions s
                JOIN books b ON b.id = s.book_id
                WHERE s.book_id != ''
                GROUP BY s.book_id
                ORDER BY seconds DESC
                LIMIT 12
                """
            )
            summary.bookStats = bookRows.map { row in
                BookReadingStat(
                    bookId: row["book_id"],
                    title: row["title"],
                    format: BookFormat(rawValue: row["format"]) ?? .txt,
                    durationSeconds: row["seconds"] ?? 0,
                    sessionCount: row["sessions"] ?? 0,
                    progression: row["progression"] ?? 0
                )
            }

            let tagRows = try Row.fetchAll(
                db,
                sql: """
                SELECT t.tag, SUM(s.duration_seconds) AS seconds, COUNT(DISTINCT t.book_id) AS book_count
                FROM book_tags t
                JOIN reading_sessions s ON s.book_id = t.book_id
                WHERE s.book_id != ''
                GROUP BY t.tag
                ORDER BY seconds DESC, book_count DESC
                LIMIT 12
                """
            )
            summary.tagStats = tagRows.map { row in
                TagReadingStat(
                    tag: row["tag"],
                    durationSeconds: row["seconds"] ?? 0,
                    bookCount: row["book_count"] ?? 0
                )
            }
            let completionRows = try Row.fetchAll(
                db,
                sql: "SELECT book_id, title, format, completed_at FROM reading_completions ORDER BY completed_at DESC"
            )
            summary.completedBooks = completionRows.map { row in
                let rawFormat: String = row["format"]
                return ReadingCompletion(
                    bookId: row["book_id"],
                    title: row["title"],
                    format: BookFormat(rawValue: rawFormat) ?? .txt,
                    completedAt: Date(timeIntervalSince1970: row["completed_at"])
                )
            }
            return summary
        }
    }

    func fetchDailyReadingDetails(dayKey: String) throws -> [DailyBookReadingDetail] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT s.book_id, b.title, b.format,
                       SUM(s.duration_seconds) AS seconds, COUNT(DISTINCT substr(s.id, 1, 36)) AS sessions
                FROM reading_sessions s
                JOIN books b ON b.id = s.book_id
                WHERE s.day = ? AND s.book_id != ''
                GROUP BY s.book_id
                ORDER BY seconds DESC, b.title ASC
                """,
                arguments: [dayKey]
            )
            return rows.map { row in
                DailyBookReadingDetail(
                    bookId: row["book_id"],
                    title: row["title"],
                    format: BookFormat(rawValue: row["format"]) ?? .txt,
                    durationSeconds: row["seconds"] ?? 0,
                    sessionCount: row["sessions"] ?? 0
                )
            }
        }
    }

    func resetReadingStats() throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM reading_sessions")
            try db.execute(sql: "DELETE FROM reading_completions")
            try db.execute(sql: "DELETE FROM reading_private_daily")
        }
    }

    func snapshot(to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try dbQueue.vacuum(into: destination.path)
    }

    // MARK: - Mapping

    static func mapBook(_ row: Row) -> Book {
        let formatRaw: String = row["format"]
        return Book(
            id: row["id"],
            title: row["title"],
            author: row["author"],
            format: BookFormat(rawValue: formatRaw) ?? .txt,
            fileHash: row["file_hash"],
            fileName: row["file_name"],
            fileSize: row["file_size"],
            coverPath: row["cover_path"],
            coverRecipe: LibraryCoverRecipe.decode(row["cover_recipe_v1"]),
            txtAppendStartUTF16: row["txt_append_start_utf16"],
            addedAt: Date(timeIntervalSince1970: row["added_at"]),
            lastOpenedAt: (row["last_opened_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
            progression: row["progression"],
            isPinned: ((row["is_pinned"] as Int64?) ?? 0) != 0,
            importNote: row["import_note"]
        )
    }

    private static let maxOccurrencesPerSegment = 6

    // Search segments use the imported chapters, even when the reader uses custom rules.
    // Fetch each matching chapter and the original text length once per search snapshot.
    private struct TXTSearchChapter {
        let start: Int
        let length: Int
        let total: Int
    }

    private static func searchHits(rows: [Row], query: String, limit: Int, db: Database) throws -> [SearchHit] {
        var chapters: [String: [Int: TXTSearchChapter]] = [:]
        var hits: [SearchHit] = []
        for row in rows {
            guard let data: Data = row["locator_json"],
                  let locator = try? ReadingLocator.decode(data) else { continue }
            var chapter: TXTSearchChapter?
            if case let .txt(target) = locator {
                let id: String = row["book_id"]
                chapter = chapters[id]?[target.chapterIndex]
                if chapter == nil, let record = try Row.fetchOne(db, sql: """
                    SELECT c.start_utf16, c.length_utf16,
                           tail.start_utf16 AS tail_start, tail.length_utf16 AS tail_length
                    FROM chapters c JOIN chapters tail ON tail.book_id = c.book_id
                    WHERE c.book_id = ? AND c.chapter_index = ?
                    ORDER BY tail.chapter_index DESC LIMIT 1
                    """, arguments: [id, target.chapterIndex]) {
                    let tail: Int = record["tail_start"]
                    let length: Int = record["tail_length"]
                    if tail >= 0, length > 0, length <= Int.max - tail {
                        chapter = TXTSearchChapter(start: record["start_utf16"], length: record["length_utf16"],
                                                   total: tail + length)
                        chapters[id, default: [:]][target.chapterIndex] = chapter
                    }
                }
            }
            let matches = mapSearchHits(row: row, query: query, decodedLocator: locator, chapter: chapter)
            hits.append(contentsOf: matches.prefix(limit - hits.count))
            if hits.count == limit { break }
        }
        return hits
    }

    private static func mapSearchHits(row: Row, query: String, decodedLocator: ReadingLocator,
                                      chapter: TXTSearchChapter?) -> [SearchHit] {
        let rawFormat: String = row["format"]
        let bookId: String = row["book_id"]
        let segmentIndex: Int = row["segment_index"]
        let segmentTitle: String = row["segment_title"]
        let text: String = row["text"]
        let bookTitle: String = row["book_title"]
        let format = BookFormat(rawValue: rawFormat) ?? .txt
        let occurrences = occurrenceRanges(in: text, query: query)

        guard !occurrences.isEmpty else {
            return [
                SearchHit(
                    id: "\(bookId)-\(segmentIndex)-0",
                    bookId: bookId,
                    bookTitle: bookTitle,
                    format: format,
                    title: segmentTitle,
                    snippet: makeFallbackSnippet(text: text),
                    locator: decodedLocator
                ),
            ]
        }

        return occurrences.enumerated().map { occurrence, range in
            SearchHit(
                id: "\(bookId)-\(segmentIndex)-\(occurrence)",
                bookId: bookId,
                bookTitle: bookTitle,
                format: format,
                title: segmentTitle,
                snippet: makeSnippet(text: text, matchRange: range),
                locator: refineTXTLocation(decodedLocator, matchRange: range, chapter: chapter)
            )
        }
    }

    private static func occurrenceRanges(in text: String, query: String) -> [NSRange] {
        let nsText = text as NSString
        guard nsText.length > 0, !query.isEmpty else { return [] }

        var ranges: [NSRange] = []
        var cursor = 0
        while cursor < nsText.length, ranges.count < maxOccurrencesPerSegment {
            let searchRange = NSRange(location: cursor, length: nsText.length - cursor)
            let range = nsText.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchRange
            )
            guard range.location != NSNotFound, range.length > 0 else { break }
            ranges.append(range)
            cursor = NSMaxRange(range)
        }
        return ranges
    }

    private static func refineTXTLocation(
        _ locator: ReadingLocator,
        matchRange: NSRange,
        chapter: TXTSearchChapter?
    ) -> ReadingLocator {
        guard case let .txt(segment) = locator, segment.utf16Offset >= 0,
              matchRange.location <= Int.max - segment.utf16Offset else { return locator }
        let relative = segment.utf16Offset + matchRange.location
        guard let chapter, chapter.start >= 0, chapter.start < chapter.total,
              chapter.length <= chapter.total - chapter.start, relative < chapter.length,
              matchRange.length <= chapter.length - relative else {
            // An old book without a chapter table can still use its legacy jump.
            guard segment.isLegacy else { return locator }
            return .txt(TXTLocator(chapterIndex: segment.chapterIndex, utf16Offset: relative,
                                   progression: segment.progression))
        }
        let base = chapter.start + segment.utf16Offset
        guard segment.isLegacy || segment.currentAbsoluteUTF16 == base,
              segment.progression == Double(base) / Double(chapter.total) else { return locator }
        let absolute = chapter.start + relative
        return .txt(TXTLocator(chapterIndex: segment.chapterIndex, utf16Offset: relative,
                               progression: Double(absolute) / Double(chapter.total), absoluteUTF16: absolute))
    }

    private static func likePattern(_ query: String) -> String {
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    private static func makeSnippet(
        text: String,
        matchRange: NSRange,
        radius: Int = 36
    ) -> String {
        let nsText = text as NSString
        let length = nsText.length
        guard length > 0 else { return "" }

        let matchStart = min(max(matchRange.location, 0), length)
        let matchEnd = min(max(NSMaxRange(matchRange), matchStart), length)
        let rawStart = max(0, matchStart - radius)
        let rawEnd = min(length, matchEnd + radius)

        var start = rawStart
        if start > 0, start < length {
            start = nsText.rangeOfComposedCharacterSequence(at: start).location
        }
        var end = rawEnd
        if end > 0, end < length {
            end = max(end, NSMaxRange(nsText.rangeOfComposedCharacterSequence(at: end - 1)))
        }

        let window = nsText.substring(
            with: NSRange(location: start, length: max(0, end - start))
        )
        let normalized = window
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = start > 0 ? "…" : ""
        let suffix = end < length ? "…" : ""
        return prefix + normalized + suffix
    }

    private static func makeFallbackSnippet(text: String, radius: Int = 36) -> String {
        let normalized = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > radius * 2 else { return normalized }
        return String(normalized.prefix(radius * 2)) + "…"
    }
}
