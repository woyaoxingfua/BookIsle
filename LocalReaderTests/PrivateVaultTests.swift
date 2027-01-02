import CryptoKit
import PDFKit
import ReadiumZIPFoundation
import UIKit
import XCTest
@testable import LocalReader

final class PrivateVaultTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    // MARK: - Helpers

    private func makePaths() throws -> LibraryPaths {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderVaultTests-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(root)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        try paths.setActiveDatabaseName("library.sqlite")
        return paths
    }

    private func makeTemporaryFile(name: String, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderVaultInputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeKey(_ seed: UInt8) -> SymmetricKey {
        SymmetricKey(data: Data(repeating: seed, count: 32))
    }

    @MainActor
    private func makeEnvironment(
        paths: LibraryPaths,
        key: SymmetricKey
    ) throws -> (AppEnvironment, PrivateVaultStore) {
        let store = try PrivateVaultStore(paths: paths, key: key)
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        return (env, store)
    }

    @MainActor
    private func waitForImport(_ env: AppEnvironment, timeout: TimeInterval = 15) async {
        let deadline = Date().addingTimeInterval(timeout)
        while env.isImporting && Date() < deadline {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertFalse(env.isImporting, "导入超时")
    }

    private func archivePaths(_ url: URL) async throws -> [String] {
        let archive = try await Archive(url: url, accessMode: .read)
        let entries = try await archive.entries()
        return entries.map(\.path)
    }

    private func contains(_ data: Data, _ needle: Data) -> Bool {
        data.range(of: needle) != nil
    }

    private func rebuildArchive(
        _ sourceURL: URL,
        mutate: (URL) throws -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("LocalReaderVaultArchive-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(root)
        let entriesDir = root.appendingPathComponent("entries", isDirectory: true)
        try fm.createDirectory(at: entriesDir, withIntermediateDirectories: true)
        let source = try await Archive(url: sourceURL, accessMode: .read)
        for entry in try await source.entries() {
            let normalized = entry.path.replacingOccurrences(of: "\\", with: "/")
            guard !normalized.isEmpty else { continue }
            let destination = entriesDir.appendingPathComponent(normalized)
            if entry.type == .directory {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let checksum = try await source.extract(entry, to: destination)
                XCTAssertEqual(checksum, entry.checksum)
            }
        }
        try mutate(entriesDir)
        let outputURL = root.appendingPathComponent("mutated.lrbackup")
        let outputArchive = try await Archive(url: outputURL, accessMode: .create)
        let enumerator = fm.enumerator(at: entriesDir, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        var relatives: [String] = []
        while let item = enumerator?.nextObject() as? URL {
            relatives.append(String(item.standardizedFileURL.path.dropFirst(entriesDir.standardizedFileURL.path.count + 1)))
        }
        relatives.sort()
        for relative in relatives {
            let itemURL = entriesDir.appendingPathComponent(relative)
            let isDirectory = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let archivePath = isDirectory ? (relative.hasSuffix("/") ? relative : relative + "/") : relative
            try await outputArchive.addEntry(with: archivePath, fileURL: itemURL, compressionMethod: .deflate)
        }
        return outputURL
    }

    // MARK: - Crypto, auth, auto-lock

    func testAESGCMAndPBKDF2Primitives() throws {
        let key = makeKey(0x11)
        let plaintext = Data("绝密正文：蓝色灯塔与银色钥匙".utf8)
        let sealed = try VaultCrypto.seal(plaintext, using: key)
        XCTAssertNotEqual(sealed, plaintext)
        XCTAssertEqual(try VaultCrypto.open(sealed, using: key), plaintext)
        XCTAssertThrowsError(try VaultCrypto.open(sealed, using: makeKey(0x22)))

        var tampered = sealed
        tampered[tampered.count - 1] ^= 0x01
        XCTAssertThrowsError(try VaultCrypto.open(tampered, using: key))

        let salt = Data(repeating: 0x33, count: 16)
        let derived1 = try VaultCrypto.pbkdf2SHA256(password: "口令测试", salt: salt, iterations: 500)
        let derived2 = try VaultCrypto.pbkdf2SHA256(password: "口令测试", salt: salt, iterations: 500)
        let derived3 = try VaultCrypto.pbkdf2SHA256(password: "口令测试", salt: salt, iterations: 501)
        XCTAssertEqual(derived1, derived2)
        XCTAssertNotEqual(derived1, derived3)
        XCTAssertEqual(derived1.count, 32)
    }

    func testBackupPasswordPolicyAndLegacyDerivation() throws {
        for password in ["    ", "1234", "          ", " 123456789 "] {
            XCTAssertFalse(PrivateVaultBackup.acceptsNewPassphrase(password))
        }
        XCTAssertTrue(PrivateVaultBackup.acceptsNewPassphrase("独立备份口令2026"))
        XCTAssertEqual(PrivateVaultBackup.defaultPBKDF2Iterations, 600_000)
        let result = try VaultCrypto.pbkdf2SHA256(password: "password", salt: Data("salt".utf8), iterations: 1)
        XCTAssertEqual(result.map { String(format: "%02x", $0) }.joined(),
                       "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
    }

    func testVaultAuthAndAutoLockPolicy() throws {
        let config = try VaultAuthService.makeConfig(
            passphrase: "芝麻开门",
            pin: "4826",
            iterations: 600
        )
        XCTAssertTrue(VaultAuthService.verifyPassphrase(" 芝麻开门 ", config: config))
        XCTAssertFalse(VaultAuthService.verifyPassphrase("错误口令", config: config))
        XCTAssertTrue(VaultAuthService.verifyPIN("4826", config: config))
        XCTAssertFalse(VaultAuthService.verifyPIN("0000", config: config))
        XCTAssertFalse(VaultAuthService.isPINFormatValid("12ab"))
        XCTAssertFalse(VaultAuthService.isPINFormatValid("123"))
        XCTAssertTrue(VaultAuthService.isPINFormatValid("12345678"))

        let backgroundedAt = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(
            VaultAutoLockPolicy.shouldLock(
                backgroundedAt: backgroundedAt,
                now: backgroundedAt.addingTimeInterval(59),
                timeout: 60
            )
        )
        XCTAssertTrue(
            VaultAutoLockPolicy.shouldLock(
                backgroundedAt: backgroundedAt,
                now: backgroundedAt.addingTimeInterval(60),
                timeout: 60
            )
        )
    }

    // MARK: - Encrypted storage and private import

    @MainActor
    func testPrivateImportEncryptsFilesCoverAndDatabaseAtRest() async throws {
        let paths = try makePaths()
        let key = makeKey(0x31)
        let (env, _) = try makeEnvironment(paths: paths, key: key)
        let text = "秘密之书\n作者：匿名\n\n第一章 暗号\n这是绝密正文：蓝色灯塔与银色钥匙。"
        let inputURL = try makeTemporaryFile(name: "秘密之书.txt", data: Data(text.utf8))

        try env.enterPrivateVault()
        XCTAssertTrue(env.isPrivateMode)
        env.importFiles([inputURL])
        await waitForImport(env)

        let book = try XCTUnwrap(env.books.first)
        XCTAssertEqual(env.books.count, 1)
        XCTAssertEqual(book.title, "秘密之书")
        XCTAssertTrue(book.fileName.hasSuffix(".lrbook"))

        let fm = FileManager.default
        let privateFileNames = try fm.contentsOfDirectory(atPath: paths.privateFilesDir.path)
        XCTAssertEqual(privateFileNames.count, 1)
        XCTAssertTrue(privateFileNames[0].hasSuffix(".lrbook"))
        XCTAssertFalse(privateFileNames[0].contains("秘密"))
        XCTAssertFalse(privateFileNames[0].contains("之书"))
        let privateCoverNames = try fm.contentsOfDirectory(atPath: paths.privateCoversDir.path)
        XCTAssertEqual(privateCoverNames.count, 1)
        XCTAssertTrue(privateCoverNames[0].hasSuffix(".lrcover"))
        XCTAssertFalse(privateCoverNames[0].contains("秘密"))

        let bookBlob = try Data(contentsOf: paths.privateFilesDir.appendingPathComponent(privateFileNames[0]))
        XCTAssertFalse(bookBlob.starts(with: Data("秘密之书".utf8)))
        XCTAssertFalse(contains(bookBlob, Data("秘密之书".utf8)))
        XCTAssertFalse(contains(bookBlob, Data("蓝色灯塔".utf8)))
        let coverBlob = try Data(contentsOf: paths.privateCoversDir.appendingPathComponent(privateCoverNames[0]))
        XCTAssertFalse(coverBlob.starts(with: Data([0xFF, 0xD8, 0xFF])))
        XCTAssertFalse(coverBlob.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))

        let encryptedDatabase = try Data(contentsOf: paths.privateDatabaseURL)
        XCTAssertFalse(encryptedDatabase.starts(with: Data("SQLite format 3".utf8)))
        XCTAssertFalse(contains(encryptedDatabase, Data("秘密之书".utf8)))
        XCTAssertFalse(contains(encryptedDatabase, Data("蓝色灯塔".utf8)))

        XCTAssertTrue((try fm.contentsOfDirectory(atPath: paths.filesDir.path)).isEmpty)
        XCTAssertTrue((try fm.contentsOfDirectory(atPath: paths.coversDir.path)).isEmpty)

        let decryptedURL = try env.readerFileURL(for: book)
        XCTAssertEqual(decryptedURL.pathExtension, "txt")
        XCTAssertEqual(try Data(contentsOf: decryptedURL), Data(text.utf8))
        let coverURL = try XCTUnwrap(env.coverURL(for: book))
        XCTAssertNotNil(UIImage(contentsOfFile: coverURL.path))
        let found = try await env.scanBooks("蓝色灯塔")
        XCTAssertFalse(found.isEmpty)
        let remaining = try fm.contentsOfDirectory(atPath: decryptedURL.deletingLastPathComponent().path)
        XCTAssertFalse(remaining.contains { $0.hasPrefix("search-") })
        XCTAssertTrue(fm.fileExists(atPath: decryptedURL.path))
        XCTAssertFalse(SearchEngine.metadata(try env.database.fetchBooks(), query: "秘密之书").isEmpty)

        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 8, progression: 0.42))
        env.saveProgress(bookId: book.id, locator: locator, progression: 0.42)
        env.lockPrivateVault()
        XCTAssertFalse(env.isPrivateMode)
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: paths.privateVaultDir.appendingPathComponent("vault.sqlite").path))
        let stagingItems = (try? fm.contentsOfDirectory(atPath: paths.stagingDir.path)) ?? []
        XCTAssertFalse(stagingItems.contains(where: { $0.hasPrefix("private-session-") }))

        try env.enterPrivateVault()
        let reopened = try XCTUnwrap(env.books.first)
        XCTAssertEqual(reopened.id, book.id)
        XCTAssertEqual(reopened.progression, 0.42, accuracy: 0.001)
        XCTAssertEqual(try env.database.loadProgress(bookId: book.id)?.locator, locator)
        let foundAgain = try await env.scanBooks("银色钥匙")
        XCTAssertFalse(foundAgain.isEmpty)
        env.lockPrivateVault()
    }

    @MainActor
    func testPrivateVaultImportWorksForTXTEPUBAndPDF() async throws {
        let paths = try makePaths()
        let key = makeKey(0x35)
        let (env, _) = try makeEnvironment(paths: paths, key: key)
        let fixtures = try await DemoFixtureBuilder.buildAll()
        try env.enterPrivateVault()
        env.importFiles(fixtures)
        await waitForImport(env)
        XCTAssertEqual(Set(env.books.map(\.format)), Set(BookFormat.allCases))
        XCTAssertEqual(env.books.count, 3)

        for book in env.books {
            let fileURL = try env.readerFileURL(for: book)
            XCTAssertEqual(fileURL.pathExtension, book.format.rawValue)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            if book.format == .pdf {
                XCTAssertNotNil(PDFDocument(url: fileURL))
            }
            XCTAssertNotNil(env.coverURL(for: book))
        }
        let found = try await env.scanBooks("BookIsle")
        XCTAssertFalse(found.isEmpty)
        env.lockPrivateVault()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.privateVaultDir.appendingPathComponent("vault.sqlite").path))
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: paths.filesDir.path)).isEmpty)
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: paths.coversDir.path)).isEmpty)
    }

    @MainActor
    func testLegacyIndexBackfillPreservesAnchors() async throws {
        let paths = try makePaths()
        let (env, _) = try makeEnvironment(paths: paths, key: makeKey(0x64))
        let text = "第一章 旧书\r\n" + String(repeating: "平湖秋月😀落霞孤鹜\r\n", count: 5500)
        let url = try makeTemporaryFile(name: "旧书.txt", data: Data(text.utf8))
        env.importFiles([url])
        await waitForImport(env)
        let book = try XCTUnwrap(env.books.first)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 4112, progression: 0.07))
        env.saveProgress(bookId: book.id, locator: locator, progression: 0.07)
        env.addBookmark(bookId: book.id, locator: locator, title: "旧书签", excerpt: "平湖")
        env.addHighlight(bookId: book.id, locator: locator, quote: "跨页", color: .green, note: "原标记",
                         txtRangeStart: 3800, txtRangeEnd: 4800, pdfRects: nil)
        let db = env.database
        var bundle = try XCTUnwrap(db.exportBookBundle(id: book.id))
        let expected = try XCTUnwrap(db.txtIndex(bookId: book.id))
        bundle.txtIndexData = nil
        try db.deleteBook(id: book.id)
        try db.insertBookBundle(bundle)
        XCTAssertNil(try db.txtIndex(bookId: book.id))
        let file = try env.readerFileURL(for: book)
        let migrated = await env.prepareTXTIndex(for: book, url: file, chapters: bundle.chapters)
        let source = try TXTSource(url: file, index: XCTUnwrap(migrated))
        XCTAssertNotNil(source.index)
        XCTAssertEqual(source.fullText, TXTParser.normalize(text))
        XCTAssertEqual(try db.txtIndex(bookId: book.id)?.cuts.map(\.byte), expected.cuts.map(\.byte))
        XCTAssertEqual(try db.loadProgress(bookId: book.id)?.locator, locator)
        XCTAssertEqual(try db.bookmarks(bookId: book.id).first?.title, "旧书签")
        let mark = try XCTUnwrap(db.exportBookBundle(id: book.id)?.highlights.first)
        XCTAssertEqual(mark.txtRangeStart, 3800)
        XCTAssertEqual(mark.txtRangeEnd, 4800)
    }

    // MARK: - Moving books

    @MainActor
    func testMoveExistingBookIntoAndOutOfPrivateVaultPreservesData() async throws {
        let paths = try makePaths()
        let key = makeKey(0x42)
        let (env, _) = try makeEnvironment(paths: paths, key: key)
        let text = "搬家之书\n作者：测试\n\n第一章 移动\n这里有独特词语：翡翠钟楼。" + String(repeating: "清风明月😀\n", count: 7200)
        let inputURL = try makeTemporaryFile(name: "搬家之书.txt", data: Data(text.utf8))
        env.importFiles([inputURL])
        await waitForImport(env)
        let normalBook = try XCTUnwrap(env.books.first)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 3, progression: 0.5))
        env.saveProgress(bookId: normalBook.id, locator: locator, progression: 0.5)
        env.addBookmark(bookId: normalBook.id, locator: locator, title: "移动书签", excerpt: "翡翠钟楼")
        env.addHighlight(
            bookId: normalBook.id,
            locator: locator,
            quote: "翡翠钟楼",
            color: .green,
            note: "搬家用笔记",
            txtRangeStart: 20,
            txtRangeEnd: 24,
            pdfRects: nil
        )
        let index = try XCTUnwrap(env.database.txtIndex(bookId: normalBook.id))
        let originalHash = normalBook.fileHash

        let scope = TXTRuleScope.book(normalBook.id)
        let rule = TXTRenderRule(name: "携带规则", pattern: "只属于这本书")
        env.upsertRenderRule(rule, scope: scope)
        let movedIn = await env.moveBookToPrivate(bookId: normalBook.id)
        XCTAssertTrue(movedIn)
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertEqual(try env.database.bookCount(), 0)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: paths.fileURL(named: normalBook.fileName).path))
        XCTAssertTrue(fm.fileExists(atPath: paths.privateDatabaseURL.path))
        let found = try await env.scanBooks("翡翠钟楼")
        XCTAssertTrue(found.isEmpty)
        XCTAssertNil(try env.database.txtIndex(bookId: normalBook.id))
        for file in try fm.contentsOfDirectory(at: paths.databasesDir, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: file)
            XCTAssertNil(bytes.range(of: Data("翡翠钟楼".utf8)))
            XCTAssertNil(bytes.range(of: Data("\"cuts\":".utf8)))
        }

        try env.enterPrivateVault()
        XCTAssertEqual(env.renderRules(for: scope), [rule])
        let second = TXTRenderRule(name: "仅私密", pattern: "规则不应外泄")
        env.upsertRenderRule(second, scope: scope)
        env.lockPrivateVault()
        XCTAssertFalse(try String(contentsOf: paths.rulesURL, encoding: .utf8).contains("规则不应外泄"))
        try env.enterPrivateVault()
        XCTAssertEqual(env.renderRules(for: scope), [rule, second])
        let privateBook = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try env.database.txtIndex(bookId: privateBook.id)?.cuts.map(\.byte), index.cuts.map(\.byte))
        XCTAssertEqual(privateBook.id, normalBook.id)
        XCTAssertEqual(privateBook.title, "搬家之书")
        XCTAssertEqual(privateBook.fileHash, originalHash)
        XCTAssertTrue(privateBook.fileName.hasSuffix(".lrbook"))
        XCTAssertEqual(try env.database.chapters(bookId: privateBook.id).count, 1)
        XCTAssertEqual(try env.database.loadProgress(bookId: privateBook.id)?.locator, locator)
        XCTAssertEqual(try env.database.bookmarks(bookId: privateBook.id).first?.title, "移动书签")
        XCTAssertEqual(try env.database.highlights(bookId: privateBook.id).first?.note, "搬家用笔记")
        let foundAgain = try await env.scanBooks("翡翠钟楼")
        XCTAssertFalse(foundAgain.isEmpty)
        let decrypted = try env.readerFileURL(for: privateBook)
        XCTAssertEqual(try BookImporter.sha256Hex(of: decrypted), originalHash)
        XCTAssertNotNil(env.coverURL(for: privateBook))

        let movedOut = await env.moveBookOutOfPrivate(bookId: privateBook.id)
        XCTAssertTrue(movedOut)
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertNil(try env.database.book(id: privateBook.id))
        env.lockPrivateVault()

        XCTAssertEqual(env.renderRules(for: scope), [rule, second])
        let restoredBook = try XCTUnwrap(env.books.first)
        let restoredIndex = try XCTUnwrap(env.database.txtIndex(bookId: restoredBook.id))
        XCTAssertEqual(restoredIndex.cuts.map(\.utf16), index.cuts.map(\.utf16))
        XCTAssertNotNil(try TXTSource(url: env.readerFileURL(for: restoredBook), index: restoredIndex).index)
        let normalShelfHits = try await env.scanBooks("翡翠钟楼")
        XCTAssertFalse(normalShelfHits.isEmpty)
        XCTAssertEqual(restoredBook.id, privateBook.id)
        XCTAssertEqual(restoredBook.title, "搬家之书")
        XCTAssertEqual(restoredBook.fileName, "\(originalHash).txt")
        XCTAssertEqual(try BookImporter.sha256Hex(of: paths.fileURL(named: restoredBook.fileName)), originalHash)
        XCTAssertEqual(try env.database.loadProgress(bookId: restoredBook.id)?.locator, locator)
        XCTAssertEqual(try env.database.bookmarks(bookId: restoredBook.id).first?.title, "移动书签")
        XCTAssertEqual(try env.database.highlights(bookId: restoredBook.id).first?.note, "搬家用笔记")
        let restoredHits = try await env.scanBooks("翡翠钟楼")
        XCTAssertFalse(restoredHits.isEmpty)
    }

    // MARK: - Isolation

    @MainActor
    func testNormalModeIsolationForShelfSearchExportAndDefaultBackup() async throws {
        let paths = try makePaths()
        let key = makeKey(0x55)
        let (env, store) = try makeEnvironment(paths: paths, key: key)
        let normalText = "普通之书\n作者：公开\n\n第一章 公开\n普通书正文词语：金色麦田。"
        let privateText = "机密之书\n作者：隐藏\n\n第一章 机密\n私密书正文词语：紫色密道。"
        let normalURL = try makeTemporaryFile(name: "普通之书.txt", data: Data(normalText.utf8))
        let privateURL = try makeTemporaryFile(name: "机密之书.txt", data: Data(privateText.utf8))

        env.importFiles([normalURL])
        await waitForImport(env)
        let normalBook = try XCTUnwrap(env.books.first)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 2, progression: 0.3))
        env.addBookmark(bookId: normalBook.id, locator: locator, title: "普通书签", excerpt: "金色麦田")

        try env.enterPrivateVault()
        env.importFiles([privateURL])
        await waitForImport(env)
        let privateBook = try XCTUnwrap(env.books.first)
        XCTAssertEqual(privateBook.title, "机密之书")
        env.saveProgress(bookId: privateBook.id, locator: locator, progression: 0.8)
        env.addBookmark(bookId: privateBook.id, locator: locator, title: "私密书签", excerpt: "紫色密道")
        env.addHighlight(
            bookId: privateBook.id,
            locator: locator,
            quote: "紫色密道",
            color: .blue,
            note: "私密笔记内容",
            txtRangeStart: 1,
            txtRangeEnd: 5,
            pdfRects: nil
        )
        env.markOpened(privateBook)
        env.lockPrivateVault()

        XCTAssertFalse(env.isPrivateMode)
        XCTAssertEqual(env.books.map(\.title), ["普通之书"])
        XCTAssertEqual(env.books.first?.progression ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(
            LibraryQuery.apply(books: env.books, sort: .title, filter: .all).map(\.title),
            ["普通之书"]
        )
        XCTAssertTrue(SearchEngine.metadata(try env.database.fetchBooks(), query: "机密").isEmpty)
        let found = try await env.scanBooks("紫色密道")
        XCTAssertTrue(found.isEmpty)
        let foundAgain = try await env.scanBooks("机密之书")
        XCTAssertTrue(foundAgain.isEmpty)

        env.updateSearch(query: "紫色密道")
        try await Task.sleep(nanoseconds: 550_000_000)
        XCTAssertTrue(env.searchHits.isEmpty)
        env.updateSearch(query: "机密之书")
        try await Task.sleep(nanoseconds: 550_000_000)
        XCTAssertTrue(env.searchHits.isEmpty)
        env.updateSearch(query: "")

        let notesURL = try XCTUnwrap(try NotesExportService.exportLibrary(database: env.database))
        defer { try? FileManager.default.removeItem(at: notesURL) }
        let markdown = try String(contentsOf: notesURL, encoding: .utf8)
        XCTAssertTrue(markdown.contains("普通之书"))
        XCTAssertTrue(markdown.contains("普通书签"))
        XCTAssertFalse(markdown.contains("机密之书"))
        XCTAssertFalse(markdown.contains("紫色密道"))
        XCTAssertFalse(markdown.contains("私密笔记内容"))
        XCTAssertFalse(markdown.contains("私密书签"))

        try Data("orphan".utf8).write(to: paths.filesDir.appendingPathComponent("unreferenced.txt"))
        try Data("orphan".utf8).write(to: paths.coversDir.appendingPathComponent("unreferenced.jpg"))
        let backupURL = try await BackupService.export(database: env.database, paths: paths)
        defer { try? FileManager.default.removeItem(at: backupURL) }
        let entries = try await archivePaths(backupURL)
        XCTAssertFalse(entries.contains(where: { $0.contains("unreferenced") }))
        XCTAssertFalse(entries.contains(PrivateVaultBackup.encryptedPayloadName))
        XCTAssertFalse(entries.contains(where: { $0.contains("PrivateVault") || $0.contains("private") }))
        let manifest = try await BackupService.inspectManifest(from: backupURL)
        XCTAssertNotEqual(manifest.includesPrivateVault, true)
        XCTAssertNil(manifest.privateVaultFileName)
        XCTAssertNil(manifest.privateVaultBookCount)
        XCTAssertEqual(manifest.bookCount, 1)

        let freshPaths = try makePaths()
        let freshStore = try PrivateVaultStore(paths: freshPaths, key: makeKey(0x66))
        _ = try await BackupService.restore(from: backupURL, paths: freshPaths, privateVault: freshStore)
        let freshEnv = AppEnvironment(paths: freshPaths, privateVaultStore: freshStore)
        XCTAssertEqual(freshEnv.books.map(\.title), ["普通之书"])
        let normalShelfHits = try await freshEnv.scanBooks("紫色密道")
        XCTAssertTrue(normalShelfHits.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: freshPaths.privateVaultDir.path))
        XCTAssertEqual(try freshStore.privateBookCount(), 0)

        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.privateDatabaseURL.path))
        XCTAssertEqual(try store.privateBookCount(), 1)
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.map(\.title), ["机密之书"])
        let restoredHits = try await env.scanBooks("紫色密道")
        XCTAssertFalse(restoredHits.isEmpty)
        env.lockPrivateVault()
    }

    // MARK: - Encrypted private backup

    @MainActor
    func testPrivateOnlyBackupReplacesOnlyVaultAndRejectsInvalidInput() async throws {
        let sourcePaths = try makePaths()
        let (source, sourceStore) = try makeEnvironment(paths: sourcePaths, key: makeKey(0x31))
        let privateData = Data("第一章 晚风\n灯塔后的月光只在夜晚出现。".utf8)
        let input = try makeTemporaryFile(name: "灯塔故事.txt", data: privateData)
        try source.enterPrivateVault()
        source.importFiles([input])
        await waitForImport(source)
        let original = try XCTUnwrap(source.books.first)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 8, progression: 0.4))
        source.saveProgress(bookId: original.id, locator: locator, progression: 0.4)
        source.addBookmark(bookId: original.id, locator: locator, title: "灯塔", excerpt: "月光")
        source.lockPrivateVault()

        do {
            _ = try await BackupService.exportPrivateOnly(privateVault: sourceStore, privatePassphrase: "1234")
            XCTFail("导出服务也必须执行口令检查")
        } catch LibraryError.invalidBackup(_) {}
        let passphrase = "独立口令-只恢复所选书库"
        let url = try await BackupService.exportPrivateOnly(privateVault: sourceStore, privatePassphrase: passphrase)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.pathExtension, "lrvault")
        var bytes = try Data(contentsOf: url)
        XCTAssertTrue(bytes.starts(with: PrivateVaultBackup.encryptionMagic))
        XCTAssertFalse(contains(bytes, privateData))
        XCTAssertFalse(contains(bytes, Data(original.title.utf8)))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: sourcePaths.stagingDir.path)
            .contains { $0.hasPrefix("private-session-") })

        let paths = try makePaths()
        let (target, store) = try makeEnvironment(paths: paths, key: makeKey(0x32))
        let normalURL = try makeTemporaryFile(name: "目标书架.txt", data: Data("普通书架保持不变。".utf8))
        target.importFiles([normalURL])
        await waitForImport(target)
        let normal = try XCTUnwrap(target.books.first)
        let normalFile = paths.fileURL(named: normal.fileName)
        let pointer = try Data(contentsOf: paths.pointerURL)
        let oldInput = try makeTemporaryFile(name: "替换前.txt", data: Data("原有私密内容。".utf8))
        try target.enterPrivateVault()
        target.importFiles([oldInput])
        await waitForImport(target)
        let oldBook = try XCTUnwrap(target.books.first)
        target.lockPrivateVault()
        let oldDatabase = try Data(contentsOf: paths.privateDatabaseURL)

        // Build a legacy fixture from our own test vault using the original header format.
        let start = PrivateVaultBackup.encryptionMagic.count
        let salt = bytes.subdata(in: start..<(start + 16))
        let header = start + 20
        XCTAssertEqual(Array(bytes[(header - 4)..<header]), [0, 9, 39, 192])
        let key = try VaultCrypto.pbkdf2SHA256(password: passphrase, salt: salt, iterations: 600_000)
        let plain = try VaultCrypto.open(Data(bytes.dropFirst(header)), using: SymmetricKey(data: key))
        let legacyKey = try VaultCrypto.pbkdf2SHA256(password: "1234", salt: salt, iterations: 60_000)
        var legacy = PrivateVaultBackup.encryptionMagic + salt + Data([0, 0, 234, 96])
        legacy.append(try VaultCrypto.seal(plain, using: SymmetricKey(data: legacyKey)))
        let legacyDir = paths.stagingDir.appendingPathComponent(UUID().uuidString)
        let restored = try await PrivateVaultBackup.decryptPayload(legacy, passphrase: "1234", into: legacyDir)
        XCTAssertEqual(restored.manifest.bookCount, 1)
        try FileManager.default.removeItem(at: legacyDir)

        bytes[bytes.count - 1] ^= 0x01
        let damaged = try makeTemporaryFile(name: "损坏.lrvault", data: bytes)
        for (candidate, password) in [(url, "不是正确口令"), (damaged, passphrase)] {
            do {
                try await BackupService.restorePrivateOnly(from: candidate, privateVault: store, privatePassphrase: password)
                XCTFail("校验失败时不能替换私密库")
            } catch LibraryError.invalidBackup(_) {
                XCTAssertEqual(try Data(contentsOf: paths.privateDatabaseURL), oldDatabase)
                XCTAssertTrue(FileManager.default.fileExists(atPath: store.filesDir.appendingPathComponent(oldBook.fileName).path))
            }
        }

        try await BackupService.restorePrivateOnly(from: url, privateVault: store, privatePassphrase: passphrase)
        XCTAssertEqual(try Data(contentsOf: paths.pointerURL), pointer)
        XCTAssertEqual(try target.database.fetchBooks().map(\.id), [normal.id])
        XCTAssertEqual(try Data(contentsOf: normalFile), try Data(contentsOf: normalURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.filesDir.appendingPathComponent(oldBook.fileName).path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: paths.stagingDir.path)
            .contains { $0.hasPrefix("private-session-") })
        try target.enterPrivateVault()
        XCTAssertEqual(target.books.map(\.id), [original.id])
        XCTAssertEqual(try target.database.loadProgress(bookId: original.id)?.progression, 0.4)
        XCTAssertEqual(target.bookmarks(for: original.id).map(\.title), ["灯塔"])
        XCTAssertEqual(try Data(contentsOf: target.readerFileURL(for: original)), privateData)
        let found = try await target.scanBooks("灯塔后")
        XCTAssertFalse(found.isEmpty)
        target.lockPrivateVault()
        XCTAssertEqual(target.books.map(\.id), [normal.id])
    }

    @MainActor
    func testEncryptedPrivateBackupRoundTripAndWrongPassphrase() async throws {
        let sourcePaths = try makePaths()
        let sourceKey = makeKey(0x71)
        let (sourceEnv, sourceStore) = try makeEnvironment(paths: sourcePaths, key: sourceKey)
        let normalText = "来源普通书\n作者：公开\n\n第一章 公开\n普通正文：金色麦田。"
        let privateText = "来源私密书\n作者：隐藏\n\n第一章 机密\n私密正文：紫色密道。"
        let normalURL = try makeTemporaryFile(name: "来源普通书.txt", data: Data(normalText.utf8))
        let privateURL = try makeTemporaryFile(name: "来源私密书.txt", data: Data(privateText.utf8))
        sourceEnv.importFiles([normalURL])
        await waitForImport(sourceEnv)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 4, progression: 0.75))
        try sourceEnv.enterPrivateVault()
        sourceEnv.importFiles([privateURL])
        await waitForImport(sourceEnv)
        let privateBook = try XCTUnwrap(sourceEnv.books.first)
        sourceEnv.saveProgress(bookId: privateBook.id, locator: locator, progression: 0.75)
        sourceEnv.addBookmark(bookId: privateBook.id, locator: locator, title: "私密书签", excerpt: "紫色密道")
        sourceEnv.addHighlight(
            bookId: privateBook.id,
            locator: locator,
            quote: "紫色密道",
            color: .blue,
            note: "私密笔记",
            txtRangeStart: 1,
            txtRangeEnd: 5,
            pdfRects: nil
        )
        sourceEnv.lockPrivateVault()

        let passphrase = "独立备份口令2026"
        let backupURL = try await BackupService.export(
            database: sourceEnv.database,
            paths: sourcePaths,
            includePrivateVault: true,
            privateVault: sourceStore,
            privatePassphrase: passphrase,
            privateBackupIterations: 600_000
        )
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let manifest = try await BackupService.inspectManifest(from: backupURL)
        XCTAssertEqual(manifest.includesPrivateVault, true)
        XCTAssertEqual(manifest.privateVaultFileName, PrivateVaultBackup.encryptedPayloadName)
        XCTAssertEqual(manifest.privateVaultBookCount, 1)
        XCTAssertEqual(manifest.bookCount, 1)
        let entries = try await archivePaths(backupURL)
        XCTAssertTrue(entries.contains(PrivateVaultBackup.encryptedPayloadName))

        let fm = FileManager.default
        let wrongPaths = try makePaths()
        let wrongStore = try PrivateVaultStore(paths: wrongPaths, key: makeKey(0x72))
        do {
            _ = try await BackupService.restore(
                from: backupURL,
                paths: wrongPaths,
                privateVault: wrongStore,
                privatePassphrase: "错误口令"
            )
            XCTFail("错误口令不应恢复成功")
        } catch let error as LibraryError {
            guard case let .invalidBackup(reason) = error else {
                return XCTFail("错误类型不符：\(error)")
            }
            XCTAssertTrue(reason.contains("口令") || reason.contains("损坏"))
        }
        XCTAssertEqual(wrongPaths.activeDatabaseName(), "library.sqlite")
        let wrongDB = try AppDatabase(url: wrongPaths.databaseURL(named: "library.sqlite"))
        XCTAssertEqual(try wrongDB.bookCount(), 0)
        XCTAssertFalse(fm.fileExists(atPath: wrongPaths.privateVaultDir.path))

        let freshPaths = try makePaths()
        let newKey = makeKey(0x73)
        let newStore = try PrivateVaultStore(paths: freshPaths, key: newKey)
        let newName = try await BackupService.restore(
            from: backupURL,
            paths: freshPaths,
            privateVault: newStore,
            privatePassphrase: passphrase
        )
        XCTAssertEqual(freshPaths.activeDatabaseName(), newName)
        let restoredEnv = AppEnvironment(paths: freshPaths, privateVaultStore: newStore)
        XCTAssertEqual(restoredEnv.books.map(\.title), ["来源普通书"])
        let freshEncryptedDB = try Data(contentsOf: freshPaths.privateDatabaseURL)
        XCTAssertFalse(freshEncryptedDB.starts(with: Data("SQLite format 3".utf8)))
        XCTAssertFalse(contains(freshEncryptedDB, Data("来源私密书".utf8)))
        try restoredEnv.enterPrivateVault()
        let restoredPrivate = try XCTUnwrap(restoredEnv.books.first)
        XCTAssertEqual(restoredPrivate.title, "来源私密书")
        XCTAssertEqual(restoredPrivate.id, privateBook.id)
        XCTAssertEqual(try restoredEnv.database.loadProgress(bookId: restoredPrivate.id)?.progression ?? -1, 0.75, accuracy: 0.001)
        XCTAssertEqual(try restoredEnv.database.bookmarks(bookId: restoredPrivate.id).first?.title, "私密书签")
        XCTAssertEqual(try restoredEnv.database.highlights(bookId: restoredPrivate.id).first?.note, "私密笔记")
        let found = try await restoredEnv.scanBooks("紫色密道")
        XCTAssertFalse(found.isEmpty)
        let decryptedURL = try restoredEnv.readerFileURL(for: restoredPrivate)
        XCTAssertEqual(try BookImporter.sha256Hex(of: decryptedURL), privateBook.fileHash)
        restoredEnv.lockPrivateVault()
    }

    @MainActor
    func testEncryptedPrivateBackupIntegrityAndRollback() async throws {
        // Build a valid encrypted backup from a source library.
        let sourcePaths = try makePaths()
        let (sourceEnv, sourceStore) = try makeEnvironment(paths: sourcePaths, key: makeKey(0x81))
        let normalURL = try makeTemporaryFile(
            name: "备份普通书.txt",
            data: Data("备份普通书\n作者：甲\n\n第一章\n普通备份正文。".utf8)
        )
        let privateURL = try makeTemporaryFile(
            name: "备份私密书.txt",
            data: Data("备份私密书\n作者：乙\n\n第一章\n私密备份正文：金色隧道。".utf8)
        )
        sourceEnv.importFiles([normalURL])
        await waitForImport(sourceEnv)
        try sourceEnv.enterPrivateVault()
        sourceEnv.importFiles([privateURL])
        await waitForImport(sourceEnv)
        sourceEnv.lockPrivateVault()
        let passphrase = "回滚备份口令2026"
        let backupURL = try await BackupService.export(
            database: sourceEnv.database,
            paths: sourcePaths,
            includePrivateVault: true,
            privateVault: sourceStore,
            privatePassphrase: passphrase,
            privateBackupIterations: 600_000
        )
        defer { try? FileManager.default.removeItem(at: backupURL) }

        // Destination library with its own normal and private books.
        let destinationPaths = try makePaths()
        let destinationKey = makeKey(0x82)
        let (destinationEnv, destinationStore) = try makeEnvironment(paths: destinationPaths, key: destinationKey)
        let originalNormalURL = try makeTemporaryFile(
            name: "原有普通书.txt",
            data: Data("原有普通书\n作者：丙\n\n第一章\n原有普通正文：银色山谷。".utf8)
        )
        let originalPrivateURL = try makeTemporaryFile(
            name: "原有私密书.txt",
            data: Data("原有私密书\n作者：丁\n\n第一章\n原有私密正文：翡翠湖面。".utf8)
        )
        destinationEnv.importFiles([originalNormalURL])
        await waitForImport(destinationEnv)
        let originalNormalBook = try XCTUnwrap(destinationEnv.books.first)
        let originalNormalFileURL = destinationPaths.fileURL(named: originalNormalBook.fileName)
        let originalNormalFileData = try Data(contentsOf: originalNormalFileURL)
        try destinationEnv.enterPrivateVault()
        destinationEnv.importFiles([originalPrivateURL])
        await waitForImport(destinationEnv)
        let originalPrivateBook = try XCTUnwrap(destinationEnv.books.first)
        destinationEnv.lockPrivateVault()
        let fm = FileManager.default
        let originalVaultDatabase = try Data(contentsOf: destinationPaths.privateDatabaseURL)
        let originalPrivateFiles = try fm.contentsOfDirectory(atPath: destinationPaths.privateFilesDir.path).sorted()
        XCTAssertTrue(try destinationStore.privateBookCount() == 1)

        // Tampered encrypted payload (outer CRC rebuilt, AES-GCM tag broken) must fail before swapping.
        let tamperedBackupURL = try await rebuildArchive(backupURL) { entriesDir in
            let payloadURL = entriesDir.appendingPathComponent(PrivateVaultBackup.encryptedPayloadName)
            var data = try Data(contentsOf: payloadURL)
            data[data.count - 1] ^= 0x01
            try data.write(to: payloadURL, options: .atomic)
        }
        do {
            _ = try await BackupService.restore(
                from: tamperedBackupURL,
                paths: destinationPaths,
                privateVault: destinationStore,
                privatePassphrase: passphrase
            )
            XCTFail("篡改的私密库密文不应恢复成功")
        } catch let error as LibraryError {
            guard case let .invalidBackup(reason) = error else {
                return XCTFail("错误类型不符：\(error)")
            }
            XCTAssertTrue(reason.contains("损坏") || reason.contains("口令"))
        }
        XCTAssertEqual(destinationEnv.books.map(\.title), ["原有普通书"])
        XCTAssertEqual(try destinationStore.privateBookCount(), 1)
        XCTAssertEqual(try Data(contentsOf: originalNormalFileURL), originalNormalFileData)

        // Force a failure during swap; rollback must preserve both normal and private libraries.
        try fm.removeItem(at: destinationPaths.pointerURL)
        try fm.createDirectory(at: destinationPaths.pointerURL, withIntermediateDirectories: true)
        do {
            _ = try await BackupService.restore(
                from: backupURL,
                paths: destinationPaths,
                privateVault: destinationStore,
                privatePassphrase: passphrase
            )
            XCTFail("活动数据库指针不可写时恢复应失败")
        } catch let error as LibraryError {
            guard case .invalidBackup = error else {
                return XCTFail("错误类型不符：\(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: originalNormalFileURL), originalNormalFileData)
        XCTAssertEqual(try Data(contentsOf: destinationPaths.privateDatabaseURL), originalVaultDatabase)
        XCTAssertEqual(
            try fm.contentsOfDirectory(atPath: destinationPaths.privateFilesDir.path).sorted(),
            originalPrivateFiles
        )
        let destinationDatabase = try AppDatabase(
            url: destinationPaths.databaseURL(named: destinationPaths.activeDatabaseName())
        )
        XCTAssertEqual(try destinationDatabase.fetchBooks().map(\.title), ["原有普通书"])
        let reopenedEnv = AppEnvironment(paths: destinationPaths, privateVaultStore: destinationStore)
        XCTAssertEqual(reopenedEnv.books.map(\.title), ["原有普通书"])
        try reopenedEnv.enterPrivateVault()
        XCTAssertEqual(reopenedEnv.books.map(\.title), ["原有私密书"])
        XCTAssertEqual(reopenedEnv.books.first?.id, originalPrivateBook.id)
        let found = try await reopenedEnv.scanBooks("翡翠湖面")
        XCTAssertFalse(found.isEmpty)
        reopenedEnv.lockPrivateVault()
    }
}
