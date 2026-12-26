import CryptoKit
import Foundation
import XCTest
@testable import LocalReader

final class TXTRevisionTests: XCTestCase {
    private struct Fixture {
        let env: AppEnvironment
        let store: PrivateVaultStore
        let book: Book
        let original: Data
        let incoming: Data
        let url: URL
        let start: Int

        var journal: URL { store.paths.privateVaultDir.appendingPathComponent("pending-revision.bin") }

        func encryptedFiles() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: store.filesDir.path))
        }
    }

    @MainActor
    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Revision-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        let text = "第一章 春雨\n" + String(repeating: "山路弯弯，🌱破土。\n", count: 32)
        let original = Data(text.utf8)
        let incoming = Data((text + "第二章 夏日\n河水涨了，桥边开出了白花。").utf8)
        let url = root.appendingPathComponent("山路.txt")
        try original.write(to: url)
        let book = try await BookImporter(paths: paths, database: env.database).importFile(at: url)
        env.reloadBooks()
        let moved = await env.moveBookToPrivate(bookId: book.id)
        XCTAssertTrue(moved)
        try incoming.write(to: url, options: .atomic)
        try env.enterPrivateVault()
        let privateBook = try XCTUnwrap(env.books.first)
        XCTAssertEqual(privateBook.id, book.id)
        return Fixture(env: env, store: store, book: privateBook, original: original,
                       incoming: incoming, url: url, start: text.utf16.count)
    }

    @MainActor
    func testReviewedBytesSurviveProviderChangesAndVaultRoundTrip() async throws {
        let f = try await fixture()
        let env = f.env
        let oldCache = try env.readerFileURL(for: f.book)
        let previous = try Data(contentsOf: f.store.encryptedDatabaseURL)
        let choice = try await env.reviewTXT(f.book, incomingURL: f.url)
        let preview = try XCTUnwrap(choice.preview)
        XCTAssertEqual(preview.appendedLocator.currentAbsoluteUTF16, f.start)
        XCTAssertEqual(preview.comparison.originalUTF16, f.start)
        XCTAssertNil(preview.currentAbsoluteUTF16)
        XCTAssertEqual(try Data(contentsOf: f.store.encryptedDatabaseURL), previous)
        XCTAssertEqual(try f.encryptedFiles(), [f.book.fileName])
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.journal.path))
        try Data("文件提供方已把文件换成别的内容。".utf8).write(to: f.url, options: .atomic)

        let updated = try await env.commitTXT(choice)
        XCTAssertEqual(updated.id, f.book.id)
        XCTAssertEqual(updated.coverPath, f.book.coverPath)
        XCTAssertEqual(updated.coverRecipe, f.book.coverRecipe)
        XCTAssertEqual(updated.fileHash, preview.comparison.incomingHash)
        XCTAssertEqual(updated.txtAppendStartUTF16, f.start)
        XCTAssertNotEqual(updated.fileName, f.book.fileName)
        XCTAssertNil(try env.database.loadProgress(bookId: updated.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldCache.path))
        XCTAssertEqual(try f.encryptedFiles(), [updated.fileName])
        XCTAssertEqual(try Data(contentsOf: env.readerFileURL(for: updated)), f.incoming)
        XCTAssertFalse(env.isLibraryBusy)
        env.lockPrivateVault()
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: env.paths.filesDir.path).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.journal.path))
        try env.enterPrivateVault()
        let reopened = try XCTUnwrap(env.books.first)
        XCTAssertEqual(reopened.txtAppendStartUTF16, f.start)
        XCTAssertEqual(try Data(contentsOf: env.readerFileURL(for: reopened)), f.incoming)

        let moved = await env.moveBookOutOfPrivate(bookId: reopened.id)
        XCTAssertTrue(moved)
        env.lockPrivateVault()
        let normal = try XCTUnwrap(env.books.first)
        XCTAssertEqual(normal.txtAppendStartUTF16, f.start)
        XCTAssertEqual(try Data(contentsOf: env.readerFileURL(for: normal)), f.incoming)
        let movedBack = await env.moveBookToPrivate(bookId: normal.id)
        XCTAssertTrue(movedBack)
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.first?.txtAppendStartUTF16, f.start)
        let lastPage = TXTLocator(chapterIndex: preview.appendedLocator.chapterIndex, utf16Offset: 0,
                                  progression: 1, absoluteUTF16: f.start)
        env.saveProgress(bookId: normal.id, locator: .txt(lastPage), progression: 1)
        XCTAssertNil(env.books.first?.txtAppendStartUTF16)
        env.lockPrivateVault()
        try env.enterPrivateVault()
        let finished = try XCTUnwrap(env.books.first)
        XCTAssertNil(finished.txtAppendStartUTF16)
        XCTAssertTrue(finished.isFinished)
        env.lockPrivateVault()
    }

    @MainActor
    func testCancelledAndExpiredReviewsCannotChangeEitherLibrary() async throws {
        let f = try await fixture()
        let choice = try await f.env.reviewTXT(f.book, incomingURL: f.url)
        XCTAssertNotNil(choice.preview)
        // This task inherits the main actor and cannot enter commitTXT before cancellation.
        let task = Task { @MainActor in try await f.env.commitTXT(choice) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled confirmation was accepted")
        } catch is CancellationError {}
        XCTAssertEqual(try f.encryptedFiles(), [f.book.fileName])
        XCTAssertFalse(f.env.isLibraryBusy)
        f.env.lockPrivateVault()
        do {
            try await f.env.commitTXT(choice)
            XCTFail("Vault preview accepted by normal library")
        } catch TXTRevisionError.expired {}
        XCTAssertTrue(f.env.books.isEmpty)
        try f.env.enterPrivateVault()
        XCTAssertNotEqual(choice.sessionID, f.env.vaultSessionID)
        do {
            try await f.env.commitTXT(choice)
            XCTFail("Previous unlock's preview was accepted")
        } catch TXTRevisionError.expired {}
        XCTAssertEqual(try Data(contentsOf: f.env.readerFileURL(for: f.book)), f.original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.journal.path))
        f.env.lockPrivateVault()
    }

    @MainActor
    func testOnlyLatestReviewSurvivesAndNormalPreviewExpiresAfterSwitchingLibraries() async throws {
        let f = try await fixture()
        let moved = await f.env.moveBookOutOfPrivate(bookId: f.book.id)
        XCTAssertTrue(moved)
        f.env.lockPrivateVault()
        let book = try XCTUnwrap(f.env.books.first)
        let first = try await f.env.reviewTXT(book, incomingURL: f.url)
        let latest = try await f.env.reviewTXT(book, incomingURL: f.url)
        XCTAssertNotNil(first.preview)
        XCTAssertNotNil(latest.preview)
        do {
            try await f.env.commitTXT(first)
            XCTFail("Superseded preview was accepted")
        } catch TXTRevisionError.expired {}
        try f.env.enterPrivateVault()
        f.env.lockPrivateVault()
        XCTAssertTrue(f.env.database === latest.owner)
        do {
            try await f.env.commitTXT(latest)
            XCTFail("Switching away and back reactivated a normal-library preview")
        } catch TXTRevisionError.expired {}
        XCTAssertEqual(try Data(contentsOf: f.env.readerFileURL(for: book)), f.original)
        let current = try await f.env.reviewTXT(book, incomingURL: f.url)
        let updated = try await f.env.commitTXT(current)
        XCTAssertEqual(updated.id, book.id)
        XCTAssertEqual(try Data(contentsOf: f.env.readerFileURL(for: updated)), f.incoming)
        do {
            try await f.env.commitTXT(current)
            XCTFail("Replayed preview was accepted")
        } catch TXTRevisionError.expired {}
    }

    @MainActor
    func testChangedPrefixIsAdvisoryOnly() async throws {
        let f = try await fixture()
        try (Data("不同的首段。\n".utf8) + f.incoming).write(to: f.url)
        let choice = try await f.env.reviewTXT(f.book, incomingURL: f.url)
        XCTAssertEqual(choice.comparison.outcome, .changedPrefix(firstDifferenceUTF16: 0))
        XCTAssertNil(choice.preview)
        XCTAssertTrue(choice.allowCopy)
        do {
            try await f.env.commitTXT(choice)
            XCTFail("Non-append preview changed the book")
        } catch TXTRevisionError.expired {}
        XCTAssertEqual(try f.encryptedFiles(), [f.book.fileName])
        XCTAssertEqual(try Data(contentsOf: f.env.readerFileURL(for: f.book)), f.original)
        f.env.lockPrivateVault()
    }

    @MainActor
    private func interrupted(published: Bool) async throws {
        let f = try await fixture()
        f.env.lockPrivateVault()
        let old = try f.store.openSession()
        let update = try PrivateTXTAppend.prepare(in: old, book: f.book, original: f.original, incoming: f.incoming)
        let sealed = try Data(contentsOf: f.journal)
        XCTAssertNil(sealed.range(of: Data(f.book.fileName.utf8)))
        XCTAssertNil(sealed.range(of: Data(update.updated.fileHash.utf8)))
        let opened = try VaultCrypto.open(sealed, using: f.store.key)
        XCTAssertNotNil(opened.range(of: Data(update.updated.fileName.utf8)))
        XCTAssertEqual(try f.encryptedFiles(), [f.book.fileName, update.updated.fileName])
        XCTAssertEqual(try old.database.book(id: f.book.id)?.fileHash, f.book.fileHash)
        if published { try update.publish() }
        // Simulate losing both in-memory sessions before cleanup or discard.
        old.closeAndCleanup()
        update.candidate.closeAndCleanup()

        let store = try PrivateVaultStore(paths: f.store.paths, key: f.store.key)
        let reopened = try store.openSession()
        defer { reopened.closeAndCleanup() }
        let expected = published ? update.updated : f.book
        XCTAssertEqual(try reopened.database.book(id: f.book.id)?.fileHash, expected.fileHash)
        try PrivateTXTAppend.recover(in: reopened)
        try PrivateTXTAppend.recover(in: reopened)
        XCTAssertEqual(try f.encryptedFiles(), [expected.fileName])
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.journal.path))
        XCTAssertEqual(try Data(contentsOf: reopened.decryptedBookURL(for: expected)), published ? f.incoming : f.original)
    }

    @MainActor
    func testInterruptedPreparationKeepsOriginalSnapshot() async throws {
        try await interrupted(published: false)
    }

    @MainActor
    func testInterruptedPublicationKeepsUpdatedSnapshot() async throws {
        try await interrupted(published: true)
    }

    @MainActor
    func testRecoveryPreservesUnidentifiedRetiredFileAndJournal() async throws {
        let f = try await fixture()
        f.env.lockPrivateVault()
        let old = try f.store.openSession()
        let update = try PrivateTXTAppend.prepare(in: old, book: f.book, original: f.original, incoming: f.incoming)
        try update.publish()
        old.closeAndCleanup()
        update.candidate.closeAndCleanup()
        let originalURL = f.store.filesDir.appendingPathComponent(f.book.fileName)
        let unexpected = try VaultCrypto.seal(Data("unrelated".utf8), using: f.store.key)
        try unexpected.write(to: originalURL, options: .atomic)
        let reopened = try f.store.openSession()
        defer { reopened.closeAndCleanup() }
        XCTAssertThrowsError(try PrivateTXTAppend.recover(in: reopened))
        XCTAssertEqual(try Data(contentsOf: originalURL), unexpected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.journal.path))
        XCTAssertEqual(try Data(contentsOf: reopened.decryptedBookURL(for: update.updated)), f.incoming)
    }
}
