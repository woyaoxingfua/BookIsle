import CryptoKit
import Foundation

final class PrivateVaultSession: @unchecked Sendable {
    let id = UUID()
    let store: PrivateVaultStore
    let directory: URL
    let databaseURL: URL
    let database: AppDatabase
    private let readerDirectory: URL
    private let coverDirectory: URL
    private let lock = NSLock()
    private var decryptedFiles: [String: URL] = [:]
    private var decryptedCovers: [String: URL] = [:]

    init(store: PrivateVaultStore, directory: URL, databaseURL: URL, database: AppDatabase) {
        self.store = store
        self.directory = directory
        self.databaseURL = databaseURL
        self.database = database
        self.readerDirectory = directory.appendingPathComponent("ReaderFiles", isDirectory: true)
        self.coverDirectory = directory.appendingPathComponent("Covers", isDirectory: true)
    }

    private let snapshotLock = NSLock()
    private var persistedChanges: Int?
    private struct SnapshotIdentity: Equatable {
        let inode: UInt64
        let size: UInt64
        let modified: Date

        init?(_ url: URL) {
            guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let inode = info[.systemFileNumber] as? NSNumber,
                  let size = info[.size] as? NSNumber, size.uint64Value > 0,
                  let modified = info[.modificationDate] as? Date else { return nil }
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.modified = modified
        }
    }
    private var persistedIdentity: SnapshotIdentity?
    private var closed = false
    private let generationLock = NSLock()
    private var backgroundGeneration = 0

    // Invalidate any queued writes from an old session before copying it.
    func persistInBackground(generation: Int) throws {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        guard !closed, generation == writeGeneration else { return }
        try persistLocked()
    }

    func invalidateBackgroundWrites() {
        snapshotLock.lock()
        advanceGeneration()
        snapshotLock.unlock()
    }

    private func advanceGeneration() {
        generationLock.lock()
        backgroundGeneration &+= 1
        generationLock.unlock()
    }

    var writeGeneration: Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return backgroundGeneration
    }

    func persist() throws {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        guard !closed else { throw TXTRevisionError.expired }
        try persistLocked()
    }

    private func persistLocked() throws {
        // Read before snapshotting. A later transaction must remain dirty even
        // if it commits during encryption. Failed saves never advance the marker.
        let changes = try database.dbQueue.read { $0.totalChangesCount }
        if persistedChanges == changes, let persistedIdentity,
           persistedIdentity == SnapshotIdentity(store.encryptedDatabaseURL) { return }
        try store.persist(database: database, sessionDirectory: directory)
        persistedIdentity = SnapshotIdentity(store.encryptedDatabaseURL)
        persistedChanges = changes
    }

    func decryptedBookURL(for book: Book) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw TXTRevisionError.expired }
        // 按 fileName 索引，避免永久替换等换盘操作后仍命中同 book.id 的旧明文缓存。
        if let cached = decryptedFiles[book.fileName], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        let data = try store.decryptFile(named: book.fileName, in: store.filesDir)
        try FileManager.default.createDirectory(at: readerDirectory, withIntermediateDirectories: true)
        let url = readerDirectory.appendingPathComponent("\(UUID().uuidString.lowercased()).\(book.format.rawValue)")
        try data.write(to: url, options: .atomic)
        decryptedFiles[book.fileName] = url
        return url
    }

    /// Search owns this file only for the duration of one scan. Never evict a reader's live URL.
    func temporarySearchURL(for book: Book) throws -> URL {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw TXTRevisionError.expired }
        try Task.checkCancellation()
        let data = try store.decryptFile(named: book.fileName, in: store.filesDir)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: readerDirectory, withIntermediateDirectories: true)
        let url = readerDirectory.appendingPathComponent("search-\(UUID().uuidString).\(book.format.rawValue)")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    func invalidateDecryptedBook(fileName: String) {
        lock.lock()
        let removed = decryptedFiles.removeValue(forKey: fileName)
        lock.unlock()
        if let removed {
            try? FileManager.default.removeItem(at: removed)
        }
    }

    func decryptedCoverURL(for book: Book) throws -> URL? {
        guard let coverPath = book.coverPath else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let cached = decryptedCovers[coverPath], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        let data = try store.decryptFile(named: coverPath, in: store.coversDir)
        try FileManager.default.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
        let url = coverDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        try data.write(to: url, options: .atomic)
        decryptedCovers[coverPath] = url
        return url
    }

    func discardDecryptedCovers(_ names: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        for name in names {
            if let url = decryptedCovers.removeValue(forKey: name) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func snapshotDatabase(to destination: URL) throws {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        advanceGeneration()
        try database.snapshot(to: destination)
    }

    func discardPlaintextCaches() {
        lock.lock()
        defer { lock.unlock() }
        decryptedFiles.removeAll()
        decryptedCovers.removeAll()
        try? FileManager.default.removeItem(at: readerDirectory)
        try? FileManager.default.removeItem(at: coverDirectory)
    }

    func closeAndCleanup() {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        guard !closed else { return }
        lock.lock()
        closed = true
        defer { lock.unlock() }
        try? database.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

final class PrivateVaultStore: @unchecked Sendable {
    let paths: LibraryPaths
    let key: SymmetricKey
    let filesDir: URL
    let coversDir: URL
    let encryptedDatabaseURL: URL

    init(paths: LibraryPaths, key: SymmetricKey? = nil) throws {
        self.paths = paths
        if let key {
            self.key = key
        } else {
            self.key = try VaultKeychain.loadOrCreateVaultKey()
        }
        self.filesDir = paths.privateFilesDir
        self.coversDir = paths.privateCoversDir
        self.encryptedDatabaseURL = paths.privateDatabaseURL
    }

    func prepareDirectories() throws {
        let fm = FileManager.default
        for directory in [paths.privateVaultDir, filesDir, coversDir] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: paths.stagingDir, withIntermediateDirectories: true)
    }

    var vaultExists: Bool {
        FileManager.default.fileExists(atPath: encryptedDatabaseURL.path)
    }

    func writeEncryptedBook(from plaintextURL: URL) throws -> String {
        let data = try Data(contentsOf: plaintextURL, options: .mappedIfSafe)
        return try writeEncryptedBook(data: data)
    }

    func writeEncryptedBook(data: Data) throws -> String {
        try prepareDirectories()
        let name = "\(UUID().uuidString.lowercased()).lrbook"
        let sealed = try VaultCrypto.seal(data, using: key)
        try sealed.write(to: filesDir.appendingPathComponent(name), options: .atomic)
        return name
    }

    func writeEncryptedCover(data: Data) throws -> String {
        try prepareDirectories()
        let name = "\(UUID().uuidString.lowercased()).lrcover"
        let sealed = try VaultCrypto.seal(data, using: key)
        try sealed.write(to: coversDir.appendingPathComponent(name), options: .atomic)
        return name
    }

    func removeEncryptedFile(named name: String?) {
        guard let name, LibraryPaths.isSafeFileName(name) else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: filesDir.appendingPathComponent(name))
        try? fm.removeItem(at: coversDir.appendingPathComponent(name))
    }

    func encryptPlaintextFile(at sourceURL: URL, to destinationURL: URL) throws {
        let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        let sealed = try VaultCrypto.seal(data, using: key)
        try sealed.write(to: destinationURL, options: .atomic)
    }

    func decryptFile(named name: String, in directory: URL) throws -> Data {
        guard LibraryPaths.isSafeFileName(name) else {
            throw LibraryError.privateVault("私密文件路径非法")
        }
        let sealed = try Data(contentsOf: directory.appendingPathComponent(name))
        return try VaultCrypto.open(sealed, using: key)
    }

    func openSession(copying source: PrivateVaultSession? = nil) throws -> PrivateVaultSession {
        try prepareDirectories()
        let fm = FileManager.default
        let directory = paths.stagingDir.appendingPathComponent(
            "private-session-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        try? fm.removeItem(at: directory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let dbURL = directory.appendingPathComponent("vault.sqlite")
        do {
            if let source {
                guard source.store === self else { throw LibraryError.privateVault("书库已经变化") }
                try source.snapshotDatabase(to: dbURL)
            } else if fm.fileExists(atPath: encryptedDatabaseURL.path) {
                let sealed = try Data(contentsOf: encryptedDatabaseURL)
                let plaintext = try VaultCrypto.open(sealed, using: key)
                try plaintext.write(to: dbURL, options: .atomic)
            }
            let database = try AppDatabase(url: dbURL)
            return PrivateVaultSession(
                store: self,
                directory: directory,
                databaseURL: dbURL,
                database: database
            )
        } catch {
            try? fm.removeItem(at: directory)
            if let libraryError = error as? LibraryError { throw libraryError }
            throw LibraryError.privateVault("无法打开私密库：\(error.localizedDescription)")
        }
    }

    func withTransientSession<T>(_ body: (PrivateVaultSession) throws -> T) throws -> T {
        let session = try openSession()
        do {
            let result = try body(session)
            try session.persist()
            session.closeAndCleanup()
            return result
        } catch {
            session.closeAndCleanup()
            throw error
        }
    }

    func persist(database: AppDatabase, sessionDirectory: URL) throws {
        try prepareDirectories()
        let fm = FileManager.default
        let snapshotURL = sessionDirectory.appendingPathComponent(
            "vault-snapshot-\(UUID().uuidString.lowercased()).sqlite"
        )
        defer { try? fm.removeItem(at: snapshotURL) }
        try database.snapshot(to: snapshotURL)
        try encryptPlaintextFile(at: snapshotURL, to: encryptedDatabaseURL)
    }

    func privateBookCount() throws -> Int {
        guard vaultExists else { return 0 }
        let session = try openSession()
        defer { session.closeAndCleanup() }
        return try session.database.bookCount()
    }

    // MARK: - Moving books between normal and private libraries

    private func transferIndex(_ bundle: BookBundle, from database: AppDatabase, url: URL) throws -> Data? {
        let book = bundle.book
        guard book.format == .txt, book.fileSize > 96 * 1024 else { return nil }
        if let blob = bundle.txtIndexData,
           let index = try? JSONDecoder().decode(TXTBlockIndex.self, from: blob),
           index.valid(for: Int(book.fileSize)) { return blob }
        return try database.buildMissingIndex(book: book, url: url, chapters: bundle.chapters)
            .map { try JSONEncoder().encode($0) }
    }

    func moveBookFromNormal(
        bookId: String,
        normalDatabase: AppDatabase,
        normalPaths: LibraryPaths,
        activeSession: PrivateVaultSession? = nil,
        rules: [TXTRenderRule]? = nil
    ) throws -> Book {
        let session = try activeSession ?? openSession()
        defer { if activeSession == nil { session.closeAndCleanup() } }
        let item = try stageMove(bookId, normalDatabase, normalPaths, session, rules)
        try commitMoves([item], normalDatabase, normalPaths, session)
        return item.moved
    }

    private typealias StagedMove = (source: Book, moved: Book)

    func moveBatch(_ books: [Book], from database: AppDatabase, paths: LibraryPaths,
                   activeSession: PrivateVaultSession?,
                   rules: [String: [TXTRenderRule]] = [:],
                   progress: @MainActor @Sendable (Int) -> Bool) async throws -> (ids: [String], errors: [String]) {
        let session = try activeSession ?? openSession()
        defer { if activeSession == nil { session.closeAndCleanup() } }
        var staged = [StagedMove]()
        var failures = [String]()
        // Release chapter and search buffers after each book; retain only file references.
        for (index, book) in books.enumerated() {
            guard await progress(index) else { break }
            do {
                let item = try autoreleasepool { try stageMove(book.id, database, paths, session, rules[book.id]) }
                staged.append(item)
            } catch { failures.append("\(book.title)：\(error.localizedDescription)") }
        }
        _ = await progress(books.count)
        try commitMoves(staged, database, paths, session)
        return (staged.map { $0.source.id }, failures)
    }

    private func commitMoves(_ staged: [StagedMove], _ normal: AppDatabase,
                             _ paths: LibraryPaths, _ session: PrivateVaultSession) throws {
        guard !staged.isEmpty else { return }
        let ids = staged.map { $0.source.id }
        do {
            try session.persist()
            let expected = Dictionary(uniqueKeysWithValues: staged.map { ($0.source.id, $0.source) })
            try normal.deleteBooks(ids: ids, movingToVault: true, expected: expected)
        } catch {
            // 补偿删除并尽力回滚快照；无论持久化是否再次抛错，都要清理未入库的新密文避免磁盘孤儿泄漏。
            try? session.database.deleteBooks(ids: ids)
            try? session.persist()
            for item in staged {
                removeEncryptedFile(named: item.moved.fileName)
                removeEncryptedFile(named: item.moved.coverPath)
            }
            throw error
        }
        for (book, _) in staged {
            try? FileManager.default.removeItem(at: paths.fileURL(named: book.fileName))
            if let name = book.coverPath, let url = paths.coverURL(named: name) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func stageMove(_ bookId: String, _ normalDatabase: AppDatabase,
                           _ normalPaths: LibraryPaths, _ session: PrivateVaultSession,
                           _ rules: [TXTRenderRule]?) throws -> StagedMove {
        guard session.store === self else { throw LibraryError.privateVault("会话已失效") }
        guard let bundle = try normalDatabase.exportBookBundle(id: bookId) else {
            throw LibraryError.privateVault("书籍不存在")
        }
        let fm = FileManager.default
        let sourceBook = bundle.book
        guard try session.database.book(hash: sourceBook.fileHash) == nil,
              try session.database.book(id: bookId) == nil else {
            throw LibraryError.privateVault("私密库中已有同一本书")
        }
        let plainURL = normalPaths.fileURL(named: sourceBook.fileName)
        guard fm.fileExists(atPath: plainURL.path) else {
            throw LibraryError.privateVault("原书文件缺失")
        }
        try prepareDirectories()
        let blobName = try writeEncryptedBook(from: plainURL)
        var coverBlobName: String?
        do {
            if let coverPath = sourceBook.coverPath,
               let coverURL = normalPaths.coverURL(named: coverPath),
               fm.fileExists(atPath: coverURL.path)
            {
                let coverData = try Data(contentsOf: coverURL, options: .mappedIfSafe)
                coverBlobName = try writeEncryptedCover(data: coverData)
            }
            let movedBook = Book(
                id: sourceBook.id,
                title: sourceBook.title,
                author: sourceBook.author,
                format: sourceBook.format,
                fileHash: sourceBook.fileHash,
                fileName: blobName,
                fileSize: sourceBook.fileSize,
                coverPath: coverBlobName,
                coverRecipe: sourceBook.coverRecipe,
                txtAppendStartUTF16: sourceBook.txtAppendStartUTF16,
                addedAt: sourceBook.addedAt,
                lastOpenedAt: sourceBook.lastOpenedAt,
                progression: sourceBook.progression,
                isPinned: sourceBook.isPinned,
                importNote: sourceBook.importNote
            )
            let movedBundle = BookBundle(
                book: movedBook,
                chapters: bundle.chapters,
                progress: bundle.progress,
                bookmarks: bundle.bookmarks,
                highlights: bundle.highlights,
                segments: bundle.segments,
                txtIndexData: try transferIndex(bundle, from: normalDatabase, url: plainURL),
                tags: bundle.tags, chapterRule: bundle.chapterRule, indexEnabled: bundle.indexEnabled, privateRules: rules
            )
            try session.database.insertBookBundle(movedBundle)
            return (sourceBook, movedBook)
        } catch {
            removeEncryptedFile(named: blobName)
            removeEncryptedFile(named: coverBlobName)
            throw error
        }
    }

    func moveBookToNormal(
        bookId: String,
        session: PrivateVaultSession,
        normalDatabase: AppDatabase,
        normalPaths: LibraryPaths
    ) throws -> Book {
        guard let bundle = try session.database.exportBookBundle(id: bookId) else {
            throw LibraryError.privateVault("书籍不存在")
        }
        let sourceBook = bundle.book
        if try normalDatabase.book(hash: sourceBook.fileHash) != nil {
            throw LibraryError.privateVault("普通书库已有同一本书")
        }
        let fm = FileManager.default
        try normalPaths.prepare()
        let canonicalName = "\(sourceBook.fileHash).\(sourceBook.format.rawValue)"
        let canonicalURL = normalPaths.fileURL(named: canonicalName)
        let coverName = "\(sourceBook.fileHash).jpg"
        let coverURL = normalPaths.coversDir.appendingPathComponent(coverName)
        let plaintext = try decryptFile(named: sourceBook.fileName, in: filesDir)
        var coverData: Data?
        if let coverPath = sourceBook.coverPath {
            coverData = try decryptFile(named: coverPath, in: coversDir)
        }
        try? fm.removeItem(at: canonicalURL)
        try? fm.removeItem(at: coverURL)
        do {
            try plaintext.write(to: canonicalURL, options: .atomic)
            if let coverData {
                try coverData.write(to: coverURL, options: .atomic)
            }
        } catch {
            try? fm.removeItem(at: canonicalURL)
            try? fm.removeItem(at: coverURL)
            throw LibraryError.privateVault("无法写入普通书库")
        }
        let movedBook = Book(
            id: sourceBook.id,
            title: sourceBook.title,
            author: sourceBook.author,
            format: sourceBook.format,
            fileHash: sourceBook.fileHash,
            fileName: canonicalName,
            fileSize: sourceBook.fileSize,
            coverPath: coverData == nil ? nil : coverName,
            coverRecipe: sourceBook.coverRecipe,
            txtAppendStartUTF16: sourceBook.txtAppendStartUTF16,
            addedAt: sourceBook.addedAt,
            lastOpenedAt: sourceBook.lastOpenedAt,
            progression: sourceBook.progression,
            isPinned: sourceBook.isPinned,
            importNote: sourceBook.importNote
        )
        var movedBundle = BookBundle(
            book: movedBook,
            chapters: bundle.chapters,
            progress: bundle.progress,
            bookmarks: bundle.bookmarks,
            highlights: bundle.highlights,
            segments: bundle.segments,
            txtIndexData: nil,
            tags: bundle.tags, chapterRule: bundle.chapterRule, indexEnabled: bundle.indexEnabled
        )
        do {
            movedBundle.txtIndexData = try transferIndex(bundle, from: session.database, url: canonicalURL)
            try normalDatabase.insertBookBundle(movedBundle)
        } catch {
            try? fm.removeItem(at: canonicalURL)
            try? fm.removeItem(at: coverURL)
            throw LibraryError.privateVault("移出私密库失败：\(error.localizedDescription)")
        }
        do {
            try session.database.deleteBook(id: bookId)
            try session.persist()
        } catch {
            try? session.database.insertBookBundle(bundle)
            try? normalDatabase.deleteBook(id: bookId, movingToVault: true)
            try? fm.removeItem(at: canonicalURL)
            try? fm.removeItem(at: coverURL)
            throw error
        }
        removeEncryptedFile(named: sourceBook.fileName)
        removeEncryptedFile(named: sourceBook.coverPath)
        return movedBook
    }
}
