import PDFKit
import Foundation
import ImageIO

enum BookTransferMode: String, CaseIterable { case bookOnly, withData, dataOnly }

struct BookTransferSelection: Identifiable {
    let book: Book
    var mode: BookTransferMode = .bookOnly
    var progress = false
    var bookmarks = false
    var highlights = false
    var cover = false
    var id: String { book.id }
}

enum BookTransferError: LocalizedError {
    case empty, invalid, changed, missing, busy, noRecords, tooLarge, io, lockedPDF

    var errorDescription: String? {
        switch self {
        case .empty: return "请至少选择一本书。"
        case .invalid: return "存档格式不受支持，或文件内容与清单不一致。"
        case .lockedPDF: return "加密 PDF 无法在导出时核对阅读记录，请选择仅原书。"
        case .changed: return "书籍或阅读进度已变化，请重新预览后再操作。"
        case .missing: return "未找到完全相同的原书，请先导入对应版本。"
        case .busy: return "请在普通书架空闲时操作。"
        case .noRecords: return "有仅导出数据的书没有所选记录，请调整导出范围。"
        case .tooLarge: return "所选文件过大，请减少书目后重试。"
        case .io: return "未能处理存档，请检查文件和可用空间。"
        }
    }
}

/// All temporary data is owned by one sheet or one pending operation.
private final class TransferWorkspace {
    let root: URL
    init(paths: LibraryPaths) throws {
        root = paths.stagingDir.appendingPathComponent("book-transfer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    deinit { cleanup() }
}

final class BookTransferOutput: Identifiable {
    let url: URL
    private let workspace: TransferWorkspace
    let skippedPDFs: [String]
    fileprivate init(url: URL, workspace: TransferWorkspace, skippedPDFs: [String] = []) {
        self.skippedPDFs = skippedPDFs
        self.url = url
        self.workspace = workspace
    }
    func cleanup() { workspace.cleanup() }
}

struct BookTransferItem: Identifiable {
    let id: String
    let title: String
    let format: BookFormat
    let isExisting: Bool
    let localProgress: Double?
    let incomingProgress: Double?
    let localUpdated: Date?
    let incomingUpdated: Date?
    let bookmarkCount: Int
    let highlightCount: Int
    let hasCover: Bool
    let unavailableReason: String?
}

private struct TransferManifest: Codable {
    let version: Int
    let created: Date
    let items: [Entry]

    struct Entry: Codable {
        let id: String
        let title: String
        let author: String
        let format: BookFormat
        let fileHash: String
        let fileSize: Int64
        let file: Component?
        let records: Component?
        let cover: Component?
        let recipe: LibraryCoverRecipe?
    }

    struct Component: Codable {
        let path: String
        let size: Int64
        let sha256: String
    }
}

private struct PreparedTransfer {
    let entry: TransferManifest.Entry
    let localID: String?
    let previousProgress: BookTransferRecords.Progress?
    let records: BookTransferRecords?
    let file: URL?
    let cover: URL?
}

final class BookTransferPreview {
    let items: [BookTransferItem]
    fileprivate let owner: AppDatabase
    fileprivate let workspace: TransferWorkspace
    fileprivate let entries: [PreparedTransfer]
    fileprivate init(items: [BookTransferItem], owner: AppDatabase, workspace: TransferWorkspace,
                     entries: [PreparedTransfer]) {
        self.items = items
        self.owner = owner
        self.workspace = workspace
        self.entries = entries
    }
}

enum BookTransferService {
    private static let fm = FileManager.default
    private static let maxManifest: Int64 = 4 * 1024 * 1024
    private static let maxRecords: Int64 = 32 * 1024 * 1024
    static func recordBytes(_ total: Int64, adding bytes: Int64) throws -> Int64 {
        let limit: Int64 = 64 * 1024 * 1024
        guard (0...limit).contains(total), (0...maxRecords).contains(bytes), bytes <= limit - total else {
            throw BookTransferError.tooLarge
        }
        return total + bytes
    }

    private static let maxCover: Int64 = 16 * 1024 * 1024

    private static func measure(_ url: URL, max: Int64) throws -> Int64 {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, let number = attrs[.size] as? NSNumber,
              number.int64Value > 0 else { throw BookTransferError.invalid }
        guard number.int64Value <= max else { throw BookTransferError.tooLarge }
        return number.int64Value
    }

    private static func validateCover(_ url: URL) throws {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(image) as String? == "public.jpeg",
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              (1...12000).contains(w), (1...12000).contains(h), w * h <= 40_000_000
        else { throw BookTransferError.invalid }
    }

    private static func fileStem(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let stem = String(title.prefix(48)).components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return stem.isEmpty ? "电子书" : stem
    }

    static func export(_ choices: [BookTransferSelection], paths: LibraryPaths,
                       database db: AppDatabase) async throws -> BookTransferOutput {
        guard !choices.isEmpty else { throw BookTransferError.empty }
        guard Set(choices.map(\.id)).count == choices.count, choices.count <= 1000 else { throw BookTransferError.invalid }
        let work = try TransferWorkspace(paths: paths)
        let payload = work.root.appendingPathComponent("payload", isDirectory: true)
        try fm.createDirectory(at: payload, withIntermediateDirectories: false)
        let raw = choices.allSatisfy { $0.mode == .bookOnly }
        var recordsTotal: Int64 = 0
        var skippedPDFs: [String] = []
        var manifest: [TransferManifest.Entry] = []
        for (i, choice) in choices.enumerated() {
            try Task.checkCancellation()
            guard let book = try db.book(id: choice.id), book.fileHash == choice.book.fileHash,
                  let source = paths.safeFileURL(named: book.fileName),
                  try measure(source, max: BatchImportService.maxBookFileSize) == book.fileSize,
                  try BookImporter.sha256Hex(of: source) == book.fileHash else { throw BookTransferError.changed }
            if raw {
                let prefix = choices.count == 1 ? "" : String(format: "%03d - ", i + 1)
                let out = payload.appendingPathComponent(prefix + fileStem(book.title) + "." + book.format.rawValue)
                try fm.copyItem(at: source, to: out)
                if choices.count == 1 { return BookTransferOutput(url: out, workspace: work) }
                continue
            }
            guard !book.title.isEmpty, book.title.utf8.count <= 8192, book.author.utf8.count <= 8192 else {
                throw BookTransferError.invalid
            }
            let wantsRecords = choice.mode != .bookOnly && (choice.progress || choice.bookmarks || choice.highlights)
            let locked = wantsRecords && book.format == .pdf && PDFDocument(url: source)?.isLocked == true
            if locked {
                skippedPDFs.append(book.title)
                if choice.mode == .dataOnly { continue }
            }
            let id = UUID().uuidString.lowercased()
            let prefix = "books/\(id)/"
            try fm.createDirectory(at: payload.appendingPathComponent(prefix), withIntermediateDirectories: true)
            func describe(_ path: String, limit: Int64) throws -> TransferManifest.Component {
                let url = payload.appendingPathComponent(prefix + path)
                return .init(path: prefix + path, size: try measure(url, max: limit),
                             sha256: try BookImporter.sha256Hex(of: url))
            }
            var file: TransferManifest.Component?
            var records: TransferManifest.Component?
            var cover: TransferManifest.Component?
            if choice.mode != .dataOnly {
                let name = "original." + book.format.rawValue
                try fm.copyItem(at: source, to: payload.appendingPathComponent(prefix + name))
                file = try describe(name, limit: BatchImportService.maxBookFileSize)
                guard file?.sha256 == book.fileHash else { throw BookTransferError.changed }
            }
            if wantsRecords && !locked {
                let data = try await db.exportTransferRecords(for: book, progress: choice.progress,
                                                        bookmarks: choice.bookmarks, highlights: choice.highlights)
                if data.progress != nil || !data.bookmarks.isEmpty || !data.highlights.isEmpty {
                    try JSONEncoder().encode(data).write(to: payload.appendingPathComponent(prefix + "records.json"))
                    let part = try describe("records.json", limit: maxRecords)
                    recordsTotal = try recordBytes(recordsTotal, adding: part.size)
                    records = part
                }
            }
            guard file != nil || records != nil else { throw BookTransferError.noRecords }
            if choice.mode == .withData, choice.cover, let name = book.coverPath {
                guard let image = paths.coverURL(named: name) else { throw BookTransferError.invalid }
                _ = try measure(image, max: maxCover)
                try validateCover(image)
                try fm.copyItem(at: image, to: payload.appendingPathComponent(prefix + "cover.jpg"))
                cover = try describe("cover.jpg", limit: maxCover)
            }
            manifest.append(.init(id: id, title: book.title, author: book.author, format: book.format,
                                  fileHash: book.fileHash, fileSize: book.fileSize, file: file, records: records,
                                  cover: cover, recipe: cover == nil ? nil : book.coverRecipe))
        }
        if !raw {
            guard !manifest.isEmpty else { throw BookTransferError.lockedPDF }
            let body = TransferManifest(version: 1, created: Date(), items: manifest)
            let data = try JSONEncoder().encode(body)
            guard data.count <= maxManifest else { throw BookTransferError.tooLarge }
            try data.write(to: payload.appendingPathComponent("manifest.json"))
        }
        let out = work.root.appendingPathComponent(raw ? "原书.zip" : "阅读存档.lrbook")
        try await BookTransferArchive.pack(directory: payload, to: out)
        return BookTransferOutput(url: out, workspace: work, skippedPDFs: skippedPDFs)
    }

    static func preview(_ url: URL, paths: LibraryPaths, database db: AppDatabase) async throws -> BookTransferPreview {
        guard url.isFileURL, url.pathExtension.lowercased() == "lrbook" else { throw BookTransferError.invalid }
        let work = try TransferWorkspace(paths: paths)
        let folder = work.root.appendingPathComponent("unpacked", isDirectory: true)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let names = try await BookTransferArchive.unpack(url, into: folder)
        let archived = try db.archivedIDs()
        var remaining = Set(names)
        guard remaining.count == names.count, remaining.remove("manifest.json") != nil else {
            throw BookTransferError.invalid
        }
        let manifest = folder.appendingPathComponent("manifest.json")
        _ = try measure(manifest, max: maxManifest)
        let body = try JSONDecoder().decode(TransferManifest.self, from: Data(contentsOf: manifest))
        guard body.version == 1, (1...1000).contains(body.items.count),
              Set(body.items.map(\.id)).count == body.items.count,
              Set(body.items.map(\.fileHash)).count == body.items.count else { throw BookTransferError.invalid }
        var items: [BookTransferItem] = []
        var entries: [PreparedTransfer] = []
        var recordsTotal: Int64 = 0
        for entry in body.items {
            try Task.checkCancellation()
            guard UUID(uuidString: entry.id)?.uuidString.lowercased() == entry.id,
                  entry.fileHash.utf8.count == 64,
                  entry.fileHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  (1...BatchImportService.maxBookFileSize).contains(entry.fileSize),
                  !entry.title.isEmpty, entry.title.utf8.count <= 8192, entry.author.utf8.count <= 8192,
                  entry.file != nil || entry.records != nil,
                  entry.cover == nil || entry.file != nil,
                  entry.recipe == nil || entry.cover != nil else { throw BookTransferError.invalid }
            func validate(_ part: TransferManifest.Component?, _ name: String, limit: Int64) throws -> URL? {
                guard let part else { return nil }
                guard part.path == "books/\(entry.id)/\(name)", remaining.remove(part.path) != nil else {
                    throw BookTransferError.invalid
                }
                let url = folder.appendingPathComponent(part.path)
                guard try measure(url, max: limit) == part.size,
                      try BookImporter.sha256Hex(of: url) == part.sha256 else { throw BookTransferError.invalid }
                return url
            }
            let file = try validate(entry.file, "original." + entry.format.rawValue, limit: BatchImportService.maxBookFileSize)
            if let part = entry.file {
                guard part.size == entry.fileSize, part.sha256 == entry.fileHash else { throw BookTransferError.invalid }
            }
            let cover = try validate(entry.cover, "cover.jpg", limit: maxCover)
            if let cover { try validateCover(cover) }
            var records: BookTransferRecords?
            if let url = try validate(entry.records, "records.json", limit: maxRecords) {
                recordsTotal = try recordBytes(recordsTotal, adding: entry.records?.size ?? 0)
                let parsed = try JSONDecoder().decode(BookTransferRecords.self, from: Data(contentsOf: url))
                guard parsed.fileHash == entry.fileHash, parsed.format == entry.format else { throw BookTransferError.invalid }
                records = parsed
            }
            let local = try db.book(hash: entry.fileHash)
            let previous = try local.flatMap { archived.contains($0.id) ? nil : try db.transferProgress(for: $0) }
            var issue: String?
            if let local {
                if archived.contains(local.id) {
                    issue = "原书在已合并原件中，请先放回书架。"
                } else if local.format != entry.format || local.fileSize != entry.fileSize {
                    issue = "原书格式或长度不符。"
                } else if let records {
                    do { try await db.validateTransferRecords(records, for: local) }
                    catch let error as TransferRecordError { issue = error.localizedDescription }
                    catch { issue = "无法核对阅读数据，已跳过。" }
                } else {
                    issue = "这本书已在书库中。"
                }
            } else if file == nil {
                issue = BookTransferError.missing.errorDescription
            }
            items.append(BookTransferItem(id: entry.id, title: entry.title, format: entry.format, isExisting: local != nil,
                                          localProgress: previous?.progression, incomingProgress: records?.progress?.progression,
                                          localUpdated: previous?.updatedAt, incomingUpdated: records?.progress?.updatedAt,
                                          bookmarkCount: records?.bookmarks.count ?? 0,
                                          highlightCount: records?.highlights.count ?? 0, hasCover: cover != nil,
                                          unavailableReason: issue))
            if issue == nil {
                entries.append(PreparedTransfer(entry: entry, localID: local?.id, previousProgress: previous,
                                                records: records, file: file, cover: cover))
            }
        }
        guard remaining.isEmpty else { throw BookTransferError.invalid }
        return BookTransferPreview(items: items, owner: db, workspace: work, entries: entries)
    }

    static func apply(_ preview: BookTransferPreview, selected: Set<String>, replaceProgress: Set<String>,
                      paths: LibraryPaths, database db: AppDatabase) async throws -> String {
        guard preview.owner === db, !selected.isEmpty,
              selected.isSubset(of: Set(preview.entries.map { $0.entry.id })) else { throw BookTransferError.changed }
        var added = 0, merged = 0, failed = 0
        var reasons = [String]()
        for item in preview.entries where selected.contains(item.entry.id) {
            if Task.isCancelled { break }
            do {
                let current = try db.book(hash: item.entry.fileHash)
                guard current?.id == item.localID else { throw BookTransferError.changed }
                if let current, let records = item.records {
                    let replace = replaceProgress.contains(item.entry.id)
                    try await db.mergeTransferRecords(records, into: current, replaceProgress: replace,
                                                expectedProgress: item.previousProgress)
                    merged += 1
                } else {
                    try await insert(item, paths: paths, db: db, work: preview.workspace)
                    added += 1
                }
            } catch {
                failed += 1
                let message = (error as? BookTransferError)?.localizedDescription
                    ?? (error as? TransferRecordError)?.localizedDescription
                    ?? "无法读取或写入书籍，请检查存档与可用空间。"
                if reasons.count < 3 { reasons.append("《\(item.entry.title)》\(message)") }
            }
        }
        let skipped = preview.items.count - added - merged - failed
        return "新增 \(added) 本，合并 \(merged) 本，跳过 \(skipped) 本，失败 \(failed) 本。" + reasons.map { "\n" + $0 }.joined()
    }

    /// Parse and validate against a throwaway library before publishing any
    /// files. Each book and all its selected records enter the live DB together.
    private static func insert(_ item: PreparedTransfer, paths: LibraryPaths,
                               db: AppDatabase, work: TransferWorkspace) async throws {
        let meta = item.entry
        guard let file = item.file, try BookImporter.sha256Hex(of: file) == meta.fileHash else {
            throw BookTransferError.changed
        }
        let temp = LibraryPaths(root: work.root.appendingPathComponent(UUID().uuidString))
        try temp.prepare()
        defer { try? fm.removeItem(at: temp.root) }
        let scratch = try AppDatabase(url: temp.databaseURL(named: "library.sqlite"))
        defer { try? scratch.close() }
        let named = temp.root.appendingPathComponent(fileStem(meta.title) + "." + meta.format.rawValue)
        try fm.linkItem(at: file, to: named)
        let imported = try await BookImporter(paths: temp, database: scratch).importFile(at: named, buildSearchIndex: BookImporter.indexNewBooks)
        guard imported.fileHash == meta.fileHash, imported.format == meta.format else { throw BookTransferError.invalid }
        if let records = item.records {
            try await scratch.mergeTransferRecords(records, into: imported, replaceProgress: true)
        }
        guard let bundle = try scratch.exportBookBundle(id: imported.id) else { throw BookTransferError.invalid }
        let image = item.cover ?? temp.coverURL(named: imported.coverPath)
        let imageName = image == nil ? nil : UUID().uuidString.lowercased() + ".jpg"
        let book = Book(id: imported.id, title: meta.title, author: meta.author, format: meta.format,
                        fileHash: imported.fileHash, fileName: imported.fileName, fileSize: imported.fileSize,
                        coverPath: imageName, coverRecipe: item.cover == nil ? imported.coverRecipe : meta.recipe,
                        txtAppendStartUTF16: bundle.book.txtAppendStartUTF16,
                        addedAt: imported.addedAt, lastOpenedAt: nil, progression: bundle.book.progression)
        let target = paths.fileURL(named: book.fileName)
        let targetCover = paths.coverURL(named: imageName)
        var staged: [URL] = []
        do {
            try Task.checkCancellation()
            try fm.linkItem(at: temp.fileURL(named: imported.fileName), to: target)
            staged.append(target)
            if let image, let targetCover {
                try fm.linkItem(at: image, to: targetCover)
                staged.append(targetCover)
            }
            let marks = bundle.bookmarks.map {
                StoredBookmark(id: UUID().uuidString, bookId: book.id, locatorData: $0.locatorData,
                               title: $0.title, excerpt: $0.excerpt, createdAt: $0.createdAt)
            }
            let notes = bundle.highlights.map {
                StoredHighlight(id: UUID().uuidString, bookId: book.id, locatorData: $0.locatorData,
                                quote: $0.quote, color: $0.color, note: $0.note,
                                txtRangeStart: $0.txtRangeStart, txtRangeEnd: $0.txtRangeEnd,
                                pdfRectsData: $0.pdfRectsData, style: $0.style, pdfStartPage: $0.pdfStartPage,
                                pdfStartCharOffset: $0.pdfStartCharOffset, pdfEndPage: $0.pdfEndPage,
                                pdfEndCharOffset: $0.pdfEndCharOffset, pdfPageRectsData: $0.pdfPageRectsData,
                                createdAt: $0.createdAt, updatedAt: $0.updatedAt)
            }
            try db.insertBookBundle(BookBundle(book: book, chapters: bundle.chapters, progress: bundle.progress,
                                              bookmarks: marks, highlights: notes,
                                              segments: bundle.segments, txtIndexData: bundle.txtIndexData,
                                              indexEnabled: bundle.indexEnabled))
        } catch {
            for url in staged { try? fm.removeItem(at: url) }
            throw error
        }
    }
}
