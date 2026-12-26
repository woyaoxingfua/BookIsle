import CryptoKit
import ReadiumZIPFoundation
import XCTest
@testable import LocalReader

final class PureLibroImportTests: XCTestCase {
    private let fm = FileManager.default

    @MainActor
    private func makeLibrary() throws -> (LibraryPaths, AppEnvironment) {
        let root = fm.temporaryDirectory.appendingPathComponent("PureLibroTest-" + UUID().uuidString)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        let env = AppEnvironment(paths: paths, privateVaultStore: store)
        return (paths, env)
    }

    private func makeSamplePureBooksFolder(under root: URL, bookId: String = "104815494867484744") throws -> URL {
        let pureRoot = root.appendingPathComponent(".PureBooks", isDirectory: true)
        let bookDir = pureRoot.appendingPathComponent("parserBooks/\(bookId)", isDirectory: true)
        try fm.createDirectory(at: bookDir, withIntermediateDirectories: true)

        let body = (0..<5).map { i in
            "第\(i + 1)章 章节标题\(i + 1)\n" + String(repeating: "这是一段用于测试 PureLibro 迁移定位的正文内容。\n", count: 40)
        }.joined()
        try Data(body.utf8).write(to: bookDir.appendingPathComponent("测试样本.txt"))
        try Data().write(to: bookDir.appendingPathComponent(".download"))
        try Data(#"{"CL":491,"P":0.8728306,"CI":40,"CP":0.21428572}"#.utf8)
            .write(to: bookDir.appendingPathComponent("readProgress"))
        try Data(#"{"bookId":104815494867484744,"readProgressChangeDate":801603739.027}"#.utf8)
            .write(to: bookDir.appendingPathComponent("cloudDriveRecord"))
        return pureRoot
    }

    func testTXTLocatorPrefersChapterOffsetWhenConsistentAndFallsBackToRatio() {
        let chapters = [
            TXTChapter(index: 0, title: "第一章", startUTF16: 0, lengthUTF16: 5000),
            TXTChapter(index: 1, title: "第二章", startUTF16: 5000, lengthUTF16: 5000)
        ]

        let matched = PureLibroImportService.resolveTXTLocator(
            normalizedLength: 10000,
            chapters: chapters,
            progress: PureLibroReadProgress(overallProgression: 0.549, chapterIndex: 1, chapterLocation: 491, chapterProgression: 0.1)
        )
        XCTAssertEqual(matched?.accuracy, .chapterAndOffset)
        XCTAssertEqual(matched?.locator.absoluteUTF16, 5491)
        XCTAssertEqual(matched?.locator.chapterIndex, 1)
        XCTAssertEqual(matched?.locator.utf16Offset, 491)

        let fallback = PureLibroImportService.resolveTXTLocator(
            normalizedLength: 10000,
            chapters: chapters,
            progress: PureLibroReadProgress(overallProgression: 0.8728306, chapterIndex: 40, chapterLocation: 491, chapterProgression: 0.214)
        )
        XCTAssertEqual(fallback?.accuracy, .overallRatioEstimate)
        XCTAssertEqual(fallback?.locator.absoluteUTF16, 8728)
        XCTAssertEqual(fallback?.locator.chapterIndex, 1)
        XCTAssertEqual(fallback?.locator.utf16Offset, 3728)
    }

    @MainActor
    func testFolderScanPreviewImportAndDuplicateProtection() async throws {
        let (paths, env) = try makeLibrary()
        let pureRoot = try makeSamplePureBooksFolder(under: paths.root)

        let session = try await env.scanPureLibroImport(from: pureRoot)
        XCTAssertEqual(session.candidates.count, 1)
        let candidate = try XCTUnwrap(session.candidates.first)
        XCTAssertEqual(candidate.title, "测试样本")
        XCTAssertEqual(candidate.format, .txt)
        XCTAssertNil(candidate.existingBookId)
        XCTAssertEqual(candidate.progress?.chapterLocation, 491)
        XCTAssertNotNil(candidate.readProgressDate)
        XCTAssertTrue(candidate.selected)

        let summary = await env.executePureLibroImport(session: session, candidates: session.candidates)
        XCTAssertEqual(summary.importedBooks, 1)
        XCTAssertEqual(summary.failed, 0)
        XCTAssertFalse(fm.fileExists(atPath: session.workspaceURL.path))
        XCTAssertEqual(env.books.count, 1)

        let imported = try XCTUnwrap(env.books.first)
        let saved = try XCTUnwrap(env.database.loadProgress(bookId: imported.id))
        XCTAssertEqual(saved.progression, 0.8728306, accuracy: 0.0001)
        if case let .txt(txt) = saved.locator {
            XCTAssertNotNil(txt.absoluteUTF16)
        } else {
            XCTFail("Expected TXT locator")
        }

        let second = try await env.scanPureLibroImport(from: pureRoot)
        let secondCandidate = try XCTUnwrap(second.candidates.first)
        XCTAssertEqual(secondCandidate.existingBookId, imported.id)
        XCTAssertFalse(secondCandidate.selected)
        env.cancelPureLibroImport(session: second)
        XCTAssertFalse(fm.fileExists(atPath: second.workspaceURL.path))
        XCTAssertEqual(env.books.count, 1)
    }

    @MainActor
    func testZipImportRejectsUnsafeTraversalAndImportsValidArchive() async throws {
        let (paths, env) = try makeLibrary()
        let pureRoot = try makeSamplePureBooksFolder(under: paths.root)
        let validZip = paths.root.appendingPathComponent("valid-purebooks.zip")
        try await fm.zipItem(at: pureRoot, to: validZip, shouldKeepParent: true)

        let session = try await env.scanPureLibroImport(from: validZip)
        XCTAssertEqual(session.candidates.count, 1)
        let summary = await env.executePureLibroImport(session: session, candidates: session.candidates)
        XCTAssertEqual(summary.importedBooks, 1)
        XCTAssertEqual(env.books.count, 1)

        let unsafeZip = paths.root.appendingPathComponent("unsafe.zip")
        let archive = try await Archive(url: unsafeZip, accessMode: .create)
        let evil = Data("bad".utf8)
        try await archive.addEntry(with: "../escape.txt", type: .file, uncompressedSize: Int64(evil.count)) { position, size in
            evil.subdata(in: Int(position)..<Int(position) + size)
        }
        do {
            _ = try await env.scanPureLibroImport(from: unsafeZip)
            XCTFail("Expected unsafeArchivePath error")
        } catch PureLibroImportError.unsafeArchivePath {}
    }

    @MainActor
    func testVaultImportIsolatesDataFromOrdinaryLibrary() async throws {
        let (paths, env) = try makeLibrary()
        let pureRoot = try makeSamplePureBooksFolder(under: paths.root)
        try env.enterPrivateVault()
        let session = try await env.scanPureLibroImport(from: pureRoot)
        XCTAssertTrue(session.workspaceURL.lastPathComponent.hasPrefix("private-session-import-"))

        let summary = await env.executePureLibroImport(session: session, candidates: session.candidates)
        XCTAssertEqual(summary.importedBooks, 1)
        XCTAssertEqual(env.books.count, 1)
        env.lockPrivateVault()
        XCTAssertTrue(env.books.isEmpty)

        try env.enterPrivateVault()
        XCTAssertEqual(env.books.count, 1)
        let imported = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try env.database.loadProgress(bookId: imported.id)?.progression ?? 0, 0.8728306, accuracy: 0.0001)
        env.lockPrivateVault()
    }

    @MainActor
    func testCleanupWhitelistRecognizesPureLibroPrefix() async throws {
        let (paths, _) = try makeLibrary()
        let stale = paths.stagingDir.appendingPathComponent("purelibro-import-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: stale.appendingPathComponent("sample.txt"))
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: stale.path)

        let preview = try await LibraryCleanup.preview(paths: paths, scope: .ordinary, protectedURLs: [], minimumAge: 60)
        XCTAssertEqual(preview.candidates.map(\.name), [stale.lastPathComponent])
        let outcome = try await LibraryCleanup.execute(paths: paths, scope: .ordinary, candidateNames: [stale.lastPathComponent], protectedURLs: [], minimumAge: 60)
        XCTAssertEqual(outcome.removedItems, 1)
        XCTAssertEqual(outcome.freedBytes, 64)
    }

    @MainActor
    func testSingleReadProgressFileImportForExistingBook() async throws {
        let (paths, env) = try makeLibrary()
        let pureRoot = try makeSamplePureBooksFolder(under: paths.root)
        let bookFile = pureRoot.appendingPathComponent("parserBooks/104815494867484744/测试样本.txt")
        let progressFile = pureRoot.appendingPathComponent("parserBooks/104815494867484744/readProgress")

        _ = try await BookImporter(paths: paths, database: env.database).importFile(at: bookFile)
        env.reloadBooks()
        let normalBook = try XCTUnwrap(env.books.first)
        let normalPreview = try await env.previewPureLibroProgress(from: progressFile, for: normalBook)
        XCTAssertEqual(normalPreview.percentText, "87.3%")
        XCTAssertTrue(env.commitPureLibroProgress(normalPreview))
        XCTAssertEqual(try env.database.loadProgress(bookId: normalBook.id)?.progression ?? 0, 0.8728306, accuracy: 0.0001)

        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [normalBook.id])
        XCTAssertTrue(moved)
        let vaultBook = try XCTUnwrap(env.books.first)
        let updatedProgress = paths.root.appendingPathComponent("readProgress")
        try Data(#"{"CL":235,"P":0.870169,"CI":40,"CP":0.142857}"#.utf8).write(to: updatedProgress)
        let vaultPreview = try await env.previewPureLibroProgress(from: updatedProgress, for: vaultBook)
        XCTAssertEqual(vaultPreview.percentText, "87.0%")
        XCTAssertTrue(env.commitPureLibroProgress(vaultPreview))
        env.lockPrivateVault()

        try env.enterPrivateVault()
        let reloadedBook = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try env.database.loadProgress(bookId: reloadedBook.id)?.progression ?? 0, 0.870169, accuracy: 0.0001)
        env.lockPrivateVault()
    }
}
