import Foundation
import GRDB
import PDFKit
import ReadiumShared

/// The portable representation deliberately has no database IDs for books,
/// filenames, collections, search corpus or reader caches.
struct BookTransferRecords: Codable, Equatable {
    struct Progress: Codable, Equatable {
        var locator: ReadingLocator
        var progression: Double
        var updatedAt: Date
        var txtAppendStartUTF16: Int?
    }

    struct Mark: Codable, Hashable {
        var sourceID: String
        var locator: ReadingLocator
        var title: String
        var excerpt: String
        var createdAt: Date

        fileprivate var content: Self {
            var value = self
            value.sourceID = ""
            value.createdAt = .distantPast
            return value
        }
    }

    struct Annotation: Codable, Hashable {
        var sourceID: String
        var locator: ReadingLocator
        var quote: String
        var color: HighlightColor
        var style: HighlightStyle
        var note: String
        var txtRangeStart: Int?
        var txtRangeEnd: Int?
        var pdfRects: [PDFRect]?
        var pdfStartPage: Int?
        var pdfStartCharOffset: Int?
        var pdfEndPage: Int?
        var pdfEndCharOffset: Int?
        var pdfPageRects: [PDFPageRect]?
        var createdAt: Date
        var updatedAt: Date

        fileprivate var content: Self {
            var value = self
            value.sourceID = ""
            value.createdAt = .distantPast
            value.updatedAt = .distantPast
            return value
        }
    }

    var version: Int = 1
    let fileHash: String
    let format: BookFormat
    var progress: Progress?
    var bookmarks: [Mark]
    var highlights: [Annotation]

    func validate(for book: Book) throws {
        guard version == 1, fileHash == book.fileHash, format == book.format,
              fileHash.utf8.count == 64, fileHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw TransferRecordError.wrongEdition }
        guard bookmarks.count <= 100_000, highlights.count <= 100_000 else { throw TransferRecordError.invalid }
        func check(_ locator: ReadingLocator) throws {
            guard (0...1).contains(locator.progression) else { throw TransferRecordError.invalid }
            switch (format, locator) {
            case (.txt, .txt(let position)):
                guard position.chapterIndex >= 0, position.utf16Offset >= 0,
                      position.isLegacy || position.currentAbsoluteUTF16 != nil else { throw TransferRecordError.invalid }
            case (.pdf, .pdf(let position)):
                guard position.pageIndex >= 0 else { throw TransferRecordError.invalid }
            case (.epub, .epub(let data)):
                _ = try Self.epubResource(data)
            default: throw TransferRecordError.invalid
            }
        }
        func checkID(_ id: String) throws {
            guard !id.isEmpty, id.utf8.count <= 256, !id.contains("\0") else { throw TransferRecordError.invalid }
        }
        if let progress {
            try check(progress.locator)
            guard progress.progression == progress.locator.progression, progress.updatedAt.timeIntervalSince1970.isFinite
            else { throw TransferRecordError.invalid }
            if let start = progress.txtAppendStartUTF16 {
                guard format == .txt, start > 0 else { throw TransferRecordError.invalid }
            }
            if case .epub(let bytes) = progress.locator {
                guard try Self.withoutExcerpt(progress.locator).epubData == Self.sortedJSON(bytes)
                else { throw TransferRecordError.invalid }
            }
        }
        for mark in bookmarks {
            try checkID(mark.sourceID)
            try check(mark.locator)
            guard mark.createdAt.timeIntervalSince1970.isFinite else { throw TransferRecordError.invalid }
        }
        for item in highlights {
            try checkID(item.sourceID)
            try check(item.locator)
            guard item.createdAt.timeIntervalSince1970.isFinite, item.updatedAt.timeIntervalSince1970.isFinite
            else { throw TransferRecordError.invalid }
            if format != .txt, item.txtRangeStart != nil || item.txtRangeEnd != nil { throw TransferRecordError.invalid }
            if format != .pdf {
                guard item.pdfRects == nil, item.pdfPageRects == nil, item.pdfStartPage == nil, item.pdfEndPage == nil,
                      item.pdfStartCharOffset == nil, item.pdfEndCharOffset == nil else { throw TransferRecordError.invalid }
            }
        }
    }

    private static func sortedJSON(_ bytes: Data) throws -> Data {
        try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: bytes), options: [.sortedKeys])
    }

    /// Even a progress-only Readium locator can contain a quote and context.
    fileprivate static func withoutExcerpt(_ location: ReadingLocator) throws -> ReadingLocator {
        guard case .epub(let bytes) = location else { return location }
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw TransferRecordError.invalid
        }
        let locator = object.filter { ["href", "type", "locations"].contains($0.key) }
        return .epub(data: try JSONSerialization.data(withJSONObject: locator, options: [.sortedKeys]))
    }

    fileprivate static func epubResource(_ bytes: Data) throws -> String {
        guard bytes.count <= 512 * 1024,
              let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let href = object["href"] as? String,
              let url = URLComponents(string: href), url.scheme == nil, url.host == nil, url.query == nil,
              !url.path.contains("\\"), BatchImportService.isSafeArchivePath(url.path),
              let location = try? Locator(jsonData: bytes) else { throw TransferRecordError.invalid }
        for ratio in [location.locations.progression, location.locations.totalProgression].compactMap({ $0 }) {
            guard (0...1).contains(ratio) else { throw TransferRecordError.invalid }
        }
        if let position = location.locations.position, position < 1 { throw TransferRecordError.invalid }
        return url.path
    }
}

private enum TransferRecordError: LocalizedError {
    case wrongEdition, invalid, missingFile
    var errorDescription: String? {
        switch self {
        case .wrongEdition: return "存档与当前原书版本不符，未合并阅读记录。"
        case .invalid: return "阅读记录的位置或标注范围无法核实，未合并本书数据。"
        case .missingFile: return "原书缺失或无法读取，未合并阅读记录。"
        }
    }
}

extension AppDatabase {
    func transferProgress(for book: Book) throws -> BookTransferRecords.Progress? {
        try dbQueue.read { db in
            try Self.readTransfer(db, book: book, progress: true, bookmarks: false, highlights: false).progress
        }
    }

    func exportTransferRecords(for book: Book, progress: Bool, bookmarks: Bool, highlights: Bool,
                               fileURL: URL? = nil) throws -> BookTransferRecords {
        let records = try dbQueue.read { db in
            try Self.readTransfer(db, book: book, progress: progress, bookmarks: bookmarks, highlights: highlights)
        }
        try validateTransferRecords(records, for: book, fileURL: fileURL)
        return records
    }

    /// Validate against the destination's actual bytes and local index. A vault
    /// caller must provide its own session-scoped plaintext URL.
    func validateTransferRecords(_ records: BookTransferRecords, for book: Book, fileURL: URL? = nil) throws {
        try records.validate(for: book)
        guard let current = try self.book(id: book.id), current.fileName == book.fileName,
              current.fileHash == book.fileHash, current.format == book.format, current.fileSize == book.fileSize
        else { throw TransferRecordError.wrongEdition }
        let library = databaseURL.deletingLastPathComponent().deletingLastPathComponent()
        let url = fileURL ?? library.appendingPathComponent("Files").appendingPathComponent(book.fileName)
        guard LibraryPaths.isSafeFileName(book.fileName), url.isFileURL,
              fileURL != nil || databaseURL.deletingLastPathComponent().lastPathComponent == "Databases" else {
            throw TransferRecordError.missingFile
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              Int64(size) == book.fileSize, try BookImporter.sha256Hex(of: url) == book.fileHash
        else { throw TransferRecordError.wrongEdition }
        var locations = records.bookmarks.map(\.locator) + records.highlights.map(\.locator)
        if let progress = records.progress { locations.append(progress.locator) }
        guard !locations.isEmpty else { return }
        switch book.format {
        case .txt:
            let text = try TXTParser.normalizedText(contentsOf: url)
            let anchors = TXTAnchorResolver(normalizedText: text, chapters: try chapters(bookId: book.id))
            let length = text.utf16.count
            for location in locations {
                guard case let .verified(start, _) = anchors.resolve(location),
                      location.progression == 1 || location.progression == Double(start) / Double(length)
                else { throw TransferRecordError.invalid }
            }
            if let start = records.progress?.txtAppendStartUTF16, anchors.locator(at: start) == nil {
                throw TransferRecordError.invalid
            }
            for item in records.highlights {
                let mark = Highlight(bookId: book.id, locator: item.locator, quote: item.quote,
                                     txtRangeStart: item.txtRangeStart, txtRangeEnd: item.txtRangeEnd)
                guard case .verified = anchors.resolve(highlight: mark) else { throw TransferRecordError.invalid }
            }
        case .pdf:
            guard let pdf = PDFKit.PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0 else {
                throw TransferRecordError.missingFile
            }
            for location in locations {
                guard case .pdf(let position) = location, position.pageIndex < pdf.pageCount,
                      let _ = pdf.page(at: position.pageIndex) else { throw TransferRecordError.invalid }
            }
            for item in records.highlights { try Self.checkPDFAnnotation(item, in: pdf) }
        case .epub:
            // Only resources indexed from this edition count. Avoid guessing
            // the destination of a fixed-layout resource with no local evidence.
            var needed = try Set(locations.map { try BookTransferRecords.epubResource($0.epubData) })
            try dbQueue.read { db in
                let cursor = try Data.fetchCursor(db, sql: "SELECT locator_json FROM search_segments WHERE book_id = ?",
                                                  arguments: [book.id])
                while !needed.isEmpty, let data = try cursor.next() {
                    guard case .epub(let bytes) = try ReadingLocator.decode(data),
                          let resource = try? BookTransferRecords.epubResource(bytes) else { continue }
                    needed.remove(resource)
                }
            }
            guard needed.isEmpty else { throw TransferRecordError.invalid }
        }
    }

    private static func checkPDFAnnotation(_ mark: BookTransferRecords.Annotation, in pdf: PDFKit.PDFDocument) throws {
        guard case .pdf(let locator) = mark.locator else { throw TransferRecordError.invalid }
        let start = mark.pdfStartPage ?? locator.pageIndex
        let end = mark.pdfEndPage ?? start
        guard start == locator.pageIndex, start <= end, end < pdf.pageCount else { throw TransferRecordError.invalid }
        if mark.pdfStartPage != nil || mark.pdfEndPage != nil || mark.pdfStartCharOffset != nil || mark.pdfEndCharOffset != nil {
            guard mark.pdfStartPage != nil, mark.pdfEndPage != nil,
                  let a = mark.pdfStartCharOffset, let b = mark.pdfEndCharOffset,
                  let first = pdf.page(at: start), let last = pdf.page(at: end),
                  a >= 0, b > 0, a < first.numberOfCharacters, b <= last.numberOfCharacters,
                  start != end || a < b else { throw TransferRecordError.invalid }
        }
        func valid(_ rect: PDFRect) -> Bool {
            rect.x >= 0 && rect.y >= 0 && rect.width > 0 && rect.height > 0 &&
            rect.x + rect.width <= 1.000001 && rect.y + rect.height <= 1.000001
        }
        let firstRects = mark.pdfRects ?? []
        let allRects = mark.pdfPageRects ?? []
        guard firstRects.allSatisfy(valid),
              allRects.allSatisfy({ (start...end).contains($0.pageIndex) && valid($0.rect) }),
              (!firstRects.isEmpty && start == end) ||
                (allRects.contains(where: { $0.pageIndex == start }) && allRects.contains(where: { $0.pageIndex == end }))
        else { throw TransferRecordError.invalid }
    }

    /// A single transaction per book. Equal content is skipped regardless of
    /// source ID, while an ID collision with a changed note creates a new row.
    func mergeTransferRecords(_ records: BookTransferRecords, into book: Book, replaceProgress: Bool = false,
                              fileURL: URL? = nil, expectedProgress: BookTransferRecords.Progress? = nil) throws {
        try validateTransferRecords(records, for: book, fileURL: fileURL)
        try dbQueue.write { db in
            let current = try Self.readTransfer(db, book: book, progress: records.progress != nil,
                                                bookmarks: !records.bookmarks.isEmpty, highlights: !records.highlights.isEmpty)
            if let progress = records.progress, replaceProgress || current.progress == nil {
                guard current.progress == expectedProgress else { throw BookTransferError.changed }
                let stored = try progress.locator.encoded()
                try db.execute(sql: """
                    INSERT INTO reading_progress(book_id, locator_json, progression, updated_at) VALUES (?, ?, ?, ?)
                    ON CONFLICT(book_id) DO UPDATE SET locator_json = excluded.locator_json,
                        progression = excluded.progression, updated_at = excluded.updated_at
                    """, arguments: [book.id, stored, progress.progression, progress.updatedAt.timeIntervalSince1970])
                try db.execute(sql: """
                    UPDATE books SET progression = ?, txt_append_start_utf16 = COALESCE(txt_append_start_utf16, ?)
                    WHERE id = ?
                    """, arguments: [progress.progression, progress.txtAppendStartUTF16, book.id])
            }
            func availableID(_ proposed: String, table: String) throws -> String {
                let used = try Int.fetchOne(db, sql: "SELECT 1 FROM \(table) WHERE id = ?", arguments: [proposed])
                return used == nil ? proposed : UUID().uuidString
            }
            var seenMarks = Set(current.bookmarks.map(\.content))
            for mark in records.bookmarks where seenMarks.insert(mark.content).inserted {
                try Task.checkCancellation()
                let id = try availableID(mark.sourceID, table: "bookmarks")
                try db.execute(sql: """
                    INSERT INTO bookmarks(id, book_id, locator_json, title, excerpt, created_at) VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [id, book.id, try mark.locator.encoded(), mark.title, mark.excerpt, mark.createdAt.timeIntervalSince1970])
            }
            var seenNotes = Set(current.highlights.map(\.content))
            for item in records.highlights where seenNotes.insert(item.content).inserted {
                try Task.checkCancellation()
                let id = try availableID(item.sourceID, table: "highlights")
                let rects = try item.pdfRects.map { try JSONEncoder().encode($0) }
                let pageRects = try item.pdfPageRects.map { try JSONEncoder().encode($0) }
                try db.execute(sql: """
                    INSERT INTO highlights(id, book_id, locator_json, quote, color, note, txt_range_start, txt_range_end,
                        pdf_rects_json, style, pdf_start_page, pdf_start_char, pdf_end_page, pdf_end_char,
                        pdf_page_rects_json, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [
                        id, book.id, try item.locator.encoded(), item.quote, item.color.rawValue, item.note,
                        item.txtRangeStart, item.txtRangeEnd, rects, item.style.rawValue, item.pdfStartPage,
                        item.pdfStartCharOffset, item.pdfEndPage, item.pdfEndCharOffset, pageRects,
                        item.createdAt.timeIntervalSince1970, item.updatedAt.timeIntervalSince1970
                    ])
            }
            try Task.checkCancellation()
        }
    }

    private static func readTransfer(_ db: Database, book: Book, progress: Bool,
                                     bookmarks: Bool, highlights: Bool) throws -> BookTransferRecords {
        guard let live = try Row.fetchOne(db, sql: """
            SELECT txt_append_start_utf16 FROM books WHERE id = ? AND file_hash = ? AND file_name = ? AND format = ?
            AND id NOT IN (SELECT source FROM merged_books)
            """, arguments: [book.id, book.fileHash, book.fileName, book.format.rawValue])
        else { throw TransferRecordError.wrongEdition }
        var result = BookTransferRecords(fileHash: book.fileHash, format: book.format, bookmarks: [], highlights: [])
        if progress, let row = try Row.fetchOne(db, sql: "SELECT * FROM reading_progress WHERE book_id = ?", arguments: [book.id]) {
            let updated: Double = row["updated_at"]
            let locator = try ReadingLocator.decode(row["locator_json"])
            result.progress = .init(locator: try BookTransferRecords.withoutExcerpt(locator), progression: row["progression"],
                                    updatedAt: Date(timeIntervalSince1970: updated), txtAppendStartUTF16: live["txt_append_start_utf16"])
        }
        if bookmarks {
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM bookmarks WHERE book_id = ? ORDER BY created_at, id",
                                        arguments: [book.id])
            for row in rows {
                let created: Double = row["created_at"]
                result.bookmarks.append(.init(sourceID: row["id"], locator: try ReadingLocator.decode(row["locator_json"]),
                                              title: row["title"], excerpt: row["excerpt"], createdAt: Date(timeIntervalSince1970: created)))
            }
        }
        if highlights {
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM highlights WHERE book_id = ? ORDER BY created_at, id",
                                        arguments: [book.id])
            for row in rows {
                let created: Double = row["created_at"], updated: Double = row["updated_at"]
                let color: String = row["color"], style: String = row["style"]
                guard let parsedColor = HighlightColor(rawValue: color), let parsedStyle = HighlightStyle(rawValue: style) else {
                    throw TransferRecordError.invalid
                }
                let rects: Data? = row["pdf_rects_json"], pages: Data? = row["pdf_page_rects_json"]
                result.highlights.append(.init(
                    sourceID: row["id"], locator: try ReadingLocator.decode(row["locator_json"]), quote: row["quote"],
                    color: parsedColor, style: parsedStyle, note: row["note"],
                    txtRangeStart: row["txt_range_start"], txtRangeEnd: row["txt_range_end"],
                    pdfRects: try rects.map { try JSONDecoder().decode([PDFRect].self, from: $0) },
                    pdfStartPage: row["pdf_start_page"], pdfStartCharOffset: row["pdf_start_char"],
                    pdfEndPage: row["pdf_end_page"], pdfEndCharOffset: row["pdf_end_char"],
                    pdfPageRects: try pages.map { try JSONDecoder().decode([PDFPageRect].self, from: $0) },
                    createdAt: Date(timeIntervalSince1970: created), updatedAt: Date(timeIntervalSince1970: updated)))
            }
        }
        return result
    }
}
