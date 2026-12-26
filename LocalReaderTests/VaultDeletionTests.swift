import CryptoKit
import XCTest
@testable import LocalReader

@MainActor
final class VaultDeletionTests: XCTestCase {
    private let fm = FileManager.default

    private func library() async throws -> AppEnvironment {
        let root = fm.temporaryDirectory.appendingPathComponent("DeleteTest-" + UUID().uuidString)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let importer = BookImporter(paths: paths, database: env.database)
        for i in 1...3 {
            let file = root.appendingPathComponent("测试\(i).txt")
            try Data("第一章 测试\(i)\n仅在隔离测试目录创建示例文本。".utf8).write(to: file)
            _ = try await importer.importFile(at: file)
        }
        env.reloadBooks()
        let ids = env.books.map(\.id)
        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: Array(ids.prefix(2)))
        XCTAssertTrue(moved)
        XCTAssertEqual(env.books.count, 2)
        return env
    }

    private func blockSave(_ paths: LibraryPaths) throws -> URL {
        let saved = paths.root.appendingPathComponent("preserved.enc")
        try fm.moveItem(at: paths.privateDatabaseURL, to: saved)
        try fm.createDirectory(at: paths.privateDatabaseURL, withIntermediateDirectories: false)
        try Data([0]).write(to: paths.privateDatabaseURL.appendingPathComponent("block"))
        return saved
    }

    private func unblock(_ paths: LibraryPaths, _ saved: URL) throws {
        try fm.removeItem(at: paths.privateDatabaseURL)
        try fm.moveItem(at: saved, to: paths.privateDatabaseURL)
    }

    private func ciphertext(_ book: Book, _ paths: LibraryPaths) throws -> [Data] {
        let cover = try XCTUnwrap(book.coverPath)
        return try [Data(contentsOf: paths.privateFilesDir.appendingPathComponent(book.fileName)),
                    Data(contentsOf: paths.privateCoversDir.appendingPathComponent(cover))]
    }

    func testSingleDeleteFailureRetainsOriginalAndRetryPublishes() async throws {
        let env = try await library()
        let book = try XCTUnwrap(env.books.first)
        let bytes = try ciphertext(book, env.paths)
        let saved = try blockSave(env.paths)
        env.deleteBook(book)
        XCTAssertNotNil(env.alertMessage)
        XCTAssertEqual(try env.database.bookCount(), 2)
        XCTAssertEqual(try ciphertext(book, env.paths), bytes)
        try unblock(env.paths, saved)
        env.deleteBook(book)
        XCTAssertNil(try env.database.book(id: book.id))
        XCTAssertFalse(fm.fileExists(atPath: env.paths.privateFilesDir.appendingPathComponent(book.fileName).path))
        XCTAssertFalse(fm.fileExists(atPath: env.paths.privateCoversDir.appendingPathComponent(try XCTUnwrap(book.coverPath)).path))
        env.lockPrivateVault()
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.count, 1)
        let remaining = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try BookImporter.sha256Hex(of: env.readerFileURL(for: remaining)), remaining.fileHash)
        env.lockPrivateVault()
    }

    func testBatchDeleteFailureRetainsAllAndDoesNotReportSuccess() async throws {
        let env = try await library()
        let books = env.books
        let bytes = try books.map { try ciphertext($0, env.paths) }
        let saved = try blockSave(env.paths)
        let first = await env.batchDeleteBooks(ids: books.map(\.id))
        XCTAssertFalse(first)
        XCTAssertEqual(try env.database.bookCount(), 2)
        XCTAssertEqual(try books.map { try ciphertext($0, env.paths) }, bytes)
        try unblock(env.paths, saved)
        let second = await env.batchDeleteBooks(ids: books.map(\.id))
        XCTAssertTrue(second)
        env.lockPrivateVault()
        XCTAssertEqual(env.books.count, 1)
        try env.enterPrivateVault()
        XCTAssertTrue(env.books.isEmpty)
        env.lockPrivateVault()
    }

    func testStaleDetailCannotDeleteBookAfterChangingLibrary() async throws {
        let env = try await library()
        let privateBook = try XCTUnwrap(env.books.first)
        let movedOut = await env.moveBookOutOfPrivate(bookId: privateBook.id)
        XCTAssertTrue(movedOut)
        env.lockPrivateVault()
        let normal = try XCTUnwrap(env.database.book(id: privateBook.id))
        XCTAssertNotEqual(normal.fileName, privateBook.fileName)
        env.deleteBook(privateBook)
        XCTAssertNotNil(try env.database.book(id: normal.id))
        XCTAssertEqual(try BookImporter.sha256Hex(of: env.readerFileURL(for: normal)), normal.fileHash)
    }

    func testLockFailureDiscardsPlaintextAndBlocksSecondWriter() async throws {
        let env = try await library()
        let book = try XCTUnwrap(env.books.first)
        let plain = try env.readerFileURL(for: book)
        let cover = try XCTUnwrap(env.coverURL(for: book))
        let saved = try blockSave(env.paths)
        env.lockPrivateVault()
        XCTAssertFalse(env.isPrivateMode)
        XCTAssertFalse(fm.fileExists(atPath: plain.path))
        XCTAssertFalse(fm.fileExists(atPath: cover.path))
        try unblock(env.paths, saved)
        let normal = try XCTUnwrap(env.books.first)
        let moved = await env.moveBookToPrivate(bookId: normal.id)
        XCTAssertFalse(moved)
        let batch = await env.batchMoveBooksToPrivate(ids: [normal.id])
        XCTAssertFalse(batch)
        XCTAssertNotNil(try env.database.book(id: normal.id))
        try env.enterPrivateVault()
        XCTAssertEqual(try BookImporter.sha256Hex(of: env.readerFileURL(for: book)), book.fileHash)
        XCTAssertNotNil(env.coverURL(for: book))
        env.lockPrivateVault()
    }

    func testPrivateCollectionMutationsPersistWithoutLocking() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("CollectionPersist-" + UUID().uuidString)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let file = root.appendingPathComponent("合集测试.txt")
        try Data("第一章 合集\n测试私密合集即时持久化。".utf8).write(to: file)
        _ = try await BookImporter(paths: paths, database: env.database).importFile(at: file)
        env.reloadBooks()
        let bookId = try XCTUnwrap(env.books.first?.id)
        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [bookId])
        XCTAssertTrue(moved)

        let created = try XCTUnwrap(env.createCollection(name: "私密合集A"))
        XCTAssertTrue(env.batchAddBooksToCollection(bookIds: [bookId], collectionId: created.id))
        env.renameCollection(id: created.id, name: "私密合集B")

        // Verify persisted on disk without locking first (simulates unexpected kill).
        do {
            let check = try store.openSession()
            defer { check.closeAndCleanup() }
            let cols = try check.database.collections()
            XCTAssertEqual(cols.map { $0.name }, ["私密合集B"])
            XCTAssertEqual(try check.database.bookIDs(inCollection: created.id), Set([bookId]))
        }

        XCTAssertTrue(env.batchRemoveBooksFromCollection(bookIds: [bookId], collectionId: created.id))
        env.deleteCollection(id: created.id)

        do {
            let check = try store.openSession()
            defer { check.closeAndCleanup() }
            XCTAssertTrue(try check.database.collections().isEmpty)
        }
        env.lockPrivateVault()
    }
}
