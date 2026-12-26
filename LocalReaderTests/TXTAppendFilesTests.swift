import CryptoKit
import Foundation
import XCTest
@testable import LocalReader

final class TXTAppendFilesTests: XCTestCase {
    private struct Fixture {
        let paths: LibraryPaths
        let databaseURL: URL
        let book: Book
        let original: Data
        let incoming: Data
        let cover: Data

        var target: URL {
            let hash = SHA256.hash(data: incoming).map { String(format: "%02x", $0) }.joined()
            return paths.fileURL(named: hash + ".txt")
        }

        var journalDirectory: URL { paths.libraryDir.appendingPathComponent("TXTRevisions") }

        func interrupt(after phase: TXTAppendFiles.Phase) throws {
            let db = try AppDatabase(url: databaseURL)
            defer { try? db.close() }
            XCTAssertThrowsError(try TXTAppendFiles.commit(
                book: book, original: original, incoming: incoming, paths: paths, database: db, stopAfter: phase
            )) { error in
                XCTAssertTrue(error is TXTAppendFiles.Interrupted, "Unexpected failure at \(phase): \(error)")
            }
        }
    }

    private func fixture() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AppendFiles-\(UUID())")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try paths.setActiveDatabaseName("test.sqlite")
        let url = paths.databaseURL(named: paths.activeDatabaseName())
        let db = try AppDatabase(url: url)
        defer { try? db.close() }
        let source = root.appendingPathComponent("山路.txt")
        let text = "第一章 山路\n" + String(repeating: "路边的野花开了。\n", count: 80)
        let original = Data(text.utf8)
        let incoming = Data((text + "第二章 河岸\n薄雾散去，露出了渡口。\n").utf8)
        try original.write(to: source)
        let book = try await BookImporter(paths: paths, database: db).importFile(at: source)
        let image = try XCTUnwrap(paths.coverURL(named: book.coverPath))
        let cover = try Data(contentsOf: image)
        XCTAssertFalse(cover.isEmpty)
        XCTAssertEqual(book.coverPath, book.fileHash + ".jpg")
        return Fixture(paths: paths, databaseURL: url, book: book, original: original,
                       incoming: incoming, cover: cover)
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testSmallAppendToNearlyFinishedBookSurvivesBackupAndRestore() async throws {
        let f = try await fixture()
        let db = try AppDatabase(url: f.databaseURL)
        defer { try? db.close() }
        let chapter = try XCTUnwrap(db.chapters(bookId: f.book.id).last)
        let end = chapter.endUTF16
        let offset = end - 1
        let anchor = ReadingLocator.txt(TXTLocator(
            chapterIndex: chapter.index, utf16Offset: offset - chapter.startUTF16,
            progression: 1, absoluteUTF16: offset
        ))
        try db.saveProgress(bookId: f.book.id, locator: anchor, progression: 1)
        try db.addBookmark(Bookmark(bookId: f.book.id, locator: anchor, title: "旧末页"))
        let folder = try db.createCollection(name: "连载")
        try db.addBooks([f.book.id], toCollection: folder.id)
        var newBytes = f.original
        newBytes.append(contentsOf: "续".utf8)
        let next = try TXTAppendFiles.commit(book: f.book, original: f.original, incoming: newBytes,
                                             paths: f.paths, database: db)
        XCTAssertEqual(next.txtAppendStartUTF16, end)
        XCTAssertFalse(next.isFinished)
        XCTAssertEqual(next.progression, Double(offset) / Double(end + 1), accuracy: 1e-12)
        var nearEnd = next
        nearEnd.progression = 0.99999
        XCTAssertTrue(LibraryQuery.apply(books: [nearEnd], sort: .recent, filter: .finished).isEmpty)
        XCTAssertEqual(LibraryQuery.apply(books: [nearEnd], sort: .recent, filter: .reading).count, 1)
        let backup = try await BackupService.export(database: db, paths: f.paths)
        defer { try? FileManager.default.removeItem(at: backup) }
        let other = LibraryPaths(root: f.paths.root.appendingPathComponent("restored"))
        try other.prepare()
        let name = try await BackupService.restore(from: backup, paths: other)
        let restored = try AppDatabase(url: other.databaseURL(named: name))
        defer { try? restored.close() }
        let saved = try XCTUnwrap(restored.book(id: next.id))
        XCTAssertEqual(saved.txtAppendStartUTF16, end)
        XCTAssertEqual(saved.coverRecipe, f.book.coverRecipe)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(other.coverURL(named: saved.coverPath))), f.cover)
        XCTAssertEqual(try Data(contentsOf: other.fileURL(named: saved.fileName)), newBytes)
        XCTAssertEqual(try restored.bookIDs(inCollection: folder.id), [saved.id])
        let mark = try XCTUnwrap(restored.bookmarks(bookId: saved.id).first)
        XCTAssertEqual(try restored.loadProgress(bookId: saved.id)?.locator, mark.locator)
        guard case .txt(let location) = mark.locator else { return XCTFail("书签格式发生变化") }
        XCTAssertEqual(location.currentAbsoluteUTF16, offset)
    }

    func testRestartAtEveryPhaseRecoversOnlyTheCommittedRevision() async throws {
        for phase in TXTAppendFiles.Phase.allCases {
            let f = try await fixture()
            try f.interrupt(after: phase)
            f.paths.cleanStaging()
            XCTAssertEqual(try names(f.journalDirectory).filter { $0.hasSuffix(".json") }.count, 1)
            let db = try AppDatabase(url: f.databaseURL)
            defer { try? db.close() }
            for _ in 0..<2 {
                XCTAssertEqual(TXTAppendFiles.recover(paths: f.paths, database: db), 0, "\(phase)")
                let book = try XCTUnwrap(db.book(id: f.book.id))
                let committed = phase == .committed
                XCTAssertEqual(book.fileName, committed ? f.target.lastPathComponent : f.book.fileName)
                XCTAssertEqual(try names(f.paths.filesDir), [book.fileName])
                XCTAssertEqual(try names(f.paths.coversDir), [try XCTUnwrap(book.coverPath)])
                XCTAssertEqual(try Data(contentsOf: f.paths.fileURL(named: book.fileName)),
                               committed ? f.incoming : f.original)
                let image = try XCTUnwrap(f.paths.coverURL(named: book.coverPath))
                XCTAssertEqual(try Data(contentsOf: image), f.cover)
                XCTAssertEqual(book.coverRecipe, f.book.coverRecipe)
                XCTAssertEqual(book.txtAppendStartUTF16 != nil, committed)
                XCTAssertTrue(try names(f.journalDirectory).isEmpty)
            }
        }
    }

    func testExistingDestinationIsNeverOverwrittenOrRemoved() async throws {
        let f = try await fixture()
        let db = try AppDatabase(url: f.databaseURL)
        defer { try? db.close() }
        for contents in [Data("其他文件".utf8), f.incoming] {
            try contents.write(to: f.target, options: .atomic)
            XCTAssertThrowsError(try TXTAppendFiles.commit(book: f.book, original: f.original,
                incoming: f.incoming, paths: f.paths, database: db))
            XCTAssertEqual(TXTAppendFiles.recover(paths: f.paths, database: db), 0)
            XCTAssertEqual(try Data(contentsOf: f.target), contents)
            XCTAssertEqual(try Data(contentsOf: f.paths.fileURL(named: f.book.fileName)), f.original)
            XCTAssertEqual(try db.book(id: f.book.id)?.fileHash, f.book.fileHash)
        }
    }

    func testRecoveryPreservesReplacedPublishedFileEvenForIdenticalBytes() async throws {
        let f = try await fixture()
        try f.interrupt(after: .filesPublished)
        // Replace only the published link. The staged inode remains alive.
        try f.incoming.write(to: f.target, options: .atomic)
        let db = try AppDatabase(url: f.databaseURL)
        defer { try? db.close() }
        let before = try names(f.journalDirectory)
        for _ in 0..<2 {
            XCTAssertEqual(TXTAppendFiles.recover(paths: f.paths, database: db), 1)
            XCTAssertEqual(try names(f.journalDirectory), before)
            XCTAssertEqual(try Data(contentsOf: f.target), f.incoming)
            XCTAssertEqual(try Data(contentsOf: f.paths.fileURL(named: f.book.fileName)), f.original)
            XCTAssertEqual(try names(f.paths.coversDir).count, 2)
        }
    }

    func testCorruptCommittedFileKeepsOriginalAndRecoveryRecord() async throws {
        let f = try await fixture()
        try f.interrupt(after: .committed)
        let damaged = Data("模拟损坏".utf8)
        try damaged.write(to: f.target, options: .atomic)
        let db = try AppDatabase(url: f.databaseURL)
        defer { try? db.close() }
        XCTAssertEqual(TXTAppendFiles.recover(paths: f.paths, database: db), 1)
        XCTAssertEqual(try Data(contentsOf: f.paths.fileURL(named: f.book.fileName)), f.original)
        XCTAssertEqual(try Data(contentsOf: f.target), damaged)
        XCTAssertTrue(try names(f.journalDirectory).contains { $0.hasSuffix(".json") })
        XCTAssertEqual(try names(f.paths.coversDir).count, 2)
    }

    func testReimportingOldEditionCannotChangeRevisedCover() async throws {
        let f = try await fixture()
        let db = try AppDatabase(url: f.databaseURL)
        defer { try? db.close() }
        let revised = try TXTAppendFiles.commit(book: f.book, original: f.original, incoming: f.incoming,
                                               paths: f.paths, database: db)
        XCTAssertNotEqual(revised.coverPath, f.book.coverPath)
        let retained = try XCTUnwrap(f.paths.coverURL(named: revised.coverPath))
        let oldURL = f.paths.root.appendingPathComponent("旧版.txt")
        try f.original.write(to: oldURL)
        let old = try await BookImporter(paths: f.paths, database: db).importFile(at: oldURL)
        XCTAssertNotEqual(old.id, revised.id)
        XCTAssertEqual(old.coverPath, f.book.coverPath)
        XCTAssertEqual(try db.bookCount(), 2)
        XCTAssertEqual(try db.book(id: revised.id)?.coverPath, revised.coverPath)
        XCTAssertEqual(try Data(contentsOf: retained), f.cover)
        XCTAssertEqual(try Data(contentsOf: f.target), f.incoming)
        // A later revision must reuse an already independent cover.
        let next = f.incoming + Data("第三章 回程\n归鸟掠过树梢。\n".utf8)
        let again = try TXTAppendFiles.commit(book: revised, original: f.incoming, incoming: next,
                                             paths: f.paths, database: db)
        XCTAssertEqual(again.coverPath, revised.coverPath)
        XCTAssertEqual(try Data(contentsOf: retained), f.cover)
        XCTAssertEqual(try Data(contentsOf: f.paths.fileURL(named: old.fileName)), f.original)
        XCTAssertEqual(try names(f.paths.coversDir).count, 2)
        XCTAssertTrue(try names(f.journalDirectory).isEmpty)
    }
}
