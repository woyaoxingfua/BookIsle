import Foundation
import CryptoKit
import GRDB

enum MergeAction {
    case pair(MergePair)
    case join([Book], String)
}

struct MergeAddition: Equatable {
    let addedUTF16Count: Int
    let affectedChapterTitles: [String]
    let affectedChapterCount: Int
    let excerpt: String
    let isExcerptTruncated: Bool
}

struct MergePair: Identifiable {
    enum Kind: String { case update = "TXT 续更", duplicate = "正文相同", possible = "疑似副本" }
    let source: Book
    let target: Book
    let kind: Kind
    var headerChanged = false
    var takeOriginalProgress = true
    var addition: MergeAddition? = nil
    var id: String { source.id + "/" + target.id }
    var reversed: Self { Self(source: target, target: source, kind: kind) }
}

struct MergeScan {
    var pairs: [MergePair] = []
    var skipped = 0

    static func scan(_ books: [Book], load: (Book) throws -> Data) throws -> Self {
        struct Entry {
            let book: Book
            let count: Int
            let digest: Data
        }
        var result = Self()
        var buckets: [Data: [Entry]] = [:]
        var shortLengths = Set<Int>()
        var matched = Set<String>()
        var hints = [String: [Entry]]()
        var serials = [Data: [Entry]]()
        func add(_ a: Book, _ b: Book, _ kind: MergePair.Kind, header: Bool = false) {
            let key = [a.id, b.id].sorted().joined(separator: "/")
            if matched.insert(key).inserted { result.pairs.append(MergePair(source: a, target: b, kind: kind, headerChanged: header)) }
        }
        // Retain only fingerprints. A matching start is a hint, never proof of an update.
        for book in books where book.format == .txt {
            try Task.checkCancellation()
            do {
                let text = try read(book, load: load)
                let key = Data(text.utf8.prefix(256))
                if key.count < 256 { shortLengths.insert(key.count) }
                let digest = Data(SHA256.hash(data: Data(text.utf8)))
                let entry = Entry(book: book, count: text.utf16.count, digest: digest)
                buckets[key, default: []].append(entry)
                if let header = SerialHeader.parse(text) {
                    let body = text.utf16.dropFirst(header.end)
                    let key = Data(String(decoding: body.prefix(128), as: UTF16.self).utf8)
                    serials[key, default: []].append(entry)
                }
                let title = DuplicateBookDetector.workTitle(book.title)
                if !title.isEmpty { hints["name:" + title, default: []].append(entry) }
                // A changed banner or file name should not hide the same opening chapters.
                let sample = String(text.prefix(8192))
                if let heading = sample.range(of: #"(?m)^\h*第[一二三四五六七八九十零〇0-9０-９]+[章回节卷]"#,
                                              options: .regularExpression) {
                    let excerpt = sample[heading.lowerBound...].prefix(512).filter { !$0.isWhitespace }
                    if excerpt.count >= 128 {
                        let fingerprint = Data(SHA256.hash(data: Data(excerpt.utf8))).base64EncodedString()
                        hints["body:" + fingerprint, default: []].append(entry)
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.skipped += 1 }
        }
        // Very short chapters can still be the complete prefix of a longer import.
        for (key, group) in buckets {
            for length in shortLengths where length < key.count {
                guard let short = buckets[Data(key.prefix(length))]?.first else { continue }
                let old = try read(short.book, load: load)
                for item in group {
                    try Task.checkCancellation()
                    if try extends(old, read(item.book, load: load)) {
                        add(short.book, item.book, .update)
                        break
                    }
                }
            }
        }
        for group in buckets.values where group.count > 1 {
            let sorted = group.sorted { $0.count != $1.count ? $0.count < $1.count : $0.book.addedAt < $1.book.addedAt }
            var unique: [Entry] = []
            var canonical: [Data: Book] = [:]
            for item in sorted {
                if let first = canonical[item.digest] { add(item.book, first, .duplicate) }
                else { canonical[item.digest] = item.book; unique.append(item) }
            }
            for (index, item) in unique.enumerated() where index + 1 < unique.count {
                try Task.checkCancellation()
                let old = try read(item.book, load: load)
                for other in unique.dropFirst(index + 1) where other.count > item.count {
                    try Task.checkCancellation()
                    let newer = try read(other.book, load: load)
                    if extends(old, newer) { add(item.book, other.book, .update); break }
                }
            }
        }
        for group in serials.values where group.count > 1 {
            let editions = group.sorted { $0.count < $1.count }
            for (index, item) in editions.dropLast().enumerated() {
                try Task.checkCancellation()
                let old = try read(item.book, load: load)
                for other in editions.dropFirst(index + 1) where other.count > item.count {
                    try Task.checkCancellation()
                    let key = [item.book.id, other.book.id].sorted().joined(separator: "/")
                    guard !matched.contains(key) else { continue }
                    if SerialHeader.alignment(old, try read(other.book, load: load)) != nil {
                        add(item.book, other.book, .update, header: true)
                        break
                    }
                }
            }
        }
        for group in DuplicateBookDetector.detect(in: books) {
            guard let first = group.books.first else { continue }
            for next in group.books.dropFirst() { add(next, first, .possible) }
        }
        for group in hints.values where group.count > 1 {
            let sorted = group.sorted { $0.book.addedAt < $1.book.addedAt }
            for (a, b) in zip(sorted, sorted.dropFirst()) { add(a.book, b.book, .possible) }
        }
        result.pairs.sort { $0.source.title.localizedStandardCompare($1.source.title) == .orderedAscending }
        return result
    }

    static func additionPreview(
        for pair: MergePair,
        load: (Book) throws -> Data,
        chapters: (Book) throws -> [TXTChapter]
    ) throws -> MergeAddition? {
        guard pair.kind == .update else { return nil }
        let old = try read(pair.source, load: load)
        let new = try read(pair.target, load: load)
        let alignment = pair.headerChanged ? SerialHeader.alignment(old, new) : nil
        if pair.headerChanged {
            guard alignment != nil else { throw TXTRevisionError.expired }
        } else {
            guard extends(old, new) else { throw TXTRevisionError.expired }
        }
        let start = old.utf16.count + (alignment?.shift ?? 0)
        let newText = new as NSString
        guard start >= 0, start < newText.length else { throw TXTRevisionError.expired }

        let excerptRange = NSRange(location: start, length: min(800, newText.length - start))
        let safeRange = newText.rangeOfComposedCharacterSequences(for: excerptRange)
        let excerpt = newText.substring(with: safeRange)
        let affected = try chapters(pair.target).filter { $0.endUTF16 > start && $0.startUTF16 < newText.length }
        return MergeAddition(
            addedUTF16Count: newText.length - start,
            affectedChapterTitles: affected.prefix(12).map(\.title),
            affectedChapterCount: affected.count,
            excerpt: excerpt,
            isExcerptTruncated: safeRange.upperBound < newText.length
        )
    }

    static func extends(_ old: String, _ new: String) -> Bool {
        let n = old.utf16.count
        guard n > 0, new.utf16.count > n, new.utf16.starts(with: old.utf16) else { return false }
        let rest = NSRange(location: n, length: new.utf16.count - n)
        return (new as NSString).rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
                                                  options: [], range: rest).location != NSNotFound
    }

    static func read(_ book: Book, load: (Book) throws -> Data) throws -> String {
        guard book.format == .txt else { throw TXTRevisionError.invalidFile }
        let data = try load(book)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == book.fileHash else {
            throw TXTRevisionError.expired
        }
        return TXTParser.normalize(try TXTParser.decode(data: data))
    }

    static func concatenate(_ parts: [Book], into url: URL, load: (Book) throws -> Data) throws {
        guard parts.count >= 2, Set(parts.map(\.id)).count == parts.count else { throw TXTRevisionError.invalidFile }
        try Data().write(to: url, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        var bytes = 0
        for (i, book) in parts.enumerated() {
            try Task.checkCancellation()
            let text = try read(book, load: load)
            let data = Data(text.utf8)
            bytes += data.count + (i == 0 ? 0 : 2)
            guard bytes <= BatchImportService.maxBookFileSize else {
                throw LibraryError.importFailed("拼接后超过单本大小限制。")
            }
            if i > 0 { try output.write(contentsOf: Data("\n\n".utf8)) }
            try output.write(contentsOf: data)
        }
    }
}

extension AppDatabase {
    func archivedIDs() throws -> Set<String> {
        try dbQueue.read { db in Set(try String.fetchAll(db, sql: "SELECT source FROM merged_books")) }
    }

    func unarchive(_ id: String) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM merged_books WHERE source = ?", arguments: [id]) }
    }

    // Keep both files and original records intact. Only copy verified TXT anchors.
    func combine(_ pair: MergePair, load: (Book) throws -> Data) throws {
        let a = pair.source, b = pair.target
        guard a.id != b.id else { throw TXTRevisionError.expired }
        var anchors: (TXTAnchorResolver, TXTAnchorResolver)?
        var appendedAt: Int?
        var header: SerialHeader.Alignment?
        if pair.kind != .possible {
            let old = try MergeScan.read(a, load: load)
            let new = try MergeScan.read(b, load: load)
            if pair.kind == .update {
                if pair.headerChanged { header = SerialHeader.alignment(old, new) }
                guard header != nil || MergeScan.extends(old, new) else { throw TXTAppendDatabaseError.invalidAppend }
                appendedAt = old.utf16.count + (header?.shift ?? 0)
            } else if !old.utf16.elementsEqual(new.utf16) { throw TXTRevisionError.expired }
            anchors = try (TXTAnchorResolver(normalizedText: old, chapters: chapters(bookId: a.id)),
                           TXTAnchorResolver(normalizedText: new, chapters: chapters(bookId: b.id)))
        }
        try Task.checkCancellation()
        try dbQueue.write { db in
            for book in [a, b] {
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT * FROM books WHERE id = ? AND id NOT IN (SELECT source FROM merged_books)
                    """, arguments: [book.id]), Self.mapBook(row) == book else { throw TXTRevisionError.expired }
            }
            if let (source, destination) = anchors {
                func mapped(_ row: Row, highlight: Bool = false) throws -> TXTLocator {
                    let data: Data = row["locator_json"]
                    let locator = try ReadingLocator.decode(data)
                    let resolution: TXTAnchorResolver.Resolution
                    if highlight {
                        let mark = Highlight(id: row["id"], bookId: a.id, locator: locator, quote: row["quote"],
                                             txtRangeStart: row["txt_range_start"], txtRangeEnd: row["txt_range_end"])
                        resolution = source.resolve(highlight: mark)
                    } else { resolution = source.resolve(locator) }
                    guard case let .verified(offset, _) = resolution, offset >= (header?.oldStart ?? 0),
                          let target = destination.locator(at: offset + (header?.shift ?? 0))
                    else { throw TXTAppendDatabaseError.uncertainProgress }
                    return target
                }
                let useSource = b.progression == 0 || (pair.takeOriginalProgress && a.progression > 0)
                if useSource, let row = try Row.fetchOne(db, sql: "SELECT * FROM reading_progress WHERE book_id = ?", arguments: [a.id]) {
                    var position = try mapped(row)
                    if pair.kind == .duplicate && a.progression == 1 { position.progression = 1 }
                    let data = try ReadingLocator.txt(position).encoded()
                    try db.execute(sql: """
                        INSERT OR REPLACE INTO reading_progress (book_id, locator_json, progression, updated_at)
                        VALUES (?, ?, ?, ?)
                        """, arguments: [b.id, data, position.progression, Date().timeIntervalSince1970])
                    try db.execute(sql: "UPDATE books SET progression = ?, txt_append_start_utf16 = ? WHERE id = ?",
                                   arguments: [position.progression, appendedAt, b.id])
                } else if useSource && a.progression > 0 { throw TXTAppendDatabaseError.uncertainProgress }
                if let appendedAt, useSource && a.progression == 0 && b.progression == 0 {
                    try db.execute(sql: "UPDATE books SET txt_append_start_utf16 = ? WHERE id = ?", arguments: [appendedAt, b.id])
                }
                for table in ["bookmarks", "highlights"] {
                    let highlight = table == "highlights"
                    let fields = highlight ? "quote, color, note, txt_range_start, txt_range_end, style, created_at, updated_at" :
                        "title, excerpt, created_at"
                    let selected = highlight ? "quote, color, note, txt_range_start + ?, txt_range_end + ?, style, created_at, updated_at" : fields
                    let copies = try Row.fetchAll(db, sql: "SELECT * FROM \(table) WHERE book_id = ?", arguments: [b.id])
                    let byDate = Dictionary(grouping: copies) { $0["created_at"] as Double }
                    for row in try Row.fetchAll(db, sql: "SELECT * FROM \(table) WHERE book_id = ?", arguments: [a.id]) {
                        let new = try mapped(row, highlight: highlight)
                        let originalID: String = row["id"]
                        // A restored source may have been edited since the previous merge.
                        // Compare the mapped content, retaining both versions on conflict.
                        let locator = try ReadingLocator.txt(new).encoded()
                        let existing = byDate[row["created_at"] as Double] ?? []
                        let identical = try existing.contains { copy in
                            let bytes: Data = copy["locator_json"]
                            guard try ReadingLocator.decode(bytes) == .txt(new) else { return false }
                            let keys = highlight ? ["quote", "color", "note", "style"] : ["title", "excerpt"]
                            guard keys.allSatisfy({ (copy[$0] as String?) == (row[$0] as String?) }) else { return false }
                            if highlight {
                                for key in ["txt_range_start", "txt_range_end"] {
                                    let value: Int? = row[key]
                                    if (copy[key] as Int?) != value.map({ $0 + (header?.shift ?? 0) }) { return false }
                                }
                            }
                            return true
                        }
                        if identical { continue }
                        var args: StatementArguments = [UUID().uuidString, b.id, locator]
                        if highlight { args += [header?.shift ?? 0, header?.shift ?? 0] }
                        args += [originalID, a.id]
                        try db.execute(sql: """
                            INSERT INTO \(table) (id, book_id, locator_json, \(fields))
                            SELECT ?, ?, ?, \(selected) FROM \(table) WHERE id = ? AND book_id = ?
                            """, arguments: args)
                    }
                }
            }
            try db.execute(sql: """
                INSERT OR IGNORE INTO book_tags(book_id, tag, created_at)
                SELECT ?, tag, created_at FROM book_tags WHERE book_id = ?
                """, arguments: [b.id, a.id])
            if (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book_tags WHERE book_id = ?", arguments: [b.id]) ?? 0) > 12 {
                throw LibraryError.importFailed("合并后标签超过 12 个，请先整理标签。")
            }
            try db.execute(sql: """
                INSERT OR IGNORE INTO collection_books(collection_id, book_id, added_at)
                SELECT collection_id, ?, added_at FROM collection_books WHERE book_id = ?
                """, arguments: [b.id, a.id])
            var note = b.importNote ?? ""
            if let old = a.importNote, !old.isEmpty, !note.components(separatedBy: "\n\n").contains(old) {
                note += (note.isEmpty ? "" : "\n\n") + old
            }
            try db.execute(sql: "UPDATE books SET import_note = ?, is_pinned = MAX(is_pinned, ?) WHERE id = ?",
                           arguments: [note.isEmpty ? nil : note, a.isPinned ? 1 : 0, b.id])
            // Archive membership belongs to the source. Moving or deleting a target
            // must never bring its previous editions back onto the visible shelf.
            try db.execute(sql: "UPDATE merged_books SET target = ? WHERE target = ?", arguments: [b.id, a.id])
            try db.execute(sql: "INSERT INTO merged_books(source, target) VALUES (?, ?)", arguments: [a.id, b.id])
            try Task.checkCancellation()
        }
    }
}
