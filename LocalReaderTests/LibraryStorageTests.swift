import CryptoKit
import XCTest
@testable import LocalReader

final class LibraryStorageTests: XCTestCase {
    private let fm = FileManager.default
    private func makePaths() throws -> LibraryPaths {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return paths
    }

    private func put(_ size: Int, _ parent: URL, _ name: String) throws {
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data(repeating: 42, count: size).write(to: parent.appendingPathComponent(name))
    }

    func testScopesNeverCountEachOtherOrSharedStaging() async throws {
        let p = try makePaths()
        try put(7, p.filesDir, "book.txt")
        try put(13, p.coversDir, "cover.jpg")
        try put(19, p.databasesDir, "library.sqlite")
        try put(11, p.databasesDir, "library.sqlite-wal")
        try put(5, p.fontsDir, "book.ttf")
        try put(3, p.rulesDir, "txt-rules.json")
        try put(1, p.libraryDir, "active.json")
        try put(23, p.privateFilesDir, "book.enc")
        try put(17, p.privateCoversDir, "cover.enc")
        try put(31, p.privateVaultDir, "vault.sqlite.enc")
        try put(83, p.stagingDir, "restore-pending")
        let normal = try await LibraryStorage.scan(paths: p, scope: .ordinary)
        let vault = try await LibraryStorage.scan(paths: p, scope: .vault)
        XCTAssertEqual(normal.total, 59)
        XCTAssertEqual(normal.bytes[.database], 30)
        XCTAssertEqual(normal.files, 7)
        XCTAssertEqual(vault.total, 71)
        XCTAssertEqual(vault.bytes[.database], 31)
        XCTAssertEqual(vault.files, 3)
        XCTAssertNil(vault.bytes[.fonts])
        XCTAssertEqual(try Data(contentsOf: p.stagingDir.appendingPathComponent("restore-pending")).count, 83)
    }

    func testSkippingLinksAndDuplicateInodesDoesNotModifyFiles() async throws {
        let p = try makePaths()
        try put(9, p.filesDir, "original.txt")
        let original = p.fileURL(named: "original.txt")
        try fm.linkItem(at: original, to: p.fileURL(named: "duplicate.txt"))
        try put(90, p.privateFilesDir, "hidden.enc")
        try fm.createSymbolicLink(at: p.fileURL(named: "outside"), withDestinationURL: p.privateFilesDir)
        try fm.createSymbolicLink(at: p.fileURL(named: "loop"), withDestinationURL: p.libraryDir)
        try fm.createSymbolicLink(at: p.fileURL(named: "missing"), withDestinationURL: p.fileURL(named: "absent"))
        let before = try fm.contentsOfDirectory(atPath: p.filesDir.path).sorted()
        let report = try await LibraryStorage.scan(paths: p, scope: .ordinary)
        XCTAssertEqual(report.total, 9)
        XCTAssertEqual(report.files, 1)
        XCTAssertEqual(report.excludedLinks, 3)
        XCTAssertEqual(report.duplicates, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.filesDir.path).sorted(), before)
    }

    func testHiddenNestedEmptyAndSparseFilesUseLogicalLength() async throws {
        let p = try makePaths()
        let folder = p.filesDir.appendingPathComponent("nested")
        try put(0, folder, ".empty")
        try put(1, folder, "sparse")
        let file = try FileHandle(forWritingTo: folder.appendingPathComponent("sparse"))
        try file.truncate(atOffset: 4_194_305)
        try file.close()
        try put(31, p.libraryDir.appendingPathComponent("TXTRevisions"), "pending.json")
        let report = try await LibraryStorage.scan(paths: p, scope: .ordinary)
        XCTAssertEqual(report.bytes[.originals], 4_194_305)
        XCTAssertEqual(report.bytes[.pending], 31)
        XCTAssertEqual(report.files, 3)
    }

    func testCancellationStopsScan() async throws {
        let p = try makePaths()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LibraryStorage.scan(paths: p, scope: .ordinary)
        }
        do {
            _ = try await task.value
            XCTFail("取消后不能发布数据")
        } catch is CancellationError {}
    }

    func testStartupRemovesOnlyRecognizedTemporaryDirectories() throws {
        let p = try makePaths()
        let token = UUID().uuidString
        let keep = ["old-private-vault-" + token, "restore-" + token, "batch-" + token,
                    "private-session-unknown", "book-transfer-personal", "private-session-restore-pending"]
        let remove = ["private-session-" + token, "private-session-restore-" + token,
                      "private-session-export-" + token, "book-transfer-" + token]
        let single = p.importWorkspace(privateMode: true, batch: false)
        let batch = p.importWorkspace(privateMode: true, batch: true)
        let regular = p.importWorkspace(privateMode: false, batch: true)
        for name in keep + remove { try put(4, p.stagingDir.appendingPathComponent(name), "item") }
        for dir in [single, batch, regular] { try put(3, dir, "sample.txt") }
        let alias = p.stagingDir.appendingPathComponent("private-session-" + UUID().uuidString)
        try fm.createSymbolicLink(at: alias, withDestinationURL: regular)
        try put(6, p.stagingDir, "book-transfer-" + token.lowercased() + ".txt")
        p.cleanupStalePrivateSessions()
        p.cleanupStalePrivateSessions()
        for name in keep { XCTAssertTrue(fm.fileExists(atPath: p.stagingDir.appendingPathComponent(name).path)) }
        for name in remove { XCTAssertFalse(fm.fileExists(atPath: p.stagingDir.appendingPathComponent(name).path)) }
        XCTAssertFalse(fm.fileExists(atPath: single.path))
        XCTAssertFalse(fm.fileExists(atPath: batch.path))
        XCTAssertTrue(fm.fileExists(atPath: regular.path))
        XCTAssertTrue(fm.fileExists(atPath: alias.path))
        XCTAssertTrue(fm.fileExists(atPath: p.stagingDir.appendingPathComponent("book-transfer-" + token.lowercased() + ".txt").path))
    }

    func testMissingAndRedirectedScopeCannotExposeOtherLibrary() async throws {
        let p = try makePaths()
        try put(20, p.filesDir, "stay.txt")
        let empty = try await LibraryStorage.scan(paths: p, scope: .vault)
        XCTAssertEqual(empty.total, 0)
        XCTAssertFalse(fm.fileExists(atPath: p.privateVaultDir.path))
        try fm.createSymbolicLink(at: p.privateVaultDir, withDestinationURL: p.libraryDir)
        do {
            _ = try await LibraryStorage.scan(paths: p, scope: .vault)
            XCTFail("不应跟随重定向根目录")
        } catch LibraryStorage.Failure.invalidRoot {}
    }

    private func backdate(_ url: URL, secondsAgo: TimeInterval) throws {
        let past = Date().addingTimeInterval(-secondsAgo)
        try fm.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
    }

    func testCleanupOnlyRemovesExpiredWhitelistedItemsAndPreservesProtectedAndOriginals() async throws {
        let p = try makePaths()
        let bookFile = p.filesDir.appendingPathComponent("user-book.txt")
        let bookData = Data("用户原书不能被清理".utf8)
        try bookData.write(to: bookFile)
        try put(15, p.coversDir, "cover.jpg")
        try put(25, p.libraryDir.appendingPathComponent("TXTRevisions"), "pending.json")

        let expiredImport = p.stagingDir.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
        let expiredExport = p.stagingDir.appendingPathComponent("backup-export-" + UUID().uuidString, isDirectory: true)
        let activeExport = p.stagingDir.appendingPathComponent("backup-export-" + UUID().uuidString, isDirectory: true)
        let recentImport = p.stagingDir.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
        let unknownDir = p.stagingDir.appendingPathComponent("mystery-dir", isDirectory: true)
        let unknownFile = p.stagingDir.appendingPathComponent("import-not-a-uuid.txt")
        let linkDir = p.stagingDir.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)

        try put(100, expiredImport, "a.tmp")
        try put(200, expiredExport, "b.tmp")
        try put(300, activeExport, "share.lrbackup")
        try put(400, recentImport, "c.tmp")
        try put(500, unknownDir, "keep.dat")
        try Data(repeating: 7, count: 50).write(to: unknownFile)
        try fm.createSymbolicLink(at: linkDir, withDestinationURL: p.filesDir)

        try backdate(expiredImport, secondsAgo: 3600)
        try backdate(expiredExport, secondsAgo: 3600)
        try backdate(activeExport, secondsAgo: 3600)
        try backdate(unknownDir, secondsAgo: 3600)

        let protected: Set<URL> = [activeExport.appendingPathComponent("share.lrbackup")]
        let preview = try await LibraryCleanup.preview(paths: p, scope: .ordinary, protectedURLs: protected, minimumAge: 60)
        XCTAssertEqual(preview.candidates.map(\.name).sorted(), [expiredExport.lastPathComponent, expiredImport.lastPathComponent].sorted())
        XCTAssertEqual(preview.totalBytes, 300)
        XCTAssertEqual(preview.skippedActive, 1)
        XCTAssertEqual(preview.skippedRecent, 1)
        XCTAssertEqual(preview.skippedLinks, 1)
        XCTAssertEqual(preview.skippedUnknown, 2)

        let outcome = try await LibraryCleanup.execute(
            paths: p,
            scope: .ordinary,
            candidateNames: preview.candidates.map(\.name) + [activeExport.lastPathComponent, unknownDir.lastPathComponent, linkDir.lastPathComponent],
            protectedURLs: protected,
            minimumAge: 60
        )
        XCTAssertEqual(outcome.removedItems, 2)
        XCTAssertEqual(outcome.freedBytes, 300)
        XCTAssertEqual(outcome.failedItems, 1)

        XCTAssertFalse(fm.fileExists(atPath: expiredImport.path))
        XCTAssertFalse(fm.fileExists(atPath: expiredExport.path))
        XCTAssertTrue(fm.fileExists(atPath: activeExport.path))
        XCTAssertTrue(fm.fileExists(atPath: recentImport.path))
        XCTAssertTrue(fm.fileExists(atPath: unknownDir.path))
        XCTAssertTrue(fm.fileExists(atPath: unknownFile.path))
        XCTAssertTrue(fm.fileExists(atPath: p.filesDir.appendingPathComponent("user-book.txt").path))
        XCTAssertEqual(try Data(contentsOf: bookFile), bookData)
        XCTAssertTrue(fm.fileExists(atPath: p.coversDir.appendingPathComponent("cover.jpg").path))
        XCTAssertTrue(fm.fileExists(atPath: p.libraryDir.appendingPathComponent("TXTRevisions/pending.json").path))
    }

    func testOrdinaryCleanupNeverRevealsOrRemovesPrivateSessions() async throws {
        let p = try makePaths()
        let activeVault = p.stagingDir.appendingPathComponent("private-session-" + UUID().uuidString.lowercased(), isDirectory: true)
        let staleVault = p.stagingDir.appendingPathComponent("private-session-import-" + UUID().uuidString, isDirectory: true)
        try put(128, activeVault, "vault.sqlite")
        try put(256, staleVault, "item.tmp")
        try backdate(activeVault, secondsAgo: 3600)
        try backdate(staleVault, secondsAgo: 3600)

        let ordinaryPreview = try await LibraryCleanup.preview(paths: p, scope: .ordinary, protectedURLs: [], minimumAge: 60)
        XCTAssertTrue(ordinaryPreview.candidates.isEmpty)
        XCTAssertEqual(ordinaryPreview.skippedActive, 0)
        XCTAssertEqual(ordinaryPreview.skippedRecent, 0)
        XCTAssertEqual(ordinaryPreview.skippedUnknown, 0)
        XCTAssertEqual(ordinaryPreview.skippedLinks, 0)

        let ordinaryAttempt = try await LibraryCleanup.execute(
            paths: p,
            scope: .ordinary,
            candidateNames: [staleVault.lastPathComponent],
            protectedURLs: [],
            minimumAge: 60
        )
        XCTAssertEqual(ordinaryAttempt.removedItems, 0)
        XCTAssertTrue(fm.fileExists(atPath: staleVault.path))

        let vaultPreview = try await LibraryCleanup.preview(paths: p, scope: .vault, protectedURLs: [activeVault], minimumAge: 60)
        XCTAssertEqual(vaultPreview.candidates.map(\.name), [staleVault.lastPathComponent])
        XCTAssertEqual(vaultPreview.skippedActive, 1)

        let vaultOutcome = try await LibraryCleanup.execute(
            paths: p,
            scope: .vault,
            candidateNames: vaultPreview.candidates.map(\.name),
            protectedURLs: [activeVault],
            minimumAge: 60
        )
        XCTAssertEqual(vaultOutcome.removedItems, 1)
        XCTAssertEqual(vaultOutcome.freedBytes, 256)
        XCTAssertTrue(fm.fileExists(atPath: activeVault.path))
        XCTAssertFalse(fm.fileExists(atPath: staleVault.path))
    }

    @MainActor
    func testExplicitSearchIndexRebuildPreservesSearchResults() async throws {
        let p = try makePaths()
        let store = try PrivateVaultStore(paths: p, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: p, privateVaultStore: store)
        let src = p.root.appendingPathComponent("索引测试.txt")
        try Data("第一章 序幕\n这是一段包含独特词组星际灯塔的测试文本。".utf8).write(to: src)
        _ = try await BookImporter(paths: p, database: env.database).importFile(at: src)
        env.reloadBooks()

        let before = try env.database.searchContent(query: "星际灯塔")
        XCTAssertEqual(before.count, 1)

        let rebuiltNormal = await env.rebuildSearchIndex()
        XCTAssertNotNil(rebuiltNormal)
        XCTAssertGreaterThan(rebuiltNormal ?? 0, 0)
        XCTAssertEqual(try env.database.searchContent(query: "星际灯塔").count, 1)

        let bookId = try XCTUnwrap(env.books.first?.id)
        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [bookId])
        XCTAssertTrue(moved)
        XCTAssertEqual(try env.database.searchContent(query: "星际灯塔").count, 1)

        let rebuiltVault = await env.rebuildSearchIndex()
        XCTAssertNotNil(rebuiltVault)
        XCTAssertGreaterThan(rebuiltVault ?? 0, 0)
        XCTAssertEqual(try env.database.searchContent(query: "星际灯塔").count, 1)
        env.lockPrivateVault()
    }
}
