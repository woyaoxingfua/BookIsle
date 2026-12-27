import CryptoKit
import XCTest
@testable import LocalReader

@MainActor
final class BookTransferServiceTests: XCTestCase {
    private func library() throws -> AppEnvironment {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let vault = try PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
        return AppEnvironment(paths: paths, privateVaultStore: vault)
    }

    private func seed(_ env: AppEnvironment, _ title: String = "灯塔") async throws -> Book {
        let file = env.paths.root.appendingPathComponent(title + ".txt")
        let text = "第一章 海岸\n" + String(repeating: "隐含正文不可进入仅进度存档。", count: 50) + title
        try Data(text.utf8).write(to: file)
        let book = try await BookImporter(paths: env.paths, database: env.database).importFile(at: file)
        let p = 7.0 / Double(text.utf16.count)
        let anchor = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 7, progression: p, absoluteUTF16: 7))
        try env.database.saveProgress(bookId: book.id, locator: anchor, progression: p)
        try env.database.addBookmark(Bookmark(bookId: book.id, locator: anchor, title: "旧灯塔", excerpt: "不可公开摘录"))
        try env.database.addHighlight(Highlight(bookId: book.id, locator: anchor, quote: "隐含", note: "个人批注",
                                                txtRangeStart: 7, txtRangeEnd: 9))
        env.reloadBooks()
        return book
    }

    func testNewBookThenDuplicateAndExplicitProgressChoice() async throws {
        let a = try library(), b = try library()
        let book = try await seed(a)
        let unrelated = try await seed(b, "原有书")
        let out = try await a.exportSelection([.init(book: book, mode: .withData, progress: true,
                                                    bookmarks: true, highlights: true, cover: true)])
        defer { out.cleanup() }
        let initial = try await b.previewTransfer(out.url)
        let id = try XCTUnwrap(initial.items.first?.id)
        XCTAssertFalse(initial.items[0].isExisting)
        XCTAssertEqual(try b.database.bookCount(), 1)
        let summary = try await b.applyTransfer(initial, selected: [id], replaceProgress: [])
        XCTAssertTrue(summary.contains("新增 1"), summary)
        let fresh = try XCTUnwrap(b.database.book(hash: book.fileHash))
        XCTAssertNotEqual(fresh.id, book.id)
        XCTAssertEqual(fresh.title, book.title)
        XCTAssertEqual(fresh.coverRecipe, book.coverRecipe)
        XCTAssertEqual(try b.database.highlights(bookId: fresh.id).first?.note, "个人批注")
        let local = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0))
        try b.database.saveProgress(bookId: fresh.id, locator: local, progression: 0)
        for replace in [false,true] {
            let again = try await b.previewTransfer(out.url)
            XCTAssertTrue(again.items[0].isExisting)
            _ = try await b.applyTransfer(again, selected: [id], replaceProgress: replace ? [id] : [])
            XCTAssertEqual(try b.database.bookmarks(bookId: fresh.id).count, 1)
            XCTAssertEqual(try b.database.highlights(bookId: fresh.id).count, 1)
            let stored = try XCTUnwrap(b.database.loadProgress(bookId: fresh.id))
            XCTAssertEqual(stored.progression > 0, replace)
        }
        XCTAssertNotNil(try b.database.book(id: unrelated.id))
    }

    func testDataOnlyRejectsAbsentEditionAndExcludesPersonalText() async throws {
        let a = try library(), b = try library()
        let book = try await seed(a)
        let out = try await a.exportSelection([.init(book: book, mode: .dataOnly, progress: true)])
        let dir = a.paths.root.appendingPathComponent("unpacked")
        let names = try await BookTransferArchive.unpack(out.url, into: dir)
        XCTAssertEqual(names.count, 2)
        for name in names {
            let body = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            for secret in ["隐含正文", "不可公开摘录", "个人批注", book.id, "search_segments", "cover.jpg"] {
                XCTAssertFalse(body.contains(secret))
            }
        }
        let preview = try await b.previewTransfer(out.url)
        XCTAssertNotNil(preview.items.first?.unavailableReason)
        XCTAssertEqual(try b.database.bookCount(), 0)
        out.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.url.path))
    }

    func testRawAndMultiBookOptionsAreIndependent() async throws {
        let a = try library(), b = try library()
        let x = try await seed(a), y = try await seed(a, "山谷")
        let single = try await a.exportSelection([.init(book: x)])
        XCTAssertEqual(try BookImporter.sha256Hex(of: single.url), x.fileHash)
        let raw = try await a.exportSelection([.init(book: x), .init(book: y)])
        XCTAssertEqual(raw.url.pathExtension, "zip")
        let names = try await BookTransferArchive.unpack(raw.url, into: a.paths.root.appendingPathComponent("raw"))
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { $0.hasSuffix(".txt") })
        let out = try await a.exportSelection([.init(book: x), .init(book: y, mode: .withData, bookmarks: true)])
        let loaded = try await b.previewTransfer(out.url)
        XCTAssertEqual(loaded.items.map(\.bookmarkCount), [0, 1])
        XCTAssertTrue(loaded.items.allSatisfy { $0.incomingProgress == nil })
        _ = try await b.applyTransfer(loaded, selected: [loaded.items[1].id], replaceProgress: [])
        XCTAssertNil(try b.database.book(hash: x.fileHash))
        let imported = try XCTUnwrap(b.database.book(hash: y.fileHash))
        XCTAssertNil(try b.database.loadProgress(bookId: imported.id))
        XCTAssertEqual(try b.database.bookmarks(bookId: imported.id).count, 1)
        XCTAssertTrue(try b.database.highlights(bookId: imported.id).isEmpty)
    }

    func testPreviewCannotReplaceNewerProgressOrCrossLibraries() async throws {
        let a = try library(), b = try library()
        let x = try await seed(a), y = try await seed(b)
        let out = try await a.exportSelection([.init(book: x, mode: .dataOnly, progress: true)])
        let preview = try await b.previewTransfer(out.url)
        let selected = Set(preview.items.map(\.id))
        let newer = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0))
        try b.database.saveProgress(bookId: y.id, locator: newer, progression: 0)
        let result = try await b.applyTransfer(preview, selected: selected, replaceProgress: selected)
        XCTAssertTrue(result.contains("失败 1"), result)
        XCTAssertEqual(try b.database.loadProgress(bookId: y.id)?.locator, newer)
        do {
            _ = try await a.applyTransfer(preview, selected: selected, replaceProgress: [])
            XCTFail("允许跨库提交预览")
        } catch BookTransferError.changed {}
    }

    func testPDFAndEPUBTransferPreservesLocationsAndOmitsProgressExcerpt() async throws {
        let a = try library(), b = try library()
        let urls = try await DemoFixtureBuilder.buildAll()
        defer { try? FileManager.default.removeItem(at: urls[0].deletingLastPathComponent()) }
        let importer = BookImporter(paths: a.paths, database: a.database)
        let pdf = try await importer.importFile(at: urls[2])
        let epub = try await importer.importFile(at: urls[1], buildSearchIndex: false)
        let page = ReadingLocator.pdf(PDFLocator(pageIndex: 0, progression: 0))
        let rect = PDFRect(x: 0.1, y: 0.5, width: 0.4, height: 0.05)
        try a.database.addHighlight(Highlight(bookId: pdf.id, locator: page, quote: "星河", pdfRects: [rect]))
        let json = #"{"href":"OEBPS/chapter1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2,"totalProgression":0.1},"text":{"highlight":"私有片段"}}"#
        let anchor = ReadingLocator.epub(data: Data(json.utf8))
        try a.database.saveProgress(bookId: epub.id, locator: anchor, progression: 0.1)
        let out = try await a.exportSelection([.init(book: pdf, mode: .withData, highlights: true),
                                               .init(book: epub, mode: .withData, progress: true)])
        let preview = try await b.previewTransfer(out.url)
        let summary = try await b.applyTransfer(preview, selected: Set(preview.items.map(\.id)), replaceProgress: [])
        XCTAssertTrue(summary.contains("新增 2"), summary)
        let doc = try XCTUnwrap(b.database.book(hash: pdf.fileHash))
        XCTAssertEqual(try b.database.highlights(bookId: doc.id).first?.pdfRects, [rect])
        let novel = try XCTUnwrap(b.database.book(hash: epub.fileHash))
        let progress = try XCTUnwrap(b.database.loadProgress(bookId: novel.id))
        XCTAssertEqual(progress.progression, 0.1)
        XCTAssertFalse(String(decoding: progress.locator.epubData, as: UTF8.self).contains("私有片段"))
        try b.database.clearSearchIndex()
        let again = try await b.previewTransfer(out.url)
        XCTAssertTrue(again.items.allSatisfy { $0.unavailableReason == nil })
        var invalid = try await b.database.exportTransferRecords(for: doc, progress: false, bookmarks: false, highlights: true)
        invalid.highlights[0].pdfRects = [PDFRect(x: 0.8, y: 0, width: 0.4, height: 0.1)]
        do { try await b.database.mergeTransferRecords(invalid, into: doc); XCTFail("越界批注应拒绝") } catch {}
        XCTAssertEqual(try b.database.highlights(bookId: doc.id).count, 1)
    }

    func testTamperedArchiveAndPrivateModeAreRejected() async throws {
        let a = try library(), b = try library()
        let book = try await seed(a)
        let output = try await a.exportSelection([.init(book: book, mode: .withData, progress: true)])
        let dir = a.paths.root.appendingPathComponent("edit")
        let files = try await BookTransferArchive.unpack(output.url, into: dir)
        let records = try XCTUnwrap(files.first { $0.hasSuffix("records.json") })
        try Data("{}".utf8).write(to: dir.appendingPathComponent(records))
        let changed = a.paths.root.appendingPathComponent("changed.lrbook")
        try await BookTransferArchive.pack(directory: dir, to: changed)
        do { _ = try await b.previewTransfer(changed); XCTFail("篡改后仍通过") } catch {}
        XCTAssertEqual(try b.database.bookCount(), 0)
        try b.enterPrivateVault()
        do { _ = try await b.previewTransfer(output.url); XCTFail("不应进入普通导入") } catch BookTransferError.busy {}
        do { _ = try await b.exportSelection([.init(book: book)]); XCTFail("不应导出") } catch BookTransferError.busy {}
        b.lockPrivateVault()
    }
}
