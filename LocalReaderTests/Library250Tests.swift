import XCTest
import CryptoKit
@testable import LocalReader

@MainActor
final class Library250Tests: XCTestCase {
    private func makeEnv() throws -> AppEnvironment {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LR250-\(UUID().uuidString)")
        let paths = LibraryPaths(root: root)
        try paths.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try AppEnvironment(paths: paths, privateVaultStore: PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256)))
    }

    private func add(_ env: AppEnvironment, _ title: String, _ text: String) async throws -> Book {
        let url = env.paths.root.appendingPathComponent(title + ".txt")
        try Data(text.utf8).write(to: url)
        env.handleIncomingURL(url)
        for _ in 0..<500 where env.isImporting { try await Task.sleep(for: .milliseconds(20)) }
        return try XCTUnwrap(env.books.first { $0.title == title })
    }

    let body = "第一章 春日\n" + String(repeating: "夜雨初歇，桥下有鱼。🍃\n", count: 14)

    func testChapterRuleOnlyChangesSelectedBookAndSurvivesVaultMove() async throws {
        let env = try makeEnv()
        let a = try await add(env, "分章甲", String(repeating: body, count: 12))
        let b = try await add(env, "分章乙", body + "另一本")
        let original = try env.database.chapters(bookId: b.id)
        var config = TXTChapterRuleConfig()
        config.mode = .fixedLength
        config.fixedLength = 200
        let applied = await env.applyChapterRule(config, to: a)
        XCTAssertTrue(applied)
        XCTAssertEqual(env.chapterConfig(for: a.id), config)
        XCTAssertEqual(env.chapterConfig(for: b.id), .default)
        XCTAssertEqual(try env.database.chapters(bookId: b.id), original)
        let text = try TXTParser.normalizedText(contentsOf: env.readerFileURL(for: a))
        let expected = TXTChapterDetector.detect(in: text, config: config).chapters
        XCTAssertEqual(try env.database.chapters(bookId: a.id), expected)
        let moved = await env.moveBookToPrivate(bookId: a.id)
        XCTAssertTrue(moved)
        try env.enterPrivateVault()
        XCTAssertEqual(env.chapterConfig(for: a.id), config)
        XCTAssertEqual(try env.database.chapters(bookId: a.id), expected)
        env.lockPrivateVault()
    }

    func testUnchangedVaultSkipsSnapshotAndStaleWorkerCannotPublish() throws {
        let env = try makeEnv()
        let store = try PrivateVaultStore(paths: env.paths, key: SymmetricKey(size: .bits256))
        let session = try store.openSession()
        defer { session.closeAndCleanup() }
        try session.persist()
        let first = try Data(contentsOf: store.encryptedDatabaseURL)
        try session.persist()
        XCTAssertEqual(try Data(contentsOf: store.encryptedDatabaseURL), first)
        let generation = session.writeGeneration
        try session.database.clearSearchIndex()
        try session.database.dbQueue.write { db in
            try db.execute(sql: "CREATE TABLE dirty_test (value INTEGER)")
            try db.execute(sql: "INSERT INTO dirty_test VALUES (1)")
        }
        session.invalidateBackgroundWrites()
        try session.persistInBackground(generation: generation)
        XCTAssertEqual(try Data(contentsOf: store.encryptedDatabaseURL), first)
        try session.persistInBackground(generation: session.writeGeneration)
        XCTAssertNotEqual(try Data(contentsOf: store.encryptedDatabaseURL), first)
    }

    func testShareUpdateAndRestoreWithAnnotations() async throws {
        let env = try makeEnv()
        let old = try await add(env, "长夜", body)
        let newer = try await add(env, "长夜【更新】", body + "第二章 风\n新的章节。")
        let start = (body as NSString).range(of: "夜雨").location
        let fraction = Double(start) / Double(body.utf16.count)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: start, progression: fraction, absoluteUTF16: start))
        env.queueTXTProgress(bookId: old.id, locator: locator, value: fraction)
        env.flushTXTProgress()
        try env.database.addBookmark(Bookmark(bookId: old.id, locator: locator, title: "旧页"))
        try env.database.addHighlight(Highlight(bookId: old.id, locator: locator, quote: "夜雨", note: "摘录",
                                               txtRangeStart: start, txtRangeEnd: start + 2))
        try env.editLibrary { db in
            try db.setTags(["春天"], forBookId: old.id)
            try db.saveImportNotes([old.id: "小陈推荐"])
        }
        let scan = try await env.scanForMerges()
        let pair = try XCTUnwrap(scan.pairs.first { $0.kind == .update })
        let addition = try XCTUnwrap(pair.addition)
        let expectedAddition = "第二章 风\n新的章节。"
        XCTAssertEqual(addition.addedUTF16Count, expectedAddition.utf16.count)
        XCTAssertEqual(addition.excerpt, expectedAddition)
        XCTAssertEqual(addition.affectedChapterTitles, ["第二章 风"])
        XCTAssertFalse(addition.isExcerptTruncated)
        try await env.performMerge(.pair(pair))
        XCTAssertEqual(env.books.map(\.id), [newer.id])
        XCTAssertEqual(env.books.first?.importNote, "小陈推荐")
        XCTAssertEqual(env.tags(for: newer.id), ["春天"])
        XCTAssertEqual(env.highlights(for: newer.id).first?.note, "摘录")
        XCTAssertEqual(env.bookmarks(for: newer.id).first?.title, "旧页")
        XCTAssertEqual(env.mergedOriginals.map(\.id), [old.id])
        XCTAssertEqual(try env.database.searchBooks(query: "长夜").count, 1)
        let saved = try env.database.loadProgress(bookId: newer.id)
        guard case let .txt(txt)? = saved?.locator else { return XCTFail("进度缺失") }
        XCTAssertEqual(txt.currentAbsoluteUTF16, start)
        XCTAssertLessThan(txt.progression, fraction)
        try env.editLibrary { try $0.unarchive(old.id) }
        XCTAssertEqual(env.books.count, 2)
        XCTAssertEqual(env.highlights(for: old.id).count, 1)
        var changed = try XCTUnwrap(env.highlights(for: old.id).first)
        changed.note = "补充内容"
        try env.database.updateHighlight(changed)
        for pass in 0..<2 {
            let updated = try await env.scanForMerges()
            try await env.performMerge(.pair(XCTUnwrap(updated.pairs.first { $0.kind == .update })))
            XCTAssertEqual(env.highlights(for: newer.id).map(\.note).sorted(), ["摘录", "补充内容"].sorted())
            XCTAssertEqual(env.bookmarks(for: newer.id).count, 1)
            if pass == 0 { try env.editLibrary { try $0.unarchive(old.id) } }
        }
    }

    func testPrivateRewriteFailureLeavesLiveAndReopenedBookReadable() async throws {
        let env = try makeEnv()
        let source = try await add(env, "私密替换", body)
        let moved = await env.moveBookToPrivate(bookId: source.id)
        XCTAssertTrue(moved)
        try env.enterPrivateVault()
        let book = try XCTUnwrap(env.books.first)
        let fm = FileManager.default
        let url = env.paths.privateDatabaseURL
        let backup = env.paths.root.appendingPathComponent("saved")
        try fm.moveItem(at: url, to: backup)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        try Data([1]).write(to: url.appendingPathComponent("block"))
        let failed = await env.commitPermanentTXTReplace(book: book, find: "夜雨", replace: "清风", isRegex: false)
        XCTAssertNil(failed)
        XCTAssertEqual(try env.database.book(id: book.id)?.fileName, book.fileName)
        try fm.removeItem(at: url)
        try fm.moveItem(at: backup, to: url)
        env.lockPrivateVault()
        try env.enterPrivateVault()
        let restored = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try TXTParser.normalizedText(contentsOf: env.readerFileURL(for: restored)), body)
        let ok = await env.commitPermanentTXTReplace(book: restored, find: "夜雨", replace: "清风", isRegex: false)
        XCTAssertEqual(ok, 14)
        env.lockPrivateVault()
        try env.enterPrivateVault()
        let changed = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try TXTParser.normalizedText(contentsOf: env.readerFileURL(for: changed)),
                       body.replacingOccurrences(of: "夜雨", with: "清风"))
        env.lockPrivateVault()
    }

    func testDeletedHighlightRollsBackAndLegacyChapterSurvivesExport() async throws {
        let env = try makeEnv()
        let text = body + "\n第二章 晴天\n批注🍃正文\n" + body
        let book = try await add(env, "划线替换", text)
        let start = (text as NSString).range(of: "批注").location
        let chapter = try XCTUnwrap(env.database.chapters(bookId: book.id).last { $0.startUTF16 <= start })
        XCTAssertGreaterThan(chapter.startUTF16, 0)
        let fraction = Double(start) / Double(text.utf16.count)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: chapter.index, utf16Offset: start - chapter.startUTF16,
                                                    progression: fraction))
        try env.database.addBookmark(Bookmark(bookId: book.id, locator: locator, title: "旧书签"))
        try env.database.addHighlight(Highlight(bookId: book.id, locator: locator, quote: "批注", note: "原笔记",
                                               txtRangeStart: start, txtRangeEnd: start + 2))
        env.queueTXTProgress(bookId: book.id, locator: locator, value: fraction)
        env.flushTXTProgress()
        let blocked = await env.commitPermanentTXTReplace(book: book, find: "批注", replace: "", isRegex: false)
        XCTAssertNil(blocked)
        XCTAssertEqual(try env.database.book(id: book.id)?.fileHash, book.fileHash)
        XCTAssertEqual(env.highlights(for: book.id).first?.quote, "批注")
        let keyName = "autoIndexSearchOnImport"
        let previous = UserDefaults.standard.object(forKey: keyName)
        defer { UserDefaults.standard.set(previous, forKey: keyName) }
        UserDefaults.standard.set(false, forKey: keyName)
        let count = await env.commitPermanentTXTReplace(book: book, find: "夜雨", replace: "风", isRegex: false)
        XCTAssertGreaterThan(try env.database.searchSegmentCount(), 0)
        XCTAssertEqual(count, 28)
        let current = try XCTUnwrap(env.books.first)
        let records = try await env.database.exportTransferRecords(for: current, progress: true, bookmarks: true, highlights: true)
        XCTAssertNotNil(records.progress)
        guard case let .txt(saved)? = records.bookmarks.first?.locator else { return XCTFail() }
        XCTAssertEqual(saved.currentAbsoluteUTF16, start - 14)
        XCTAssertEqual(records.highlights.first?.note, "原笔记")
    }

    func testSingleBookSearchIndexBuildRebuildAndClearAreIsolated() async throws {
        let env = try makeEnv()
        let first = try await add(env, "索引甲", "第一章 开始\n云雀独有标记\n正文\n")
        let second = try await add(env, "索引乙", "第二章 开始\n海豚独有标记\n正文\n")
        try env.database.clearSearchIndex()
        env.reloadBooks()

        let firstResult = await env.rebuildSearchIndex(for: first)
        let firstCount = try XCTUnwrap(firstResult)
        XCTAssertGreaterThan(firstCount, 0)
        var firstStatus = env.searchIndexStatus(for: first.id)
        var secondStatus = env.searchIndexStatus(for: second.id)
        XCTAssertTrue(firstStatus.enabled)
        XCTAssertEqual(firstStatus.count, firstCount)
        XCTAssertFalse(secondStatus.enabled)
        XCTAssertEqual(secondStatus.count, 0)
        XCTAssertEqual(try env.database.searchContent(query: "云雀独有").map(\.bookId), [first.id])
        XCTAssertTrue(try env.database.searchContent(query: "海豚独有").isEmpty)

        let rebuilt = await env.rebuildSearchIndex(for: first)
        XCTAssertNotNil(rebuilt)
        XCTAssertEqual(env.searchIndexStatus(for: first.id).count, firstCount)
        XCTAssertEqual(env.searchIndexStatus(for: second.id).count, 0)
        let cleared = await env.clearSearchIndex(for: first)
        XCTAssertTrue(cleared)
        firstStatus = env.searchIndexStatus(for: first.id)
        XCTAssertFalse(firstStatus.enabled)
        XCTAssertEqual(firstStatus.count, 0)
        let secondResult = await env.rebuildSearchIndex(for: second)
        XCTAssertNotNil(secondResult)
        secondStatus = env.searchIndexStatus(for: second.id)
        XCTAssertTrue(secondStatus.enabled)
        XCTAssertGreaterThan(secondStatus.count, 0)
        XCTAssertTrue(try env.database.searchContent(query: "云雀独有").isEmpty)
        XCTAssertEqual(try env.database.searchContent(query: "海豚独有").map(\.bookId), [second.id])
    }

    func testSingleBookSearchIndexSurvivesPrivateVaultReopen() async throws {
        let env = try makeEnv()
        let source = try await add(env, "私密索引", "第一章 开始\n仅这本书可检索\n正文\n")
        let moved = await env.moveBookToPrivate(bookId: source.id)
        XCTAssertTrue(moved)
        try env.enterPrivateVault()
        let book = try XCTUnwrap(env.books.first { $0.id == source.id })
        let count = await env.rebuildSearchIndex(for: book)
        let countValue = try XCTUnwrap(count)
        env.lockPrivateVault()
        try env.enterPrivateVault()
        var status = env.searchIndexStatus(for: book.id)
        XCTAssertTrue(status.enabled)
        XCTAssertEqual(status.count, countValue)
        let cleared = await env.clearSearchIndex(for: book)
        XCTAssertTrue(cleared)
        env.lockPrivateVault()
        try env.enterPrivateVault()
        status = env.searchIndexStatus(for: book.id)
        XCTAssertFalse(status.enabled)
        XCTAssertEqual(status.count, 0)
        env.lockPrivateVault()
    }

    func testPythonRegexPermanentReplacementUsesPreviewedDialect() async throws {
        let env = try makeEnv()
        let book = try await add(env, "Python替换", "前 星河 星河 后\n")
        let find = #"(?P<word>星河)\s+(?P=word)"#
        let replace = #"\g<word>"#
        let preview = try await env.previewRewriteInBackground(
            book: book, find: find, replace: replace, isRegex: true, dialect: .python
        )
        XCTAssertEqual(preview.matchCount, 1)
        let count = await env.commitPermanentTXTReplace(
            book: book, find: find, replace: replace, isRegex: true, dialect: .python
        )
        XCTAssertEqual(count, 1)
        let current = try XCTUnwrap(env.books.first { $0.id == book.id })
        let data = try Data(contentsOf: env.paths.fileURL(named: current.fileName))
        XCTAssertEqual(try TXTParser.decode(data: data), "前 星河 后\n")
    }

    func testSingleBookTXTIndexRebuildUsesCustomChapters() async throws {
        let env = try makeEnv()
        let unique = "独有锚点词九九"
        let chapterOne = "【第1幕】甲\n" + String(repeating: "山间薄雾缓缓升起，溪水绕过青石。\n", count: 12)
        let chapterTwo = "【第2幕】乙\n"
            + String(repeating: "林间风声轻轻吹过，落叶铺满小路。\n", count: 6)
            + unique + "\n"
            + String(repeating: "暮色降临灯火渐明，行人踏上归途。\n", count: 6)
        let book = try await add(env, "自定义分章索引", chapterOne + chapterTwo)
        if !env.searchIndexStatus(for: book.id).enabled {
            let initial = await env.rebuildSearchIndex(for: book)
            XCTAssertNotNil(initial)
        }
        XCTAssertTrue(env.searchIndexStatus(for: book.id).enabled)

        let config = TXTChapterRuleConfig(mode: .custom, customPattern: #"^【第[0-9]+幕】.*$"#)
        let revisionBefore = env.searchIndexRevision
        let applied = await env.applyChapterRule(config, to: book)
        XCTAssertTrue(applied)
        XCTAssertEqual(env.chapterConfig(for: book.id), config)
        XCTAssertEqual(env.searchIndexRevision, revisionBefore + 1)

        let rebuildCount = await env.rebuildSearchIndex(for: book)
        let count = try XCTUnwrap(rebuildCount)
        XCTAssertGreaterThan(count, 0)
        let text = try TXTParser.normalizedText(contentsOf: env.readerFileURL(for: book))
        let expectedChapters = TXTChapterDetector.detect(in: text, config: config).chapters
        let expectedSegments = TXTParser.makeSearchSegments(text: text, chapters: expectedChapters)
        XCTAssertEqual(expectedChapters.map(\.title), ["【第1幕】甲", "【第2幕】乙"])
        XCTAssertEqual(count, expectedSegments.count)
        XCTAssertEqual(env.searchIndexStatus(for: book.id).count, expectedSegments.count)

        for chapter in expectedChapters {
            let chapterHits = try env.database.searchContent(query: chapter.title, bookId: book.id)
            XCTAssertFalse(chapterHits.isEmpty)
            XCTAssertEqual(Set(chapterHits.map(\.title)), Set([chapter.title]))
        }
        let hits = try env.database.searchContent(query: unique, bookId: book.id)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.title, "【第2幕】乙")
        guard case let .txt(locator)? = hit.locator else { return XCTFail("缺少 TXT 定位") }
        let expectedOffset = (text as NSString).range(of: unique).location
        XCTAssertEqual(locator.currentAbsoluteUTF16, expectedOffset)
    }

    func testEmptySearchSegmentsKeepIndexDisabled() async throws {
        let env = try makeEnv()
        let book = try await add(env, "空索引", "第一章 开始\n正文\n")
        try env.database.replaceSearchSegments(bookId: book.id, segments: [])
        XCTAssertFalse(try env.database.shouldIndex(book.id))
        XCTAssertEqual(try env.database.searchSegmentCount(bookId: book.id), 0)
    }

    func testOversizeImportRejectedBeforeCopy() async throws {
        let env = try makeEnv()
        let url = env.paths.root.appendingPathComponent("oversized.txt")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(BatchImportService.maxBookFileSize) + 1)
        try handle.close()
        do {
            _ = try await BookImporter(paths: env.paths, database: env.database).importFile(at: url)
            XCTFail("应拒绝超大文件")
        } catch { XCTAssertTrue(error.localizedDescription.contains("512 MB")) }
        XCTAssertEqual(try env.database.bookCount(), 0)
    }

    func testArchiveBlocksTransferDuringPreviewAndApply() async throws {
        let env = try makeEnv()
        let old = try await add(env, "书籍原版", body)
        _ = try await add(env, "书籍新版", body + "续篇")
        let loc = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0))
        try env.database.addBookmark(Bookmark(bookId: old.id, locator: loc, title: "原版"))
        let file = try await env.exportSelection([.init(book: old, mode: .dataOnly, progress: false,
                                                        bookmarks: true, highlights: false, cover: false)])
        defer { file.cleanup() }
        let initial = try await env.previewTransfer(file.url)
        let id = try XCTUnwrap(initial.items.first?.id)
        let scan = try await env.scanForMerges()
        try await env.performMerge(.pair(XCTUnwrap(scan.pairs.first { $0.kind == .update })))
        let result = try await env.applyTransfer(initial, selected: [id], replaceProgress: [])
        XCTAssertTrue(result.contains("失败 1"), result)
        do {
            let url = env.paths.root.appendingPathComponent("书籍原版.txt")
            _ = try await BookImporter(paths: env.paths, database: env.database).importFile(at: url)
            XCTFail("应提示已归档")
        } catch { XCTAssertTrue(error.localizedDescription.contains("重新放回书架")) }
        let after = try await env.previewTransfer(file.url)
        XCTAssertTrue(after.items.first?.unavailableReason?.contains("放回书架") == true)
    }

    func testTransferRecordBudgetAndCardLayout() throws {
        let mb: Int64 = 1024 * 1024
        XCTAssertEqual(try BookTransferService.recordBytes(32 * mb, adding: 32 * mb), 64 * mb)
        XCTAssertThrowsError(try BookTransferService.recordBytes(64 * mb, adding: 1))
        let long = try XCTUnwrap(QuoteCardRenderer.renderCard(quote: String(repeating: "长句\n", count: 40),
            note: String(repeating: "笔记\n", count: 30), bookTitle: String(repeating: "长书名", count: 40), author: "作者"))
        XCTAssertGreaterThan(long.size.height, 4600)
        XCTAssertNil(QuoteCardRenderer.renderCard(quote: String(repeating: "长句\n", count: 400),
                                                  note: nil, bookTitle: "书名", author: "作者"))
    }

    func testReadingSlicesAcrossMidnightAndPause() throws {
        let env = try makeEnv()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 25)))
        var timer = ActiveReadingTimer()
        timer.startOrResume(at: midnight.addingTimeInterval(-120))
        timer.pause(at: midnight.addingTimeInterval(60))
        timer.startOrResume(at: midnight.addingTimeInterval(7200))
        let end = midnight.addingTimeInterval(7260)
        let duration = timer.finish(at: end)
        for isPrivate in [false, true] {
            env.recordReadingSession(bookId: "test", durationSeconds: duration, units: 7, completed: false,
                                     date: end, calendar: cal, privateBook: isPrivate, active: timer.activeIntervals)
        }
        let stats = env.fetchReadingStats(now: end, calendar: cal)
        XCTAssertEqual(stats.todayDurationSeconds, 240)
        XCTAssertEqual(stats.totalDurationSeconds, 480)
        XCTAssertEqual(stats.totalUnits, 14)
        XCTAssertEqual(stats.hourlyDurationSeconds[23], 120)
        XCTAssertEqual(stats.hourlyDurationSeconds[0], 60)
        XCTAssertEqual(stats.hourlyDurationSeconds[2], 60)
        XCTAssertEqual(stats.hourlyDurationSeconds[1] ?? 0, 0)
    }

    func testDuplicateDifferentEncodingAndStalePreview() async throws {
        let env = try makeEnv()
        _ = try await add(env, "副本甲", body)
        _ = try await add(env, "副本乙", "\u{FEFF}" + body.replacingOccurrences(of: "\n", with: "\r\n"))
        let scan = try await env.scanForMerges()
        let pair = try XCTUnwrap(scan.pairs.first { $0.kind == .duplicate })
        try env.database.updateBookMetadata(id: pair.source.id, title: "已改名", author: "")
        do { try await env.performMerge(.pair(pair)); XCTFail("应拒绝失效预览") } catch {}
        XCTAssertTrue(try env.database.archivedIDs().isEmpty)
        env.reloadBooks()
        let refresh = try await env.scanForMerges()
        try await env.performMerge(.pair(XCTUnwrap(refresh.pairs.first)))
        XCTAssertEqual(env.books.count, 1)
    }

    func testNoticeAndTitleReviewInVault() async throws {
        let key = "askImportNote"
        let previous = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(previous, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        let env = try makeEnv()
        try env.enterPrivateVault()
        let old = try await add(env, "《长夜》【悬疑】【完结】", body)
        _ = try await add(env, old.title, body)
        XCTAssertEqual(env.noteQueue, [old.id])
        let change = try XCTUnwrap(TitleSuggestion.parse(old))
        XCTAssertEqual(change.title, "长夜")
        XCTAssertEqual(change.suffixes, ["悬疑", "完结"])
        try env.editLibrary { db in
            try db.setTags(["原有"], forBookId: old.id)
            try db.applyTitles([change], addTags: true)
            try db.saveImportNotes([old.id: "朋友推荐"])
        }
        env.lockPrivateVault()
        XCTAssertTrue(env.noteQueue.isEmpty)
        XCTAssertTrue(env.books.isEmpty)
        try env.enterPrivateVault()
        let book = try XCTUnwrap(env.books.first)
        XCTAssertEqual(book.importNote, "朋友推荐")
        XCTAssertEqual(book.title, "长夜")
        XCTAssertEqual(Set(env.tags(for: old.id)), ["原有", "悬疑", "完结"])
        XCTAssertNil(TitleSuggestion.parse(book))
        let moved = await env.moveBookOutOfPrivate(bookId: book.id)
        XCTAssertTrue(moved)
        env.lockPrivateVault()
        XCTAssertEqual(env.books.first?.importNote, "朋友推荐")
        XCTAssertEqual(Set(env.tags(for: old.id)), ["原有", "悬疑", "完结"])
    }

    func testOrderedTXTJoinAndNoImplicitDeletion() async throws {
        let env = try makeEnv()
        let a = try await add(env, "第一卷", body)
        let b = try await add(env, "第二卷", "第二章 湖\n风吹荷叶。")
        try await env.performMerge(.join([b, a], "合订本"))
        XCTAssertEqual(env.books.count, 3)
        let joined = try XCTUnwrap(env.books.first { $0.title == "合订本" })
        XCTAssertEqual(try TXTParser.normalizedText(contentsOf: env.readerFileURL(for: joined)), "第二章 湖\n风吹荷叶。\n\n" + body)
        XCTAssertFalse(MergeScan.extends(body, body + " \n"))
        XCTAssertFalse(MergeScan.extends(body, "其他" + body))
        do { try await env.performMerge(.join([a, a], "重复")); XCTFail("不能重复拼接同一卷") } catch {}
        XCTAssertEqual(env.books.count, 3)
    }

    func testPossibleDuplicateNeverCopiesLocationsOrResurfacesWhenMovingTarget() async throws {
        let env = try makeEnv()
        let first = try await add(env, "版本", body)
        let second = try await add(env, "《版本》", "前言不同。" + body)
        let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0))
        try env.database.addBookmark(Bookmark(bookId: second.id, locator: locator, title: "不要迁移"))
        let scan = try await env.scanForMerges()
        let possible = try XCTUnwrap(scan.pairs.first { $0.kind == .possible })
        XCTAssertEqual(possible.source.id, second.id)
        try await env.performMerge(.pair(possible))
        XCTAssertTrue(env.bookmarks(for: first.id).isEmpty)
        XCTAssertEqual(try env.database.totalAnnotationCount(), 0)
        let moved = await env.moveBookToPrivate(bookId: first.id)
        XCTAssertTrue(moved)
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertEqual(env.mergedOriginals.map(\.id), [second.id])
    }

    func testLockThresholdAndClockRollback() {
        let t = Date()
        XCTAssertTrue(VaultAutoLockPolicy.shouldLock(backgroundedAt: t, now: t, timeout: 0))
        XCTAssertFalse(VaultAutoLockPolicy.shouldLock(backgroundedAt: t, now: t + 29, timeout: 30))
        XCTAssertTrue(VaultAutoLockPolicy.shouldLock(backgroundedAt: t, now: t + 30, timeout: 30))
        XCTAssertTrue(VaultAutoLockPolicy.shouldLock(backgroundedAt: t, now: t - 1, timeout: 30))
    }

    func testScrollCheckpointCannotOvertakeExitSave() async throws {
        let env = try makeEnv()
        let book = try await add(env, "后台进度", body)
        let first = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 10, progression: 0.1, absoluteUTF16: 10))
        let final = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 50, progression: 0.5, absoluteUTF16: 50))
        env.database.checkpointTXTScroll(bookId: book.id, locator: first, progression: 0.1)
        XCTAssertEqual(try env.database.loadProgress(bookId: book.id)?.locator, first)
        for _ in 0..<15 { env.database.checkpointTXTScroll(bookId: book.id, locator: first, progression: 0.1) }
        env.queueTXTProgress(bookId: book.id, locator: final, value: 0.5)
        env.flushTXTProgress()
        XCTAssertEqual(try env.database.loadProgress(bookId: book.id)?.locator, final)
        XCTAssertEqual(env.books.first?.progression, 0.5)
    }

    func testLongPressAndAutoScrollSelectionGuard() async throws {
        XCTAssertTrue(TXTPageTap.isShortTap(duration: 0.08, hasSelection: false))
        XCTAssertFalse(TXTPageTap.isShortTap(duration: 0.6, hasSelection: false))
        XCTAssertFalse(TXTPageTap.isShortTap(duration: 0.08, hasSelection: true))
        let env = try makeEnv()
        let book = try await add(env, "选字", String(repeating: body, count: 25))
        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .verticalScroll
        let center = ReaderCommandCenter()
        let vc = try TXTReaderViewController(fileURL: env.readerFileURL(for: book), chapters: [],
            initialLocator: nil, preferences: prefs, center: center,
            onProgress: { _, _, _, _ in }, onSelection: { _ in }, onToggleChrome: {})
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = vc
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        vc.view.layoutIfNeeded()
        for _ in 0..<100 where vc.debugVerticalText.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
        let scroll = try XCTUnwrap(vc.view.subviews.compactMap { $0 as? UITextView }.first { !$0.isHidden })
        let start = scroll.contentOffset.y
        for _ in 0..<120 { XCTAssertTrue(center.smoothScroll(by: 0.1)) }
        XCTAssertEqual(scroll.contentOffset.y - start, 12, accuracy: 0.5)
        scroll.selectedRange = NSRange(location: 13, length: 1)
        let y = scroll.contentOffset.y
        XCTAssertFalse(center.smoothScroll(by: 1))
        XCTAssertFalse(center.stepPage(by: 1))
        XCTAssertEqual(scroll.contentOffset.y, y)
        XCTAssertEqual(scroll.selectedRange.length, 1)
    }

    func testShelfPrivateThumbnailReuseAndInvalidation() async throws {
        let env = try makeEnv()
        let book = try await add(env, "Cover", body)
        let store = try PrivateVaultStore(paths: env.paths, key: SymmetricKey(size: .bits256))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 90)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
        }
        let path = try store.writeEncryptedCover(data: XCTUnwrap(image.jpegData(compressionQuality: 0.9)))
        let cache = ShelfCoverCache(store: store)
        let key = ShelfCoverCache.Key(path: path, url: nil, recipe: nil, title: book.title,
                                      author: book.author, night: false, scope: cache.id)
        let first = await cache.load(key, book: book)
        XCTAssertNotNil(first)
        let second = await cache.load(key, book: book)
        XCTAssertTrue(first === second)
        cache.invalidate()
        let stale = await cache.load(key, book: book)
        XCTAssertNil(stale)
    }

    func testCurlReleaseAndRollback() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        for forward in [true, false] {
            for target: CGFloat in [0, 1] {
                let view = TXTPageCurlTransitionView(frame: window.bounds, underView: nil,
                    frontView: UIView(), backView: UIView(), forward: forward, paperBackColor: .white, isDark: false)
                window.rootViewController?.view.addSubview(view)
                view.applyProgress(0.4)
                let start = CACurrentMediaTime()
                var completions = 0
                view.animate(to: target, duration: 0.15) { completions += 1 }
                for _ in 0..<100 where completions == 0 { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertGreaterThan(CACurrentMediaTime() - start, 0.12)
                XCTAssertEqual(completions, 1)
                XCTAssertEqual(view.progress, target, accuracy: 0.01)
                view.cancel()
            }
        }
    }

    func testTapCurlDrawsIntermediateFramesInBothDirections() async throws {
        let env = try makeEnv()
        let book = try await add(env, "卷页", String(repeating: body, count: 15))
        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .pageCurl
        let center = ReaderCommandCenter()
        let vc = try TXTReaderViewController(fileURL: env.readerFileURL(for: book), chapters: [],
            initialLocator: nil, preferences: prefs, center: center,
            onProgress: { _, _, _, _ in }, onSelection: { _ in }, onToggleChrome: {})
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = vc
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        vc.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        for _ in 0..<100 where vc.debugNativeCurlController == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pvc = try XCTUnwrap(vc.debugNativeCurlController)
        XCTAssertEqual(vc.debugPageContainerView.frame, vc.view.bounds)
        XCTAssertGreaterThan(vc.debugTextViewFrameInContainer.minY, 0)
        XCTAssertLessThan(vc.debugTextViewFrameInContainer.width, vc.view.bounds.width)
        XCTAssertEqual(pvc.transitionStyle, .pageCurl)
        XCTAssertTrue(pvc.isDoubleSided)
        let original = vc.debugVisibleOriginalOffset
        for delta in [1, -1] {
            let start = CACurrentMediaTime()
            XCTAssertTrue(center.stepPage(by: delta))
            if !UIAccessibility.isReduceMotionEnabled {
                XCTAssertFalse(pvc.view.isHidden)
            }
            let setup = CACurrentMediaTime() - start
            for _ in 0..<300 where !pvc.view.isHidden {
                try await Task.sleep(for: .milliseconds(10))
            }
            print("Curl delta=\(delta) setup_ms=\(setup * 1000) hidden_after_ms=\((CACurrentMediaTime() - start) * 1000)")
            XCTAssertTrue(pvc.view.isHidden)
        }
        XCTAssertEqual(original, vc.debugVisibleOriginalOffset)
    }

    func testTXTPagedModesUseFullScreenPageContainerWithEmbeddedChrome() async throws {
        let env = try makeEnv()
        let book = try await add(env, "状态栏", String(repeating: body, count: 12))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        defer { previous?.makeKey() }
        for mode in [PageTurnMode.pageCurl, .coverSmooth, .slide, .instant] {
            var prefs = ReaderPreferences()
            prefs.pageTurnMode = mode
            prefs.showReaderHeader = true
            prefs.showReaderFooter = true
            let vc = try TXTReaderViewController(
                fileURL: env.readerFileURL(for: book),
                chapters: [],
                initialLocator: nil,
                preferences: prefs,
                center: ReaderCommandCenter(),
                onProgress: { _, _, _, _ in },
                onSelection: { _ in },
                onToggleChrome: {},
                bookTitle: book.title,
                chromeVisible: false
            )
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = vc
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            vc.view.layoutIfNeeded()
            for _ in 0..<150 where vc.debugPageCount == 0 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(vc.debugPageCount, 0, "mode \(mode.rawValue) should paginate")
            XCTAssertEqual(vc.debugPageContainerView.frame, vc.view.bounds, "mode \(mode.rawValue)")
            XCTAssertFalse(vc.debugPageStatusChromeView.isHidden, "mode \(mode.rawValue)")
            let chrome = try XCTUnwrap(vc.debugPageStatusChromeView as? TXTPageStatusChromeView)
            XCTAssertFalse(chrome.headerLabel.isHidden, "mode \(mode.rawValue) header should show")
            XCTAssertFalse((chrome.headerLabel.text ?? "").isEmpty)
            XCTAssertFalse(chrome.footerTimeLabel.isHidden, "mode \(mode.rawValue) footer time should show")
            XCTAssertFalse(chrome.footerProgressLabel.isHidden, "mode \(mode.rawValue) footer progress should show")
            XCTAssertFalse((chrome.footerProgressLabel.text ?? "").isEmpty)

            var headerHidden = prefs
            headerHidden.showReaderHeader = false
            vc.update(preferences: headerHidden)
            XCTAssertTrue(chrome.headerLabel.isHidden, "mode \(mode.rawValue) header should hide")
            XCTAssertFalse(chrome.footerTimeLabel.isHidden, "mode \(mode.rawValue) footer should stay visible")

            var footerHidden = prefs
            footerHidden.showReaderFooter = false
            vc.update(preferences: footerHidden)
            XCTAssertFalse(chrome.headerLabel.isHidden, "mode \(mode.rawValue) header should stay visible")
            XCTAssertTrue(chrome.footerTimeLabel.isHidden, "mode \(mode.rawValue) footer time should hide")
            XCTAssertTrue(chrome.footerProgressLabel.isHidden, "mode \(mode.rawValue) footer progress should hide")

            vc.update(preferences: prefs)
            XCTAssertFalse(chrome.headerLabel.isHidden)
            XCTAssertFalse(chrome.footerTimeLabel.isHidden)
            vc.update(chromeVisible: true)
            XCTAssertTrue(chrome.headerLabel.isHidden, "chromeVisible 展开菜单时应隐藏页眉")
            XCTAssertTrue(chrome.footerTimeLabel.isHidden, "chromeVisible 展开菜单时应隐藏页脚时间")
            XCTAssertTrue(chrome.footerProgressLabel.isHidden, "chromeVisible 展开菜单时应隐藏页脚进度")
            vc.update(chromeVisible: false)
            XCTAssertFalse(chrome.headerLabel.isHidden)
            XCTAssertFalse(chrome.footerTimeLabel.isHidden)
        }
    }

    func testInteractiveCoverAndSlideDragKeepsTransformAndCenterThroughLayout() async throws {
        let env = try makeEnv()
        let book = try await add(env, "拖动翻页", String(repeating: body, count: 18))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        for mode in [PageTurnMode.coverSmooth, .slide] {
            var prefs = ReaderPreferences()
            prefs.pageTurnMode = mode
            let vc = try TXTReaderViewController(
                fileURL: env.readerFileURL(for: book),
                chapters: [],
                initialLocator: nil,
                preferences: prefs,
                center: ReaderCommandCenter(),
                onProgress: { _, _, _, _ in },
                onSelection: { _ in },
                onToggleChrome: {}
            )
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = vc
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKey()
            }
            vc.view.layoutIfNeeded()
            for _ in 0..<150 where vc.debugPageCount < 2 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(vc.debugPageCount, 1, "mode \(mode.rawValue) should have a next page")
            let container = vc.debugPageContainerView
            let width = vc.view.bounds.width
            let origin = vc.debugCurrentPageIndex
            let settledCenter = container.center
            XCTAssertEqual(container.transform, .identity, "mode \(mode.rawValue)")

            // 起始页向左拖动 45% 屏宽，模拟进入交互翻页并处于非 identity transform。
            let translation = CGPoint(x: -width * 0.45, y: 0)
            vc.debugDriveInteractivePan(
                state: .began,
                translation: translation,
                velocity: CGPoint(x: -520, y: 0)
            )
            XCTAssertTrue(vc.debugIsInteractiveDragging, "mode \(mode.rawValue)")
            XCTAssertNotEqual(container.transform, .identity, "mode \(mode.rawValue) should apply drag transform")
            let dragTransform = container.transform
            let dragCenter = container.center
            XCTAssertEqual(dragCenter.x, settledCenter.x, accuracy: 0.5, "mode \(mode.rawValue)")
            XCTAssertEqual(dragCenter.y, settledCenter.y, accuracy: 0.5, "mode \(mode.rawValue)")

            // 插入快照后主动触发布局：不得重置 transform，也不得改写在拖动中的 center。
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()
            XCTAssertEqual(container.transform, dragTransform, "layout must keep drag transform for \(mode.rawValue)")
            XCTAssertEqual(container.center.x, dragCenter.x, accuracy: 0.5, "mode \(mode.rawValue)")
            XCTAssertEqual(container.center.y, dragCenter.y, accuracy: 0.5, "mode \(mode.rawValue)")

            // 松手提交翻页，动画结束后 transform 回归 identity 且切到目标页。
            vc.debugDriveInteractivePan(
                state: .ended,
                translation: translation,
                velocity: CGPoint(x: -520, y: 0)
            )
            for _ in 0..<150 where vc.debugHasActivePageAnimation {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(vc.debugHasActivePageAnimation, "mode \(mode.rawValue) animation should settle")
            XCTAssertEqual(container.transform, .identity, "mode \(mode.rawValue) transform should reset after release")
            XCTAssertEqual(container.center.x, settledCenter.x, accuracy: 0.5, "mode \(mode.rawValue)")
            XCTAssertEqual(container.center.y, settledCenter.y, accuracy: 0.5, "mode \(mode.rawValue)")
            XCTAssertEqual(vc.debugCurrentPageIndex, origin + 1, "mode \(mode.rawValue) should commit to target page")
        }
    }

    func testNativeCurlDoubleSidedDataSourceInterleavesBackPages() async throws {
        let env = try makeEnv()
        let book = try await add(env, "双面", String(repeating: body, count: 15))
        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .pageCurl
        let vc = try TXTReaderViewController(
            fileURL: env.readerFileURL(for: book),
            chapters: [],
            initialLocator: nil,
            preferences: prefs,
            center: ReaderCommandCenter(),
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = vc
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        vc.view.layoutIfNeeded()
        for _ in 0..<150 where vc.debugNativeCurlController == nil || vc.debugPageCount < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pvc = try XCTUnwrap(vc.debugNativeCurlController)
        XCTAssertGreaterThan(vc.debugPageCount, 1)
        let front0 = try XCTUnwrap(pvc.viewControllers?.first as? TXTNativeCurlLeafViewController)
        XCTAssertEqual(front0.pageIndex, 0)
        XCTAssertFalse(front0.isBack)

        let back0 = try XCTUnwrap(vc.pageViewController(pvc, viewControllerAfter: front0) as? TXTNativeCurlLeafViewController)
        XCTAssertEqual(back0.pageIndex, 0)
        XCTAssertTrue(back0.isBack)
        let front1 = try XCTUnwrap(vc.pageViewController(pvc, viewControllerAfter: back0) as? TXTNativeCurlLeafViewController)
        XCTAssertEqual(front1.pageIndex, 1)
        XCTAssertFalse(front1.isBack)

        let backBefore = try XCTUnwrap(vc.pageViewController(pvc, viewControllerBefore: front1) as? TXTNativeCurlLeafViewController)
        XCTAssertEqual(backBefore.pageIndex, 0)
        XCTAssertTrue(backBefore.isBack)
        let frontAgain = try XCTUnwrap(vc.pageViewController(pvc, viewControllerBefore: backBefore) as? TXTNativeCurlLeafViewController)
        XCTAssertEqual(frontAgain.pageIndex, 0)
        XCTAssertFalse(frontAgain.isBack)

        XCTAssertNil(vc.pageViewController(pvc, viewControllerBefore: front0))
        let last = vc.debugPageCount - 1
        let lastFront = TXTNativeCurlLeafViewController(
            pageIndex: last,
            isBack: false,
            image: nil,
            backgroundColor: .white,
            isDark: false
        )
        XCTAssertNil(vc.pageViewController(pvc, viewControllerAfter: lastFront))
        let lastBack = TXTNativeCurlLeafViewController(
            pageIndex: last,
            isBack: true,
            image: nil,
            backgroundColor: .white,
            isDark: false
        )
        XCTAssertNil(vc.pageViewController(pvc, viewControllerAfter: lastBack))
    }
}

extension Library250Tests {
    private func edition(_ n: Int) -> String { "《云山纪》整理01_\(n)章连载_作品作者：青石" }
    private func novel(_ n: Int) -> String {
        (1...n).map { "第\($0)章 雨\n" + String(repeating: "青山夜雨，流水入江。\n", count: 32) }.joined()
    }

    func testSerial17Shelf() async throws {
        let env = try makeEnv()
        let old = try await add(env, edition(17), "          " + edition(17) + "\n" + novel(17))
        let new = try await add(env, edition(18), "          " + edition(18) + "\n" + novel(18))
        for i in 1...15 { _ = try await add(env, "散文\(i)", String(repeating: "游记\(i)篇", count: 8 + i)) }
        XCTAssertEqual(env.books.count, 17)
        let result = try await env.scanForMerges()
        print("LR32 PROBE shelf=\(env.books.count) matches=\(result.pairs.count) skipped=\(result.skipped)")
        let pair = try XCTUnwrap(result.pairs.first { $0.source.id == old.id && $0.target.id == new.id && $0.kind == .update })
        try await env.performMerge(.pair(pair))
        XCTAssertEqual(env.mergedOriginals.map(\.id), [old.id])
    }

    func testElevenMoves() async throws {
        let env = try makeEnv()
        var ids = [String]()
        let core = novel(32)
        for i in 1...12 {
            let b = try await add(env, "游记\(i)", "卷\(i)\n" + String(repeating: core, count: 5))
            if i <= 11 { ids.append(b.id) }
        }
        let normal = env.database
        let indexed = try normal.searchSegmentCount()
        try env.enterPrivateVault()
        let start = Date()
        let ok = await env.batchMoveBooksToPrivate(ids: ids)
        print("LR32 PROBE eleven seconds=\(Date().timeIntervalSince(start)) bytesEach=\(core.utf8.count*5) indexed=\(indexed) fts=\(normal.ftsEnabled)")
        XCTAssertTrue(ok)
        XCTAssertEqual(try normal.bookCount(), 1)
        XCTAssertEqual(Set(env.books.map(\.id)), Set(ids))
        env.lockPrivateVault()
        try env.enterPrivateVault()
        XCTAssertEqual(Set(env.books.map(\.id)), Set(ids))
        XCTAssertEqual(try normal.searchSegmentCount() + env.database.searchSegmentCount(), indexed)
    }
}

extension Library250Tests {
    func testHeaderShiftPreservesNotesInBothPaths() async throws {
        for scan in [false, true] {
            let env = try makeEnv()
            let old = edition(9) + "\n" + novel(9)
            let new = edition(10) + "\n" + novel(10)
            let book = try await add(env, edition(9), old)
            let start = (old as NSString).range(of: "流水").location
            let fraction = Double(start) / Double(old.utf16.count)
            let locator = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0,
                                                       progression: fraction, absoluteUTF16: start))
            env.saveProgress(bookId: book.id, locator: locator, progression: fraction)
            try env.database.addBookmark(Bookmark(bookId: book.id, locator: locator, title: "旧页"))
            try env.database.addHighlight(Highlight(bookId: book.id, locator: locator, quote: "流水",
                                                    txtRangeStart: start, txtRangeEnd: start + 2))
            let target: Book
            if scan {
                target = try await add(env, edition(10), new)
                let results = try await env.scanForMerges()
                let pair = try XCTUnwrap(results.pairs.first)
                XCTAssertTrue(pair.headerChanged)
                let addition = try XCTUnwrap(pair.addition)
                XCTAssertEqual(
                    addition.addedUTF16Count,
                    novel(10).utf16.count - novel(9).utf16.count
                )
                XCTAssertTrue(addition.affectedChapterTitles.contains("第10章 雨"))
                XCTAssertGreaterThanOrEqual(addition.affectedChapterCount, 1)
                XCTAssertTrue(addition.excerpt.contains("第10章 雨"))
                try await env.performMerge(.pair(pair))
            } else {
                let url = env.paths.root.appendingPathComponent(edition(10) + ".txt")
                try Data(new.utf8).write(to: url)
                let choice = try await env.reviewTXT(book, incomingURL: url)
                XCTAssertEqual(choice.preview?.comparison.appendStart, old.utf16.count + 1)
                target = try await env.commitTXT(choice)
            }
            let mark = try XCTUnwrap(env.highlights(for: target.id).first)
            XCTAssertEqual(mark.txtRangeStart, start + 1)
            XCTAssertEqual(mark.txtRangeEnd, start + 3)
            guard case let .txt(saved)? = try env.database.loadProgress(bookId: target.id)?.locator,
                  case let .txt(bookmark)? = env.bookmarks(for: target.id).first?.locator else { return XCTFail() }
            XCTAssertEqual(saved.currentAbsoluteUTF16, start + 1)
            XCTAssertEqual(bookmark.currentAbsoluteUTF16, start + 1)
            XCTAssertEqual(try env.database.book(id: target.id)?.txtAppendStartUTF16, old.utf16.count + 1)
        }
    }

    func testEditedSerialIsHintOnly() async throws {
        let env = try makeEnv()
        let a = try await add(env, edition(17), edition(17) + "\n" + novel(17))
        let incoming = edition(18) + "\n" + novel(18).replacingOccurrences(of: "流水", with: "溪水")
        let url = env.paths.root.appendingPathComponent("外部.txt")
        try Data(incoming.utf8).write(to: url)
        let choice = try await env.reviewTXT(a, incomingURL: url)
        XCTAssertNil(choice.preview)
        XCTAssertTrue(choice.comparison.changedLine?.contains("18章") == true)
        _ = try await add(env, edition(18), incoming)
        let scan = try await env.scanForMerges()
        XCTAssertEqual(scan.pairs.map(\.kind), [.possible])
        XCTAssertEqual(DuplicateBookDetector.displayTitle(edition(18)), "云山纪")
    }

    func testMoveSnapshotFailureKeepsOrdinaryBooks() async throws {
        let env = try makeEnv()
        let a = try await add(env, "春", body)
        let b = try await add(env, "秋", body + "秋雨")
        let normal = env.database
        try env.enterPrivateVault()
        let url = env.paths.privateDatabaseURL
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.moveItem(at: url, to: env.paths.root.appendingPathComponent("initial.enc"))
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data([0]).write(to: url.appendingPathComponent("block"))
        let moved = await env.batchMoveBooksToPrivate(ids: [a.id, b.id])
        XCTAssertFalse(moved)
        XCTAssertTrue(env.books.isEmpty)
        XCTAssertEqual(try normal.bookCount(), 2)
        for book in [a,b] {
            XCTAssertEqual(try BookImporter.sha256Hex(of: env.paths.fileURL(named: book.fileName)), book.fileHash)
        }
        XCTAssertNil(env.vaultMoveStep)
    }
}

extension Library250Tests {
    func testRejectChapterTextCounterAndIgnoreChangedBannerForDiscovery() async throws {
        let line = "第一章 春天\n作者更新至第17章\n"
        XCTAssertNil(SerialHeader.alignment(line + novel(2), line.replacingOccurrences(of: "17", with: "18") + novel(3)))
        let env = try makeEnv()
        _ = try await add(env, "甲集", "短序\n" + novel(9))
        _ = try await add(env, "乙集", "长前言与改动\n" + novel(10))
        let scan = try await env.scanForMerges()
        XCTAssertEqual(scan.pairs.map(\.kind), [.possible])
    }

    func testMovePartialFailureKeepsMissingSourceRowAndOtherBooksReadable() async throws {
        let env = try makeEnv()
        let a = try await add(env, "春", body)
        let b = try await add(env, "秋", body + "秋雨")
        let normal = env.database
        try FileManager.default.removeItem(at: env.paths.fileURL(named: b.fileName))
        try env.enterPrivateVault()
        let moved = await env.batchMoveBooksToPrivate(ids: [a.id, b.id])
        XCTAssertFalse(moved)
        XCTAssertEqual(try normal.fetchBooks().map(\.id), [b.id])
        XCTAssertEqual(env.books.map(\.id), [a.id])
        env.lockPrivateVault()
        try env.enterPrivateVault()
        let retained = try XCTUnwrap(env.books.first)
        XCTAssertEqual(try BookImporter.sha256Hex(of: env.readerFileURL(for: retained)), a.fileHash)
    }
}
