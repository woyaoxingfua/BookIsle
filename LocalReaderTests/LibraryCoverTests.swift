import CryptoKit
import SQLite3
import UIKit
import XCTest
@testable import LocalReader

final class LibraryCoverTests: XCTestCase {
    private func library() throws -> LibraryPaths {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Covers-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        try paths.setActiveDatabaseName("library.sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return paths
    }

    @MainActor
    private func environment() throws -> AppEnvironment {
        let paths = try library()
        let vault = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        return AppEnvironment(paths: paths, privateVaultStore: vault)
    }

    @MainActor
    private func add(_ title: String, to env: AppEnvironment) async throws -> Book {
        let file = env.paths.root.appendingPathComponent("\(title).txt")
        try Data("\(title)\n作者：作者甲\n第一章 开始\n这是本地测试用的正文。\n".utf8).write(to: file)
        let book = try await BookImporter(paths: env.paths, database: env.database).importFile(at: file)
        env.reloadBooks()
        return book
    }

    func testLegacyBookMigratesWithoutChangingImage() throws {
        let paths = try library()
        let url = paths.databaseURL(named: "library.sqlite")
        let image = paths.coversDir.appendingPathComponent("old.jpg")
        let original = Data("legacy-bytes".utf8)
        try original.write(to: image)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let sql = """
            CREATE TABLE books (
                id TEXT PRIMARY KEY, title TEXT, author TEXT, format TEXT, file_hash TEXT UNIQUE,
                file_name TEXT, file_size INTEGER, cover_path TEXT, added_at REAL, last_opened_at REAL, progression REAL
            );
            INSERT INTO books VALUES ('old','旧书','','txt','123','book.txt',1,'old.jpg',0,NULL,0.25);
            """
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(handle), SQLITE_OK)
        let db = try AppDatabase(url: url)
        defer { try? db.close() }
        let restored = try XCTUnwrap(db.book(id: "old"))
        XCTAssertEqual(restored.progression, 0.25)
        XCTAssertEqual(restored.coverPath, "old.jpg")
        XCTAssertNil(restored.coverRecipe)
        XCTAssertEqual(try Data(contentsOf: image), original)
        XCTAssertNil(LibraryCoverRecipe.decode(Data("unknown-format".utf8)))
        let encoded = try JSONEncoder().encode(restored)
        XCTAssertEqual(try JSONDecoder().decode(Book.self, from: encoded), restored)
    }

    func testAllTemplatesAreStableAndDecodeWithinPixelBudget() async throws {
        let paths = try library()
        let renderer = LibraryCoverRenderer.shared
        let title = "漫长的标题 📚" + String(repeating: "书名MixedSuffix", count: 10)
        var variants = Set<Data>()
        for template in LibraryCoverRecipe.Template.allCases {
            let recipe = LibraryCoverRecipe.generated(hash: "fa07de99", template: template)
            let decoded = try XCTUnwrap(LibraryCoverRecipe.decode(try recipe.encoded()))
            XCTAssertEqual(decoded, recipe)
            let jpeg = try await renderer.generatedJPEG(title: title, author: "无名氏", recipe: recipe)
            let again = try await renderer.generatedJPEG(title: title, author: "无名氏", recipe: decoded)
            XCTAssertEqual(jpeg, again)
            variants.insert(jpeg)
            let full = try XCTUnwrap(UIImage(data: jpeg))
            XCTAssertEqual(full.size, CGSize(width: 600, height: 900))
            let url = paths.root.appendingPathComponent("\(template.rawValue).jpg")
            try jpeg.write(to: url)
            let thumb = await LibraryCoverRenderer.thumbnail(at: url, maxPixelSize: 175)
            let size = try XCTUnwrap(thumb?.size)
            XCTAssertLessThanOrEqual(size.height, 175)
            XCTAssertLessThan(size.width, size.height)
        }
        XCTAssertEqual(variants.count, LibraryCoverRecipe.Template.allCases.count)
        XCTAssertEqual(LibraryCoverRecipe.Template.allCases.count, 8)
        for palette in 0..<LibraryCoverRecipe.paletteCount {
            let swatch = LibraryCoverRecipe.generated(hash: "fa07de99", template: .landscape, palette: palette)
            XCTAssertNotNil(LibraryCoverRecipe.decode(try swatch.encoded()))
        }
        let invalidPalette = #"{"version":1,"source":"generated","template":"landscape","seed":1,"palette":12,"centered":false}"#
        XCTAssertNil(LibraryCoverRecipe.decode(Data(invalidPalette.utf8)))
        let missing = await LibraryCoverRenderer.thumbnail(at: paths.root.appendingPathComponent("none.jpg"), maxPixelSize: 100)
        XCTAssertNil(missing)
    }

    @MainActor
    func testStaleBatchRollsBackAllRowsAndStagedFiles() async throws {
        let env = try environment()
        let a = try await add("甲卷", to: env)
        let b = try await add("乙卷", to: env)
        let first = LibraryCoverDraft(book: a, recipe: .generated(hash: a.fileHash, variant: 1))
        let second = LibraryCoverDraft(book: b, recipe: .generated(hash: b.fileHash, variant: 1))
        XCTAssertEqual(a.coverRecipe, .generated(hash: a.fileHash))
        let owner = env.database
        try await env.applyCoverDrafts([second], in: owner)
        let updated = try XCTUnwrap(owner.book(id: b.id))
        XCTAssertNotEqual(updated.coverPath, b.coverPath)
        let directory = env.paths.coversDir.path
        let before = try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
        do {
            try await env.applyCoverDrafts([first, second], in: owner)
            XCTFail("Stale batch accepted")
        } catch LibraryCoverError.expired {}
        XCTAssertEqual(try owner.book(id: a.id)?.coverPath, a.coverPath)
        XCTAssertEqual(try owner.book(id: b.id)?.coverPath, updated.coverPath)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory).sorted(), before)
        XCTAssertFalse(env.isLibraryBusy)
        env.isExporting = true
        do {
            try await env.applyCoverDrafts([first], in: owner)
            XCTFail("Overlapping operation accepted")
        } catch LibraryCoverError.busy {}
        env.isExporting = false
        try await env.applyCoverDrafts([first, LibraryCoverDraft(book: updated, recipe: .generated(hash: b.fileHash, variant: 2))], in: owner)
        XCTAssertEqual(try owner.book(id: a.id)?.coverRecipe, first.recipe)
        XCTAssertNotEqual(try owner.book(id: b.id)?.coverPath, updated.coverPath)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory).count, 2)
    }

    @MainActor
    func testCustomImageAndProgressSurviveBackupRestore() async throws {
        let env = try environment()
        let book = try await add("自选封面", to: env)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 3, progression: 0.4))
        try env.database.saveProgress(bookId: book.id, locator: locator, progression: 0.4)
        let url = env.paths.root.appendingPathComponent("source.png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 60)).image { output in
            UIColor.orange.setFill()
            output.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        let data = try await LibraryCoverRenderer.shared.customJPEG(from: url)
        let draft = LibraryCoverDraft(book: book, recipe: .custom, customJPEG: data)
        try await env.applyCoverDrafts([draft], in: env.database)
        let package = try await BackupService.export(database: env.database, paths: env.paths)
        defer { try? FileManager.default.removeItem(at: package) }
        let target = try library()
        let name = try await BackupService.restore(from: package, paths: target)
        let restored = try AppDatabase(url: target.databaseURL(named: name))
        defer { try? restored.close() }
        let result = try XCTUnwrap(restored.book(id: book.id))
        XCTAssertEqual(result.coverRecipe, .custom)
        XCTAssertEqual(result.fileHash, book.fileHash)
        XCTAssertEqual(try restored.loadProgress(bookId: book.id)?.locator, locator)
        let restoredImage = try XCTUnwrap(target.coverURL(named: result.coverPath))
        XCTAssertEqual(try Data(contentsOf: restoredImage), data)
    }

    @MainActor
    func testFailedImageInBatchLeavesOriginalFilesAndRows() async throws {
        let env = try environment()
        let a = try await add("正常图", to: env)
        let b = try await add("坏图", to: env)
        let oldNames = try FileManager.default.contentsOfDirectory(atPath: env.paths.coversDir.path).sorted()
        let drafts = [
            LibraryCoverDraft(book: a, recipe: .generated(hash: a.fileHash, variant: 2)),
            LibraryCoverDraft(book: b, recipe: .custom, customJPEG: Data([0x00, 0x01]))
        ]
        do {
            try await env.applyCoverDrafts(drafts, in: env.database)
            XCTFail("Invalid image accepted")
        } catch LibraryCoverError.invalidImage {}
        XCTAssertEqual(try env.database.book(id: a.id)?.coverPath, a.coverPath)
        XCTAssertEqual(try env.database.book(id: b.id)?.coverPath, b.coverPath)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.paths.coversDir.path).sorted(), oldNames)
        XCTAssertFalse(env.isLibraryBusy)
    }

    @MainActor
    func testVaultSnapshotFailurePreservesOldAndNewCoverUntilLockRetry() async throws {
        let env = try environment()
        let original = try await add("快照保存", to: env)
        let movedIn = await env.moveBookToPrivate(bookId: original.id)
        XCTAssertTrue(movedIn)
        try env.enterPrivateVault()
        let book = try XCTUnwrap(env.books.first)
        let oldName = try XCTUnwrap(book.coverPath)
        let next = LibraryCoverRecipe.generated(hash: book.fileHash, variant: 2)
        let current = env.paths.privateDatabaseURL
        let saved = env.paths.root.appendingPathComponent("saved-snapshot")
        let fm = FileManager.default
        try fm.moveItem(at: current, to: saved)
        try fm.createDirectory(at: current, withIntermediateDirectories: false)
        try Data([1]).write(to: current.appendingPathComponent("block-write"))
        do {
            try await env.applyCoverDrafts([LibraryCoverDraft(book: book, recipe: next)], in: env.database)
            XCTFail("Could not persist but reported success")
        } catch LibraryCoverError.snapshotFailed {}
        let updated = try XCTUnwrap(env.books.first)
        XCTAssertEqual(updated.coverRecipe, next)
        let newName = try XCTUnwrap(updated.coverPath)
        XCTAssertNotEqual(oldName, newName)
        for name in [oldName, newName] {
            XCTAssertTrue(fm.fileExists(atPath: env.paths.privateCoversDir.appendingPathComponent(name).path))
        }
        try fm.removeItem(at: current)
        try fm.moveItem(at: saved, to: current)
        env.lockPrivateVault()
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.first?.coverRecipe, next)
        XCTAssertNotNil(env.coverURL(for: try XCTUnwrap(env.books.first)))
        env.lockPrivateVault()
    }

    @MainActor
    func testVaultCoverUsesSessionCacheAndSurvivesBothMoves() async throws {
        let env = try environment()
        let normal = try await add("跨库封面", to: env)
        let movedIn = await env.moveBookToPrivate(bookId: normal.id)
        XCTAssertTrue(movedIn)
        try env.enterPrivateVault()
        let owner = env.database
        let book = try XCTUnwrap(env.books.first)
        XCTAssertEqual(book.coverRecipe, normal.coverRecipe)
        let before = try XCTUnwrap(env.coverURL(for: book))
        let next = LibraryCoverRecipe.generated(hash: book.fileHash, variant: 1)
        let draft = LibraryCoverDraft(book: book, recipe: next)
        try await env.applyCoverDrafts([draft], in: owner)
        let updated = try XCTUnwrap(env.books.first)
        let after = try XCTUnwrap(env.coverURL(for: updated))
        let jpeg = try Data(contentsOf: after)
        XCTAssertNotEqual(before, after)
        XCTAssertFalse(FileManager.default.fileExists(atPath: before.path))
        XCTAssertEqual(updated.coverRecipe, next)
        let encrypted = env.paths.privateCoversDir.appendingPathComponent(try XCTUnwrap(updated.coverPath))
        XCTAssertNotEqual(try Data(contentsOf: encrypted), jpeg)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: env.paths.coversDir.path).isEmpty)
        env.lockPrivateVault()
        XCTAssertFalse(FileManager.default.fileExists(atPath: after.path))
        do {
            try await env.applyCoverDrafts([draft], in: owner)
            XCTFail("Expired session accepted")
        } catch LibraryCoverError.expired {}
        try env.enterPrivateVault()
        XCTAssertEqual(env.books.first?.coverRecipe, next)
        let movedOut = await env.moveBookOutOfPrivate(bookId: book.id)
        XCTAssertTrue(movedOut)
        env.lockPrivateVault()
        let returned = try XCTUnwrap(env.books.first)
        XCTAssertEqual(returned.coverRecipe, next)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(env.coverURL(for: returned))), jpeg)
    }
}

extension LibraryCoverTests {
    @MainActor
    func testDayAndNightCovers() async throws {
        let env = try environment()
        var book = try await add("《云山纪》整理01_18章连载_作品作者：青石", to: env)
        var images = [UIImage]()
        let names = [book.title, "晚风吹过南方的岛", "山海志", "飞鸟与花", "远方来信", "林间手记", "时间的形状", "长夜星河"]
        for night in [false, true] {
            for (i, template) in LibraryCoverRecipe.Template.allCases.enumerated() {
                book.title = names[i]
                book.author = "青石"
                let recipe = LibraryCoverRecipe.generated(hash: "fa16b00c", template: template, palette: [0,2,1,3,7,8,4,9][i])
                let draft = LibraryCoverDraft(book: book, recipe: recipe)
                let preview = await LibraryCoverRenderer.shared.preview(draft, compact: true, night: night)
                let image = try XCTUnwrap(preview)
                if night { XCTAssertNotEqual(image.pngData(), images[i].pngData()) }
                images.append(image)
            }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let gallery = UIGraphicsImageRenderer(size: CGSize(width: 740, height: 1060), format: format).image { ctx in
            UIColor(white: 0.94, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 740, height: 530))
            UIColor(white: 0.07, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 530, width: 740, height: 530))
            for (i, image) in images.enumerated() {
                image.draw(in: CGRect(x: 20 + (i % 4) * 180, y: 18 + (i / 4) * 253 + (i >= 8 ? 24 : 0), width: 160, height: 240))
            }
        }
        let attachment = XCTAttachment(image: gallery)
        attachment.name = "CoverGallery"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
