import CryptoKit
import PDFKit
import ReadiumZIPFoundation
import UIKit
import XCTest
@testable import LocalReader

final class M3Tests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "privateReadingStatsMode")
    }

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        UserDefaults.standard.removeObject(forKey: "privateReadingStatsMode")
        super.tearDown()
    }

    private func makeLibrary() throws -> (LibraryPaths, AppDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderM3-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(root)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        try paths.setActiveDatabaseName("library.sqlite")
        let database = try AppDatabase(url: paths.databaseURL(named: "library.sqlite"))
        return (paths, database)
    }

    private func makeTemporaryFile(name: String, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderM3Inputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderM3Dir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return directory
    }

    private func makeArchive(name: String, files: [(String, Data)]) async throws -> URL {
        let directory = try makeDirectory()
        let source = directory.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let archiveURL = directory.appendingPathComponent(name)
        let archive = try await Archive(url: archiveURL, accessMode: .create)
        for (path, data) in files {
            let fileURL = source.appendingPathComponent(UUID().uuidString)
            try data.write(to: fileURL)
            try await archive.addEntry(with: path, fileURL: fileURL, compressionMethod: .deflate)
        }
        return archiveURL
    }

    @MainActor
    private func waitForImport(_ env: AppEnvironment, timeout: TimeInterval = 15) async {
        let deadline = Date().addingTimeInterval(timeout)
        while env.isImporting && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertFalse(env.isImporting, "导入超时")
    }

    @MainActor
    private func importTxtBook(
        title: String,
        env: AppEnvironment,
        paths: LibraryPaths
    ) async throws -> Book {
        let text = "\(title)\n作者：M3作者\n\n第一章 开始\n这是《\(title)》的正文，用于合集、批量操作与统计测试。\n"
        let url = try makeTemporaryFile(name: "\(title).txt", data: Data(text.utf8))
        let importer = BookImporter(paths: paths, database: env.database)
        let book = try await importer.importFile(at: url)
        env.reloadBooks()
        return book
    }

    private func utcDate(year: Int, month: Int, day: Int, hour: Int = 10) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    // MARK: - Collections & batch operations

    @MainActor
    func testCollectionsCRUDBatchMutexAndCascade() async throws {
        let (paths, _) = try makeLibrary()
        let env = AppEnvironment(paths: paths)
        let bookA = try await importTxtBook(title: "合集测试甲", env: env, paths: paths)
        let bookB = try await importTxtBook(title: "合集测试乙", env: env, paths: paths)
        let bookC = try await importTxtBook(title: "合集测试丙", env: env, paths: paths)
        XCTAssertEqual(env.books.count, 3)

        let collection = try XCTUnwrap(env.createCollection(name: "  系列丛书  "))
        XCTAssertEqual(collection.name, "系列丛书")
        XCTAssertEqual(env.collections.map(\.id), [collection.id])
        XCTAssertNil(env.createCollection(name: "   "))
        XCTAssertNotNil(env.alertMessage)
        env.alertMessage = nil

        env.renameCollection(id: collection.id, name: "改名系列")
        XCTAssertEqual(env.collections.first?.name, "改名系列")

        XCTAssertTrue(env.batchAddBooksToCollection(bookIds: [bookA.id, bookB.id], collectionId: collection.id))
        XCTAssertEqual(env.bookIDs(inCollection: collection.id), Set([bookA.id, bookB.id]))
        XCTAssertEqual(env.collections(containing: bookA.id).map(\.name), ["改名系列"])

        // Duplicate adding is idempotent.
        XCTAssertTrue(env.batchAddBooksToCollection(bookIds: [bookA.id], collectionId: collection.id))
        XCTAssertEqual(env.bookIDs(inCollection: collection.id).count, 2)
        XCTAssertTrue(env.batchRemoveBooksFromCollection(bookIds: [bookB.id], collectionId: collection.id))
        XCTAssertEqual(env.bookIDs(inCollection: collection.id), Set([bookA.id]))

        // Busy library rejects collection changes, batch operations, and renames.
        env.isExporting = true
        XCTAssertNil(env.createCollection(name: "应被拒绝"))
        env.alertMessage = nil
        env.renameCollection(id: collection.id, name: "不应改名")
        XCTAssertEqual(env.collections.first?.name, "改名系列")
        env.alertMessage = nil
        XCTAssertFalse(env.batchAddBooksToCollection(bookIds: [bookC.id], collectionId: collection.id))
        XCTAssertFalse(env.batchRemoveBooksFromCollection(bookIds: [bookA.id], collectionId: collection.id))
        let busyDelete = await env.batchDeleteBooks(ids: [bookC.id])
        XCTAssertFalse(busyDelete)
        env.alertMessage = nil
        env.isExporting = false
        XCTAssertEqual(try env.database.bookCount(), 3)
        XCTAssertEqual(env.bookIDs(inCollection: collection.id), Set([bookA.id]))

        // Batch delete removes books, files, covers, and collection links.
        let fileA = paths.fileURL(named: bookA.fileName)
        let coverA = try XCTUnwrap(paths.coverURL(named: bookA.coverPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: coverA.path))
        let deleted = await env.batchDeleteBooks(ids: [bookA.id, bookC.id])
        XCTAssertTrue(deleted)
        XCTAssertEqual(env.books.count, 1)
        XCTAssertEqual(env.books.first?.id, bookB.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: coverA.path))
        XCTAssertTrue(env.bookIDs(inCollection: collection.id).isEmpty)

        // Deleting a collection leaves its books intact.
        XCTAssertTrue(env.batchAddBooksToCollection(bookIds: [bookB.id], collectionId: collection.id))
        env.deleteCollection(id: collection.id)
        XCTAssertTrue(env.collections.isEmpty)
        XCTAssertEqual(env.books.map(\.id), [bookB.id])

        // Empty names are rejected and duplicate collection names are allowed as distinct IDs.
        let first = try XCTUnwrap(env.createCollection(name: "同名"))
        let second = try XCTUnwrap(env.createCollection(name: "同名"))
        XCTAssertNotEqual(first.id, second.id)
        env.deleteCollection(id: first.id)
        env.deleteCollection(id: second.id)
        XCTAssertTrue(env.collections.isEmpty)
    }

    // MARK: - Batch import (folder / ZIP / Zip Slip / dedup / private encryption)

    func testArchivePathValidationHelpers() throws {
        XCTAssertTrue(BatchImportService.isSafeArchivePath("books/chapter1.txt"))
        XCTAssertTrue(BatchImportService.isSafeArchivePath("a/b/c.epub"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("../evil.txt"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("books/../../evil.txt"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("..\\evil.txt"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("/etc/passwd"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("C:/Windows/evil.txt"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("books/./evil.txt"))
        XCTAssertFalse(BatchImportService.isSafeArchivePath("__MACOSX/._book.txt"))

        let small = try makeTemporaryFile(name: "small.txt", data: Data("hello".utf8))
        XCTAssertNil(BatchImportService.validateBookFileSize(at: small))
        XCTAssertNotNil(BatchImportService.validateBookFileSize(at: small, maxFileSize: 2))
        let unsupported = try makeTemporaryFile(name: "book.mobi", data: Data("x".utf8))
        XCTAssertNotNil(BatchImportService.validateBookFileSize(at: unsupported))
        let empty = try makeTemporaryFile(name: "empty.pdf", data: Data())
        XCTAssertNotNil(BatchImportService.validateBookFileSize(at: empty))
    }

    @MainActor
    func testBatchImportFolderAndZIPSafetyDedupAndPrivateEncryption() async throws {
        let (paths, _) = try makeLibrary()
        let env = AppEnvironment(paths: paths)

        // Folder batch import with nested directories and a non-book file.
        let folder = try makeDirectory()
        let nested = folder.appendingPathComponent("子目录", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let folderA = "文件夹甲\n作者：甲\n\n第一章 开始\n文件夹甲正文：星河在窗外。"
        let folderB = "文件夹乙\n作者：乙\n\n第一章 开始\n文件夹乙正文：灯火在书页间。"
        try Data(folderA.utf8).write(to: folder.appendingPathComponent("文件夹甲.txt"))
        try Data(folderB.utf8).write(to: nested.appendingPathComponent("文件夹乙.txt"))
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent("忽略.jpg"))
        let keyName = "autoIndexSearchOnImport"
        let previous = UserDefaults.standard.object(forKey: keyName)
        defer { UserDefaults.standard.set(previous, forKey: keyName) }
        UserDefaults.standard.set(false, forKey: keyName)
        env.importFolder(folder)
        await waitForImport(env)
        XCTAssertEqual(env.books.map(\.title).sorted(), ["文件夹甲", "文件夹乙"].sorted())

        XCTAssertEqual(try env.database.searchSegmentCount(), 0)
        UserDefaults.standard.set(previous, forKey: keyName)

        // Re-importing the same folder recognizes duplicates and keeps library size.
        env.importFolder(folder)
        await waitForImport(env)
        XCTAssertEqual(env.books.count, 2)

        // ZIP archive with one new book, one duplicate, and one unrelated file.
        let newZipText = "ZIP新书\n作者：Z\n\n第一章 压缩包\nZIP 批量导入正文：灯塔与潮汐。"
        let zipURL = try await makeArchive(
            name: "batch.zip",
            files: [
                ("books/ZIP新书.txt", Data(newZipText.utf8)),
                ("books/重复甲.txt", Data(folderA.utf8)),
                ("books/cover.jpg", Data([9, 8, 7])),
            ]
        )
        env.importArchive(zipURL)
        await waitForImport(env)
        XCTAssertEqual(env.books.count, 3)
        XCTAssertTrue(env.books.contains(where: { $0.title == "ZIP新书" }))
        XCTAssertFalse(try env.database.searchContent(query: "ZIP 批量导入正文").isEmpty)

        // Zip Slip entries are rejected before extracting anything.
        let maliciousRoot = try makeDirectory()
        let staging = maliciousRoot.appendingPathComponent("extract", isDirectory: true)
        let escaped = maliciousRoot.appendingPathComponent("evil.txt")
        let evilZip = try await makeArchive(
            name: "evil.zip",
            files: [
                ("../evil.txt", Data("evil".utf8)),
            ]
        )
        do {
            _ = try await BatchImportService.extractArchive(at: evilZip, stagingDirectory: staging)
            XCTFail("包含 ../ 路径的压缩包应被拒绝")
        } catch let error as BatchImportError {
            guard case .unsafeArchivePath = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: escaped.path))

        // Valid extraction keeps staging cleanup to caller and validates CRC itself.
        let safeStaging = maliciousRoot.appendingPathComponent("safe-extract", isDirectory: true)
        let extracted = try await BatchImportService.extractArchive(at: zipURL, stagingDirectory: safeStaging)
        XCTAssertEqual(Set(extracted.urls.map(\.lastPathComponent)), Set(["ZIP新书.txt", "重复甲.txt"]))

        // Private ZIP import stores every book encrypted via the existing AES-GCM importer.
        let privatePaths = try makeLibrary().0
        let store = try PrivateVaultStore(paths: privatePaths, key: SymmetricKey(data: Data(repeating: 0x93, count: 32)))
        let privateEnv = AppEnvironment(paths: privatePaths, privateVaultStore: store)
        try privateEnv.enterPrivateVault()
        let privateZipText = "私密ZIP书\n作者：密\n\n第一章 隐藏\n私密ZIP正文：不应以明文落盘。"
        let privateZip = try await makeArchive(
            name: "private.zip",
            files: [("secret/私密ZIP书.txt", Data(privateZipText.utf8))]
        )
        privateEnv.importArchive(privateZip)
        await waitForImport(privateEnv)
        XCTAssertEqual(privateEnv.books.count, 1)
        let privateBook = try XCTUnwrap(privateEnv.books.first)
        XCTAssertEqual(privateBook.title, "私密ZIP书")
        let storedFiles = try FileManager.default.contentsOfDirectory(atPath: privatePaths.privateFilesDir.path)
        XCTAssertEqual(storedFiles.count, 1)
        XCTAssertFalse(storedFiles[0].hasSuffix(".txt"))
        let encryptedBlob = try Data(contentsOf: privatePaths.privateFilesDir.appendingPathComponent(storedFiles[0]))
        XCTAssertNil(encryptedBlob.range(of: Data("私密ZIP正文".utf8)))
        XCTAssertNil(encryptedBlob.range(of: Data("私密ZIP书".utf8)))
        let decrypted = try privateEnv.readerFileURL(for: privateBook)
        XCTAssertTrue(try String(contentsOf: decrypted, encoding: .utf8).contains("私密ZIP正文"))
        privateEnv.lockPrivateVault()
        XCTAssertEqual(try store.privateBookCount(), 1)
        XCTAssertEqual(try AppDatabase(url: privatePaths.databaseURL(named: privatePaths.activeDatabaseName())).bookCount(), 0)
    }

    // MARK: - Cross-page highlights

    @MainActor
    func testTXTCrossPageHighlightSlicingSelectionAndPersistence() async throws {
        let global = NSRange(location: 50, length: 120)
        let slices = TXTGlobalHighlightSlicer.slices(
            globalRange: global,
            pageRanges: [
                NSRange(location: 0, length: 100),
                NSRange(location: 100, length: 100),
                NSRange(location: 200, length: 100),
            ]
        )
        XCTAssertEqual(slices, [
            NSRange(location: 50, length: 50),
            NSRange(location: 0, length: 70),
        ])
        XCTAssertTrue(TXTGlobalHighlightSlicer.slices(globalRange: NSRange(location: 0, length: 0), pageRanges: [NSRange(location: 0, length: 10)]).isEmpty)

        var longText = "跨页测试\n作者：测试\n\n第一章 起点\n"
        for index in 0..<180 {
            longText += "第\(index)段，这是一段用于验证 TXT 跨页划线、全局 UTF-16 偏移与分页切片高亮的测试文字。春江潮水连海平，海上明月共潮生。\n"
        }
        longText += "\n第二章 远处\n"
        for index in 0..<80 {
            longText += "后半段第\(index)段，继续验证跨页高亮在后续页面上的渲染与定位。\n"
        }
        let (paths, _) = try makeLibrary()
        let env = AppEnvironment(paths: paths)
        let inputURL = try makeTemporaryFile(name: "跨页测试.txt", data: Data(longText.utf8))
        let importer = BookImporter(paths: paths, database: env.database)
        let book = try await importer.importFile(at: inputURL)
        env.reloadBooks()
        let chapters = try env.database.chapters(bookId: book.id)

        let center = ReaderCommandCenter()
        let controller = TXTReaderViewController(
            fileURL: paths.fileURL(named: book.fileName),
            chapters: chapters,
            initialLocator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0)),
            preferences: ReaderPreferences(theme: .paper, fontSize: 18, lineSpacing: 6, horizontalPadding: 20, pageTurnMode: .instant),
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        XCTAssertGreaterThan(controller.debugPageCount, 3)
        let page0 = try XCTUnwrap(controller.debugCurrentPageRange)
        controller.debugTurnPage(by: 1)
        let page1 = try XCTUnwrap(controller.debugCurrentPageRange)
        XCTAssertGreaterThan(page1.location, page0.location)

        let anchorStart = max(page0.location, NSMaxRange(page0) - 14)
        let anchorRange = NSRange(location: anchorStart, length: max(4, NSMaxRange(page0) - anchorStart))
        let targetRange = NSRange(location: page1.location + 4, length: min(18, max(4, page1.length - 4)))
        controller.debugTurnPage(by: -1)
        controller.debugBeginCrossPageSelection(fromOriginalRange: anchorRange)
        XCTAssertEqual(controller.debugCrossPageAnchor, anchorRange)
        controller.debugTurnPage(by: 1)
        let selection = try XCTUnwrap(controller.debugCompleteCrossPageSelection(toOriginalRange: targetRange))
        XCTAssertNil(controller.debugCrossPageAnchor)
        XCTAssertEqual(selection.txtRangeStart, anchorRange.location)
        XCTAssertEqual(selection.txtRangeEnd, NSMaxRange(targetRange))
        XCTAssertEqual(selection.quote, (longText as NSString).substring(with: NSRange(location: anchorRange.location, length: NSMaxRange(targetRange) - anchorRange.location)))

        env.addHighlight(
            bookId: book.id,
            locator: selection.locator,
            quote: selection.quote,
            color: .blue,
            note: "跨页笔记",
            txtRangeStart: selection.txtRangeStart,
            txtRangeEnd: selection.txtRangeEnd,
            pdfRects: nil,
            style: .underline
        )
        let stored = try XCTUnwrap(try env.database.highlights(bookId: book.id).first)
        XCTAssertEqual(stored.style, .underline)
        XCTAssertEqual(stored.color, .blue)
        XCTAssertEqual(stored.txtRangeStart, anchorRange.location)
        XCTAssertEqual(stored.txtRangeEnd, NSMaxRange(targetRange))
        XCTAssertEqual(stored.note, "跨页笔记")

        controller.debugSetHighlights([stored])
        XCTAssertFalse(controller.debugCurrentPageHighlightSpans().isEmpty, "跨页划线应在终点页切片渲染")
        controller.debugTurnPage(by: -1)
        XCTAssertFalse(controller.debugCurrentPageHighlightSpans().isEmpty, "跨页划线应在起点页切片渲染")
        window.isHidden = true
    }

    @MainActor
    func testPDFCrossPageHighlightAnchorsPersistenceAndRendering() async throws {
        let slices = PDFHighlightRangeResolver.slices(
            startPage: 0,
            startCharOffset: 8,
            endPage: 2,
            endCharOffset: 5,
            pageLengths: [0: 10, 1: 6, 2: 12]
        )
        XCTAssertEqual(slices, [
            PDFPageCharSlice(pageIndex: 0, range: NSRange(location: 8, length: 2)),
            PDFPageCharSlice(pageIndex: 1, range: NSRange(location: 0, length: 6)),
            PDFPageCharSlice(pageIndex: 2, range: NSRange(location: 0, length: 5)),
        ])
        let samePage = PDFHighlightRangeResolver.slices(
            startPage: 1,
            startCharOffset: 3,
            endPage: 1,
            endCharOffset: 9,
            pageLengths: [1: 20]
        )
        XCTAssertEqual(samePage, [PDFPageCharSlice(pageIndex: 1, range: NSRange(location: 3, length: 6))])
        XCTAssertTrue(PDFHighlightRangeResolver.slices(startPage: 2, startCharOffset: 0, endPage: 1, endCharOffset: 3, pageLengths: [1: 10, 2: 10]).isEmpty)

        let (paths, database) = try makeLibrary()
        let fixtures = try await DemoFixtureBuilder.buildAll()
        let pdfURL = try XCTUnwrap(fixtures.first(where: { $0.pathExtension.lowercased() == "pdf" }))
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: pdfURL)
        XCTAssertEqual(book.format, .pdf)
        XCTAssertEqual(try database.book(hash: book.fileHash)?.id, book.id)

        let rect0 = PDFPageRect(pageIndex: 0, rect: PDFRect(x: 0.08, y: 0.12, width: 0.42, height: 0.04))
        let rect0b = PDFPageRect(pageIndex: 0, rect: PDFRect(x: 0.08, y: 0.17, width: 0.30, height: 0.04))
        let rect1 = PDFPageRect(pageIndex: 1, rect: PDFRect(x: 0.08, y: 0.10, width: 0.35, height: 0.04))
        let highlight = Highlight(
            bookId: book.id,
            locator: .pdf(PDFLocator(pageIndex: 0, progression: 0)),
            quote: "跨页 PDF 摘录",
            color: .green,
            note: "跨页 PDF 笔记",
            txtRangeStart: nil,
            txtRangeEnd: nil,
            pdfRects: [rect0.rect, rect0b.rect],
            style: .underline,
            pdfStartPage: 0,
            pdfStartCharOffset: 12,
            pdfEndPage: 1,
            pdfEndCharOffset: 18,
            pdfPageRects: [rect0, rect0b, rect1]
        )
        try database.addHighlight(highlight)
        let stored = try XCTUnwrap(try database.highlights(bookId: book.id).first)
        XCTAssertEqual(stored.style, .underline)
        XCTAssertEqual(stored.pdfStartPage, 0)
        XCTAssertEqual(stored.pdfStartCharOffset, 12)
        XCTAssertEqual(stored.pdfEndPage, 1)
        XCTAssertEqual(stored.pdfEndCharOffset, 18)
        XCTAssertEqual(stored.pdfPageRects, [rect0, rect0b, rect1])

        // Style update persists alongside the cross-page anchors.
        var updated = stored
        updated.style = .highlight
        updated.color = .blue
        updated.note = "更新后的跨页笔记"
        updated.updatedAt = Date()
        try database.updateHighlight(updated)
        let afterUpdate = try XCTUnwrap(try database.highlights(bookId: book.id).first)
        XCTAssertEqual(afterUpdate.style, .highlight)
        XCTAssertEqual(afterUpdate.color, .blue)
        XCTAssertEqual(afterUpdate.note, "更新后的跨页笔记")
        XCTAssertEqual(afterUpdate.pdfStartPage, 0)
        XCTAssertEqual(afterUpdate.pdfEndPage, 1)
        XCTAssertEqual(afterUpdate.pdfPageRects, [rect0, rect0b, rect1])

        // Moving a book between normal/private libraries keeps the new highlight fields.
        let bundle = try XCTUnwrap(try database.exportBookBundle(id: book.id))
        let (otherPaths, _) = try makeLibrary()
        let otherDB = try AppDatabase(url: otherPaths.databaseURL(named: "library.sqlite"))
        try otherDB.insertBookBundle(bundle)
        let bundledHighlight = try XCTUnwrap(try otherDB.highlights(bookId: book.id).first)
        XCTAssertEqual(bundledHighlight.style, .highlight)
        XCTAssertEqual(bundledHighlight.pdfStartPage, 0)
        XCTAssertEqual(bundledHighlight.pdfStartCharOffset, 12)
        XCTAssertEqual(bundledHighlight.pdfEndPage, 1)
        XCTAssertEqual(bundledHighlight.pdfEndCharOffset, 18)
        XCTAssertEqual(bundledHighlight.pdfPageRects, [rect0, rect0b, rect1])

        // Render cross-page PDF highlight annotations on both pages.
        let center = ReaderCommandCenter()
        center.highlights = [afterUpdate]
        let controller = PDFReaderViewController(
            fileURL: paths.fileURL(named: book.fileName),
            initialLocator: .pdf(PDFLocator(pageIndex: 0, progression: 0)),
            preferences: ReaderPreferences(theme: .paper, pdfAutoCropWhitespace: false),
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let counts = controller.debugHighlightAnnotationCountsByPage
        XCTAssertEqual(counts[0], 2, "第一页应有两条按行切片的高亮标注")
        XCTAssertEqual(counts[1], 1, "第二页应有一条跨页高亮标注")
        window.isHidden = true
    }

    // MARK: - Reading statistics & privacy isolation

    @MainActor
    func testReadingStatsAggregationHeatmapSpeedAndPrivateIsolation() async throws {
        let calendar = utcCalendar()
        let day1 = utcDate(year: 2026, month: 12, day: 1)
        let day2 = utcDate(year: 2026, month: 12, day: 2)
        let day3 = utcDate(year: 2026, month: 12, day: 3)
        let (paths, _) = try makeLibrary()
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(data: Data(repeating: 0x77, count: 32)))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        XCTAssertEqual(env.privateReadingStatsMode, .totalTimeOnly)

        let normalBook = try await importTxtBook(title: "统计正常书", env: env, paths: paths)
        env.recordReadingSession(
            bookId: normalBook.id,
            durationSeconds: 600,
            units: 20,
            completed: false,
            date: day1,
            calendar: calendar
        )
        env.recordReadingSession(
            bookId: normalBook.id,
            durationSeconds: 300,
            units: 10,
            completed: false,
            date: day1,
            calendar: calendar
        )
        env.recordReadingSession(
            bookId: normalBook.id,
            durationSeconds: 1800,
            units: 40,
            completed: true,
            date: day2,
            calendar: calendar
        )
        var stats = env.fetchReadingStats(now: day2, calendar: calendar)
        XCTAssertEqual(stats.totalDurationSeconds, 2700, accuracy: 0.001)
        XCTAssertEqual(stats.todayDurationSeconds, 1800, accuracy: 0.001)
        XCTAssertEqual(stats.dailyDurationSeconds["2026-12-01"] ?? 0, 900, accuracy: 0.001)
        XCTAssertEqual(stats.dailyDurationSeconds["2026-12-02"] ?? 0, 1800, accuracy: 0.001)
        XCTAssertEqual(stats.totalUnits, 70)
        XCTAssertEqual(stats.completedBooks.count, 1)
        XCTAssertEqual(stats.completedBooks.first?.title, "统计正常书")
        XCTAssertEqual(stats.totalCompletionCount, 1)
        XCTAssertEqual(try XCTUnwrap(stats.estimatedPagesPerMinute), 70.0 / (2700.0 / 60.0), accuracy: 0.001)
        let heatmap = stats.heatmapDays(year: 2026, month: 12, calendar: calendar)
        XCTAssertEqual(heatmap.count, 31)
        XCTAssertEqual(heatmap.first(where: { $0.day == 1 })?.level, 2)
        XCTAssertEqual(heatmap.first(where: { $0.day == 2 })?.level, 3)
        XCTAssertEqual(heatmap.first(where: { $0.day == 3 })?.level, 0)

        // Private reading: default only contributes to aggregate total time/count; no title or cover leaks.
        try env.enterPrivateVault()
        let privateText = "机密统计书\n作者：隐\n\n第一章 密室\n机密统计正文：不可泄露。"
        let privateURL = try makeTemporaryFile(name: "机密统计书.txt", data: Data(privateText.utf8))
        env.importFiles([privateURL])
        await waitForImport(env)
        let privateBook = try XCTUnwrap(env.books.first)
        env.recordReadingSession(
            bookId: privateBook.id,
            durationSeconds: 1200,
            units: 30,
            completed: true,
            date: day2,
            calendar: calendar,
            privateBook: true
        )
        env.lockPrivateVault()

        stats = env.fetchReadingStats(now: day2, calendar: calendar)
        XCTAssertEqual(stats.totalDurationSeconds, 3900, accuracy: 0.001)
        XCTAssertEqual(stats.privateDurationSeconds, 1200, accuracy: 0.001)
        XCTAssertEqual(stats.privateUnits, 30)
        XCTAssertEqual(stats.dailyDurationSeconds["2026-12-02"] ?? 0, 3000, accuracy: 0.001)
        XCTAssertEqual(stats.completedBooks.count, 1, "完读明细只能包含普通书")
        XCTAssertEqual(stats.completedBooks.first?.title, "统计正常书")
        XCTAssertFalse(stats.completedBooks.contains(where: { $0.title == "机密统计书" }))
        XCTAssertEqual(stats.privateCompletionCount, 1)
        XCTAssertEqual(stats.totalCompletionCount, 2)
        // Normal database contains no private book row, title, or per-book private session.
        XCTAssertTrue(try env.database.searchBooks(query: "机密统计书").isEmpty)
        XCTAssertEqual(try env.database.bookCount(), 1)
        let normalSessions = try env.database.fetchReadingStats(now: day2, calendar: calendar, includePrivateAggregate: false)
        XCTAssertEqual(normalSessions.totalDurationSeconds, 2700, accuracy: 0.001)
        XCTAssertEqual(normalSessions.completedBooks.count, 1)

        // Excluded mode records nothing at all for private books.
        env.privateReadingStatsMode = .excluded
        env.recordReadingSession(
            bookId: privateBook.id,
            durationSeconds: 500,
            units: 12,
            completed: true,
            date: day3,
            calendar: calendar,
            privateBook: true
        )
        let displayed = env.fetchReadingStats(respectPrivacyMode: true, now: day3, calendar: calendar)
        XCTAssertEqual(displayed.privateDurationSeconds, 0)
        XCTAssertEqual(displayed.privateCompletionCount, 0)
        XCTAssertEqual(displayed.totalDurationSeconds, 2700, accuracy: 0.001)
        // The source aggregates are preserved for a future opt-in.
        stats = env.fetchReadingStats(now: day3, calendar: calendar)
        XCTAssertEqual(stats.totalDurationSeconds, 3900, accuracy: 0.001)
        XCTAssertEqual(stats.privateDurationSeconds, 1200, accuracy: 0.001)
        XCTAssertEqual(stats.privateCompletionCount, 1)
        XCTAssertNil(stats.dailyDurationSeconds["2026-12-03"])
        XCTAssertEqual(stats.todayDurationSeconds, 0, accuracy: 0.001)
    }

    // MARK: - Backup includes M3 data & rollback preserves it

    @MainActor
    func testM3CollectionsHighlightsStatsIncludedInBackupAndRollback() async throws {
        let calendar = utcCalendar()
        let day = utcDate(year: 2026, month: 12, day: 20)
        let (sourcePaths, _) = try makeLibrary()
        let sourceEnv = AppEnvironment(paths: sourcePaths)
        let book = try await importTxtBook(title: "备份M3书", env: sourceEnv, paths: sourcePaths)
        let collection = try XCTUnwrap(sourceEnv.createCollection(name: "备份系列"))
        XCTAssertTrue(sourceEnv.batchAddBooksToCollection(bookIds: [book.id], collectionId: collection.id))
        sourceEnv.recordReadingSession(
            bookId: book.id,
            durationSeconds: 1500,
            units: 45,
            completed: true,
            date: day,
            calendar: calendar
        )
        let highlight = Highlight(
            bookId: book.id,
            locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 4, progression: 0.1)),
            quote: "备份跨页划线",
            color: .blue,
            note: "备份跨页笔记",
            txtRangeStart: 10,
            txtRangeEnd: 100,
            pdfRects: nil,
            style: .underline
        )
        sourceEnv.addHighlight(
            bookId: book.id,
            locator: highlight.locator,
            quote: highlight.quote,
            color: .blue,
            note: highlight.note,
            txtRangeStart: highlight.txtRangeStart,
            txtRangeEnd: highlight.txtRangeEnd,
            pdfRects: nil,
            style: .underline
        )

        let backupURL = try await BackupService.export(database: sourceEnv.database, paths: sourcePaths)
        defer { try? FileManager.default.removeItem(at: backupURL) }
        let restoredPaths = try makeLibrary().0
        let newName = try await BackupService.restore(from: backupURL, paths: restoredPaths)
        XCTAssertEqual(restoredPaths.activeDatabaseName(), newName)
        let restoredEnv = AppEnvironment(paths: restoredPaths)
        XCTAssertEqual(restoredEnv.collections.map(\.name), ["备份系列"])
        let restoredCollection = try XCTUnwrap(restoredEnv.collections.first)
        XCTAssertEqual(restoredEnv.bookIDs(inCollection: restoredCollection.id), Set([book.id]))
        let restoredHighlight = try XCTUnwrap(try restoredEnv.database.highlights(bookId: book.id).first)
        XCTAssertEqual(restoredHighlight.style, .underline)
        XCTAssertEqual(restoredHighlight.txtRangeStart, 10)
        XCTAssertEqual(restoredHighlight.txtRangeEnd, 100)
        XCTAssertEqual(restoredHighlight.note, "备份跨页笔记")
        let restoredStats = restoredEnv.fetchReadingStats(now: day, calendar: calendar)
        XCTAssertEqual(restoredStats.totalDurationSeconds, 1500, accuracy: 0.001)
        XCTAssertEqual(restoredStats.completedBooks.first?.title, "备份M3书")
        XCTAssertEqual(try restoredEnv.database.collections().count, 1)

        // Restore failure (active pointer unwritable) rolls back all M3 data.
        let (protectedPaths, protectedDB) = try makeLibrary()
        let protectedEnv = AppEnvironment(paths: protectedPaths)
        let originalBook = try await importTxtBook(title: "受保护书", env: protectedEnv, paths: protectedPaths)
        let originalCollection = try XCTUnwrap(protectedEnv.createCollection(name: "原合集"))
        XCTAssertTrue(protectedEnv.batchAddBooksToCollection(bookIds: [originalBook.id], collectionId: originalCollection.id))
        protectedEnv.recordReadingSession(
            bookId: originalBook.id,
            durationSeconds: 420,
            units: 12,
            completed: true,
            date: day,
            calendar: calendar
        )
        protectedEnv.addHighlight(
            bookId: originalBook.id,
            locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0)),
            quote: "原有划线",
            color: .yellow,
            note: "原有笔记",
            txtRangeStart: 1,
            txtRangeEnd: 5,
            pdfRects: nil,
            style: .highlight
        )
        try FileManager.default.removeItem(at: protectedPaths.pointerURL)
        try FileManager.default.createDirectory(at: protectedPaths.pointerURL, withIntermediateDirectories: false)
        do {
            _ = try await BackupService.restore(from: backupURL, paths: protectedPaths)
            XCTFail("活动数据库指针不可写时恢复应失败")
        } catch let error as LibraryError {
            guard case .invalidBackup = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }
        XCTAssertEqual(try protectedDB.bookCount(), 1)
        XCTAssertEqual(try protectedDB.fetchBooks().first?.id, originalBook.id)
        XCTAssertEqual(try protectedDB.collections().map(\.name), ["原合集"])
        XCTAssertEqual(try protectedDB.bookIDs(inCollection: originalCollection.id), Set([originalBook.id]))
        XCTAssertEqual(try protectedDB.highlights(bookId: originalBook.id).first?.style, .highlight)
        XCTAssertEqual(try protectedDB.highlights(bookId: originalBook.id).first?.quote, "原有划线")
        let protectedStats = protectedEnv.fetchReadingStats(now: day, calendar: calendar)
        XCTAssertEqual(protectedStats.totalDurationSeconds, 420, accuracy: 0.001)
        XCTAssertEqual(protectedStats.completedBooks.map(\.title), ["受保护书"])
    }

    // MARK: - Small pure policy checks

    @MainActor
    func testBatchMoveBooksBetweenNormalAndPrivateVaultRespectsMutex() async throws {
        let paths = try makeLibrary().0
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(data: Data(repeating: 0x42, count: 32)))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let bookA = try await importTxtBook(title: "批量私密甲", env: env, paths: paths)
        let bookB = try await importTxtBook(title: "批量私密乙", env: env, paths: paths)
        let collection = try XCTUnwrap(env.createCollection(name: "搬家合集"))
        XCTAssertTrue(env.batchAddBooksToCollection(bookIds: [bookA.id, bookB.id], collectionId: collection.id))

        env.isExporting = true
        let busyMoveIn = await env.batchMoveBooksToPrivate(ids: [bookA.id, bookB.id])
        XCTAssertFalse(busyMoveIn)
        env.alertMessage = nil
        env.isExporting = false
        XCTAssertEqual(env.books.count, 2)

        let movedIn = await env.batchMoveBooksToPrivate(ids: [bookA.id, bookB.id])
        XCTAssertTrue(movedIn)
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertEqual(try store.privateBookCount(), 2)
        XCTAssertTrue(env.bookIDs(inCollection: collection.id).isEmpty)

        try env.enterPrivateVault()
        XCTAssertEqual(Set(env.books.map(\.title)), Set(["批量私密甲", "批量私密乙"]))
        let privateIDs = env.books.map(\.id)
        let movedOut = await env.batchMoveBooksOutOfPrivate(ids: privateIDs)
        XCTAssertTrue(movedOut)
        XCTAssertTrue(env.books.isEmpty)
        env.lockPrivateVault()
        XCTAssertEqual(Set(env.books.map(\.title)), Set(["批量私密甲", "批量私密乙"]))
        XCTAssertEqual(try env.database.bookCount(), 2)
    }

    @MainActor
    func testVaultPickerUsesUnlockedSessionAndPreservesOtherLibrary() async throws {
        let paths = try makeLibrary().0
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let a = try await importTxtBook(title: "选择一本甲", env: env, paths: paths)
        let b = try await importTxtBook(title: "选择一本乙", env: env, paths: paths)
        let normal = env.database
        XCTAssertTrue(try env.normalBooksForVault().isEmpty)
        try env.enterPrivateVault()
        let session = env.database
        XCTAssertEqual(try env.normalBooksForVault().count, 2)
        let first = await env.batchMoveBooksToPrivate(ids: [a.id])
        XCTAssertTrue(first)
        XCTAssertTrue(env.database === session)
        XCTAssertEqual(env.books.map(\.id), [a.id])
        XCTAssertEqual(try env.normalBooksForVault().map(\.id), [b.id])
        XCTAssertEqual(try normal.fetchBooks().map(\.id), [b.id])
        let location = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 5, progression: 0.5))
        env.saveProgress(bookId: a.id, locator: location, progression: 0.5)
        let backup = await env.exportBackup(includePrivateVault: true, privateOnly: true, privatePassphrase: "test-backup")
        let url = try XCTUnwrap(backup)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.pathExtension, "lrvault")
        let second = await env.batchMoveBooksToPrivate(ids: [b.id])
        XCTAssertTrue(second)
        XCTAssertEqual(try session.bookCount(), 2)
        env.lockPrivateVault()
        XCTAssertNil(env.importStatus)
        XCTAssertNil(env.lastExportedBackup)
        XCTAssertTrue(try env.normalBooksForVault().isEmpty)
        let rejected = await env.restoreBackup(from: url, privatePassphrase: "test-backup")
        XCTAssertFalse(rejected)
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.count, 2)
        let ok = await env.restoreBackup(from: url, privatePassphrase: "test-backup")
        XCTAssertTrue(ok)
        XCTAssertFalse(env.isPrivateMode)
        XCTAssertTrue(env.database === normal)
        XCTAssertTrue(env.books.isEmpty)
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.map(\.id), [a.id])
        XCTAssertEqual(try env.database.loadProgress(bookId: a.id)?.locator, location)
        env.lockPrivateVault()
    }

    @MainActor
    func testLockWhileBusyHidesContentAndDefersSessionClose() async throws {
        let paths = try makeLibrary().0
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let normal = env.database
        let book = try await importTxtBook(title: "会话样本", env: env, paths: paths)
        env.isImporting = true
        XCTAssertThrowsError(try env.enterPrivateVault())
        XCTAssertNil(env.vaultSessionID)
        XCTAssertEqual(env.books.map(\.id), [book.id])
        env.isImporting = false
        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [book.id])
        XCTAssertTrue(moved)
        for importing in [true, false] {
            let previousID = try XCTUnwrap(env.vaultSessionID)
            let previousDB = env.database
            env.isImporting = importing
            env.isVaultWorking = !importing
            env.importStatus = book.title
            env.alertMessage = book.title
            env.lockPrivateVault()
            XCTAssertFalse(env.isPrivateMode)
            XCTAssertNil(env.vaultSessionID)
            XCTAssertTrue(env.database === normal)
            XCTAssertTrue(env.books.isEmpty)
            XCTAssertNil(env.importStatus)
            XCTAssertNil(env.alertMessage)
            XCTAssertEqual(try previousDB.bookCount(), 1)
            XCTAssertThrowsError(try env.enterPrivateVault())
            env.isImporting = false
            env.isVaultWorking = false
            try env.enterPrivateVault()
            XCTAssertNotEqual(env.vaultSessionID, previousID)
            XCTAssertEqual(env.books.map(\.id), [book.id])
        }
        env.lockPrivateVault()
    }

    func testDictionaryTermNormalizationAndHighlightStyleDefaults() {
        XCTAssertEqual(ReaderDictionarySupport.normalizedTerm(from: "  “Hello!” \n"), "Hello")
        XCTAssertEqual(ReaderDictionarySupport.normalizedTerm(from: "  汉字，"), "汉字")
        XCTAssertEqual(HighlightStyle.allCases.map(\.displayName), ["高亮", "下划线"])
        let legacyStyleHighlight = Highlight(
            bookId: "b",
            locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0)),
            quote: "q"
        )
        XCTAssertEqual(legacyStyleHighlight.style, .highlight)
        XCTAssertNil(legacyStyleHighlight.pdfStartPage)
    }
}
