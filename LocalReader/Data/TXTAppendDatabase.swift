import Foundation
import GRDB

/// No book text, image or file paths are needed by the confirmation UI.
struct TXTAppendPreview {
    let comparison: TXTAppendReview.Comparison
    let previousChapterCount: Int
    let incomingChapterCount: Int
    let currentAbsoluteUTF16: Int?
    let appendedLocator: TXTLocator
}

enum TXTAppendDatabaseError: LocalizedError, Equatable {
    case staleBook, invalidAppend, duplicate, fileConflict, invalidChapters
    case uncertainProgress, uncertainBookmark, uncertainHighlight

    var errorDescription: String? {
        switch self {
        case .staleBook: return "原书、封面或章节已变化，请重新选择原书。"
        case .invalidAppend: return "新版必须完整保留旧正文，并在末尾增加新内容。"
        case .duplicate: return "书库中已有这份新版文件，不能覆盖原书。"
        case .fileConflict: return "无法安全保留原书或封面，请重新选择文件。"
        case .invalidChapters: return "无法核对新旧章节范围，原书未更改。"
        case .uncertainProgress: return "无法确认旧阅读位置，请打开原书确认位置后再试。"
        case .uncertainBookmark: return "有书签无法准确定位，建议将新版另存为一本书。"
        case .uncertainHighlight: return "有划线与原文不一致，建议将新版另存为一本书。"
        }
    }
}

extension AppDatabase {
    // Read the book identity and its chapters in one snapshot. A stale preview
    // must never pair a newer chapter table with an earlier file.
    private func appendChapters(for book: Book) throws -> [TXTChapter] {
        try dbQueue.read { db in
            guard try Int.fetchOne(db, sql: """
                SELECT 1 FROM books WHERE id = ? AND format = 'txt' AND file_hash = ?
                    AND file_name = ? AND file_size = ? AND cover_path IS ?
                """, arguments: [book.id, book.fileHash, book.fileName, book.fileSize, book.coverPath]) != nil
            else { throw TXTAppendDatabaseError.staleBook }
            return try Row.fetchAll(db, sql: """
                SELECT chapter_index, title, start_utf16, length_utf16 FROM chapters
                WHERE book_id = ? ORDER BY chapter_index
                """, arguments: [book.id]).map {
                TXTChapter(index: $0["chapter_index"], title: $0["title"],
                           startUTF16: $0["start_utf16"], lengthUTF16: $0["length_utf16"])
            }
        }
    }

    /// Both entry points accept plaintext bytes from the caller's current library
    /// session. A preview is never accepted as authority for a later write.
    @discardableResult
    func validateTXTAppend(book: Book, original: Data, incoming: Data) throws -> TXTAppendPreview {
        let revision = try TXTAppendRevision(
            book: book, chapters: appendChapters(for: book), original: original, incoming: incoming,
            config: chapterRule(for: book.id) ?? .default
        )
        return try dbQueue.read { db in
            let records = try revision.rebaseRecords(in: db)
            return TXTAppendPreview(
                comparison: revision.comparison,
                previousChapterCount: revision.chapters.count,
                incomingChapterCount: revision.parsed.chapters.count,
                currentAbsoluteUTF16: records.progress?.currentAbsoluteUTF16,
                appendedLocator: revision.appendedLocator
            )
        }
    }

    /// The caller stages new files first and retains the originals until a
    /// successful commit (and, for a vault, a successful encrypted snapshot).
    @discardableResult
    func applyTXTAppend(
        book: Book, original: Data, incoming: Data, fileName: String, coverPath: String?
    ) throws -> Book {
        guard LibraryPaths.isSafeFileName(fileName),
              fileName.caseInsensitiveCompare(book.fileName) != .orderedSame,
              (coverPath == nil) == (book.coverPath == nil),
              coverPath.map(LibraryPaths.isSafeFileName) ?? true else {
            throw TXTAppendDatabaseError.fileConflict
        }
        let revision = try TXTAppendRevision(
            book: book, chapters: appendChapters(for: book), original: original, incoming: incoming,
            config: chapterRule(for: book.id) ?? .default
        )
        let index = TXTBlockIndex.build(data: incoming, normalized: revision.parsed.text)
        let indexData = try index.map { try JSONEncoder().encode($0) }
        try Task.checkCancellation()

        return try dbQueue.write { db in
            let records = try revision.rebaseRecords(in: db)
            if try Int.fetchOne(db, sql: """
                SELECT 1 FROM books WHERE id <> ?
                AND (file_name = ? COLLATE NOCASE OR cover_path = ? COLLATE NOCASE) LIMIT 1
                """, arguments: [book.id, fileName, coverPath]) != nil {
                throw TXTAppendDatabaseError.fileConflict
            }
            // Keep the entire existing book row, including flags and fields from
            // newer templates that the current recipe decoder may not understand.
            try db.execute(sql: """
                UPDATE books
                SET file_hash = ?, file_name = ?, file_size = ?, cover_path = ?,
                    txt_index_v1 = ?, txt_append_start_utf16 = ?, progression = ?
                WHERE id = ? AND format = 'txt' AND file_hash = ? AND file_name = ?
                  AND cover_path IS ?
                """, arguments: [
                    revision.comparison.incomingHash, fileName, Int64(incoming.count), coverPath,
                    indexData, revision.comparison.appendStart, records.progress?.progression ?? 0,
                    book.id, book.fileHash, book.fileName, book.coverPath
                ])
            guard db.changesCount == 1 else { throw TXTAppendDatabaseError.staleBook }

            try records.update(in: db, bookID: book.id, shift: revision.comparison.header?.shift ?? 0)
            try revision.replaceChaptersAndSearch(in: db)
            try Task.checkCancellation()
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM books WHERE id = ?", arguments: [book.id])
            else { throw TXTAppendDatabaseError.staleBook }
            return Self.mapBook(row)
        }
    }
}

private struct TXTAppendRevision {
    let book: Book
    let chapters: [TXTChapter]
    let comparison: TXTAppendReview.Comparison
    let parsed: ParsedTXT
    let source: TXTAnchorResolver
    let destination: TXTAnchorResolver
    let appendedLocator: TXTLocator

    init(book: Book, chapters: [TXTChapter], original: Data, incoming: Data, config: TXTChapterRuleConfig) throws {
        guard book.format == .txt, book.fileSize == Int64(original.count) else {
            throw TXTAppendDatabaseError.staleBook
        }
        let review: TXTAppendReview
        do {
            review = try TXTAppendReview(original: original, expectedOriginalHash: book.fileHash, chapters: chapters)
        } catch TXTAppendReview.ReviewError.originalHashMismatch {
            throw TXTAppendDatabaseError.staleBook
        }
        let comparison = try review.compare(incoming: incoming)
        guard comparison.outcome == .appendCandidate else { throw TXTAppendDatabaseError.invalidAppend }
        let parsed = try TXTParser.parse(data: incoming, fileName: book.fileName, config: config)
        try Task.checkCancellation()
        let destination = TXTAnchorResolver(normalizedText: parsed.text, chapters: parsed.chapters)
        // A newly detected heading can suppress a short preface. Never silently
        // make text that was readable in the old edition unreachable in the new one.
        guard let first = chapters.first, let newFirst = parsed.chapters.first,
              review.anchors.locator(at: first.startUTF16) != nil,
              newFirst.startUTF16 <= first.startUTF16 + max(0, comparison.header?.shift ?? 0),
              parsed.text.utf16.count == comparison.incomingUTF16,
              let appended = destination.locator(at: comparison.appendStart) else {
            throw TXTAppendDatabaseError.invalidChapters
        }
        self.book = book
        self.chapters = chapters
        self.comparison = comparison
        self.parsed = parsed
        source = review.anchors
        self.destination = destination
        appendedLocator = appended
    }

    /// Read on the same connection and in the same transaction as the final
    /// UPDATE. The reader may have advanced or created annotations since preview.
    func rebaseRecords(in db: Database) throws -> TXTAppendRecords {
        try Task.checkCancellation()
        guard let row = try Row.fetchOne(db, sql: """
            SELECT progression FROM books
            WHERE id = ? AND format = 'txt' AND file_hash = ? AND file_name = ?
              AND file_size = ? AND cover_path IS ?
            """, arguments: [book.id, book.fileHash, book.fileName, book.fileSize, book.coverPath])
        else { throw TXTAppendDatabaseError.staleBook }
        if try Int.fetchOne(db, sql: "SELECT 1 FROM books WHERE file_hash = ? LIMIT 1",
                            arguments: [comparison.incomingHash]) != nil {
            throw TXTAppendDatabaseError.duplicate
        }
        let live = try Row.fetchAll(db, sql: """
            SELECT chapter_index, start_utf16, length_utf16
            FROM chapters WHERE book_id = ? ORDER BY chapter_index
            """, arguments: [book.id])
        guard live.count == chapters.count else { throw TXTAppendDatabaseError.staleBook }
        for (chapter, current) in zip(chapters, live) {
            guard current["chapter_index"] as Int == chapter.index,
                  current["start_utf16"] as Int == chapter.startUTF16,
                  current["length_utf16"] as Int == chapter.lengthUTF16 else {
                throw TXTAppendDatabaseError.staleBook
            }
        }

        var records = TXTAppendRecords()
        let bookProgress: Double = row["progression"]
        if let saved = try Row.fetchOne(db, sql: """
            SELECT locator_json, progression FROM reading_progress WHERE book_id = ?
            """, arguments: [book.id]) {
            let locator = try decode(saved, failure: .uncertainProgress)
            let persisted: Double = saved["progression"]
            guard persisted == bookProgress, persisted == locator.progression else {
                throw TXTAppendDatabaseError.uncertainProgress
            }
            records.progress = try rebase(source.resolve(locator), failure: .uncertainProgress)
        } else if bookProgress != 0 {
            throw TXTAppendDatabaseError.uncertainProgress
        }

        for mark in try Row.fetchAll(db, sql: "SELECT id, locator_json FROM bookmarks WHERE book_id = ?",
                                     arguments: [book.id]) {
            try Task.checkCancellation()
            let locator = try decode(mark, failure: .uncertainBookmark)
            let updated = try rebase(source.resolve(locator), failure: .uncertainBookmark)
            records.bookmarks.append((mark["id"], updated))
        }
        for mark in try Row.fetchAll(db, sql: """
            SELECT id, locator_json, txt_range_start, txt_range_end, quote FROM highlights WHERE book_id = ?
            """, arguments: [book.id]) {
            try Task.checkCancellation()
            let locator = try decode(mark, failure: .uncertainHighlight)
            let highlight = Highlight(
                id: mark["id"], bookId: book.id, locator: locator, quote: mark["quote"],
                txtRangeStart: mark["txt_range_start"], txtRangeEnd: mark["txt_range_end"]
            )
            let updated = try rebase(source.resolve(highlight: highlight), failure: .uncertainHighlight)
            records.highlights.append((highlight.id, updated))
        }
        return records
    }

    private func decode(_ row: Row, failure: TXTAppendDatabaseError) throws -> ReadingLocator {
        guard let bytes: Data = row["locator_json"], let locator = try? ReadingLocator.decode(bytes) else {
            throw failure
        }
        return locator
    }

    private func rebase(
        _ resolution: TXTAnchorResolver.Resolution, failure: TXTAppendDatabaseError
    ) throws -> TXTLocator {
        guard case .verified(let offset, _) = resolution,
              offset >= (comparison.header?.oldStart ?? 0),
              let target = destination.locator(at: offset + (comparison.header?.shift ?? 0)) else { throw failure }
        return target
    }

    func replaceChaptersAndSearch(in db: Database) throws {
        try db.execute(sql: "DELETE FROM chapters WHERE book_id = ?", arguments: [book.id])
        let chapterSQL = try db.makeStatement(sql: """
            INSERT INTO chapters(book_id, chapter_index, title, start_utf16, length_utf16)
            VALUES (?, ?, ?, ?, ?)
            """)
        for chapter in parsed.chapters {
            try Task.checkCancellation()
            try chapterSQL.execute(arguments: [
                book.id, chapter.index, chapter.title, chapter.startUTF16, chapter.lengthUTF16
            ])
        }
        // The existing content-table triggers update search_fts on delete and
        // insert. The same rows also drive the LIKE path for short queries.
        guard try Bool.fetchOne(db, sql: "SELECT index_enabled FROM books WHERE id = ?", arguments: [book.id]) == true else { return }
        try db.execute(sql: "DELETE FROM search_segments WHERE book_id = ?", arguments: [book.id])
        let insertSQL = try db.makeStatement(sql: """
            INSERT INTO search_segments(book_id, segment_index, title, text, locator_json) VALUES (?, ?, ?, ?, ?)
            """)
        for (index, segment) in parsed.segments.enumerated() {
            try Task.checkCancellation()
            // parsed.segments 已经位于新文件坐标系中，不可再经 rebase() 叠加 header.shift。
            guard case .verified(let offset, _) = destination.resolve(segment.locator),
                  let anchor = destination.locator(at: offset) else {
                throw TXTAppendDatabaseError.invalidChapters
            }
            let data = try ReadingLocator.txt(anchor).encoded()
            try insertSQL.execute(arguments: [book.id, index, segment.title, segment.text, data])
        }
    }
}

private struct TXTAppendRecords {
    var progress: TXTLocator?
    var bookmarks: [(String, TXTLocator)] = []
    var highlights: [(String, TXTLocator)] = []

    func update(in db: Database, bookID: String, shift: Int) throws {
        if shift != 0 {
            try db.execute(sql: """
                UPDATE highlights SET txt_range_start = txt_range_start + ?, txt_range_end = txt_range_end + ?
                WHERE book_id = ?
                """, arguments: [shift, shift, bookID])
        }
        if let progress {
            try db.execute(sql: """
                UPDATE reading_progress SET locator_json = ?, progression = ? WHERE book_id = ?
                """, arguments: [try ReadingLocator.txt(progress).encoded(), progress.progression, bookID])
            guard db.changesCount == 1 else { throw TXTAppendDatabaseError.staleBook }
        }
        for (table, marks) in [("bookmarks", bookmarks), ("highlights", highlights)] where !marks.isEmpty {
            let statement = try db.makeStatement(sql: """
                UPDATE \(table) SET locator_json = ? WHERE id = ? AND book_id = ?
                """)
            for (id, locator) in marks {
                try Task.checkCancellation()
                try statement.execute(arguments: [try ReadingLocator.txt(locator).encoded(), id, bookID])
                guard db.changesCount == 1 else { throw TXTAppendDatabaseError.staleBook }
            }
        }
    }
}
