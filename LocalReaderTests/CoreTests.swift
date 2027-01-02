import CoreFoundation
import PDFKit
import ReadiumNavigator
import ReadiumShared
import ReadiumZIPFoundation
import SwiftUI
import UIKit
import XCTest
@testable import LocalReader

final class CoreTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    private func makeLibrary() throws -> (LibraryPaths, AppDatabase) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderTests-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(root)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        try paths.setActiveDatabaseName("library.sqlite")
        let database = try AppDatabase(url: paths.databaseURL(named: "library.sqlite"))
        return (paths, database)
    }

    private func makeTemporaryFile(name: String, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderInputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeArchive(
        name: String,
        files: [(String, Data)],
        compressionMethod: CompressionMethod = .deflate
    ) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderArchives-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let source = directory.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let archiveURL = directory.appendingPathComponent(name)
        let archive = try await Archive(url: archiveURL, accessMode: .create)
        for (path, data) in files {
            let fileURL = source.appendingPathComponent(UUID().uuidString)
            try data.write(to: fileURL)
            try await archive.addEntry(
                with: path,
                fileURL: fileURL,
                compressionMethod: compressionMethod
            )
        }
        return archiveURL
    }

    private func encodedManifest(
        bookCount: Int = 0,
        databaseFileName: String = BackupService.databaseName,
        filesDirectoryName: String = BackupService.filesDirectoryName,
        coversDirectoryName: String = BackupService.coversDirectoryName
    ) throws -> Data {
        let manifest = BackupManifest(
            formatVersion: BackupService.currentFormatVersion,
            appVersion: "test",
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            bookCount: bookCount,
            databaseFileName: databaseFileName,
            filesDirectoryName: filesDirectoryName,
            coversDirectoryName: coversDirectoryName
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(manifest)
    }

    private func encoding(_ value: CFStringEncodings) -> String.Encoding {
        String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(value.rawValue)
            )
        )
    }

    // MARK: - TXT

    func testGB18030ImportSearchProgressAndAnnotations() async throws {
        let (paths, database) = try makeLibrary()
        let text = """
        作者：测试作者

        第一章 开始
        春江潮水连海平，海上明月共潮生。

        第二章 继续
        这里是第二章的内容，包含独特词语：星河样本。
        """
        let data = try XCTUnwrap(text.data(using: encoding(CFStringEncodings.GB_18030_2000)))
        let inputURL = try makeTemporaryFile(name: "测试之书.txt", data: data)
        let importer = BookImporter(paths: paths, database: database)

        let book = try await importer.importFile(at: inputURL)
        XCTAssertEqual(book.format, .txt)
        XCTAssertEqual(book.title, "测试之书")
        XCTAssertEqual(book.author, "测试作者")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.fileURL(named: book.fileName).path))

        let duplicate = try await importer.importFile(at: inputURL)
        XCTAssertEqual(duplicate.id, book.id)
        XCTAssertEqual(try database.bookCount(), 1)

        let chapters = try database.chapters(bookId: book.id)
        XCTAssertEqual(chapters.map(\.title), ["第一章 开始", "第二章 继续"])

        let found = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "春江")
        XCTAssertFalse(found.isEmpty)
        let foundAgain = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "春江潮")
        XCTAssertFalse(foundAgain.isEmpty)
        let sampleHits = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "星河样本")
        XCTAssertFalse(sampleHits.isEmpty)
        XCTAssertFalse(SearchEngine.metadata(try database.fetchBooks(), query: "测试之书").isEmpty)

        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 1, utf16Offset: 4, progression: 0.62))
        try database.saveProgress(bookId: book.id, locator: locator, progression: 0.62, markOpened: true)
        let saved = try XCTUnwrap(try database.loadProgress(bookId: book.id))
        XCTAssertEqual(saved.locator, locator)
        XCTAssertEqual(saved.progression, 0.62, accuracy: 0.0001)

        let bookmark = Bookmark(bookId: book.id, locator: locator, title: "第二章 继续", excerpt: "这里是第二章")
        try database.addBookmark(bookmark)
        XCTAssertEqual(try database.bookmarks(bookId: book.id).count, 1)

        let highlight = Highlight(
            bookId: book.id,
            locator: locator,
            quote: "星河样本",
            color: .green,
            note: "值得重读",
            txtRangeStart: 30,
            txtRangeEnd: 34
        )
        try database.addHighlight(highlight)
        let stored = try XCTUnwrap(try database.highlights(bookId: book.id).first)
        XCTAssertEqual(stored.note, "值得重读")
        XCTAssertEqual(stored.color, .green)
        XCTAssertEqual(stored.txtRangeStart, 30)
        XCTAssertEqual(stored.txtRangeEnd, 34)

        try database.deleteHighlight(id: highlight.id)
        XCTAssertTrue(try database.highlights(bookId: book.id).isEmpty)
        try database.deleteBookmark(id: bookmark.id)
        XCTAssertTrue(try database.bookmarks(bookId: book.id).isEmpty)
    }

    func testBig5AndUTF16Decoding() throws {
        let big5Text = "第一章 開始\n這是繁體中文測試。"
        let big5Data = try XCTUnwrap(big5Text.data(using: encoding(CFStringEncodings.big5)))
        XCTAssertEqual(try TXTParser.decode(data: big5Data), big5Text)

        let traditionalText = "龍鳳臺灣繁體字測試，這是一段繁體中文內容。"
        let traditionalData = try XCTUnwrap(traditionalText.data(using: encoding(CFStringEncodings.big5)))
        XCTAssertEqual(try TXTParser.decode(data: traditionalData), traditionalText)

        let utf16Text = "第一章 开始\r\n这里是 UTF-16 内容。"
        let bom = Data([0xFF, 0xFE])
        let body = try XCTUnwrap(utf16Text.data(using: .utf16LittleEndian))
        XCTAssertEqual(try TXTParser.decode(data: bom + body), utf16Text)
        XCTAssertEqual(try TXTParser.decode(data: body), utf16Text)

        XCTAssertThrowsError(try TXTParser.decode(data: Data([0x00, 0x01, 0x02, 0x03, 0xFF, 0xFE, 0xFD, 0xFC])))
    }

    func testInvalidAndUnsupportedImports() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)

        let emptyURL = try makeTemporaryFile(name: "空文件.txt", data: Data())
        do {
            _ = try await importer.importFile(at: emptyURL)
            XCTFail("应当拒绝空文件")
        } catch {
            XCTAssertEqual(try database.bookCount(), 0)
        }

        let mobiURL = try makeTemporaryFile(name: "book.mobi", data: Data("hello".utf8))
        do {
            _ = try await importer.importFile(at: mobiURL)
            XCTFail("应当拒绝不支持的格式")
        } catch let error as LibraryError {
            guard case .unsupportedFormat = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }

        let badEPUB = try makeTemporaryFile(name: "坏书.epub", data: Data("not an epub".utf8))
        do {
            _ = try await importer.importFile(at: badEPUB)
            XCTFail("应当拒绝损坏的 EPUB")
        } catch {
            XCTAssertEqual(try database.bookCount(), 0)
        }
    }

    // MARK: - EPUB & PDF fixtures

    func testEPUBAndPDFFixturesImportAndIndex() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let urls = try await DemoFixtureBuilder.buildAll()
        XCTAssertEqual(urls.count, 3)

        var books: [Book] = []
        for url in urls {
            books.append(try await importer.importFile(at: url))
        }
        XCTAssertEqual(Set(books.map(\.format)), Set(BookFormat.allCases))
        XCTAssertEqual(try database.bookCount(), 3)

        let epub = try XCTUnwrap(books.first(where: { $0.format == .epub }))
        XCTAssertEqual(epub.title, "微光小书")
        XCTAssertEqual(epub.author, "书屿")
        let epubHits2 = try await database.scanFile(paths.fileURL(named: epub.fileName), book: epub, query: "微光")
        XCTAssertFalse(epubHits2.isEmpty)
        let epubHitsLong = try await database.scanFile(paths.fileURL(named: epub.fileName), book: epub, query: "石板路")
        XCTAssertFalse(epubHitsLong.isEmpty)
        if let locator = epubHitsLong.first?.locator {
            guard case let .epub(data) = locator else {
                return XCTFail("EPUB 搜索定位应当是 Readium Locator")
            }
            XCTAssertFalse(data.isEmpty)
        }

        let pdf = try XCTUnwrap(books.first(where: { $0.format == .pdf }))
        XCTAssertEqual(pdf.title, "星河样本")
        let pdfHits = try await database.scanFile(paths.fileURL(named: pdf.fileName), book: pdf, query: "北极星")
        XCTAssertEqual(pdfHits.first?.format, .pdf)
        if let locator = pdfHits.first?.locator {
            guard case let .pdf(pdfLocator) = locator else {
                return XCTFail("PDF 搜索定位应当是 PDFLocator")
            }
            XCTAssertEqual(pdfLocator.pageIndex, 0)
        }

        let txt = try XCTUnwrap(books.first(where: { $0.format == .txt }))
        XCTAssertEqual(try database.chapters(bookId: txt.id).count, 3)
        let found = try await database.scanFile(paths.fileURL(named: txt.fileName), book: txt, query: "灯塔")
        XCTAssertFalse(found.isEmpty)
    }

    func testEPUBSearchLocatorsPointToMatchingContent() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let urls = try await DemoFixtureBuilder.buildAll()
        let epubURL = try XCTUnwrap(urls.first(where: { $0.pathExtension == "epub" }))
        let book = try await importer.importFile(at: epubURL)

        let localReaderHits = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "BookIsle")
        let localReaderData = try XCTUnwrap(localReaderHits.first?.locator?.epubData)
        let localReaderJSON = try XCTUnwrap(String(data: localReaderData, encoding: .utf8))
        XCTAssertTrue(localReaderJSON.contains("chapter2.xhtml"))

        let rainHits = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "窗外的雨")
        let rainData = try XCTUnwrap(rainHits.first?.locator?.epubData)
        let rainJSON = try XCTUnwrap(String(data: rainData, encoding: .utf8))
        XCTAssertTrue(rainJSON.contains("chapter1.xhtml"))
    }

    func testSearchBoundaryAndStorage() async throws {
        let (paths, database) = try makeLibrary()
        let heading = "第一章 起点\n"
        let prefix = heading + String(repeating: "甲", count: 799 - heading.utf16.count)
        let text = prefix + "春江潮" + String(repeating: "星河", count: 10) + String(repeating: "乙", count: 65536)
        let input = try makeTemporaryFile(name: "边界.txt", data: Data(text.utf8))
        let start = Date()
        let book = try await BookImporter(paths: paths, database: database).importFile(at: input)
        let elapsed = Date().timeIntervalSince(start)
        try database.assertNoSearchCorpus()
        let boundary = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "春江潮")
        let repeated = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "星河")
        print("SearchAfter import=\(elapsed) segments=0 boundary=\(boundary.count) repeated=\(repeated.count)")
        XCTAssertEqual(boundary.count, 1)
        XCTAssertEqual(repeated.count, 10)
    }

    func testTXTSearchLocatorsAreAccurateAcrossChunks() async throws {
        let (paths, database) = try makeLibrary()
        let heading = "第一章 长章\n"
        var body = ""
        var expectedOffsets: [Int] = []
        for index in 0..<60 {
            var line = "段落\(index) "
            if index == 2 || index == 45 {
                let prefixLength = (line as NSString).length
                expectedOffsets.append((heading as NSString).length + (body as NSString).length + prefixLength)
                line += "目标样本词"
            }
            line += String(repeating: "云", count: 30) + "\n"
            body += line
        }
        let inputURL = try makeTemporaryFile(name: "长章搜索.txt", data: Data((heading + body).utf8))
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: inputURL)

        let hits = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: "目标样本词")
        XCTAssertEqual(hits.count, 2)
        var actualOffsets: [Int] = []
        for hit in hits {
            guard case let .txt(locator)? = hit.locator else {
                return XCTFail("TXT 搜索定位类型错误")
            }
            actualOffsets.append(locator.utf16Offset)
        }
        XCTAssertEqual(Set(actualOffsets), Set(expectedOffsets))
    }

    // MARK: - Backup

    func testBackupExportAndRestoreRoundTrip() async throws {
        let (sourcePaths, sourceDB) = try makeLibrary()
        let importer = BookImporter(paths: sourcePaths, database: sourceDB)
        let urls = try await DemoFixtureBuilder.buildAll()
        let books = try await withThrowingTaskGroup(of: Book.self) { group in
            for url in urls {
                group.addTask { try await importer.importFile(at: url) }
            }
            var result: [Book] = []
            for try await book in group {
                result.append(book)
            }
            return result
        }
        XCTAssertEqual(books.count, 3)
        let txt = try XCTUnwrap(books.first(where: { $0.format == .txt }))
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 1, utf16Offset: 6, progression: 0.44))
        try sourceDB.saveProgress(bookId: txt.id, locator: locator, progression: 0.44, markOpened: true)
        try sourceDB.addBookmark(Bookmark(bookId: txt.id, locator: locator, title: "岛上", excerpt: "午后的云"))
        try sourceDB.addHighlight(
            Highlight(
                bookId: txt.id,
                locator: locator,
                quote: "云刚好散开",
                color: .blue,
                note: "备份测试",
                txtRangeStart: 100,
                txtRangeEnd: 105
            )
        )

        let backupURL = try await BackupService.export(database: sourceDB, paths: sourcePaths)
        defer { try? FileManager.default.removeItem(at: backupURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        let (restorePaths, _) = try makeLibrary()
        // Remove the default DB to ensure we are really reading the restored snapshot.
        try? FileManager.default.removeItem(at: restorePaths.databaseURL(named: "library.sqlite"))
        let newName = try await BackupService.restore(from: backupURL, paths: restorePaths)
        XCTAssertEqual(restorePaths.activeDatabaseName(), newName)
        let restoredDB = try AppDatabase(url: restorePaths.databaseURL(named: newName))

        XCTAssertEqual(try restoredDB.bookCount(), 3)
        let restoredTxt = try XCTUnwrap(try restoredDB.fetchBooks().first(where: { $0.format == .txt }))
        XCTAssertEqual(restoredTxt.id, txt.id)
        XCTAssertEqual(try restoredDB.loadProgress(bookId: txt.id)?.locator, locator)
        XCTAssertEqual(try restoredDB.bookmarks(bookId: txt.id).first?.title, "岛上")
        XCTAssertEqual(try restoredDB.highlights(bookId: txt.id).first?.note, "备份测试")
        for book in try restoredDB.fetchBooks() {
            XCTAssertTrue(FileManager.default.fileExists(atPath: restorePaths.fileURL(named: book.fileName).path))
        }
    }

    func testCorruptBackupDoesNotModifyLibrary() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let urls = try await DemoFixtureBuilder.buildAll()
        _ = try await importer.importFile(at: urls[0])
        let before = try database.fetchBooks()
        let corruptURL = try makeTemporaryFile(name: "broken.lrbackup", data: Data("not a backup".utf8))

        do {
            _ = try await BackupService.restore(from: corruptURL, paths: paths)
            XCTFail("损坏备份不应恢复成功")
        } catch {
            XCTAssertEqual(try database.fetchBooks().map(\.id), before.map(\.id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: paths.fileURL(named: try XCTUnwrap(before.first).fileName).path))
        }
    }

    func testRestoreRejectsUnsafeManifestPathsWithoutTouchingLibrary() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let urls = try await DemoFixtureBuilder.buildAll()
        let book = try await importer.importFile(at: urls[0])
        let manifest = try encodedManifest(
            bookCount: 1,
            filesDirectoryName: "../../Library/Databases"
        )
        let archiveURL = try await makeArchive(
            name: "bad-manifest-path.lrbackup",
            files: [(BackupService.manifestName, manifest)]
        )

        do {
            _ = try await BackupService.restore(from: archiveURL, paths: paths)
            XCTFail("非法清单路径不应恢复成功")
        } catch let error as LibraryError {
            guard case .invalidBackup = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }

        XCTAssertEqual(paths.activeDatabaseName(), "library.sqlite")
        XCTAssertEqual(try database.bookCount(), 1)
        XCTAssertEqual(try database.fetchBooks().first?.id, book.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.fileURL(named: book.fileName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.databaseURL(named: "library.sqlite").path))
    }

    func testRestoreRejectsArchiveChecksumMismatch() async throws {
        let (paths, database) = try makeLibrary()
        let manifest = try encodedManifest()
        let archiveURL = try await makeArchive(
            name: "bad-crc.lrbackup",
            files: [(BackupService.manifestName, manifest)],
            compressionMethod: .none
        )
        var archiveData = try Data(contentsOf: archiveURL)
        let marker = Data("\"formatVersion\":1".utf8)
        let range = try XCTUnwrap(archiveData.range(of: marker))
        let valueIndex = range.upperBound - 1
        archiveData[valueIndex] = UInt8(ascii: "2")
        try archiveData.write(to: archiveURL)

        do {
            _ = try await BackupService.restore(from: archiveURL, paths: paths)
            XCTFail("CRC 不一致的归档不应恢复成功")
        } catch let error as LibraryError {
            guard case let .invalidBackup(reason) = error else {
                return XCTFail("错误类型不符：\(error)")
            }
            XCTAssertTrue(reason.contains("校验"), "应命中 CRC 校验：\(reason)")
        }
        XCTAssertEqual(try database.bookCount(), 0)
    }

    func testRestoreRejectsUnsafeOrMismatchedBookPayloads() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderPayload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let payload = Data("hello localreader".utf8)
        let payloadURL = directory.appendingPathComponent("payload.txt")
        try payload.write(to: payloadURL)
        let hash = try BookImporter.sha256Hex(of: payloadURL)

        func makeBook(
            fileName: String = "payload.txt",
            fileHash: String? = nil,
            fileSize: Int64 = Int64(payload.count),
            coverPath: String? = "cover.jpg"
        ) -> Book {
            Book(
                id: UUID().uuidString,
                title: "测试",
                author: "作者",
                format: .txt,
                fileHash: fileHash ?? hash,
                fileName: fileName,
                fileSize: fileSize,
                coverPath: coverPath,
                addedAt: Date(),
                lastOpenedAt: nil,
                progression: 0
            )
        }

        let invalidCases: [(String, Book)] = [
            ("非法文件名", makeBook(fileName: "../payload.txt")),
            ("非法封面路径", makeBook(coverPath: "../../Library/Files")),
            ("大小不一致", makeBook(fileSize: Int64(payload.count + 1))),
            ("内容哈希不一致", makeBook(fileHash: String(repeating: "0", count: 64))),
        ]
        for (name, book) in invalidCases {
            do {
                try BackupService.validateRestoredBooks([book], in: directory)
                XCTFail("\(name) 应被拒绝")
            } catch let error as LibraryError {
                guard case .invalidBackup = error else {
                    return XCTFail("\(name) 错误类型不符：\(error)")
                }
            }
        }

        XCTAssertNoThrow(try BackupService.validateRestoredBooks([makeBook()], in: directory))
    }

    func testActiveDatabasePointerRejectsUnsafeComponents() throws {
        let (paths, _) = try makeLibrary()
        let invalidNames = [
            "../evil.sqlite",
            "sub/library.sqlite",
            "..\\evil.sqlite",
            "library.txt",
        ]
        for name in invalidNames {
            let data = try JSONEncoder().encode(["database": name])
            try data.write(to: paths.pointerURL, options: .atomic)
            XCTAssertEqual(paths.activeDatabaseName(), "library.sqlite")
            XCTAssertThrowsError(try paths.setActiveDatabaseName(name))
        }
    }

    func testLocalOnlyHTTPClientRejectsRemoteFetch() async {
        let result = await LocalOnlyHTTPClient().fetch("https://example.com/resource")
        guard case .failure = result else {
            return XCTFail("本地阅读器不应允许远程 HTTP 请求")
        }
    }

    @MainActor
    func testRemoteBlockingRuleListCompiles() async {
        let ruleList = await LocalReaderWebPolicy.remoteBlockingRuleList()
        XCTAssertNotNil(ruleList, "WebKit 内容拦截规则应能成功编译")
    }

    func testRestoreRollbackPreservesOriginalFilesAndCovers() async throws {
        let (sourcePaths, sourceDB) = try makeLibrary()
        let sourceImporter = BookImporter(paths: sourcePaths, database: sourceDB)
        let fixtures = try await DemoFixtureBuilder.buildAll()
        _ = try await sourceImporter.importFile(at: fixtures[0])
        let backupURL = try await BackupService.export(database: sourceDB, paths: sourcePaths)
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let originalBook = try await importer.importFile(at: fixtures[2])
        let originalFileURL = paths.fileURL(named: originalBook.fileName)
        let originalCoverURL = try XCTUnwrap(paths.coverURL(named: originalBook.coverPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalFileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalCoverURL.path))

        try FileManager.default.removeItem(at: paths.pointerURL)
        try FileManager.default.createDirectory(at: paths.pointerURL, withIntermediateDirectories: false)

        do {
            _ = try await BackupService.restore(from: backupURL, paths: paths)
            XCTFail("活动数据库指针不可写时恢复应失败")
        } catch let error as LibraryError {
            guard case .invalidBackup = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }

        XCTAssertEqual(try database.bookCount(), 1)
        XCTAssertEqual(try database.fetchBooks().first?.id, originalBook.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalFileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalCoverURL.path))
        let databaseFiles = try FileManager.default.contentsOfDirectory(atPath: paths.databasesDir.path)
            .filter { $0.hasSuffix(".sqlite") }
        XCTAssertEqual(databaseFiles, ["library.sqlite"])
    }

    @MainActor
    func testLibraryBusyRejectsOverlappingOperations() async throws {
        let (paths, _) = try makeLibrary()
        let env = AppEnvironment(paths: paths)
        env.isImporting = true
        let dummyURL = try makeTemporaryFile(name: "忙碌测试.txt", data: Data("x".utf8))

        env.alertMessage = nil
        env.importFiles([dummyURL])
        XCTAssertNotNil(env.alertMessage)
        XCTAssertTrue(env.isImporting)

        env.alertMessage = nil
        let restored = await env.restoreBackup(from: dummyURL)
        XCTAssertFalse(restored)
        XCTAssertNotNil(env.alertMessage)

        env.alertMessage = nil
        let exported = await env.exportBackup()
        XCTAssertNil(exported)
        XCTAssertNotNil(env.alertMessage)
    }

    // MARK: - Library query, export, reset

    @MainActor
    func testBookCardReservesMetadataRowsAcrossTitleLengths() {
        let examples: [(String, String, Double)] = [
            ("山外", "江临川", 0),
            ("这是一部长书名小说" + String(repeating: "_ExtraLongSuffix", count: 4), "江临川", 0.99),
            ("海上零点", "", 1),
            ("Short", "A very long author name that needs truncating", 0.42)
        ]
        for screenWidth in [CGFloat(375), 390, 430] {
            // The shelf has 18 pt horizontal margins and an 18 pt gap between columns.
            let width = (screenWidth - 3 * 18) / 2
            for typeSize in [DynamicTypeSize.large, .accessibility1] {
                var heights: [CGFloat] = []
                for (title, author, progress) in examples {
                    let book = Book(
                        id: title, title: title, author: author, format: .txt,
                        fileHash: title, fileName: "example.txt", fileSize: 10,
                        coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: progress
                    )
                    let card = BookCardView(
                        book: book, coverURL: nil, onOpen: {}, onInfo: {}, onDelete: {}
                    )
                    .frame(width: width)
                    .dynamicTypeSize(typeSize)
                    let controller = UIHostingController(rootView: card)
                    let size = controller.sizeThatFits(in: CGSize(width: width, height: 1200))
                    XCTAssertGreaterThan(size.height, width * 1.5)
                    XCTAssertLessThan(size.height, 1200)
                    heights.append(size.height)
                }
                // The progress label is the last row, so a collapsed title or author moves the bottom edge.
                for height in heights.dropFirst() {
                    XCTAssertEqual(height, heights[0], accuracy: 1,
                                   "Card height mismatch at \(screenWidth) pt, \(typeSize)")
                }
            }
        }
    }

    func testLibraryQuerySortsAndFiltersBooks() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func makeBook(
            title: String,
            addedOffset: TimeInterval,
            openedOffset: TimeInterval?,
            progression: Double
        ) -> Book {
            Book(
                id: title,
                title: title,
                author: "作者",
                format: .txt,
                fileHash: title,
                fileName: "\(title).txt",
                fileSize: 10,
                coverPath: nil,
                addedAt: now.addingTimeInterval(addedOffset),
                lastOpenedAt: openedOffset.map { now.addingTimeInterval($0) },
                progression: progression
            )
        }
        let books = [
            makeBook(title: "Alpha", addedOffset: 100, openedOffset: 500, progression: 0),
            makeBook(title: "Beta", addedOffset: 300, openedOffset: nil, progression: 0.5),
            makeBook(title: "Gamma", addedOffset: 200, openedOffset: 450, progression: 1),
            makeBook(title: "Delta", addedOffset: 400, openedOffset: nil, progression: 0.001),
        ]

        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .recent, filter: .all).map(\.title),
            ["Alpha", "Gamma", "Delta", "Beta"]
        )
        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .added, filter: .all).map(\.title),
            ["Delta", "Beta", "Gamma", "Alpha"]
        )
        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .title, filter: .all).map(\.title),
            ["Alpha", "Beta", "Delta", "Gamma"]
        )
        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .progress, filter: .all).map(\.title),
            ["Gamma", "Beta", "Delta", "Alpha"]
        )
        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .recent, filter: .unread).map(\.title),
            ["Alpha", "Delta"]
        )
        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .recent, filter: .reading).map(\.title),
            ["Beta"]
        )
        XCTAssertEqual(
            LibraryQuery.apply(books: books, sort: .recent, filter: .finished).map(\.title),
            ["Gamma"]
        )
    }

    func testDuplicateImportOutcomeReportsExistingBook() async throws {
        let (paths, database) = try makeLibrary()
        let inputURL = try makeTemporaryFile(
            name: "重复导入.txt",
            data: Data("第一章 开始\n这是用于验证重复导入的正文。".utf8)
        )
        let importer = BookImporter(paths: paths, database: database)

        let first = try await importer.importFileWithOutcome(at: inputURL)
        XCTAssertTrue(first.isNew)
        let second = try await importer.importFileWithOutcome(at: inputURL)
        XCTAssertFalse(second.isNew)
        XCTAssertEqual(second.book.id, first.book.id)
        XCTAssertEqual(try database.bookCount(), 1)
    }

    func testNotesMarkdownExportAndLibraryExport() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let fixtures = try await DemoFixtureBuilder.buildAll()
        let imported = try await importer.importFile(at: fixtures[0])
        let book = try XCTUnwrap(try database.book(id: imported.id))
        let locator = ReadingLocator.txt(
            TXTLocator(chapterIndex: 1, utf16Offset: 6, progression: 0.44)
        )
        try database.saveProgress(bookId: book.id, locator: locator, progression: 0.44, markOpened: true)
        let bookmark = Bookmark(
            bookId: book.id,
            locator: locator,
            title: "岛上",
            excerpt: "午后的云刚好散开",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let highlight = Highlight(
            bookId: book.id,
            locator: locator,
            quote: "云刚好散开",
            color: .blue,
            note: "值得重读",
            txtRangeStart: 100,
            txtRangeEnd: 105,
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        try database.addBookmark(bookmark)
        try database.addHighlight(highlight)
        XCTAssertEqual(try database.totalAnnotationCount(), 2)

        let exportedAt = Date(timeIntervalSince1970: 1_700_000_200)
        let singleURL = try NotesExportService.export(
            book: book,
            bookmarks: try database.bookmarks(bookId: book.id),
            highlights: try database.highlights(bookId: book.id),
            exportedAt: exportedAt
        )
        defer { try? FileManager.default.removeItem(at: singleURL) }
        XCTAssertEqual(singleURL.pathExtension, "md")
        let singleMarkdown = try String(contentsOf: singleURL, encoding: .utf8)
        XCTAssertTrue(singleMarkdown.hasPrefix("#"))
        XCTAssertTrue(singleMarkdown.contains(book.title))
        XCTAssertTrue(singleMarkdown.contains(book.author))
        XCTAssertTrue(singleMarkdown.contains("书签"))
        XCTAssertTrue(singleMarkdown.contains("岛上"))
        XCTAssertTrue(singleMarkdown.contains("午后的云刚好散开"))
        XCTAssertTrue(singleMarkdown.contains("划线"))
        XCTAssertTrue(singleMarkdown.contains("蓝色"))
        XCTAssertTrue(singleMarkdown.contains("云刚好散开"))
        XCTAssertTrue(singleMarkdown.contains("值得重读"))

        let allURL = try XCTUnwrap(
            try NotesExportService.exportLibrary(database: database, exportedAt: exportedAt)
        )
        defer { try? FileManager.default.removeItem(at: allURL) }
        let allMarkdown = try String(contentsOf: allURL, encoding: .utf8)
        XCTAssertTrue(allMarkdown.contains(book.title))
        XCTAssertTrue(allMarkdown.contains("云刚好散开"))
        XCTAssertTrue(allMarkdown.contains("值得重读"))

        let (emptyPaths, emptyDatabase) = try makeLibrary()
        _ = emptyPaths
        XCTAssertNil(try NotesExportService.exportLibrary(database: emptyDatabase, exportedAt: exportedAt))
    }

    func testResetProgressClearsReadingStateButKeepsAnnotations() async throws {
        let (paths, database) = try makeLibrary()
        let importer = BookImporter(paths: paths, database: database)
        let fixtures = try await DemoFixtureBuilder.buildAll()
        let book = try await importer.importFile(at: fixtures[0])
        let locator = ReadingLocator.txt(
            TXTLocator(chapterIndex: 1, utf16Offset: 4, progression: 0.62)
        )
        try database.saveProgress(bookId: book.id, locator: locator, progression: 0.62, markOpened: true)
        try database.addBookmark(Bookmark(bookId: book.id, locator: locator, title: "书签"))
        try database.addHighlight(
            Highlight(
                bookId: book.id,
                locator: locator,
                quote: "云刚好散开",
                note: "保留"
            )
        )

        try database.resetProgress(bookId: book.id)
        XCTAssertNil(try database.loadProgress(bookId: book.id))
        let resetBook = try XCTUnwrap(try database.book(id: book.id))
        XCTAssertEqual(resetBook.progression, 0, accuracy: 0.0001)
        XCTAssertNil(resetBook.lastOpenedAt)
        XCTAssertEqual(try database.bookmarks(bookId: book.id).count, 1)
        XCTAssertEqual(try database.highlights(bookId: book.id).count, 1)
        XCTAssertEqual(try database.totalAnnotationCount(), 2)
    }

    // MARK: - Reading experience 1.2

    func testReaderThemeDarkIsPureBlack() {
        let color = ReaderTheme.dark.backgroundColor
        var red: CGFloat = 1
        var green: CGFloat = 1
        var blue: CGFloat = 1
        var alpha: CGFloat = 0
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        XCTAssertEqual(red, 0, accuracy: 0.0001)
        XCTAssertEqual(green, 0, accuracy: 0.0001)
        XCTAssertEqual(blue, 0, accuracy: 0.0001)
        XCTAssertEqual(alpha, 1, accuracy: 0.0001)
        XCTAssertEqual(ReaderTheme.dark.displayName, "纯黑")
    }

    func testReaderPreferencesDecodeLegacyDefaultsAndClampNewFields() throws {
        let legacy = Data(
            #"{"theme":"dark","fontSize":19,"lineSpacing":8,"horizontalPadding":22}"#.utf8
        )
        let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: legacy)
        XCTAssertEqual(decoded.theme, .dark)
        XCTAssertEqual(decoded.fontSize, 19, accuracy: 0.0001)
        XCTAssertEqual(decoded.paragraphSpacing, 6, accuracy: 0.0001)
        XCTAssertTrue(decoded.firstLineIndent)
        XCTAssertEqual(decoded.textAlignment, .justify)
        XCTAssertEqual(decoded.fontFamily, .serif)
        XCTAssertTrue(decoded.epubEnhancedLayout)

        var changed = decoded
        changed.paragraphSpacing = 99
        changed.firstLineIndent = false
        changed.textAlignment = .left
        changed.fontFamily = .rounded
        changed.epubEnhancedLayout = false
        let clamped = changed.clamped()
        XCTAssertEqual(clamped.paragraphSpacing, 16, accuracy: 0.0001)
        XCTAssertFalse(clamped.firstLineIndent)

        let roundTrip = try JSONDecoder().decode(
            ReaderPreferences.self,
            from: JSONEncoder().encode(clamped)
        )
        XCTAssertEqual(roundTrip, clamped)
    }

    func testEPUBTypographyMappingReflectsReaderPreferences() {
        let preferences = ReaderPreferences(
            theme: .dark,
            fontSize: 22,
            lineSpacing: 10,
            horizontalPadding: 26,
            paragraphSpacing: 8,
            firstLineIndent: true,
            textAlignment: .justify,
            fontFamily: .serif,
            epubEnhancedLayout: true
        )
        let mapped = EPUBReaderViewController.makePreferences(
            from: preferences,
            isFixedLayout: false
        )
        XCTAssertEqual(mapped.fontFamily, .serif)
        XCTAssertEqual(mapped.paragraphIndent ?? -1, 2.0, accuracy: 0.0001)
        XCTAssertEqual(mapped.paragraphSpacing ?? -1, 0.8, accuracy: 0.0001)
        XCTAssertEqual(mapped.textAlign, .justify)
        XCTAssertEqual(mapped.publisherStyles, false)
        XCTAssertEqual(mapped.backgroundColor?.rawValue, 0x000000)

        let fixed = EPUBReaderViewController.makePreferences(
            from: preferences,
            isFixedLayout: true
        )
        XCTAssertEqual(fixed.publisherStyles, true)

        var alternate = preferences
        alternate.firstLineIndent = false
        alternate.textAlignment = .left
        alternate.epubEnhancedLayout = false
        let mappedAlternate = EPUBReaderViewController.makePreferences(
            from: alternate,
            isFixedLayout: false
        )
        XCTAssertEqual(mappedAlternate.paragraphIndent, 0)
        XCTAssertEqual(mappedAlternate.textAlign, .left)
        XCTAssertEqual(mappedAlternate.publisherStyles, true)
    }

    func testReaderSwipeDismissPolicy() {
        XCTAssertTrue(
            ReaderSwipeDismissPolicy.shouldDismiss(
                translation: CGSize(width: 12, height: -90)
            )
        )
        XCTAssertFalse(
            ReaderSwipeDismissPolicy.shouldDismiss(
                translation: CGSize(width: 0, height: -20)
            )
        )
        XCTAssertFalse(
            ReaderSwipeDismissPolicy.shouldDismiss(
                translation: CGSize(width: 120, height: -90)
            )
        )
        XCTAssertFalse(
            ReaderSwipeDismissPolicy.shouldDismiss(
                translation: CGSize(width: 70, height: -50)
            )
        )
    }

    func testSearchContentReturnsEveryOccurrenceWithUniqueIDs() async throws {
        let (paths, database) = try makeLibrary()
        let term = "星河样本"
        let text = "第一章 开始\n\(term)。\(term)。\(term)。"
        let inputURL = try makeTemporaryFile(name: "多次命中.txt", data: Data(text.utf8))
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: inputURL)

        let nsText = text as NSString
        var expectedOffsets: [Int] = []
        var cursor = 0
        while cursor < nsText.length {
            let range = nsText.range(
                of: term,
                options: [.caseInsensitive],
                range: NSRange(location: cursor, length: nsText.length - cursor)
            )
            guard range.location != NSNotFound else { break }
            expectedOffsets.append(range.location)
            cursor = NSMaxRange(range)
        }
        XCTAssertEqual(expectedOffsets.count, 3)

        for query in ["星河", term] {
            let hits = try await database.scanFile(paths.fileURL(named: book.fileName), book: book, query: query)
            XCTAssertEqual(hits.count, 3)
            XCTAssertEqual(Set(hits.map(\.id)).count, 3)
            let offsets = hits.compactMap { hit -> Int? in
                guard case let .txt(locator)? = hit.locator else { return nil }
                return locator.utf16Offset
            }
            XCTAssertEqual(offsets, expectedOffsets)
        }
    }

    // MARK: - TXT pagination

    @MainActor
    func testTXTPaginationKeepsAnchorWhenAppearanceChanges() async throws {
        let (paths, database) = try makeLibrary()
        var longText = "长文测试\n作者：测试\n\n第一章 起点\n"
        for index in 0..<180 {
            longText += "第\(index)段，这是一段用于验证分页和重排后保持位置的测试文字。春江潮水连海平，海上明月共潮生。\n"
        }
        longText += "\n第二章 远处\n"
        for index in 0..<80 {
            longText += "后半段第\(index)段，继续验证翻页高亮和进度定位，确保文字不会丢失。\n"
        }
        let inputURL = try makeTemporaryFile(name: "长文.txt", data: Data(longText.utf8))
        let importer = BookImporter(paths: paths, database: database)
        let book = try await importer.importFile(at: inputURL)
        let chapters = try database.chapters(bookId: book.id)
        XCTAssertEqual(chapters.count, 2)

        let center = ReaderCommandCenter()
        let controller = TXTReaderViewController(
            fileURL: paths.fileURL(named: book.fileName),
            chapters: chapters,
            initialLocator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0)),
            preferences: ReaderPreferences(theme: .paper, fontSize: 18, lineSpacing: 6, horizontalPadding: 20),
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()

        let initialPageCount = controller.debugPageCount
        XCTAssertGreaterThan(initialPageCount, 3)
        controller.debugTurnPage(by: 1)
        controller.debugTurnPage(by: 1)
        XCTAssertEqual(controller.debugCurrentPageIndex, 2)
        let anchorBefore = try XCTUnwrap(controller.debugCurrentPageRange).location
        let locatorBefore = try XCTUnwrap(center.currentLocator)
        let bookmark = Bookmark(bookId: book.id, locator: locatorBefore, title: "重排书签")
        center.bookmarks = [bookmark]
        XCTAssertEqual(center.matchingBookmark(at: locatorBefore, in: center.bookmarks)?.id, bookmark.id)

        var larger = controller.preferencesForTesting
        larger.fontSize = 28
        larger.lineSpacing = 12
        controller.update(preferences: larger)
        controller.view.layoutIfNeeded()

        XCTAssertGreaterThan(controller.debugPageCount, initialPageCount)
        let rangeAfter = try XCTUnwrap(controller.debugCurrentPageRange)
        XCTAssertTrue(
            NSLocationInRange(anchorBefore, rangeAfter),
            "重排后当前页应包含原页起始位置：\(anchorBefore) 不在 \(rangeAfter)"
        )
        let locatorAfter = try XCTUnwrap(center.currentLocator)
        XCTAssertEqual(
            center.matchingBookmark(at: locatorAfter, in: center.bookmarks)?.id,
            bookmark.id,
            "重排后同一页内仍应识别已有书签，避免重复添加"
        )
        window.isHidden = true
    }
}
