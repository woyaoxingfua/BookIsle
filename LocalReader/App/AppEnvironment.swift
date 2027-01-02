import CryptoKit
import Foundation
import SwiftUI

@MainActor
final class AppEnvironment: ObservableObject {
    let paths: LibraryPaths
    let fontManager: CustomFontManager
    @Published private(set) var database: AppDatabase { didSet { latestTXTReviewID = nil } }
    @Published private(set) var mergedOriginals: [Book] = []
    @Published var noteQueue: [String] = []
    @Published var books: [Book] = []
    @Published private(set) var isPrivateMode = false
    @Published var preferences: ReaderPreferences {
        didSet { savePreferences() }
    }
    @Published var searchHits: [SearchHit] = []
    @Published var isImporting = false { didSet { finishPendingLockIfIdle() } }
    @Published var isExporting = false
    @Published var isRestoring = false
    @Published var importStatus: String?
    @Published var alertMessage: String?
    @Published var annotationRevision = 0
    @Published private(set) var searchIndexRevision = 0
    @Published var lastExportedBackup: URL?
    @Published private(set) var vaultMoveStep: Int?
    @Published var isVaultWorking = false { didSet { finishPendingLockIfIdle() } }
    @Published private(set) var customFonts: [CustomFontFace] = []
    @Published private(set) var txtRules = TXTRuleConfiguration()
    @Published private(set) var rulesRevision = 0
    @Published private(set) var collections: [BookCollection] = []
    @Published private(set) var collectionBookIDs: [String: Set<String>] = [:]
    @Published private(set) var bookTags: [String: [String]] = [:]
    @Published private(set) var allTags: [String] = []
    @Published private(set) var customThemes: [CustomReaderTheme] = []
    @Published private(set) var statsRevision = 0

    var activeCustomTheme: CustomReaderTheme? {
        guard let id = preferences.activeCustomThemeID else { return nil }
        return customThemes.first(where: { $0.id == id })
    }
    @Published var pendingVaultRestoreURL: URL?
    @Published var pendingVaultRestoreNeedsPassphrase = false
    @Published var privateReadingStatsMode: PrivateReadingStatsMode = .totalTimeOnly {
        didSet {
            UserDefaults.standard.set(privateReadingStatsMode.rawValue, forKey: "privateReadingStatsMode")
        }
    }

    private var normalDatabase: AppDatabase
    private var normalImporter: BookImporter
    private var cachedVaultStore: PrivateVaultStore?
    private var privateVaultStore: PrivateVaultStore? {
        if cachedVaultStore == nil, UIApplication.shared.isProtectedDataAvailable {
            cachedVaultStore = try? PrivateVaultStore(paths: paths)
        }
        return cachedVaultStore
    }
    private(set) var shelfCovers = ShelfCoverCache()
    private var privateSession: PrivateVaultSession? {
        didSet {
            shelfCovers.invalidate()
            shelfCovers = ShelfCoverCache(store: privateSession?.store)
        }
    }
    private var finishingSession: PrivateVaultSession?
    var vaultSessionID: UUID? { privateSession?.id }
    private var privateImporter: BookImporter?
    private var searchTask: Task<Void, Never>?
    private var privatePersistTask: Task<Void, Never>?
    /// Per-book render rules for private books stay in memory only and are
    /// discarded when leaving the private vault, so they can never leak into
    /// the normal library rules file or backups.
    private var privateBookRenderRules: [String: [TXTRenderRule]] = [:]

    var isLibraryBusy: Bool {
        isImporting || isExporting || isRestoring || isVaultWorking
    }

    private var activeImporter: BookImporter {
        if isPrivateMode, let privateImporter {
            return privateImporter
        }
        return normalImporter
    }

    init(paths: LibraryPaths? = nil, privateVaultStore: PrivateVaultStore? = nil) {
        let paths = paths ?? LibraryPaths()
        self.paths = paths
        self.fontManager = CustomFontManager(paths: paths)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTestReset") {
            try? paths.resetForTesting()
            UserDefaults.standard.removeObject(forKey: "readerPreferences")
            UserDefaults.standard.removeObject(forKey: "librarySortOption")
            UserDefaults.standard.removeObject(forKey: "libraryFilterOption")
            UserDefaults.standard.removeObject(forKey: "epubTypography.v1")
            UserDefaults.standard.removeObject(forKey: "epubFollowTXT")
            UserDefaults.standard.removeObject(forKey: "shelfAppearance.v1")
            UserDefaults.standard.removeObject(forKey: "privateReadingStatsMode")
            for key in ["askImportNote", "suffixAsTags", "vaultTimeoutSeconds", "vaultPromptOnReturn"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            VaultAuthService.deleteConfig()
            if privateVaultStore == nil {
                VaultKeychain.deleteData(account: VaultKeychain.vaultKeyAccount)
            }
        }
        #endif
        let defaults = UserDefaults.standard
        EPUBTypography.installDefaultIfNeeded(in: defaults)
        if
            let data = defaults.data(forKey: "readerPreferences"),
            let saved = try? JSONDecoder().decode(ReaderPreferences.self, from: data)
        {
            preferences = saved.clamped()
        } else {
            preferences = ReaderPreferences()
        }

        let initialDatabase: AppDatabase
        do {
            try paths.prepare()
            paths.cleanupStalePrivateSessions()
            let name = paths.activeDatabaseName()
            initialDatabase = try AppDatabase(url: paths.databaseURL(named: name))
        } catch {
            let fallbackName = "library.sqlite"
            let fallbackURL = paths.databaseURL(named: fallbackName)
            if let fallback = try? AppDatabase(url: fallbackURL) {
                initialDatabase = fallback
                try? paths.setActiveDatabaseName(fallbackName)
            } else {
                fatalError("无法打开本地数据库：\(error.localizedDescription)")
            }
        }
        database = initialDatabase
        normalDatabase = initialDatabase
        normalImporter = BookImporter(paths: paths, database: initialDatabase)
        if let privateVaultStore {
            self.cachedVaultStore = privateVaultStore
        } else {
            #if DEBUG && targetEnvironment(simulator)
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-uiTestReset") && args.contains("-uiTestVaultTimeout") {
                self.cachedVaultStore = try? PrivateVaultStore(paths: paths, key: SymmetricKey(size: .bits256))
            } else {
                self.cachedVaultStore = try? PrivateVaultStore(paths: paths)
            }
            #else
            self.cachedVaultStore = try? PrivateVaultStore(paths: paths)
            #endif
        }
        if let data = try? Data(contentsOf: paths.rulesURL),
           let decoded = try? JSONDecoder().decode(TXTRuleConfiguration.self, from: data)
        {
            txtRules = decoded
        } else {
            txtRules = TXTRuleConfiguration()
        }
        if let rawMode = UserDefaults.standard.string(forKey: "privateReadingStatsMode"),
           let mode = PrivateReadingStatsMode(rawValue: rawMode)
        {
            privateReadingStatsMode = mode
        } else {
            privateReadingStatsMode = .totalTimeOnly
        }
        customFonts = fontManager.reload()
        customThemes = CustomThemeStore.load(from: paths.customThemesURL)
        if TXTAppendFiles.recover(paths: paths, database: initialDatabase) > 0 {
            alertMessage = "有更新文件暂时无法核对，已保留待确认的文件。"
        }
        reloadBooks()
    }

    // MARK: - Library

    func reloadBooks() {
        do {
            let all = try database.fetchBooks()
            let archived = try database.archivedIDs()
            mergedOriginals = all.filter { archived.contains($0.id) }
            books = all.filter { !archived.contains($0.id) }
        } catch {
            books = []
            mergedOriginals = []
            alertMessage = "读取书架失败：\(error.localizedDescription)"
        }
        reloadCollections()
        reloadBookTags()
    }

    private func reloadBookTags() {
        do {
            bookTags = try database.allBookTags()
            allTags = try database.allUniqueTags()
        } catch {
            bookTags = [:]
            allTags = []
        }
    }

    func tags(for bookId: String) -> [String] {
        bookTags[bookId] ?? []
    }

    @discardableResult
    func setTags(_ tags: [String], for bookId: String) -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        isVaultWorking = isPrivateMode
        defer { if isPrivateMode { isVaultWorking = false } }
        do {
            try database.setTags(tags, forBookId: bookId)
            reloadBookTags()
            statsRevision += 1
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            return true
        } catch {
            alertMessage = "保存标签失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Custom themes

    @discardableResult
    func saveCustomTheme(_ theme: CustomReaderTheme, activate: Bool = true) -> Bool {
        var next = customThemes
        if let idx = next.firstIndex(where: { $0.id == theme.id }) {
            next[idx] = theme
        } else {
            next.append(theme)
        }
        do {
            try CustomThemeStore.save(next, to: paths.customThemesURL)
            customThemes = next
            let kept = Set(next.compactMap(\.backgroundImageName))
            CustomThemeStore.removeUnusedImages(keeping: kept, in: paths.themesDir)
            if activate {
                var prefs = preferences
                prefs.activeCustomThemeID = theme.id
                preferences = prefs
            }
            return true
        } catch {
            alertMessage = "保存主题失败：\(error.localizedDescription)"
            return false
        }
    }

    func deleteCustomTheme(id: String) {
        let next = customThemes.filter { $0.id != id }
        do {
            try CustomThemeStore.save(next, to: paths.customThemesURL)
            customThemes = next
            let kept = Set(next.compactMap(\.backgroundImageName))
            CustomThemeStore.removeUnusedImages(keeping: kept, in: paths.themesDir)
            if preferences.activeCustomThemeID == id {
                var prefs = preferences
                prefs.activeCustomThemeID = nil
                preferences = prefs
            }
        } catch {
            alertMessage = "删除主题失败：\(error.localizedDescription)"
        }
    }

    func importThemeBackgroundImage(from url: URL) -> String? {
        do {
            return try CustomThemeStore.importBackgroundImage(from: url, into: paths.themesDir)
        } catch {
            alertMessage = "导入背景图片失败：\(error.localizedDescription)"
            return nil
        }
    }

    func themeBackgroundImageURL(for theme: CustomReaderTheme) -> URL? {
        guard let name = theme.backgroundImageName, LibraryPaths.isSafeFileName(name) else { return nil }
        let url = paths.themesDir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func reloadCollections() {
        do {
            let loaded = try database.collections()
            var mapping: [String: Set<String>] = [:]
            for collection in loaded {
                mapping[collection.id] = try database.bookIDs(inCollection: collection.id)
            }
            collections = loaded
            collectionBookIDs = mapping
        } catch {
            alertMessage = "读取合集失败：\(error.localizedDescription)"
        }
    }

    func reloadAfterBookImport() {
        let existing = Set(books.map(\.id))
        reloadBooks()
        if UserDefaults.standard.bool(forKey: "askImportNote") {
            noteQueue.append(contentsOf: books.map(\.id).filter { !existing.contains($0) })
        }
    }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        isImporting = true
        importStatus = urls.count == 1 ? "正在导入《\(urls[0].deletingPathExtension().lastPathComponent)》…" : "正在导入 \(urls.count) 个文件…"
        let importer = self.activeImporter
        let importingPrivate = isPrivateMode
        let origin = vaultSessionID
        Task.detached(priority: .userInitiated) {
            var failures: [String] = []
            var importedCount = 0
            var addedIDs: [String] = []
            var duplicateCount = 0
            var duplicateTitles: [String] = []
            for url in urls {
                guard await MainActor.run(body: { self.vaultSessionID == origin }) else { break }
                do {
                    let autoIndex = BookImporter.indexNewBooks
                    let outcome = try await importer.importFileWithOutcome(at: url, buildSearchIndex: autoIndex)
                    if outcome.isNew {
                        importedCount += 1
                        addedIDs.append(outcome.book.id)
                    } else {
                        duplicateCount += 1
                        duplicateTitles.append(outcome.book.title)
                    }
                } catch {
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            await MainActor.run { [importedCount, duplicateCount, duplicateTitles, failures, addedIDs] in
                self.isImporting = false
                guard self.vaultSessionID == origin else { return }
                self.importStatus = nil
                if importingPrivate {
                    _ = self.persistPrivateVaultIfNeeded(showError: false)
                }
                self.reloadBooks()
                if UserDefaults.standard.bool(forKey: "askImportNote") {
                    self.noteQueue.append(contentsOf: addedIDs)
                }
                if importedCount > 0 || duplicateCount > 0 {
                    let suffix = importingPrivate ? "（私密库）" : ""
                    if importedCount > 0 && duplicateCount > 0 {
                        self.importStatus = "已导入 \(importedCount) 个文件，\(duplicateCount) 个已在书库中\(suffix)"
                    } else if importedCount > 0 {
                        self.importStatus = "已导入 \(importedCount) 个文件\(suffix)"
                    } else if duplicateCount == 1 {
                        self.importStatus = "已在书库中：《\(duplicateTitles.first ?? "")》\(suffix)"
                    } else {
                        self.importStatus = "已在书库中：\(duplicateCount) 个文件\(suffix)"
                    }
                    self.scheduleStatusClear()
                }
                if !failures.isEmpty {
                    self.alertMessage = failures.joined(separator: "\n")
                }
            }
        }
    }

    func handleIncomingURL(_ url: URL) {
        if ["lrbackup", "lrvault"].contains(url.pathExtension.lowercased()) {
            // RootView routes backup files to Settings for inspection and confirmation.
            return
        } else if url.pathExtension.lowercased() == "zip" {
            importArchive(url)
        } else {
            importFiles([url])
        }
    }

    // MARK: - Batch import (folder / ZIP)

    private enum BatchImportSource {
        case folder(URL)
        case archive(URL)
    }

    func importFolder(_ url: URL) {
        startBatchImport(.folder(url))
    }

    func importArchive(_ url: URL) {
        startBatchImport(.archive(url))
    }

    private func startBatchImport(_ source: BatchImportSource) {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        isImporting = true
        importStatus = "正在扫描批量导入内容…"
        let importer = self.activeImporter
        let importingPrivate = isPrivateMode
        let origin = vaultSessionID
        let stagingRoot = paths.importWorkspace(privateMode: importingPrivate, batch: true)
        Task.detached(priority: .userInitiated) {
            let sourceURL: URL
            switch source {
            case let .folder(url): sourceURL = url
            case let .archive(url): sourceURL = url
            }
            let accessing = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if accessing { sourceURL.stopAccessingSecurityScopedResource() }
                try? FileManager.default.removeItem(at: stagingRoot)
            }
            var failures: [String] = []
            var bookURLs: [URL] = []
            do {
                switch source {
                case let .folder(url):
                    let collected = BatchImportService.collectBookFiles(inFolder: url)
                    bookURLs = collected.urls
                    failures.append(contentsOf: collected.failures)
                case let .archive(url):
                    await MainActor.run { if self.vaultSessionID == origin { self.importStatus = "正在解压并校验 ZIP…" } }
                    let extracted = try await BatchImportService.extractArchive(
                        at: url,
                        stagingDirectory: stagingRoot
                    )
                    bookURLs = extracted.urls
                    failures.append(contentsOf: extracted.failures)
                }
            } catch {
                await MainActor.run {
                    self.isImporting = false
                    guard self.vaultSessionID == origin else { return }
                    self.importStatus = nil
                    self.alertMessage = "批量导入失败：\(error.localizedDescription)"
                }
                return
            }

            var importedCount = 0
            var addedIDs: [String] = []
            var duplicateCount = 0
            var duplicateTitles: [String] = []
            let bookCount = bookURLs.count
            for (index, bookURL) in bookURLs.enumerated() {
                guard await MainActor.run(body: {
                    guard self.vaultSessionID == origin else { return false }
                    self.importStatus = "正在导入 \(index + 1)/\(bookCount)：\(bookURL.lastPathComponent)"
                    return true
                }) else { break }
                do {
                    let outcome = try await importer.importFileWithOutcome(at: bookURL, buildSearchIndex: BookImporter.indexNewBooks)
                    if outcome.isNew {
                        importedCount += 1
                        addedIDs.append(outcome.book.id)
                    } else {
                        duplicateCount += 1
                        duplicateTitles.append(outcome.book.title)
                    }
                } catch {
                    failures.append("\(bookURL.lastPathComponent)：\(error.localizedDescription)")
                }
            }

            await MainActor.run { [importedCount, duplicateCount, duplicateTitles, failures, addedIDs] in
                self.isImporting = false
                guard self.vaultSessionID == origin else { return }
                self.importStatus = nil
                if importingPrivate {
                    _ = self.persistPrivateVaultIfNeeded(showError: false)
                }
                self.reloadBooks()
                if UserDefaults.standard.bool(forKey: "askImportNote") {
                    self.noteQueue.append(contentsOf: addedIDs)
                }
                if importedCount > 0 || duplicateCount > 0 {
                    let suffix = importingPrivate ? "（私密库）" : ""
                    if importedCount > 0 && duplicateCount > 0 {
                        self.importStatus = "批量导入完成：新增 \(importedCount) 个，跳过重复 \(duplicateCount) 个\(suffix)"
                    } else if importedCount > 0 {
                        self.importStatus = "批量导入完成：已导入 \(importedCount) 个文件\(suffix)"
                    } else if duplicateCount == 1 {
                        self.importStatus = "已在书库中：《\(duplicateTitles.first ?? "")》\(suffix)"
                    } else {
                        self.importStatus = "已在书库中：\(duplicateCount) 个文件\(suffix)"
                    }
                    self.scheduleStatusClear()
                } else if failures.isEmpty {
                    self.importStatus = "未找到 TXT、EPUB 或 PDF 文件"
                    self.scheduleStatusClear()
                }
                if !failures.isEmpty {
                    let preview = failures.prefix(6).joined(separator: "\n")
                    let extra = failures.count > 6 ? "\n… 另有 \(failures.count - 6) 项" : ""
                    self.alertMessage = preview + extra
                }
            }
        }
    }

    /// Keep the current session intact until the replacement encrypted
    /// database is durable. Nothing below the publish point may throw.
    private func commitPrivateDeletion(_ selected: [Book]) throws {
        guard let session = privateSession, session.database === database else {
            throw LibraryError.privateVault("请重新打开书库。")
        }
        try PrivateTXTAppend.recover(in: session)
        let candidate = try session.store.openSession(copying: session)
        var committed = false
        defer { if !committed { candidate.closeAndCleanup() } }
        let targets = try selected.map { expected -> Book in
            guard let current = try candidate.database.book(id: expected.id),
                  current.fileHash == expected.fileHash, current.fileName == expected.fileName else {
                throw LibraryError.privateVault("书籍已经变化，请重新选择。")
            }
            return current
        }
        try candidate.database.deleteBooks(ids: targets.map(\.id))
        let remaining = try candidate.database.fetchBooks()
        let files = Set(remaining.map { $0.fileName.lowercased() })
        let covers = Set(remaining.compactMap { $0.coverPath?.lowercased() })
        try candidate.persist()
        committed = true
        privatePersistTask?.cancel()
        searchTask?.cancel()
        searchHits = []
        privateSession = candidate
        database = candidate.database
        privateImporter = BookImporter(paths: paths, database: database, privateVault: session.store)
        session.closeAndCleanup()
        annotationRevision += 1

        func retire(_ name: String?, in directory: URL, keeping referenced: Set<String>) {
            guard let name, LibraryPaths.isSafeFileName(name), !referenced.contains(name.lowercased()) else { return }
            let url = directory.appendingPathComponent(name)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { return }
            try? FileManager.default.removeItem(at: url)
        }
        for book in targets {
            privateBookRenderRules.removeValue(forKey: book.id)
            retire(book.fileName, in: session.store.filesDir, keeping: files)
            retire(book.coverPath, in: session.store.coversDir, keeping: covers)
        }
    }

    @discardableResult
    func updateBookMetadata(bookId: String, title: String, author: String) -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            alertMessage = "书名不能为空。"
            return false
        }
        isVaultWorking = isPrivateMode
        defer { if isPrivateMode { isVaultWorking = false } }
        do {
            try database.updateBookMetadata(id: bookId, title: trimmedTitle, author: author)
            reloadBooks()
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            return true
        } catch {
            alertMessage = "更新书籍信息失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func setBookPinned(bookId: String, pinned: Bool) -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        isVaultWorking = isPrivateMode
        defer { if isPrivateMode { isVaultWorking = false } }
        do {
            try database.setBookPinned(id: bookId, pinned: pinned)
            reloadBooks()
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            return true
        } catch {
            alertMessage = "更新置顶状态失败：\(error.localizedDescription)"
            return false
        }
    }

    func deleteBook(_ book: Book) {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        do {
            guard let current = try database.book(id: book.id),
                  current.fileName == book.fileName,
                  current.fileHash == book.fileHash else {
                throw LibraryError.importFailed("书籍已经变化，请重新选择。")
            }
            let book = current
            if isPrivateMode {
                try commitPrivateDeletion([book])
            } else {
                try database.deleteBook(id: book.id)
                if let coverURL = paths.coverURL(named: book.coverPath) {
                    try? FileManager.default.removeItem(at: coverURL)
                }
                if let fileURL = paths.safeFileURL(named: book.fileName) {
                    try? FileManager.default.removeItem(at: fileURL)
                }
                if txtRules.bookRenderRules.removeValue(forKey: book.id) != nil {
                    saveRuleConfiguration()
                    rulesRevision += 1
                }
            }
            reloadBooks()
        } catch {
            alertMessage = "删除失败：\(error.localizedDescription)"
        }
    }

    #if DEBUG
    func seedDemoLibraryIfNeeded() async {
        guard books.isEmpty else { return }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiTestReaderGestures"), args.contains("-uiTestReset") {
            let file = paths.stagingDir.appendingPathComponent("长按选字.txt")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                let text = "第一章 海岸\n" + String(repeating: "潮声经过灯塔，海风穿过森林，长长的石阶一直通向山顶。", count: 260)
                try Data(text.utf8).write(to: file)
                _ = try await activeImporter.importFile(at: file)
                reloadBooks()
            } catch { alertMessage = error.localizedDescription }
            return
        }
        if args.contains("-uiTestGallery"), args.contains("-uiTestReset") {
            var layout = ShelfAppearance(mode: .wall)
            layout.style.columns = 3
            layout.style.progress = .hidden
            UserDefaults.standard.set(layout.data, forKey: "shelfAppearance.v1")
            do {
                let drafts = try await DemoFixtureBuilder.shelfCovers(in: paths.stagingDir, importer: activeImporter)
                if args.contains("-uiTestManyBooks") {
                    for i in 1...33 {
                        let file = paths.stagingDir.appendingPathComponent("书架样本\(i).txt")
                        defer { try? FileManager.default.removeItem(at: file) }
                        try Data("测试书架第\(i)本\n正文内容。".utf8).write(to: file)
                        _ = try await activeImporter.importFile(at: file)
                    }
                }
                try await applyCoverDrafts(drafts, in: database)
            } catch { alertMessage = error.localizedDescription }
            return
        }
        guard let urls = try? await DemoFixtureBuilder.buildAll() else { return }
        let importer = self.activeImporter
        _ = await Task.detached(priority: .userInitiated) {
            for url in urls {
                _ = try? await importer.importFile(at: url)
            }
        }.value
        reloadBooks()
        if ProcessInfo.processInfo.arguments.contains("-uiTestVaultTimeout"),
           ProcessInfo.processInfo.arguments.contains("-uiTestReset") {
            UserDefaults.standard.set(0, forKey: "vaultTimeoutSeconds")
            UserDefaults.standard.set(true, forKey: "vaultPromptOnReturn")
        }
        if ProcessInfo.processInfo.arguments.contains("-uiTestOrganization"),
           ProcessInfo.processInfo.arguments.contains("-uiTestReset"),
           let sample = books.first(where: { $0.format == .txt }),
           let url = try? readerFileURL(for: sample), let text = try? TXTParser.normalizedText(contentsOf: url) {
            UserDefaults.standard.set(true, forKey: "askImportNote")
            let incoming = paths.stagingDir.appendingPathComponent("《山海小记》【连载】.txt")
            try? (text + "\n第四章 夏夜\n外部分享的更新。").write(to: incoming, atomically: true, encoding: .utf8)
            handleIncomingURL(incoming)
        }
    }
    #endif

    func markOpened(_ book: Book, at date: Date = Date()) {
        try? database.markOpened(bookId: book.id, at: date)
        if let index = books.firstIndex(where: { $0.id == book.id }) {
            books[index].lastOpenedAt = date
        }
        if isPrivateMode {
            _ = persistPrivateVaultIfNeeded(showError: false)
        }
    }

    private var pendingTXT: (owner: AppDatabase, id: String, locator: ReadingLocator, value: Double)?
    private var progressWriter: Task<Void, Never>?

    func queueTXTProgress(bookId: String, locator: ReadingLocator, value: Double) {
        if let pendingTXT, pendingTXT.id != bookId { flushTXTProgress() }
        pendingTXT = (database, bookId, locator, value)
        guard progressWriter == nil else { return }
        progressWriter = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard let self else { return }
            if !isPrivateMode, preferences.pageTurnMode == .verticalScroll,
               let item = pendingTXT, item.owner === normalDatabase, item.value < 1 {
                // Keep the underlying shelf from sorting and laying out every few
                // lines. Publish its progress at a panel, background or exit flush.
                normalDatabase.checkpointTXTScroll(bookId: item.id, locator: item.locator, progression: item.value)
                progressWriter = nil
            } else {
                flushTXTProgress()
            }
        }
    }

    func flushTXTProgress() {
        progressWriter?.cancel()
        progressWriter = nil
        defer { pendingTXT = nil }
        guard let item = pendingTXT, item.owner === database else { return }
        saveProgress(bookId: item.id, locator: item.locator, progression: item.value)
    }

    func saveProgress(bookId: String, locator: ReadingLocator, progression: Double) {
        do {
            try database.saveProgress(
                bookId: bookId,
                locator: locator,
                progression: progression,
                markOpened: false
            )
            if let index = books.firstIndex(where: { $0.id == bookId }) {
                books[index].progression = min(max(progression, 0), 1)
                if progression == 1, case .txt = locator { books[index].txtAppendStartUTF16 = nil }
            }
            if isPrivateMode {
                schedulePrivateVaultPersist()
            }
        } catch {
            // Progress is persisted on every page turn; avoid interrupting reading
            // for a transient write failure.
        }
    }

    func resetProgress(bookId: String) {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        do {
            try database.resetProgress(bookId: bookId)
            if isPrivateMode {
                _ = persistPrivateVaultIfNeeded()
            }
            reloadBooks()
        } catch {
            alertMessage = "重置阅读进度失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Search

    func updateSearch(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchHits = []
            return
        }
        let database = self.database
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            let hits = await Task.detached(priority: .userInitiated) { () -> [SearchHit] in
                let titleHits = (try? database.searchBooks(query: trimmed)) ?? []
                let contentHits = (try? database.searchContent(query: trimmed)) ?? []
                return titleHits + contentHits
            }.value
            guard !Task.isCancelled else { return }
            self?.searchHits = hits
        }
    }

    // MARK: - Annotations

    func bookmarks(for bookId: String) -> [Bookmark] {
        (try? database.bookmarks(bookId: bookId)) ?? []
    }

    func highlights(for bookId: String) -> [Highlight] {
        (try? database.highlights(bookId: bookId)) ?? []
    }

    func addBookmark(bookId: String, locator: ReadingLocator, title: String, excerpt: String) {
        let bookmark = Bookmark(
            bookId: bookId,
            locator: locator,
            title: title.isEmpty ? "书签" : title,
            excerpt: excerpt
        )
        do {
            try database.addBookmark(bookmark)
            annotationRevision += 1
            if isPrivateMode {
                _ = persistPrivateVaultIfNeeded()
            }
        } catch {
            alertMessage = "添加书签失败：\(error.localizedDescription)"
        }
    }

    func deleteBookmark(id: String) {
        do {
            try database.deleteBookmark(id: id)
            annotationRevision += 1
            if isPrivateMode {
                _ = persistPrivateVaultIfNeeded()
            }
        } catch {
            alertMessage = "删除书签失败：\(error.localizedDescription)"
        }
    }

    func addHighlight(
        bookId: String,
        locator: ReadingLocator,
        quote: String,
        color: HighlightColor,
        note: String,
        txtRangeStart: Int?,
        txtRangeEnd: Int?,
        pdfRects: [PDFRect]?,
        style: HighlightStyle = .highlight,
        pdfStartPage: Int? = nil,
        pdfStartCharOffset: Int? = nil,
        pdfEndPage: Int? = nil,
        pdfEndCharOffset: Int? = nil,
        pdfPageRects: [PDFPageRect]? = nil
    ) {
        let highlight = Highlight(
            bookId: bookId,
            locator: locator,
            quote: quote,
            color: color,
            note: note,
            txtRangeStart: txtRangeStart,
            txtRangeEnd: txtRangeEnd,
            pdfRects: pdfRects,
            style: style,
            pdfStartPage: pdfStartPage,
            pdfStartCharOffset: pdfStartCharOffset,
            pdfEndPage: pdfEndPage,
            pdfEndCharOffset: pdfEndCharOffset,
            pdfPageRects: pdfPageRects
        )
        do {
            try database.addHighlight(highlight)
            annotationRevision += 1
            if isPrivateMode {
                _ = persistPrivateVaultIfNeeded()
            }
        } catch {
            alertMessage = "保存划线失败：\(error.localizedDescription)"
        }
    }

    func updateHighlight(_ highlight: Highlight) {
        var copy = highlight
        copy.updatedAt = Date()
        do {
            try database.updateHighlight(copy)
            annotationRevision += 1
            if isPrivateMode {
                _ = persistPrivateVaultIfNeeded()
            }
        } catch {
            alertMessage = "更新笔记失败：\(error.localizedDescription)"
        }
    }

    func deleteHighlight(id: String) {
        do {
            try database.deleteHighlight(id: id)
            annotationRevision += 1
            if isPrivateMode {
                _ = persistPrivateVaultIfNeeded()
            }
        } catch {
            alertMessage = "删除划线失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Backup

    func exportBackup(
        includePrivateVault: Bool = false,
        privateOnly: Bool = false,
        privatePassphrase: String? = nil
    ) async -> URL? {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return nil
        }
        let origin = vaultSessionID
        guard includePrivateVault == isPrivateMode, !privateOnly || includePrivateVault else { return nil }
        if includePrivateVault {
            guard origin != nil, privateVaultStore != nil,
                  let privatePassphrase, privatePassphrase.count >= 4,
                  persistPrivateVaultIfNeeded() else { return nil }
        }
        isExporting = true
        defer { isExporting = false }
        let database = self.normalDatabase
        let paths = self.paths
        let vault = includePrivateVault ? privateVaultStore : nil
        let passphrase = privatePassphrase
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                if privateOnly, let vault, let passphrase {
                    return try await BackupService.exportPrivateOnly(privateVault: vault, privatePassphrase: passphrase)
                }
                return try await BackupService.export(
                    database: database,
                    paths: paths,
                    includePrivateVault: includePrivateVault,
                    privateVault: vault,
                    privatePassphrase: passphrase
                )
            }.value
            guard origin == vaultSessionID else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            lastExportedBackup = url
            return url
        } catch {
            guard origin == vaultSessionID else { return nil }
            alertMessage = "导出备份失败：\(error.localizedDescription)"
            return nil
        }
    }

    func restoreBackup(from url: URL, privatePassphrase: String? = nil) async -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        let privateOnly = url.pathExtension.lowercased() == "lrvault"
        let includesVault = privateOnly || privatePassphrase != nil
        guard includesVault == isPrivateMode, finishingSession == nil else {
            alertMessage = "当前无法恢复，请检查书架状态后重试。"
            return false
        }
        if includesVault {
            guard let privatePassphrase, !privatePassphrase.isEmpty,
                  privateVaultStore != nil else { return false }
            lockPrivateVault()
            guard finishingSession == nil else { return false }
        }
        searchTask?.cancel()
        isRestoring = true
        defer { isRestoring = false }
        let paths = self.paths
        let vault = privateVaultStore
        do {
            if privateOnly, let vault, let privatePassphrase {
                try await Task.detached(priority: .userInitiated) {
                    try await BackupService.restorePrivateOnly(from: url, privateVault: vault, privatePassphrase: privatePassphrase)
                }.value
                importStatus = "已恢复备份"
                scheduleStatusClear()
                return true
            }
            let newName = try await Task.detached(priority: .userInitiated) {
                try await BackupService.restore(
                    from: url,
                    paths: paths,
                    privateVault: vault,
                    privatePassphrase: privatePassphrase
                )
            }.value
            let newDatabase = try AppDatabase(url: paths.databaseURL(named: newName))
            let oldDatabase = self.normalDatabase
            self.normalDatabase = newDatabase
            database = newDatabase
            normalImporter = BookImporter(paths: paths, database: newDatabase)
            privateSession = nil
            privateImporter = nil
            noteQueue.removeAll()
            isPrivateMode = false
            try? oldDatabase.close()
            paths.cleanupStalePrivateSessions()
            reloadRuleConfigurationFromDisk()
            customFonts = fontManager.reload()
            privateBookRenderRules = [:]
            rulesRevision += 1
            reloadBooks()
            searchHits = []
            annotationRevision += 1
            importStatus = "已恢复备份：\(books.count) 本书"
            scheduleStatusClear()
            return true
        } catch {
            alertMessage = includesVault ? "未能恢复，请检查备份文件和口令。" : "恢复备份失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Private vault

    func enterPrivateVault() throws {
        guard !isPrivateMode else { return }
        guard !isLibraryBusy else { throw LibraryError.privateVault("正在处理书库，请稍候。") }
        guard let store = privateVaultStore else {
            throw LibraryError.privateVault("私密库存储暂不可用，请解锁设备并检查可用空间后重试")
        }
        // A failed save stays recoverable in this process, behind authentication.
        let session = try finishingSession ?? store.openSession()
        do { privateBookRenderRules = try session.database.privateRulesByBook() }
        catch {
            if finishingSession == nil { session.closeAndCleanup() }
            throw error
        }
        do { try PrivateTXTAppend.recover(in: session) }
        catch { alertMessage = "有更新文件暂时无法核对，已保留待确认的文件。" }
        finishingSession = nil
        privatePersistTask?.cancel()
        searchTask?.cancel()
        searchHits = []
        privateSession = session
        privateImporter = BookImporter(paths: paths, database: session.database, privateVault: store)
        database = session.database
        noteQueue.removeAll()
        isPrivateMode = true
        rulesRevision += 1
        reloadBooks()
    }

    func lockPrivateVault() {
        flushTXTProgress()
        guard isPrivateMode else {
            PrivacyShieldWindowManager.shared.hide()
            return
        }
        privatePersistTask?.cancel()
        // Hide immediately. A worker may still own the database until its current item finishes.
        finishingSession = privateSession
        importStatus = nil
        alertMessage = nil
        lastExportedBackup = nil
        privateSession = nil
        privateImporter = nil
        searchTask?.cancel()
        searchHits = []
        privateBookRenderRules = [:]
        database = normalDatabase
        noteQueue.removeAll()
        isPrivateMode = false
        rulesRevision += 1
        reloadBooks()
        let exportsDir = FileManager.default.temporaryDirectory.appendingPathComponent("LocalReaderExports", isDirectory: true)
        if FileManager.default.fileExists(atPath: exportsDir.path) {
            try? FileManager.default.removeItem(at: exportsDir)
        }
        finishPendingLockIfIdle()
    }

    private func finishPendingLockIfIdle() {
        guard !isImporting, !isVaultWorking, let session = finishingSession else { return }
        do {
            try session.persist()
            session.closeAndCleanup()
            finishingSession = nil
        } catch {
            session.discardPlaintextCaches()
            alertMessage = "保存失败，请检查可用空间后重试。"
        }
    }

    func privateVaultWillResignActive() {
        flushTXTProgress()
        guard let session = privateSession, !isVaultWorking else { return }
        privatePersistTask?.cancel()
        var token = UIBackgroundTaskIdentifier.invalid
        token = UIApplication.shared.beginBackgroundTask(withName: "BookIsle.VaultSnapshot") {
            if token != .invalid { UIApplication.shared.endBackgroundTask(token); token = .invalid }
        }
        Task {
            defer { if token != .invalid { UIApplication.shared.endBackgroundTask(token) } }
            await persistInBackground(session)
        }
    }

    func coverURL(for book: Book) -> URL? {
        if isPrivateMode, let session = privateSession {
            if let url = try? session.decryptedCoverURL(for: book) {
                return url
            }
            return nil
        }
        return paths.coverURL(named: book.coverPath)
    }

    /// Preview is read-only. Publish the staged names together, and keep the old
    /// files until both the live database and any encrypted snapshot are durable.
    func applyCoverDrafts(_ drafts: [LibraryCoverDraft], in owner: AppDatabase) async throws {
        guard !isLibraryBusy else { throw LibraryCoverError.busy }
        let session = privateSession
        guard database === owner, isPrivateMode == (session != nil),
              !drafts.isEmpty, Set(drafts.map { $0.book.id }).count == drafts.count else {
            throw LibraryCoverError.expired
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let directory = session?.store.coversDir ?? paths.coversDir
        var staged: [LibraryCoverChange] = []
        let retired: Set<String>
        do {
            for draft in drafts {
                guard owner === database, privateSession === session else { throw LibraryCoverError.expired }
                let change = try await LibraryCoverRenderer.shared.stage(draft, paths: paths, vault: session?.store)
                staged.append(change)
            }
            try Task.checkCancellation()
            guard owner === database, privateSession === session else { throw LibraryCoverError.expired }
            retired = try owner.replaceCovers(staged)
        } catch {
            LibraryCoverRenderer.remove(Set(staged.map(\.newName)), from: directory)
            throw (error as? LibraryCoverError) ?? LibraryCoverError.saveFailed
        }
        reloadBooks()
        if let session {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try session.persist()
                    session.discardDecryptedCovers(retired)
                }.value
            } catch {
                // Neither the current in-memory session nor the previous snapshot
                // may lose its images when the encrypted snapshot cannot be saved.
                throw LibraryCoverError.snapshotFailed
            }
        }
        await Task.detached(priority: .utility) {
            LibraryCoverRenderer.remove(retired, from: directory)
        }.value
    }

    func prepareTXTIndex(for book: Book, url: URL, chapters: [TXTChapter]) async -> TXTBlockIndex? {
        guard book.fileSize > 96 * 1024 else { return nil }
        let owner = database
        if let cached = try? owner.txtIndex(bookId: book.id), cached.valid(for: Int(book.fileSize)) {
            return cached
        }
        let worker = Task.detached(priority: .userInitiated) {
            try? owner.buildMissingIndex(book: book, url: url, chapters: chapters)
        }
        let result = await withTaskCancellationHandler(operation: { await worker.value },
                                                       onCancel: { worker.cancel() })
        guard !Task.isCancelled, owner === database, let result else { return nil }
        if !isLibraryBusy {
            isVaultWorking = true
            defer { isVaultWorking = false }
            try? owner.cacheIndex(result, for: book)
            // markOpened persists the active encrypted session immediately afterwards.
        }
        return result
    }

    func prepareReaderFile(for book: Book) async throws -> URL {
        guard let session = privateSession else { return try readerFileURL(for: book) }
        let url = try await Task.detached(priority: .userInitiated) {
            try session.decryptedBookURL(for: book)
        }.value
        try Task.checkCancellation()
        guard privateSession === session else { throw TXTRevisionError.expired }
        return url
    }

    func readerFileURL(for book: Book) throws -> URL {
        if isPrivateMode, let session = privateSession {
            return try session.decryptedBookURL(for: book)
        }
        return paths.fileURL(named: book.fileName)
    }

    func moveBookToPrivate(bookId: String) async -> Bool {
        guard finishingSession == nil else {
            alertMessage = "请先重新验证并保存书库。"
            return false
        }
        guard !isPrivateMode else {
            alertMessage = "请先退出私密书架后再移入书籍。"
            return false
        }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        guard let store = privateVaultStore else {
            alertMessage = "私密库存储暂不可用，请解锁设备并检查可用空间后重试。"
            return false
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let normalDatabase = self.normalDatabase
        let paths = self.paths
        let rules = txtRules.bookRenderRules[bookId]
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try store.moveBookFromNormal(
                    bookId: bookId,
                    normalDatabase: normalDatabase,
                    normalPaths: paths, rules: rules
                )
            }.value
            searchTask?.cancel()
            searchHits = []
            if txtRules.bookRenderRules.removeValue(forKey: bookId) != nil {
                saveRuleConfiguration()
                rulesRevision += 1
            }
            reloadBooks()
            importStatus = "已移入私密库"
            scheduleStatusClear()
            return true
        } catch {
            alertMessage = "移入私密库失败：\(error.localizedDescription)"
            return false
        }
    }

    func moveBookOutOfPrivate(bookId: String) async -> Bool {
        guard isPrivateMode, let session = privateSession, let store = privateVaultStore else {
            alertMessage = "私密库尚未解锁。"
            return false
        }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let normalDatabase = self.normalDatabase
        let paths = self.paths
        do {
            let savedRules = privateBookRenderRules[bookId]
            _ = try await Task.detached(priority: .userInitiated) {
                try store.moveBookToNormal(
                    bookId: bookId,
                    session: session,
                    normalDatabase: normalDatabase,
                    normalPaths: paths
                )
            }.value
            if privateSession === session { privateBookRenderRules.removeValue(forKey: bookId) }
            if let movedRules = savedRules {
                txtRules.bookRenderRules[bookId] = movedRules
                saveRuleConfiguration()
                rulesRevision += 1
            }
            reloadBooks()
            guard privateSession === session else { return false }
            importStatus = "已移出私密库"
            scheduleStatusClear()
            return true
        } catch {
            guard privateSession === session else { return false }
            alertMessage = "移出私密库失败：\(error.localizedDescription)"
            return false
        }
    }

    private func persistInBackground(_ session: PrivateVaultSession) async {
        guard privateSession === session, !isVaultWorking else { return }
        let generation = session.writeGeneration
        do {
            try await Task.detached(priority: .utility) {
                try session.persistInBackground(generation: generation)
            }.value
        } catch {
            if privateSession === session { alertMessage = "保存私密库失败，请检查可用空间。" }
        }
    }

    private func schedulePrivateVaultPersist() {
        privatePersistTask?.cancel()
        guard let session = privateSession else { return }
        privatePersistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            await self.persistInBackground(session)
        }
    }

    @discardableResult
    private func persistPrivateVaultIfNeeded(showError: Bool = true) -> Bool {
        guard isPrivateMode, let session = privateSession else { return true }
        privatePersistTask?.cancel()
        do {
            try session.persist()
            return true
        } catch {
            if showError {
                alertMessage = "保存私密库失败：\(error.localizedDescription)"
            }
            return false
        }
    }


    func scanForMerges() async throws -> MergeScan {
        guard !isLibraryBusy else { throw TXTRevisionError.busy }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let owner = database
        let session = privateSession, paths = paths, books = books
        let worker = Task.detached(priority: .utility) {
            func load(_ book: Book) throws -> Data {
                try TXTRevisionChoice.original(book, paths: paths, session: session)
            }
            var result = try MergeScan.scan(books, load: load)
            for index in result.pairs.indices where result.pairs[index].kind == .update {
                result.pairs[index].addition = try MergeScan.additionPreview(
                    for: result.pairs[index],
                    load: load,
                    chapters: { try owner.chapters(bookId: $0.id) }
                )
            }
            return result
        }
        let result = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                           onCancel: { worker.cancel() })
        guard owner === database, session === privateSession else { throw TXTRevisionError.expired }
        return result
    }

    func performMerge(_ action: MergeAction) async throws {
        guard !isLibraryBusy else { throw TXTRevisionError.busy }
        let owner = database, paths = paths, session = privateSession, importer = activeImporter
        isVaultWorking = true
        defer { isVaultWorking = false }
        try await Task.detached(priority: .userInitiated) {
            func load(_ book: Book) throws -> Data {
                try TXTRevisionChoice.original(book, paths: paths, session: session)
            }
            switch action {
            case .pair(let pair):
                try owner.combine(pair, load: load)
            case .join(let parts, let title):
                guard !title.isEmpty, title.count <= 70, !title.contains("/"), !title.contains(":"),
                      title.utf8.count < 245 else { throw LibraryError.importFailed("请使用较短且不含路径分隔符的书名。") }
                for book in parts {
                    guard try owner.book(id: book.id) == book else { throw TXTRevisionError.expired }
                }
                let dir = paths.importWorkspace(privateMode: session != nil, batch: false)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: dir) }
                let url = dir.appendingPathComponent(title + ".txt")
                try MergeScan.concatenate(parts, into: url, load: load)
                let outcome = try await importer.importFileWithOutcome(at: url,
                    buildSearchIndex: BookImporter.indexNewBooks)
                guard outcome.isNew else { throw LibraryError.importFailed("书库中已有相同的合订本。") }
            }
        }.value
        guard database === owner, session === privateSession else { throw TXTRevisionError.expired }
        searchTask?.cancel()
        searchHits = []
        reloadBooks()
        annotationRevision += 1
        guard persistPrivateVaultIfNeeded(showError: false) else {
            throw LibraryError.privateVault("保存失败，请检查可用空间。")
        }
    }

    func editLibrary(_ change: (AppDatabase) throws -> Void) throws {
        guard !isLibraryBusy else { throw TXTRevisionError.busy }
        try change(database)
        searchTask?.cancel()
        searchHits = []
        reloadBooks()
        guard persistPrivateVaultIfNeeded(showError: false) else {
            throw LibraryError.privateVault("保存失败，请检查可用空间后重试。")
        }
    }

    // MARK: - Explicit single-book TXT revisions

    private var latestTXTReviewID: UUID?

    func reviewTXT(_ book: Book, incomingURL: URL) async throws -> TXTRevisionChoice {
        guard !isLibraryBusy, book.format == .txt else { throw TXTRevisionError.busy }
        latestTXTReviewID = nil
        let owner = database
        let session = privateSession
        let paths = paths
        isVaultWorking = true
        defer { isVaultWorking = false }
        let worker = Task.detached(priority: .userInitiated) {
            try TXTRevisionChoice.read(book: book, url: incomingURL, owner: owner, paths: paths, session: session)
        }
        let choice = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                           onCancel: { worker.cancel() })
        guard owner === database, session === privateSession else { throw TXTRevisionError.expired }
        try Task.checkCancellation()
        latestTXTReviewID = choice.id
        return choice
    }

    @discardableResult
    func commitTXT(_ choice: TXTRevisionChoice) async throws -> Book {
        guard !isLibraryBusy else { throw TXTRevisionError.busy }
        guard latestTXTReviewID == choice.id, choice.owner === database,
              choice.sessionID == vaultSessionID, choice.preview != nil,
              let incoming = choice.incoming, !choice.expired else { throw TXTRevisionError.expired }
        try Task.checkCancellation()
        latestTXTReviewID = nil
        let owner = database
        let session = privateSession
        let paths = paths
        let book = choice.book
        isVaultWorking = true
        defer { isVaultWorking = false }
        let result: Book
        if let session {
            privatePersistTask?.cancel()
            let stage = try await Task.detached(priority: .userInitiated) {
                session.invalidateBackgroundWrites()
                let original = try TXTRevisionChoice.original(book, paths: paths, session: session)
                return try PrivateTXTAppend.prepare(in: session, book: book, original: original, incoming: incoming)
            }.value
            do {
                try Task.checkCancellation()
                guard privateSession === session, owner === database else { throw TXTRevisionError.expired }
                try stage.publish()
            } catch {
                stage.discard(keeping: session)
                throw error
            }
            result = stage.updated
            privateSession = stage.candidate
            database = stage.candidate.database
            privateImporter = BookImporter(paths: paths, database: database, privateVault: session.store)
            session.closeAndCleanup()
            do { try PrivateTXTAppend.recover(in: stage.candidate) }
            catch { alertMessage = "更新已保存，部分旧文件待下次核对。" }
        } else {
            result = try await Task.detached(priority: .userInitiated) {
                let original = try TXTRevisionChoice.original(book, paths: paths, session: nil)
                return try TXTAppendFiles.commit(book: book, original: original, incoming: incoming,
                                                 paths: paths, database: owner)
            }.value
        }
        searchTask?.cancel()
        searchHits = []
        reloadBooks()
        annotationRevision += 1
        return result
    }

    // MARK: - Collections & batch operations

    @discardableResult
    func createCollection(name: String) -> BookCollection? {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return nil
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            let collection = try database.createCollection(name: name)
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            reloadCollections()
            return collection
        } catch {
            alertMessage = "创建合集失败：\(error.localizedDescription)"
            return nil
        }
    }

    func renameCollection(id: String, name: String) {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try database.renameCollection(id: id, name: name)
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            reloadCollections()
        } catch {
            alertMessage = "重命名合集失败：\(error.localizedDescription)"
        }
    }

    func deleteCollection(id: String) {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try database.deleteCollection(id: id)
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            reloadCollections()
        } catch {
            alertMessage = "删除合集失败：\(error.localizedDescription)"
        }
    }

    func addBooks(_ bookIds: [String], toCollection id: String) {
        guard !bookIds.isEmpty else { return }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try database.addBooks(bookIds, toCollection: id)
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            reloadCollections()
        } catch {
            alertMessage = "加入合集失败：\(error.localizedDescription)"
        }
    }

    func removeBooks(_ bookIds: [String], fromCollection id: String) {
        guard !bookIds.isEmpty else { return }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try database.removeBooks(bookIds, fromCollection: id)
            if isPrivateMode { _ = persistPrivateVaultIfNeeded(showError: true) }
            reloadCollections()
        } catch {
            alertMessage = "移出合集失败：\(error.localizedDescription)"
        }
    }

    func bookIDs(inCollection id: String) -> Set<String> {
        collectionBookIDs[id] ?? []
    }

    func collections(containing bookId: String) -> [BookCollection] {
        collections.filter { collectionBookIDs[$0.id]?.contains(bookId) == true }
    }

    func batchAddBooksToCollection(bookIds: [String], collectionId: String) -> Bool {
        guard !bookIds.isEmpty else { return true }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try database.addBooks(bookIds, toCollection: collectionId)
            if isPrivateMode, !persistPrivateVaultIfNeeded(showError: true) {
                reloadCollections()
                return false
            }
            reloadCollections()
            return true
        } catch {
            alertMessage = "批量加入合集失败：\(error.localizedDescription)"
            return false
        }
    }

    func batchRemoveBooksFromCollection(bookIds: [String], collectionId: String) -> Bool {
        guard !bookIds.isEmpty else { return true }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try database.removeBooks(bookIds, fromCollection: collectionId)
            if isPrivateMode, !persistPrivateVaultIfNeeded(showError: true) {
                reloadCollections()
                return false
            }
            reloadCollections()
            return true
        } catch {
            alertMessage = "批量移出合集失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func batchDeleteBooks(ids: [String]) async -> Bool {
        guard !ids.isEmpty else { return true }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let deletingPrivate = isPrivateMode
        let uniqueIDs = Set(ids)
        let targetBooks = books.filter { uniqueIDs.contains($0.id) }
        let activeDatabase = database
        do {
            guard targetBooks.count == uniqueIDs.count else {
                throw LibraryError.importFailed("书籍已经变化，请重新选择。")
            }
            if deletingPrivate {
                try commitPrivateDeletion(targetBooks)
            } else {
                try activeDatabase.deleteBooks(ids: Array(uniqueIDs))
                var rulesChanged = false
                for book in targetBooks {
                    if let coverURL = paths.coverURL(named: book.coverPath) {
                        try? FileManager.default.removeItem(at: coverURL)
                    }
                    if let fileURL = paths.safeFileURL(named: book.fileName) {
                        try? FileManager.default.removeItem(at: fileURL)
                    }
                    if txtRules.bookRenderRules.removeValue(forKey: book.id) != nil {
                        rulesChanged = true
                    }
                }
                if rulesChanged {
                    saveRuleConfiguration()
                    rulesRevision += 1
                }
            }
            reloadBooks()
            return true
        } catch {
            alertMessage = "批量删除失败：\(error.localizedDescription)"
            return false
        }
    }

    private var activeProtectedStagingURLs: Set<URL> {
        var urls = Set<URL>()
        let stagingRoot = paths.stagingDir.standardizedFileURL.path
        let prefix = stagingRoot.hasSuffix("/") ? stagingRoot : stagingRoot + "/"
        func protect(_ url: URL?) {
            guard let url else { return }
            let standardized = url.standardizedFileURL
            urls.insert(standardized)
            if standardized.path.hasPrefix(prefix) {
                let relative = String(standardized.path.dropFirst(prefix.count))
                if let first = relative.split(separator: "/").first {
                    urls.insert(paths.stagingDir.appendingPathComponent(String(first), isDirectory: true).standardizedFileURL)
                }
            }
        }
        protect(privateSession?.directory)
        protect(finishingSession?.directory)
        protect(lastExportedBackup)
        return urls
    }

    func previewStagingCleanup(scope: LibraryStorage.Scope, minimumAge: TimeInterval = 60) async throws -> LibraryCleanup.Preview {
        guard !isLibraryBusy else { throw LibraryError.importFailed("正在处理书库，请稍候。") }
        guard isPrivateMode == (scope == .vault) else { throw LibraryError.importFailed("书库已经变化。") }
        return try await LibraryCleanup.preview(
            paths: paths,
            scope: scope,
            protectedURLs: activeProtectedStagingURLs,
            minimumAge: minimumAge
        )
    }

    func runStagingCleanup(
        scope: LibraryStorage.Scope,
        candidateNames: [String],
        minimumAge: TimeInterval = 60
    ) async throws -> LibraryCleanup.Outcome {
        guard !isLibraryBusy else { throw LibraryError.importFailed("正在处理书库，请稍候。") }
        let origin = vaultSessionID
        guard isPrivateMode == (scope == .vault) else { throw LibraryError.importFailed("书库已经变化。") }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let protected = activeProtectedStagingURLs
        let outcome = try await LibraryCleanup.execute(
            paths: paths,
            scope: scope,
            candidateNames: candidateNames,
            protectedURLs: protected,
            minimumAge: minimumAge
        )
        guard origin == vaultSessionID else { return outcome }
        return outcome
    }

    func fetchAllGlobalNotes() -> [GlobalNoteItem] {
        (try? database.fetchAllGlobalNotes()) ?? []
    }

    struct PermanentTXTReplacePreview: Equatable {
        let matchCount: Int
        let sampleBefore: String?
        let sampleAfter: String?
        let resultingUTF16Length: Int
    }

    nonisolated private static func makeProgram(
        find: String,
        replace: String,
        isRegex: Bool,
        dialect: TXTRegexDialect
    ) throws -> TXTRegexProgram {
        let pattern = isRegex ? find : NSRegularExpression.escapedPattern(for: find)
        let template = isRegex ? replace : NSRegularExpression.escapedTemplate(for: replace)
        return try TXTRegexCompatibility.compile(
            pattern: pattern,
            replacement: template,
            dialect: isRegex ? dialect : .icu,
            options: []
        )
    }

    func previewPermanentTXTReplace(
        book: Book,
        find: String,
        replace: String,
        isRegex: Bool,
        dialect: TXTRegexDialect = .icu
    ) throws -> PermanentTXTReplacePreview {
        guard book.format == .txt, !find.isEmpty else {
            throw LibraryError.importFailed("请输入要查找的内容。")
        }
        return try Self.previewRewrite(
            url: readerFileURL(for: book), find: find, replace: replace, isRegex: isRegex, dialect: dialect
        )
    }

    func previewRewriteInBackground(
        book: Book,
        find: String,
        replace: String,
        isRegex: Bool,
        dialect: TXTRegexDialect = .icu
    ) async throws -> PermanentTXTReplacePreview {
        guard !isLibraryBusy, !find.isEmpty else { throw TXTRevisionError.busy }
        let owner = database
        let url = try readerFileURL(for: book)
        let result = try await Task.detached(priority: .userInitiated) {
            try Self.previewRewrite(url: url, find: find, replace: replace, isRegex: isRegex, dialect: dialect)
        }.value
        guard owner === database else { throw TXTRevisionError.expired }
        return result
    }

    nonisolated private static func previewRewrite(
        url: URL,
        find: String,
        replace: String,
        isRegex: Bool,
        dialect: TXTRegexDialect
    ) throws -> PermanentTXTReplacePreview {
        let program = try Self.makeProgram(find: find, replace: replace, isRegex: isRegex, dialect: dialect)
        let text = try TXTParser.normalizedText(contentsOf: url)
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = program.regex.matches(in: text, options: [], range: fullRange)
        let replaced = program.replacingMatches(matches, in: text)
        var before: String?
        var after: String?
        if let first = matches.first {
            let start = max(0, first.range.location - 12)
            let end = min(ns.length, NSMaxRange(first.range) + 12)
            let ctxRange = NSRange(location: start, length: max(0, end - start))
            before = ns.substring(with: ctxRange)
            let matchText = ns.substring(with: first.range)
            let context = before ?? matchText
            let contextRange = NSRange(location: 0, length: (context as NSString).length)
            let contextMatches = program.regex.matches(in: context, options: [], range: contextRange)
            after = program.replacingMatches(contextMatches, in: context)
        }
        return PermanentTXTReplacePreview(
            matchCount: matches.count,
            sampleBefore: before,
            sampleAfter: after,
            resultingUTF16Length: (replaced as NSString).length
        )
    }

    private struct Rewrite {
        let data: Data
        let hash: String
        let parsed: ParsedTXT
        let index: TXTBlockIndex?
        let edits: [(oldStart: Int, oldEnd: Int, newStart: Int, newEnd: Int)]

        func mapOffset(_ position: Int) -> Int {
            var low = 0, high = edits.count
            while low < high {
                let mid = (low + high) / 2
                if edits[mid].oldEnd < position { low = mid + 1 } else { high = mid }
            }
            guard low < edits.count else {
                guard let last = edits.last else { return position }
                return position + (last.newEnd - last.oldEnd)
            }
            let edit = edits[low]
            if position <= edit.oldStart { return position + (edit.newStart - edit.oldStart) }
            return edit.newStart + (position - edit.oldStart) * (edit.newEnd - edit.newStart) / (edit.oldEnd - edit.oldStart)
        }
    }

    nonisolated private static func prepareRewrite(
        _ sourceURL: URL,
        title: String,
        find: String,
        replace: String,
        isRegex: Bool,
        dialect: TXTRegexDialect,
        config: TXTChapterRuleConfig
    ) throws -> Rewrite? {
        let program = try Self.makeProgram(find: find, replace: replace, isRegex: isRegex, dialect: dialect)
        let original = try TXTParser.normalizedText(contentsOf: sourceURL)
        let ns = original as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let regex = program.regex
        let matches = regex.matches(in: original, options: [], range: fullRange)
        guard !matches.isEmpty else { return nil }
        var segmentsReplaced: [(oldStart: Int, oldEnd: Int, newStart: Int, newEnd: Int)] = []
        let rebuilt = NSMutableString()
        var cursor = 0
        for match in matches {
            let mr = match.range
            guard mr.location != NSNotFound, mr.location >= cursor, NSMaxRange(mr) <= ns.length else { continue }
            if mr.location > cursor {
                rebuilt.append(ns.substring(with: NSRange(location: cursor, length: mr.location - cursor)))
            }
            let replacement = program.replacementString(for: match, in: original)
            let newStart = rebuilt.length
            rebuilt.append(TXTParser.normalize(replacement))
            let newEnd = rebuilt.length
            segmentsReplaced.append((mr.location, NSMaxRange(mr), newStart, newEnd))
            cursor = NSMaxRange(mr)
        }
        if cursor < ns.length {
            rebuilt.append(ns.substring(with: NSRange(location: cursor, length: ns.length - cursor)))
        }
        let updated = rebuilt as String
        let newData = Data(updated.utf8)
        guard !newData.isEmpty else {
            throw LibraryError.importFailed("替换后内容为空，已取消写回。")
        }
        let newHash = SHA256.hash(data: newData).map { String(format: "%02x", $0) }.joined()
        let parsed = try TXTParser.parse(data: newData, fileName: title + ".txt", config: config)
        return Rewrite(data: newData, hash: newHash, parsed: parsed,
                       index: TXTBlockIndex.build(data: newData, normalized: parsed.text), edits: segmentsReplaced)
    }

    func commitPermanentTXTReplace(
        book: Book,
        find: String,
        replace: String,
        isRegex: Bool,
        dialect: TXTRegexDialect = .icu
    ) async -> Int? {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return nil
        }
        guard book.format == .txt, !find.isEmpty else { return nil }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let owner = database
        let wasPrivate = isPrivateMode
        let oldFileName = book.fileName
        do {
            flushTXTProgress()
            let sourceURL = try readerFileURL(for: book)
            let prepared = try await Task.detached(priority: .userInitiated) {
                try Self.prepareRewrite(
                    sourceURL, title: book.title, find: find, replace: replace, isRegex: isRegex, dialect: dialect,
                    config: owner.chapterRule(for: book.id) ?? .default
                )
            }.value
            try Task.checkCancellation()
            guard owner === database else { throw TXTRevisionError.expired }
            flushTXTProgress()
            guard let current = try owner.book(id: book.id),
                  current.fileName == oldFileName, current.fileHash == book.fileHash else { throw TXTRevisionError.expired }
            guard let prepared else { return 0 }
            let newData = prepared.data, newHash = prepared.hash
            let parsed = prepared.parsed, txtIndex = prepared.index
            if let conflict = try owner.book(hash: newHash), conflict.id != book.id {
                throw LibraryError.importFailed("替换后的内容与书库中另一本书完全相同，已取消。")
            }

            let candidate: PrivateVaultSession?
            if wasPrivate {
                guard let session = privateSession else { throw TXTRevisionError.expired }
                try PrivateTXTAppend.recover(in: session)
                candidate = try session.store.openSession(copying: session)
            } else { candidate = nil }
            defer { if let candidate, candidate !== privateSession { candidate.closeAndCleanup() } }
            let autoIndex = try owner.shouldIndex(book.id)

            let newFileName: String
            var wroteNewNormalFile = false
            if let store = candidate?.store {
                // 私密模式直接在内存中加密落盘，绝不将明文写入系统 tmp 目录。
                newFileName = try store.writeEncryptedBook(data: newData)
            } else {
                newFileName = "\(newHash).txt"
                let destURL = paths.filesDir.appendingPathComponent(newFileName)
                if !FileManager.default.fileExists(atPath: destURL.path) {
                    try newData.write(to: destURL, options: .atomic)
                    wroteNewNormalFile = true
                }
            }

            let newTotal = max((parsed.text as NSString).length, 1)
            var targetOffset = min(max(Int(Double(newTotal) * current.progression), 0), newTotal - 1)
            if targetOffset > 0, (0xDC00...0xDFFF).contains((parsed.text as NSString).character(at: targetOffset)) {
                targetOffset -= 1
            }
            let fraction = current.progression == 1 ? 1 : Double(targetOffset) / Double(newTotal)
            let chapter = parsed.chapters.last(where: { $0.startUTF16 <= targetOffset }) ?? parsed.chapters.first
            let newLocator: ReadingLocator? = chapter.map { ch in
                .txt(TXTLocator(
                    chapterIndex: ch.index,
                    utf16Offset: max(0, targetOffset - ch.startUTF16),
                    progression: fraction,
                    absoluteUTF16: targetOffset
                ))
            }

            do {
                try (candidate?.database ?? owner).applyPermanentTXTRewrite(
                    bookId: book.id,
                    newFileName: newFileName,
                    newFileHash: newHash,
                    newFileSize: Int64(newData.count),
                    chapters: parsed.chapters,
                    segments: autoIndex ? parsed.segments : [],
                    txtIndex: txtIndex,
                    newLocator: newLocator,
                    newProgression: fraction,
                    newText: parsed.text,
                    offsetMap: prepared.mapOffset
                )
                try candidate?.persist()
            } catch {
                if oldFileName != newFileName {
                    if wasPrivate, let store = privateVaultStore {
                        store.removeEncryptedFile(named: newFileName)
                    } else if wroteNewNormalFile {
                        try? FileManager.default.removeItem(at: paths.filesDir.appendingPathComponent(newFileName))
                    }
                }
                throw error
            }

            if let candidate {
                let previous = privateSession
                privatePersistTask?.cancel()
                privateSession = candidate
                database = candidate.database
                privateImporter = BookImporter(paths: paths, database: database, privateVault: candidate.store)
                previous?.closeAndCleanup()
            }
            searchTask?.cancel()
            searchHits = []
            annotationRevision += 1
            if oldFileName != newFileName {
                if wasPrivate, let store = privateVaultStore {
                    store.removeEncryptedFile(named: oldFileName)
                } else {
                    try? FileManager.default.removeItem(at: paths.filesDir.appendingPathComponent(oldFileName))
                }
            }
            reloadBooks()
            rulesRevision += 1
            return prepared.edits.count
        } catch {
            alertMessage = "永久替换失败：\(error.localizedDescription)"
            return nil
        }
    }

    func searchSegmentCount() -> Int {
        (try? database.searchSegmentCount()) ?? 0
    }

    func clearSearchIndex() async -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        let origin = vaultSessionID
        let owner = database
        let wasPrivate = isPrivateMode
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try owner.clearSearchIndex()
            }.value
            guard origin == vaultSessionID, owner === database else { return false }
            if wasPrivate {
                guard persistPrivateVaultIfNeeded(showError: true) else { return false }
            }
            searchTask?.cancel()
            searchHits = []
            searchIndexRevision += 1
            return true
        } catch {
            if origin == vaultSessionID {
                alertMessage = "清除搜索索引失败：\(error.localizedDescription)"
            }
            return false
        }
    }

    func rebuildSearchIndex() async -> Int? {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return nil
        }
        let origin = vaultSessionID
        let owner = database
        let wasPrivate = isPrivateMode
        let snapshotBooks = books + mergedOriginals
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            if !snapshotBooks.isEmpty {
                for book in snapshotBooks {
                    if try owner.shouldIndex(book.id) { continue }
                    guard origin == vaultSessionID, owner === database else { return nil }
                    if let url = try? readerFileURL(for: book) {
                        let existingChapters: [TXTChapter]? = book.format == .txt
                            ? (try? owner.chapters(bookId: book.id))
                            : nil
                        if let segments = try? await BookImporter.extractSearchSegments(
                            for: book, at: url, txtChapters: existingChapters
                        ), !segments.isEmpty {
                            try owner.replaceSearchSegments(bookId: book.id, segments: segments)
                        }
                    }
                }
            }
            let count = try await Task.detached(priority: .userInitiated) {
                try owner.rebuildSearchIndex()
            }.value
            guard origin == vaultSessionID, owner === database else { return nil }
            if wasPrivate {
                guard persistPrivateVaultIfNeeded(showError: true) else { return nil }
            }
            searchTask?.cancel()
            searchHits = []
            searchIndexRevision += 1
            return count
        } catch {
            if origin == vaultSessionID {
                alertMessage = "重建搜索索引失败：\(error.localizedDescription)"
            }
            return nil
        }
    }

    func searchIndexStatus(for bookId: String) -> (enabled: Bool, count: Int) {
        let enabled = (try? database.shouldIndex(bookId)) ?? false
        let count = (try? database.searchSegmentCount(bookId: bookId)) ?? 0
        return (enabled, count)
    }

    func clearSearchIndex(for book: Book) async -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        let origin = vaultSessionID
        let owner = database
        let wasPrivate = isPrivateMode
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try owner.clearSearchIndex(bookId: book.id)
            }.value
            guard origin == vaultSessionID, owner === database else { throw TXTRevisionError.expired }
            if wasPrivate {
                guard persistPrivateVaultIfNeeded(showError: true) else { return false }
            }
            searchTask?.cancel()
            searchHits = []
            searchIndexRevision += 1
            return true
        } catch {
            if origin == vaultSessionID {
                alertMessage = "清除本书索引失败：\(error.localizedDescription)"
            }
            return false
        }
    }

    func rebuildSearchIndex(for book: Book) async -> Int? {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return nil
        }
        let origin = vaultSessionID
        let owner = database
        let wasPrivate = isPrivateMode
        isVaultWorking = true
        defer { isVaultWorking = false }
        do {
            guard let current = try owner.book(id: book.id),
                  current.fileHash == book.fileHash,
                  current.fileName == book.fileName,
                  current.fileSize == book.fileSize,
                  current.format == book.format else { throw TXTRevisionError.expired }
            let url = try readerFileURL(for: current)
            let existingChapters: [TXTChapter]?
            if current.format == .txt {
                existingChapters = try owner.chapters(bookId: current.id)
            } else {
                existingChapters = nil
            }
            let segments = try await BookImporter.extractSearchSegments(
                for: current, at: url, txtChapters: existingChapters
            )
            try Task.checkCancellation()
            guard origin == vaultSessionID, owner === database else { throw TXTRevisionError.expired }
            try await Task.detached(priority: .userInitiated) {
                try owner.replaceSearchSegments(bookId: current.id, segments: segments, expectedFile: current)
            }.value
            guard origin == vaultSessionID, owner === database else { throw TXTRevisionError.expired }
            if wasPrivate {
                guard persistPrivateVaultIfNeeded(showError: true) else { return nil }
            }
            searchTask?.cancel()
            searchHits = []
            searchIndexRevision += 1
            return segments.count
        } catch {
            if origin == vaultSessionID {
                alertMessage = "建立本书索引失败：\(error.localizedDescription)"
            }
            return nil
        }
    }

    func previewPureLibroProgress(
        from fileURL: URL,
        for book: Book
    ) async throws -> PureLibroSingleProgressPreview {
        guard !isLibraryBusy else { throw PureLibroImportError.libraryBusy }
        let origin = vaultSessionID
        let owner = database
        let bookFileURL = try readerFileURL(for: book)
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        let preview = try await Task.detached(priority: .userInitiated) {
            try PureLibroImportService.previewSingleProgress(
                fileURL: fileURL,
                for: book,
                bookFileURL: bookFileURL,
                database: owner
            )
        }.value
        guard origin == vaultSessionID, owner === database else {
            throw PureLibroImportError.sessionExpired
        }
        return preview
    }

    @discardableResult
    func commitPureLibroProgress(_ preview: PureLibroSingleProgressPreview) -> Bool {
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        do {
            guard try database.book(id: preview.bookId) != nil else {
                alertMessage = "书籍已不存在。"
                return false
            }
            try database.saveProgress(
                bookId: preview.bookId,
                locator: preview.locator,
                progression: preview.progression,
                markOpened: true
            )
            if isPrivateMode {
                guard persistPrivateVaultIfNeeded(showError: true) else { return false }
            }
            reloadBooks()
            return true
        } catch {
            alertMessage = "写入进度失败：\(error.localizedDescription)"
            return false
        }
    }

    func scanPureLibroImport(from sourceURL: URL) async throws -> PureLibroScanSession {
        guard !isLibraryBusy else { throw PureLibroImportError.libraryBusy }
        let origin = vaultSessionID
        let owner = database
        let wasPrivate = isPrivateMode
        let localPaths = paths
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
        let session = try await Task.detached(priority: .userInitiated) {
            try await PureLibroImportService.scan(
                sourceURL: sourceURL,
                paths: localPaths,
                database: owner,
                isPrivate: wasPrivate
            )
        }.value
        guard origin == vaultSessionID, owner === database else {
            try? FileManager.default.removeItem(at: session.workspaceURL)
            throw PureLibroImportError.sessionExpired
        }
        return session
    }

    func cancelPureLibroImport(session: PureLibroScanSession) {
        try? FileManager.default.removeItem(at: session.workspaceURL)
    }

    func executePureLibroImport(
        session: PureLibroScanSession,
        candidates: [PureLibroCandidate]
    ) async -> PureLibroImportSummary {
        guard !isLibraryBusy else {
            return PureLibroImportSummary(importedBooks: 0, updatedProgressOnly: 0, skipped: 0, failed: candidates.filter(\.selected).count, warnings: ["正在处理书库，请稍候。"])
        }
        let origin = vaultSessionID
        let owner = database
        let wasPrivate = isPrivateMode
        let importer = activeImporter
        isVaultWorking = true
        defer { isVaultWorking = false }
        let summary = await PureLibroImportService.importCandidates(
            session: session,
            selected: candidates,
            importer: importer,
            database: owner
        )
        guard origin == vaultSessionID, owner === database else {
            return summary
        }
        if wasPrivate {
            _ = persistPrivateVaultIfNeeded(showError: true)
        }
        reloadAfterBookImport()
        return summary
    }

    func normalBooksForVault() throws -> [Book] {
        guard isPrivateMode, privateSession != nil else { return [] }
        return try normalDatabase.fetchBooks()
    }

    @discardableResult
    func batchMoveBooksToPrivate(ids: [String]) async -> Bool {
        guard finishingSession == nil else {
            alertMessage = "请先重新验证并保存书库。"
            return false
        }
        let activeSession = privateSession
        guard !ids.isEmpty else { return true }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        guard let store = privateVaultStore else {
            alertMessage = "私密库存储暂不可用，请解锁设备并检查可用空间后重试。"
            return false
        }
        let selected = Set(ids)
        let targetBooks: [Book]
        do {
            targetBooks = try normalDatabase.fetchBooks().filter { selected.contains($0.id) }
        } catch {
            alertMessage = "无法读取书架。"
            return false
        }
        guard !targetBooks.isEmpty else { return true }
        isVaultWorking = true
        defer { vaultMoveStep = nil; isVaultWorking = false }
        let normalDB = normalDatabase
        let normalPaths = paths
        var failures: [String] = []
        var movedRules = false
        privatePersistTask?.cancel()
        do {
            let result = try await store.moveBatch(targetBooks, from: normalDB, paths: normalPaths,
                                                   activeSession: activeSession, rules: txtRules.bookRenderRules) { [weak self] step in
                guard let self, self.privateSession === activeSession else { return false }
                self.vaultMoveStep = step
                return true
            }
            failures = result.errors
            for id in result.ids {
                if let rules = txtRules.bookRenderRules.removeValue(forKey: id) {
                    if activeSession != nil && privateSession === activeSession { privateBookRenderRules[id] = rules }
                    movedRules = true
                }
            }
        } catch {
            failures.append(error.localizedDescription)
        }
        searchTask?.cancel()
        searchHits = []
        if movedRules {
            saveRuleConfiguration()
            rulesRevision += 1
        }
        reloadBooks()
        guard privateSession === activeSession else { return false }
        if !failures.isEmpty {
            alertMessage = "部分书籍移入私密库失败：\n" + failures.joined(separator: "\n")
            return false
        }
        importStatus = "已批量移入私密库 \(targetBooks.count) 本"
        scheduleStatusClear()
        return true
    }

    @discardableResult
    func batchMoveBooksOutOfPrivate(ids: [String]) async -> Bool {
        guard isPrivateMode, let session = privateSession, let store = privateVaultStore else {
            alertMessage = "私密库尚未解锁。"
            return false
        }
        guard !ids.isEmpty else { return true }
        guard !isLibraryBusy else {
            alertMessage = "正在处理书库，请稍候。"
            return false
        }
        let targetBooks = books.filter { ids.contains($0.id) }
        guard !targetBooks.isEmpty else { return true }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let normalDB = normalDatabase
        let normalPaths = paths
        var failures: [String] = []
        var movedRules = false
        for book in targetBooks {
            guard privateSession === session else { break }
            do {
                let savedRules = privateBookRenderRules[book.id]
                _ = try await Task.detached(priority: .userInitiated) {
                    try store.moveBookToNormal(
                        bookId: book.id,
                        session: session,
                        normalDatabase: normalDB,
                        normalPaths: normalPaths
                    )
                }.value
                if privateSession === session { privateBookRenderRules.removeValue(forKey: book.id) }
                if let rules = savedRules {
                    txtRules.bookRenderRules[book.id] = rules
                    movedRules = true
                }
            } catch {
                failures.append("\(book.title)：\(error.localizedDescription)")
            }
        }
        if movedRules {
            saveRuleConfiguration()
            rulesRevision += 1
        }
        reloadBooks()
        guard privateSession === session else { return false }
        if !failures.isEmpty {
            alertMessage = "部分书籍移出私密库失败：\n" + failures.joined(separator: "\n")
            return false
        }
        importStatus = "已批量移出私密库 \(targetBooks.count) 本"
        scheduleStatusClear()
        return true
    }

    // MARK: - Reading statistics

    func recordReadingSession(
        bookId: String,
        durationSeconds: Double,
        units: Int,
        completed: Bool,
        date: Date = Date(),
        calendar: Calendar = .current,
        privateBook: Bool? = nil,
        active: [DateInterval] = []
    ) {
        let duration = max(0, durationSeconds)
        let unitCount = max(0, units)
        if privateBook ?? isPrivateMode {
            switch privateReadingStatsMode {
            case .excluded:
                return
            case .totalTimeOnly:
                do {
                    try normalDatabase.recordPrivateReadingAggregate(
                        durationSeconds: duration,
                        units: unitCount,
                        completedCount: completed ? 1 : 0,
                        date: date,
                        calendar: calendar, active: active
                    )
                    statsRevision += 1
                } catch {
                    // Statistics must never interrupt reading.
                }
            }
            return
        }
        do {
            try normalDatabase.recordReadingSession(
                bookId: bookId,
                durationSeconds: duration,
                units: unitCount,
                completed: completed,
                date: date,
                calendar: calendar, active: active
            )
            statsRevision += 1
        } catch {
            // Statistics must never interrupt reading.
        }
    }

    func fetchReadingStats(
        respectPrivacyMode: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ReadingStatsSummary {
        (try? normalDatabase.fetchReadingStats(
            now: now,
            calendar: calendar,
            includePrivateAggregate: !respectPrivacyMode || privateReadingStatsMode == .totalTimeOnly
        )) ?? ReadingStatsSummary()
    }

    func fetchDailyReadingDetails(dayKey: String) -> [DailyBookReadingDetail] {
        (try? normalDatabase.fetchDailyReadingDetails(dayKey: dayKey)) ?? []
    }

    @discardableResult
    func resetReadingStats() -> Bool {
        do {
            try normalDatabase.resetReadingStats()
            if isPrivateMode {
                try? database.resetReadingStats()
                _ = persistPrivateVaultIfNeeded(showError: false)
            }
            statsRevision += 1
            return true
        } catch {
            alertMessage = "重置阅读统计失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Preferences

    // MARK: - Custom fonts

    @discardableResult
    func importCustomFonts(from urls: [URL]) -> [CustomFontFace] {
        guard !urls.isEmpty else { return [] }
        var imported: [CustomFontFace] = []
        var failures: [String] = []
        for url in urls {
            do {
                let newFaces = try fontManager.importFont(from: url)
                if newFaces.isEmpty {
                    failures.append("\(url.lastPathComponent)：字体文件损坏或无法解析")
                } else {
                    imported.append(contentsOf: newFaces)
                }
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        customFonts = fontManager.reload()
        if let first = imported.first {
            var next = preferences
            next.customFontID = first.id
            preferences = next
        }
        if !failures.isEmpty {
            alertMessage = "导入字体失败：\n" + failures.joined(separator: "\n")
        }
        return imported
    }

    func removeCustomFont(fileName: String) {
        fontManager.removeFont(fileName: fileName)
        customFonts = fontManager.reload()
        if let selected = preferences.customFontID,
           fontManager.face(withID: selected) == nil
        {
            var next = preferences
            next.customFontID = nil
            preferences = next
        }
    }

    func resolvedFont(for preferences: ReaderPreferences, size: CGFloat) -> UIFont {
        fontManager.resolvedFont(
            customFontID: preferences.customFontID,
            fallback: preferences.fontFamily,
            size: size
        )
    }

    // MARK: - TXT rule configuration

    func chapterConfig(for id: String) -> TXTChapterRuleConfig {
        (try? database.chapterRule(for: id)) ?? (isPrivateMode ? .default : txtRules.chapter)
    }

    func applyChapterRule(_ config: TXTChapterRuleConfig, to book: Book) async -> Bool {
        guard book.format == .txt, !isLibraryBusy else { return false }
        isVaultWorking = true
        defer { isVaultWorking = false }
        let owner = database
        do {
            flushTXTProgress()
            let url = try await prepareReaderFile(for: book)
            guard owner === database else { return false }
            try await Task.detached(priority: .userInitiated) {
                let text = try TXTParser.normalizedText(contentsOf: url)
                try owner.replaceChapterRule(config.clamped(), book: book, text: text)
            }.value
            guard owner === database else { return false }
            rulesRevision += 1
            searchTask?.cancel()
            searchHits = []
            searchIndexRevision += 1
            if isPrivateMode { schedulePrivateVaultPersist() }
            return true
        } catch {
            if owner === database { alertMessage = "无法更新本书目录，请核对原书和阅读记录。" }
            return false
        }
    }

    // Legacy global defaults remain readable from existing backups.
    func updateChapterRuleConfig(_ config: TXTChapterRuleConfig) {
        let clamped = config.clamped()
        guard txtRules.chapter != clamped else { return }
        txtRules.chapter = clamped
        saveRuleConfiguration()
        rulesRevision += 1
    }

    func renderRules(for scope: TXTRuleScope) -> [TXTRenderRule] {
        switch scope {
        case .global:
            return txtRules.globalRenderRules
        case let .book(bookId):
            if isPrivateMode {
                return privateBookRenderRules[bookId] ?? []
            }
            return txtRules.bookRenderRules[bookId] ?? []
        }
    }

    /// Enabled global + per-book rules for rendering a particular book.
    func effectiveRenderRules(for bookId: String) -> [TXTRenderRule] {
        let global = txtRules.globalRenderRules
        let book = isPrivateMode
            ? (privateBookRenderRules[bookId] ?? [])
            : (txtRules.bookRenderRules[bookId] ?? [])
        return (global + book).filter(\.isEnabled)
    }

    func upsertRenderRule(_ rule: TXTRenderRule, scope: TXTRuleScope) {
        var rules = renderRules(for: scope)
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        setRenderRules(rules, scope: scope)
    }

    func setRenderRuleEnabled(id: String, isEnabled: Bool, scope: TXTRuleScope) {
        var rules = renderRules(for: scope)
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].isEnabled = isEnabled
        setRenderRules(rules, scope: scope)
    }

    func deleteRenderRule(id: String, scope: TXTRuleScope) {
        var rules = renderRules(for: scope)
        rules.removeAll { $0.id == id }
        setRenderRules(rules, scope: scope)
    }

    private func setRenderRules(_ rules: [TXTRenderRule], scope: TXTRuleScope) {
        switch scope {
        case .global:
            txtRules.globalRenderRules = rules
            saveRuleConfiguration()
        case let .book(bookId):
            if isPrivateMode {
                do {
                    try database.savePrivateRules(rules, for: bookId)
                    schedulePrivateVaultPersist()
                } catch {
                    alertMessage = "无法保存本书的净化规则。"
                    return
                }
                if rules.isEmpty {
                    privateBookRenderRules.removeValue(forKey: bookId)
                } else {
                    privateBookRenderRules[bookId] = rules
                }
            } else {
                if rules.isEmpty {
                    txtRules.bookRenderRules.removeValue(forKey: bookId)
                } else {
                    txtRules.bookRenderRules[bookId] = rules
                }
                saveRuleConfiguration()
            }
        }
        rulesRevision += 1
    }

    private func reloadRuleConfigurationFromDisk() {
        if let data = try? Data(contentsOf: paths.rulesURL),
           let decoded = try? JSONDecoder().decode(TXTRuleConfiguration.self, from: data)
        {
            txtRules = decoded
        } else {
            txtRules = TXTRuleConfiguration()
        }
    }

    private func saveRuleConfiguration() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(txtRules)
            try FileManager.default.createDirectory(at: paths.rulesDir, withIntermediateDirectories: true)
            try data.write(to: paths.rulesURL, options: .atomic)
        } catch {
            alertMessage = "保存 TXT 规则失败：\(error.localizedDescription)"
        }
    }

    private func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(data, forKey: "readerPreferences")
        }
    }

    private func scheduleStatusClear() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self?.importStatus?.hasPrefix("已") == true {
                self?.importStatus = nil
            }
        }
    }
}
