import CryptoKit
import Foundation
import PDFKit
import ReadiumShared
import ReadiumStreamer
import UIKit

struct ImportOutcome {
    let book: Book
    let isNew: Bool
}

/// Readium can resolve remote resources referenced by a publication. LocalReader
/// is local-only, so every HTTP request made through Readium is rejected before
/// it reaches URLSession.
final class LocalOnlyHTTPClient: HTTPClient {
    func stream(
        request: HTTPRequestConvertible,
        consume: @escaping (Data, Double?) -> HTTPResult<Void>
    ) async -> HTTPResult<HTTPResponse> {
        .failure(.offline(nil))
    }
}

final class BookImporter: @unchecked Sendable {
    static var indexNewBooks: Bool {
        UserDefaults.standard.object(forKey: "autoIndexSearchOnImport") as? Bool ?? true
    }

    private let paths: LibraryPaths
    private let database: AppDatabase
    private let privateVault: PrivateVaultStore?

    init(paths: LibraryPaths, database: AppDatabase, privateVault: PrivateVaultStore? = nil) {
        self.paths = paths
        self.database = database
        self.privateVault = privateVault
    }

    func importFile(at sourceURL: URL, buildSearchIndex: Bool = BookImporter.indexNewBooks) async throws -> Book {
        let outcome = try await importFileWithOutcome(at: sourceURL, buildSearchIndex: buildSearchIndex)
        return outcome.book
    }

    func importFileWithOutcome(at sourceURL: URL, buildSearchIndex: Bool = BookImporter.indexNewBooks) async throws -> ImportOutcome {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let ext = sourceURL.pathExtension.lowercased()
        guard let format = BookFormat(rawValue: ext) else {
            throw LibraryError.unsupportedFormat(ext.isEmpty ? "未知" : ext)
        }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw LibraryError.importFailed("找不到文件")
        }

        let sourceSize = try sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let sourceSize, sourceSize <= BatchImportService.maxBookFileSize else {
            throw LibraryError.importFailed("无法核对文件大小或文件超过 512 MB 上限。")
        }
        try paths.prepare()
        let workspace = paths.importWorkspace(privateMode: privateVault != nil, batch: false)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let stagingURL = workspace.appendingPathComponent("source." + ext)
        do {
            try FileManager.default.copyItem(at: sourceURL, to: stagingURL)
        } catch {
            throw LibraryError.importFailed("无法读取所选文件")
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: stagingURL.path)
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else { throw LibraryError.emptyFile }
        guard fileSize <= BatchImportService.maxBookFileSize else {
            throw LibraryError.importFailed("文件超过 512 MB 上限。")
        }

        let fileHash = try Self.sha256Hex(of: stagingURL)
        if let existing = try database.book(hash: fileHash) {
            if try database.archivedIDs().contains(existing.id) {
                throw LibraryError.importFailed("此书位于「设置与备份 → 扫描与合并 → 已合并原件」，可选择「重新放回书架」。")
            }
            return ImportOutcome(book: existing, isNew: false)
        }

        var txtIndex: TXTBlockIndex?
        let parsed: ParsedImport
        switch format {
        case .txt:
            let data = try Data(contentsOf: stagingURL, options: .mappedIfSafe)
            let result = try TXTParser.parse(data: data, fileName: sourceURL.lastPathComponent, buildSearchIndex: buildSearchIndex)
            txtIndex = TXTBlockIndex.build(data: data, normalized: result.text)
            parsed = ParsedImport(
                title: result.title,
                author: result.author,
                cover: nil,
                chapters: result.chapters,
                segments: result.segments
            )
        case .pdf:
            parsed = try parsePDF(url: stagingURL, fallbackTitle: sourceURL.deletingPathExtension().lastPathComponent, buildSearchIndex: buildSearchIndex)
        case .epub:
            parsed = try await parseEPUB(url: stagingURL, fallbackTitle: sourceURL.deletingPathExtension().lastPathComponent, buildSearchIndex: buildSearchIndex)
        }

        let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? sourceURL.deletingPathExtension().lastPathComponent
            : parsed.title
        let author = parsed.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "未知作者"
            : parsed.author
        let recipe: LibraryCoverRecipe
        let coverData: Data
        if let embedded = parsed.cover?.jpegData(compressionQuality: 0.84) {
            recipe = .embedded
            coverData = embedded
        } else {
            recipe = .generated(hash: fileHash)
            coverData = try await LibraryCoverRenderer.shared.generatedJPEG(
                title: title, author: author, recipe: recipe
            )
        }

        let storedFileName: String
        let storedCoverName: String?
        let normalFileURL: URL?
        let normalCoverURL: URL?
        if let privateVault {
            try privateVault.prepareDirectories()
            let blobName = try privateVault.writeEncryptedBook(from: stagingURL)
            do {
                storedCoverName = try privateVault.writeEncryptedCover(data: coverData)
            } catch {
                privateVault.removeEncryptedFile(named: blobName)
                throw error
            }
            storedFileName = blobName
            normalFileURL = nil
            normalCoverURL = nil
        } else {
            let canonicalName = "\(fileHash).\(ext)"
            let canonicalURL = paths.fileURL(named: canonicalName)
            let coverName = "\(fileHash).jpg"
            let coverURL = paths.coversDir.appendingPathComponent(coverName)
            do {
                try? FileManager.default.removeItem(at: canonicalURL)
                try FileManager.default.moveItem(at: stagingURL, to: canonicalURL)
                try? FileManager.default.removeItem(at: coverURL)
                try coverData.write(to: coverURL, options: .atomic)
            } catch {
                try? FileManager.default.removeItem(at: canonicalURL)
                try? FileManager.default.removeItem(at: coverURL)
                throw LibraryError.importFailed("写入书库失败")
            }
            storedFileName = canonicalName
            storedCoverName = coverName
            normalFileURL = canonicalURL
            normalCoverURL = coverURL
        }

        let book = Book(
            id: UUID().uuidString,
            title: title,
            author: author,
            format: format,
            fileHash: fileHash,
            fileName: storedFileName,
            fileSize: fileSize,
            coverPath: storedCoverName,
            coverRecipe: recipe,
            addedAt: Date(),
            lastOpenedAt: nil,
            progression: 0
        )

        do {
            try database.insertImportedBook(book: book, chapters: parsed.chapters, segments: parsed.segments, txtIndex: txtIndex, indexEnabled: buildSearchIndex)
        } catch {
            if let privateVault {
                privateVault.removeEncryptedFile(named: storedFileName)
                privateVault.removeEncryptedFile(named: storedCoverName)
            } else {
                // 避免并发导入同一本书失败时误删已成功入库书籍的原件或封面。
                let existingBooks = (try? database.fetchBooks()) ?? []
                let fileStillReferenced = existingBooks.contains { $0.fileName == storedFileName }
                let coverStillReferenced = storedCoverName.map { cover in
                    existingBooks.contains { $0.coverPath == cover }
                } ?? false
                if !fileStillReferenced, let normalFileURL {
                    try? FileManager.default.removeItem(at: normalFileURL)
                }
                if !coverStillReferenced, let normalCoverURL {
                    try? FileManager.default.removeItem(at: normalCoverURL)
                }
            }
            throw LibraryError.importFailed("写入数据库失败")
        }
        return ImportOutcome(book: book, isNew: true)
    }

    // MARK: - PDF

    private func parsePDF(url: URL, fallbackTitle: String, buildSearchIndex: Bool) throws -> ParsedImport {
        guard let document = PDFDocument(url: url) else {
            throw LibraryError.invalidPDF
        }
        if document.isLocked {
            // Encrypted PDFs are imported with a placeholder cover and no
            // search index; the reader asks for the password when opened and
            // unlocks the PDF in memory without modifying library state.
            return ParsedImport(
                title: fallbackTitle.isEmpty ? "未命名" : fallbackTitle,
                author: "未知作者",
                cover: nil,
                chapters: [],
                segments: []
            )
        }
        guard document.pageCount > 0 else {
            throw LibraryError.invalidPDF
        }

        let attributes = document.documentAttributes
        let metaTitle = (attributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let metaAuthor = (attributes?[PDFDocumentAttribute.authorAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = metaTitle.isEmpty ? fallbackTitle : metaTitle
        let author = metaAuthor.isEmpty ? "未知作者" : metaAuthor
        let cover = document.page(at: 0)?.thumbnail(of: CGSize(width: 600, height: 900), for: .mediaBox)

        guard buildSearchIndex else { return ParsedImport(title: title, author: author, cover: cover, chapters: [], segments: []) }
        var segments: [SearchSegment] = []
        let count = document.pageCount
        for index in 0..<count {
            guard let page = document.page(at: index) else { continue }
            let text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            segments.append(
                SearchSegment(
                    title: "第 \(index + 1) 页",
                    text: text,
                    locator: .pdf(PDFLocator(pageIndex: index, progression: Double(index) / Double(max(count, 1))))
                )
            )
        }
        return ParsedImport(title: title, author: author, cover: cover, chapters: [], segments: segments)
    }

    // MARK: - EPUB

    static func openEPUB(url: URL) async throws -> Publication {
        let httpClient = LocalOnlyHTTPClient()
        let retriever = AssetRetriever(httpClient: httpClient)
        let parser = DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: retriever,
            pdfFactory: DefaultPDFDocumentFactory()
        )
        let opener = PublicationOpener(parser: parser)

        guard let absoluteURL = AnyURL(url: url).absoluteURL else {
            throw LibraryError.invalidEPUB("无效文件地址")
        }
        let retrieveResult = await retriever.retrieve(
            url: absoluteURL,
            hints: FormatHints(mediaType: .epub)
        )
        let asset: Asset
        switch retrieveResult {
        case let .success(value):
            asset = value
        case let .failure(error):
            throw LibraryError.invalidEPUB(Self.describe(error))
        }

        let openResult = await opener.open(asset: asset, allowUserInteraction: false)
        let publication: Publication
        switch openResult {
        case let .success(value):
            publication = value
        case let .failure(error):
            let description = Self.describe(error)
            if description.lowercased().contains("lcp") || description.lowercased().contains("drm") {
                throw LibraryError.drmProtected
            }
            throw LibraryError.invalidEPUB(description)
        }
        if publication.isRestricted {
            throw LibraryError.drmProtected
        }

        return publication
    }

    private func parseEPUB(url: URL, fallbackTitle: String, buildSearchIndex: Bool) async throws -> ParsedImport {
        let publication = try await Self.openEPUB(url: url)
        let rawTitle = publication.metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = rawTitle.isEmpty ? fallbackTitle : rawTitle
        let authors = publication.metadata.authors.map(\.name).filter { !$0.isEmpty }
        let author = authors.isEmpty ? "未知作者" : authors.joined(separator: "、")

        var cover: UIImage?
        let coverResult = await publication.cover()
        if case let .success(image) = coverResult {
            cover = image
        }

        var segments: [SearchSegment] = []
        if buildSearchIndex, let content = publication.content() {
            let elements = await content.elements()
            for element in elements {
                guard
                    let textual = element as? TextualContentElement,
                    let raw = textual.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !raw.isEmpty
                else { continue }
                let locatorData = try element.locator.jsonData()
                let rawTitle = element.locator.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                segments.append(
                    SearchSegment(
                        title: rawTitle.isEmpty ? "正文" : rawTitle,
                        text: raw,
                        locator: .epub(data: locatorData)
                    )
                )
            }
        }

        return ParsedImport(title: title, author: author, cover: cover, chapters: [], segments: segments)
    }

    /// Safely attaches an imported custom cover image (e.g. from PureLibro `customCovers/`)
    /// to either the normal library or the active private vault.
    func applyCustomCover(from coverURL: URL, to book: Book) async {
        guard let jpeg = try? await LibraryCoverRenderer.shared.customJPEG(from: coverURL) else { return }
        let draft = LibraryCoverDraft(book: book, recipe: .custom, customJPEG: jpeg)
        guard let change = try? await LibraryCoverRenderer.shared.stage(draft, paths: paths, vault: privateVault) else { return }
        if let retired = try? database.replaceCovers([change]) {
            let dir = privateVault == nil ? paths.coversDir : paths.privateCoversDir
            LibraryCoverRenderer.remove(retired, from: dir)
        }
    }

    /// Re-extracts the embedded cover image from an EPUB or PDF file on disk.
    static func extractEmbeddedCover(for format: BookFormat, at fileURL: URL) async -> UIImage? {
        switch format {
        case .txt:
            return nil
        case .pdf:
            guard let document = PDFDocument(url: fileURL) else { return nil }
            return document.page(at: 0)?.thumbnail(of: CGSize(width: 600, height: 900), for: .mediaBox)
        case .epub:
            let httpClient = LocalOnlyHTTPClient()
            let retriever = AssetRetriever(httpClient: httpClient)
            let parser = DefaultPublicationParser(
                httpClient: httpClient,
                assetRetriever: retriever,
                pdfFactory: DefaultPDFDocumentFactory()
            )
            let opener = PublicationOpener(parser: parser)
            guard let absoluteURL = AnyURL(url: fileURL).absoluteURL else { return nil }
            guard case let .success(asset) = await retriever.retrieve(
                url: absoluteURL,
                hints: FormatHints(mediaType: .epub)
            ) else { return nil }
            guard case let .success(publication) = await opener.open(asset: asset, allowUserInteraction: false),
                  !publication.isRestricted else { return nil }
            guard case let .success(image) = await publication.cover() else { return nil }
            return image
        }
    }

    /// Extracts full-text search segments from an already-imported book file (used when rebuilding cleared indexes).
    static func extractSearchSegments(
        for book: Book,
        at fileURL: URL,
        txtChapters: [TXTChapter]? = nil
    ) async throws -> [SearchSegment] {
        switch book.format {
        case .txt:
            if let chapters = txtChapters, !chapters.isEmpty {
                // 使用当前自定义章节生成搜索分段，避免回退到默认分章。
                let text = try TXTParser.normalizedText(contentsOf: fileURL)
                return TXTParser.makeSearchSegments(text: text, chapters: chapters)
            }
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            let result = try TXTParser.parse(data: data, fileName: book.fileName)
            return result.segments
        case .pdf:
            guard let document = PDFDocument(url: fileURL) else { return [] }
            let count = document.pageCount
            var segments: [SearchSegment] = []
            for index in 0..<count {
                let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !text.isEmpty else { continue }
                segments.append(
                    SearchSegment(
                        title: "第 \(index + 1) 页",
                        text: text,
                        locator: .pdf(PDFLocator(pageIndex: index, progression: Double(index) / Double(max(count, 1))))
                    )
                )
            }
            return segments
        case .epub:
            let httpClient = LocalOnlyHTTPClient()
            let retriever = AssetRetriever(httpClient: httpClient)
            let parser = DefaultPublicationParser(
                httpClient: httpClient,
                assetRetriever: retriever,
                pdfFactory: DefaultPDFDocumentFactory()
            )
            let opener = PublicationOpener(parser: parser)
            guard let absoluteURL = AnyURL(url: fileURL).absoluteURL else { return [] }
            guard case let .success(asset) = await retriever.retrieve(
                url: absoluteURL,
                hints: FormatHints(mediaType: .epub)
            ) else { return [] }
            guard case let .success(publication) = await opener.open(asset: asset, allowUserInteraction: false),
                  !publication.isRestricted,
                  let content = publication.content() else { return [] }
            let elements = await content.elements()
            var segments: [SearchSegment] = []
            for element in elements {
                guard let textual = element as? TextualContentElement,
                      let raw = textual.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { continue }
                let locatorData = try element.locator.jsonData()
                let rawTitle = element.locator.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                segments.append(
                    SearchSegment(
                        title: rawTitle.isEmpty ? "正文" : rawTitle,
                        text: raw,
                        locator: .epub(data: locatorData)
                    )
                )
            }
            return segments
        }
    }

    // MARK: - Helpers

    private struct ParsedImport {
        let title: String
        let author: String
        let cover: UIImage?
        let chapters: [TXTChapter]
        let segments: [SearchSegment]
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func describe(_ error: Error) -> String {
        let text = String(describing: error)
        return text.count > 140 ? String(text.prefix(140)) : text
    }
}
