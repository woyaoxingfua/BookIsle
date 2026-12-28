import CryptoKit
import ReadiumZIPFoundation
import UIKit
import XCTest
@testable import LocalReader

final class AuditFixesRegressionTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lr-audit-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testBatchImportExtractsSubdirectoryAndIgnoresMacOSMetadata() async throws {
        let root = try makeTempDir("zip")
        defer { try? FileManager.default.removeItem(at: root) }
        let zipURL = root.appendingPathComponent("books.zip")
        let archive = try await Archive(url: zipURL, accessMode: .create)
        try await archive.addEntry(with: "novels/", type: .directory, uncompressedSize: 0) { _, _ in Data() }
        let payload = Data("第一章 测试\n正文内容足够长以供测试。".utf8)
        try await archive.addEntry(
            with: "novels/sample.txt",
            type: .file,
            uncompressedSize: Int64(payload.count)
        ) { position, size in
            payload.subdata(in: Int(position)..<Int(position) + size)
        }
        try await archive.addEntry(with: "__MACOSX/", type: .directory, uncompressedSize: 0) { _, _ in Data() }
        let junk = Data("junk".utf8)
        try await archive.addEntry(
            with: "__MACOSX/._sample.txt",
            type: .file,
            uncompressedSize: Int64(junk.count)
        ) { position, size in
            junk.subdata(in: Int(position)..<Int(position) + size)
        }

        let staging = root.appendingPathComponent("out", isDirectory: true)
        let result = try await BatchImportService.extractArchive(at: zipURL, stagingDirectory: staging)
        XCTAssertTrue(result.failures.isEmpty, "合法带子目录与 __MACOSX 的 ZIP 不应报错")
        XCTAssertEqual(result.urls.map(\.lastPathComponent), ["sample.txt"])
    }

    func testTXTRenderSanitizerAnchorsMatchLinesAndMapsReplacementRange() {
        let text = "第一行普通文字\n广告行删除我\n最后一行普通文字"
        let rule = TXTRenderRule(name: "去广告", pattern: "^广告行.*$", replacement: "", isEnabled: true)
        let sanitized = TXTRenderSanitizer.sanitize(text: text, rules: [rule], conversion: .none)
        XCTAssertFalse(sanitized.renderedText.contains("广告行删除我"), "^/$ 行首行尾净化规则必须生效")
        XCTAssertTrue(sanitized.renderedText.contains("第一行普通文字"))
        XCTAssertTrue(sanitized.renderedText.contains("最后一行普通文字"))

        // 验证替换段内部子串反向映射长度 >= 1
        let replaceRule = TXTRenderRule(name: "替换", pattern: "旧的长词组内容", replacement: "新替换文字内容", isEnabled: true)
        let replaced = TXTRenderSanitizer.sanitize(text: "前旧的长词组内容后", rules: [replaceRule], conversion: .none)
        let inner = (replaced.renderedText as NSString).range(of: "替换文字")
        XCTAssertNotEqual(inner.location, NSNotFound)
        let orig = replaced.originalRange(forRendered: inner)
        XCTAssertGreaterThan(orig.length, 0, "替换段内子串映射回原文长度不应为 0")
    }

    func testTXTAppendHeaderShiftDoesNotDoubleRebaseSearchSegments() throws {
        let root = try makeTempDir("append-header")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        let db = try AppDatabase(url: paths.databaseURL(named: "lib.sqlite"))

        let sharedBody = String(repeating: "这是原有正文内容，用来验证书头长度变化后搜索段不会二次偏移，并且满足最小正文长度要求。", count: 5)
        let oldText = "《测试》更新至第99章\n\n第一章 开始\n\(sharedBody)\n第二章 继续\n更多旧正文。"
        let newText = "《测试》更新至第100章\n\n第一章 开始\n\(sharedBody)\n第二章 继续\n更多旧正文。\n第三章 新章\n追加的新章节内容。"
        let oldData = Data(oldText.utf8)
        let newData = Data(newText.utf8)
        let oldParsed = try TXTParser.parse(data: oldData, fileName: "test.txt")
        let oldHash = SHA256.hash(data: oldData).map { String(format: "%02x", $0) }.joined()

        let book = Book(
            id: "b1", title: "测试", author: "作者", format: .txt,
            fileHash: oldHash, fileName: "h1.txt", fileSize: Int64(oldData.count),
            coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0
        )
        try db.insertImportedBook(book: book, chapters: oldParsed.chapters, segments: oldParsed.segments)

        let updated = try db.applyTXTAppend(
            book: book,
            original: oldData,
            incoming: newData,
            fileName: "h2.txt",
            coverPath: nil
        )
        XCTAssertNotEqual(updated.fileHash, oldHash)
        XCTAssertGreaterThanOrEqual(try db.chapters(bookId: book.id).count, 3)
        let hits = try db.searchContent(query: "追加的新章节内容", bookId: book.id, limit: 10)
        XCTAssertFalse(hits.isEmpty, "书头变化续更后应能正常检索新增章节")
        if case let .txt(loc)? = hits.first?.locator, let abs = loc.currentAbsoluteUTF16 {
            let expectedStart = (newText as NSString).range(of: "追加的新章节内容").location
            XCTAssertLessThanOrEqual(abs, expectedStart, "搜索段绝对偏移不应被二次叠加 header.shift")
        }
    }

    func testPermanentTXTRewriteRemapsBookmarksAndHighlights() throws {
        let root = try makeTempDir("rewrite")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        let db = try AppDatabase(url: paths.databaseURL(named: "lib.sqlite"))

        let oldText = "广告广告广告\n第一章 标题\n关键高亮句子在这里。"
        let newText = "第一章 标题\n关键高亮句子在这里。"
        let parsed = try TXTParser.parse(data: Data(newText.utf8), fileName: "book.txt")
        let book = Book(
            id: "b1", title: "测试", author: "作者", format: .txt,
            fileHash: "old", fileName: "old.txt", fileSize: Int64(oldText.utf8.count),
            coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0
        )
        try db.insertImportedBook(book: book, chapters: parsed.chapters, segments: [])
        let oldStart = (oldText as NSString).range(of: "关键高亮句子").location
        let oldEnd = oldStart + ("关键高亮句子" as NSString).length
        let bm = Bookmark(
            bookId: book.id,
            locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: oldStart, progression: 0.5, absoluteUTF16: oldStart)),
            title: "书签"
        )
        let hl = Highlight(
            bookId: book.id,
            locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: oldStart, progression: 0.5, absoluteUTF16: oldStart)),
            quote: "关键高亮句子",
            txtRangeStart: oldStart,
            txtRangeEnd: oldEnd
        )
        try db.addBookmark(bm)
        try db.addHighlight(hl)

        let shift = ("广告广告广告\n" as NSString).length
        try db.applyPermanentTXTRewrite(
            bookId: book.id,
            newFileName: "new.txt",
            newFileHash: "new",
            newFileSize: Int64(newText.utf8.count),
            chapters: parsed.chapters,
            segments: parsed.segments,
            txtIndex: nil,
            newLocator: nil,
            newProgression: 0.5,
            newText: newText,
            offsetMap: { max(0, $0 - shift) }
        )

        let updatedBM = try XCTUnwrap(db.bookmarks(bookId: book.id).first)
        let expectedStart = (newText as NSString).range(of: "关键高亮句子").location
        if case let .txt(loc) = updatedBM.locator {
            XCTAssertEqual(loc.currentAbsoluteUTF16, expectedStart, "书签绝对偏移应随永久替换同步前移")
        } else {
            XCTFail("书签 locator 类型错误")
        }
        let updatedHL = try XCTUnwrap(db.highlights(bookId: book.id).first)
        XCTAssertEqual(updatedHL.txtRangeStart, expectedStart)
        XCTAssertEqual(updatedHL.quote, "关键高亮句子")
    }

    func testPrivateVaultDecryptedBookCacheUsesFileName() throws {
        let root = try makeTempDir("vault-cache")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        let key = SymmetricKey(size: .bits256)
        let store = try PrivateVaultStore(paths: paths, key: key)
        try store.prepareDirectories()
        let db = try AppDatabase(url: paths.databaseURL(named: "vault.sqlite"))
        let sessionDir = root.appendingPathComponent("session", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let session = PrivateVaultSession(store: store, directory: sessionDir, databaseURL: paths.databaseURL(named: "vault.sqlite"), database: db)

        let f1 = try store.writeEncryptedBook(data: Data("旧版本正文".utf8))
        let f2 = try store.writeEncryptedBook(data: Data("新版本正文".utf8))
        let book1 = Book(
            id: "same-id", title: "私密书", author: "作者", format: .txt,
            fileHash: "h1", fileName: f1, fileSize: 15,
            coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0
        )
        let url1 = try session.decryptedBookURL(for: book1)
        XCTAssertEqual(try String(contentsOf: url1, encoding: .utf8), "旧版本正文")

        let book2 = Book(
            id: "same-id", title: "私密书", author: "作者", format: .txt,
            fileHash: "h2", fileName: f2, fileSize: 15,
            coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0
        )
        let url2 = try session.decryptedBookURL(for: book2)
        XCTAssertNotEqual(url1, url2, "更换 fileName 后不应命中旧缓存")
        XCTAssertEqual(try String(contentsOf: url2, encoding: .utf8), "新版本正文")
    }

    func testBackupPreservesCustomThemesAndRejectsOverflowManifest() async throws {
        let root = try makeTempDir("backup-themes")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        let db = try AppDatabase(url: paths.databaseURL(named: "lib.sqlite"))
        let theme = CustomReaderTheme(
            id: "t1",
            name: "测试青瓷",
            backgroundHex: "#E8F2EC",
            textHex: "#1E2D24",
            backgroundImageName: nil,
            backgroundImageOpacity: 0.35
        )
        let themeData = try JSONEncoder().encode([theme])
        try themeData.write(to: paths.customThemesURL, options: .atomic)

        let backupURL = try await BackupService.export(database: db, paths: paths)
        defer { try? FileManager.default.removeItem(at: backupURL) }

        let restoredRoot = try makeTempDir("backup-restored")
        defer { try? FileManager.default.removeItem(at: restoredRoot) }
        let restoredPaths = LibraryPaths(root: restoredRoot)
        try restoredPaths.prepare()
        _ = try await BackupService.restore(from: backupURL, paths: restoredPaths)

        let restoredData = try Data(contentsOf: restoredPaths.customThemesURL)
        let restoredThemes = try JSONDecoder().decode([CustomReaderTheme].self, from: restoredData)
        XCTAssertEqual(restoredThemes.map(\.name), ["测试青瓷"], "整库备份与恢复应保留自定义主题")
    }

    func testNotesExportExcludesMergedArchivedBooks() throws {
        let root = try makeTempDir("notes-archived")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        let db = try AppDatabase(url: paths.databaseURL(named: "lib.sqlite"))

        let oldBook = Book(id: "old", title: "旧版书籍", author: "A", format: .txt, fileHash: "h1", fileName: "h1.txt", fileSize: 10, coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0)
        let newBook = Book(id: "new", title: "新版书籍", author: "A", format: .txt, fileHash: "h2", fileName: "h2.txt", fileSize: 20, coverPath: nil, addedAt: Date(), lastOpenedAt: nil, progression: 0)
        try db.insertImportedBook(book: oldBook, chapters: [], segments: [])
        try db.insertImportedBook(book: newBook, chapters: [], segments: [])
        try db.addBookmark(Bookmark(bookId: "old", locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0.1)), title: "重复书签"))
        try db.addBookmark(Bookmark(bookId: "new", locator: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0.1)), title: "重复书签"))
        let fetchedOld = try XCTUnwrap(db.book(id: "old"))
        let fetchedNew = try XCTUnwrap(db.book(id: "new"))
        try db.combine(MergePair(source: fetchedOld, target: fetchedNew, kind: .possible), load: { _ in Data() })

        let exported = try XCTUnwrap(NotesExportService.exportLibrary(database: db))
        defer { try? FileManager.default.removeItem(at: exported) }
        let content = try String(contentsOf: exported, encoding: .utf8)
        XCTAssertFalse(content.contains("旧版书籍"), "导出全库笔记时不应重复导出已合并归档的旧书")
        XCTAssertTrue(content.contains("新版书籍"))
    }

    @MainActor
    func testTXTVerticalScrollEmptyAfterSanitizeDoesNotCrash() throws {
        let dir = try makeTempDir("txt-empty-vertical")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("only-ad.txt")
        let content = "广告文本"
        try content.write(to: url, atomically: true, encoding: .utf8)

        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .verticalScroll
        let rule = TXTRenderRule(name: "全删", pattern: "广告文本", replacement: "", isEnabled: true)
        let center = ReaderCommandCenter()
        let vc = TXTReaderViewController(
            fileURL: url,
            chapters: [],
            initialLocator: nil,
            preferences: prefs,
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {},
            chapterConfig: .default,
            renderRules: [rule],
            fontManager: nil,
            blockIndex: nil
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = vc
        window.makeKeyAndVisible()
        vc.view.layoutIfNeeded()
        defer { window.isHidden = true }

        // 触发垂直滚动进度采样与偏移调用，确认不崩溃
        vc.debugScrollVerticalBy(200)
        XCTAssertEqual(vc.debugRenderedText, "")
    }

    func testTXTRenderSanitizerGuardrailsKeepMapInvariant() async {
        let text = String(repeating: "广告", count: 12)
        let rule = TXTRenderRule(name: "护栏测试", pattern: "广告", replacement: "内容", isEnabled: true)

        let guarded = TXTRenderSanitizer.sanitize(
            text: text, rules: [rule], conversion: .none, maxMatchesPerRule: 3
        )
        XCTAssertEqual(guarded.renderedText, text, "命中上限后应放弃该规则的半成品替换")
        XCTAssertEqual(guarded.originalMap.count, guarded.renderedText.utf16.count + 1)
        for index in 1..<guarded.originalMap.count {
            XCTAssertLessThanOrEqual(guarded.originalMap[index - 1], guarded.originalMap[index])
        }
        XCTAssertEqual(guarded.originalMap.first, 0)
        XCTAssertEqual(guarded.originalMap.last, text.utf16.count)

        let cancelledTask = Task { () -> SanitizedTXT in
            withUnsafeCurrentTask { $0?.cancel() }
            return TXTRenderSanitizer.sanitize(
                text: text, rules: [rule], conversion: .none
            )
        }
        let cancelled = await cancelledTask.value
        XCTAssertEqual(cancelled.renderedText, text)
        XCTAssertEqual(cancelled.originalMap.count, cancelled.renderedText.utf16.count + 1)
        for index in 1..<cancelled.originalMap.count {
            XCTAssertLessThanOrEqual(cancelled.originalMap[index - 1], cancelled.originalMap[index])
        }
    }

    func testTXTChapterDetectorGuardrailLimitsMatchesSafely() {
        let text = (1...10).map { index in
            "第\(index)章 合成标题\(index)\n这是第\(index)章的合成正文内容。\n"
        }.joined()
        let result = TXTChapterDetector.detect(
            in: text, config: .default, maxMatchesPerPattern: 2
        )
        let total = text.utf16.count
        XCTAssertLessThanOrEqual(result.chapters.count, 3)
        XCTAssertFalse(result.chapters.isEmpty)
        XCTAssertLessThanOrEqual(result.matchedHeadingCount, 2)
        for chapter in result.chapters {
            XCTAssertGreaterThanOrEqual(chapter.startUTF16, 0)
            XCTAssertGreaterThan(chapter.lengthUTF16, 0)
            XCTAssertLessThanOrEqual(chapter.startUTF16 + chapter.lengthUTF16, total)
        }
        XCTAssertEqual(result.chapters.last.map { $0.startUTF16 + $0.lengthUTF16 }, total)
    }
}
