import Foundation

/// Normal-library file half of a single-book revision. The caller holds the
/// library's busy flag. No private filenames or content enter this directory.
enum TXTAppendFiles {
    private static let lock = NSLock()
    private static let fm = FileManager.default
    private static let conflict = TXTAppendDatabaseError.fileConflict

    private static func directory(_ paths: LibraryPaths) -> URL {
        paths.libraryDir.appendingPathComponent("TXTRevisions", isDirectory: true)
    }

    /// Unlike fileExists, an unreadable item or dangling link is not "missing".
    private static func exists(_ url: URL) throws -> Bool {
        do {
            _ = try fm.attributesOfItem(atPath: url.path)
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        } catch CocoaError.fileNoSuchFile {
            return false
        }
    }

    private struct Identity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64

        init(_ url: URL, type: FileAttributeType = .typeRegular) throws {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == type,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { throw conflict }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
        }
    }

    private static func active(_ paths: LibraryPaths, _ db: AppDatabase) throws -> Identity {
        let url = paths.databaseURL(named: paths.activeDatabaseName()).standardizedFileURL
        guard db.databaseURL.standardizedFileURL.path == url.path else { throw conflict }
        for folder in [paths.root, paths.libraryDir, paths.databasesDir, paths.filesDir, paths.coversDir] {
            _ = try Identity(folder, type: .typeDirectory)
        }
        return try Identity(url)
    }

    private static func check(_ url: URL, digest: String, identity: Identity? = nil) throws {
        let actual = try Identity(url)
        guard identity == nil || identity == actual, try BookImporter.sha256Hex(of: url) == digest else {
            throw conflict
        }
    }

    private static func stage(_ bytes: Data, at url: URL, hash: String) throws {
        try bytes.write(to: url, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        try check(url, digest: hash)
    }

    private struct Cover: Codable {
        let name: String
        let hash: String
        let identity: Identity
    }

    private struct Journal: Codable {
        let version: Int
        let token: String
        let database: Identity
        let bookID: String
        let oldHash: String
        let oldIdentity: Identity
        let newHash: String
        let cover: Cover?

        var oldFile: String { oldHash + ".txt" }
        var newFile: String { newHash + ".txt" }
        var copyingCover: Bool { cover?.name == oldHash + ".jpg" }
        var newCover: String? { copyingCover ? token + ".jpg" : cover?.name }
        func record(_ paths: LibraryPaths) -> URL { directory(paths).appendingPathComponent(token + ".json") }
        func stagedText(_ paths: LibraryPaths) -> URL { directory(paths).appendingPathComponent(token + ".txt") }
        func stagedCover(_ paths: LibraryPaths) -> URL { directory(paths).appendingPathComponent(token + ".jpg") }

        func validate() throws {
            func validHash(_ value: String) -> Bool {
                value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
            guard version == 1, UUID(uuidString: token)?.uuidString.lowercased() == token,
                  validHash(oldHash), validHash(newHash), oldHash != newHash else { throw conflict }
            if let cover {
                let stem = String(cover.name.dropLast(4))
                guard validHash(cover.hash), LibraryPaths.isSafeFileName(cover.name),
                      copyingCover || (cover.name.hasSuffix(".jpg") && UUID(uuidString: stem) != nil) else {
                    throw conflict
                }
            }
        }

        func checkCatalog(_ paths: LibraryPaths, _ db: AppDatabase) throws -> Bool {
            try validate()
            guard try active(paths, db) == database, let book = try db.book(id: bookID),
                  book.format == .txt,
                  try !db.txtAppendHasOtherReferences(excluding: bookID, fileName: oldFile, coverPath: cover?.name),
                  try !db.txtAppendHasOtherReferences(excluding: bookID, fileName: newFile, coverPath: newCover)
            else { throw conflict }

            let committed: Bool
            if book.fileHash == oldHash && book.fileName == oldFile && book.coverPath == cover?.name {
                committed = false
            } else if book.fileHash == newHash && book.fileName == newFile && book.coverPath == newCover {
                committed = true
            } else {
                throw TXTAppendDatabaseError.staleBook
            }

            let retained = paths.fileURL(named: book.fileName)
            try check(retained, digest: book.fileHash, identity: committed ? nil : oldIdentity)
            if let cover {
                guard let url = paths.coverURL(named: book.coverPath) else { throw conflict }
                try check(url, digest: cover.hash, identity: committed && copyingCover ? nil : cover.identity)
            }
            return committed
        }

        /// The database decides which side won. Staging hard links prove
        /// ownership of newly published files even after a process restart.
        func finish(_ paths: LibraryPaths, _ db: AppDatabase) throws {
            let committed = try checkCatalog(paths, db)
            var retired: [URL] = []
            var staging: [URL] = []
            func evaluate(_ staged: URL, _ old: URL, _ new: URL, _ oldID: Identity,
                          _ oldDigest: String, _ newDigest: String) throws {
                let present = try exists(staged)
                if present {
                    try check(staged, digest: newDigest)
                    staging.append(staged)
                }
                if committed {
                    if try exists(old) {
                        guard present, try Identity(new) == Identity(staged) else { throw conflict }
                        try check(old, digest: oldDigest, identity: oldID)
                        retired.append(old)
                    }
                } else if try exists(new) {
                    guard present, try Identity(new) == Identity(staged) else { throw conflict }
                    retired.append(new)
                }
            }
            try evaluate(stagedText(paths), paths.fileURL(named: oldFile), paths.fileURL(named: newFile),
                         oldIdentity, oldHash, newHash)
            if copyingCover, let cover, let oldURL = paths.coverURL(named: cover.name),
               let newURL = paths.coverURL(named: newCover) {
                try evaluate(stagedCover(paths), oldURL, newURL, cover.identity, cover.hash, cover.hash)
            }
            // Validate the entire set before any unlink. Keep the journal last.
            for url in retired + staging { try fm.removeItem(at: url) }
            try fm.removeItem(at: record(paths))
        }
    }

    enum Phase: CaseIterable {
        case recorded, staged, textPublished, filesPublished, committed
    }

    @discardableResult
    static func commit(book: Book, original: Data, incoming: Data, paths: LibraryPaths,
                       database: AppDatabase) throws -> Book {
        try commit(book: book, original: original, incoming: incoming, paths: paths, database: database,
                   stopAfter: nil)
    }

    /// An interrupted test intentionally bypasses normal error handling so the
    /// next connection must recover from only persisted files and SQLite state.
    struct Interrupted: Error {}

    @discardableResult
    static func commit(book: Book, original: Data, incoming: Data, paths: LibraryPaths,
                       database: AppDatabase, stopAfter: Phase?) throws -> Book {
        lock.lock()
        defer { lock.unlock() }
        let owner = try active(paths, database)
        let folder = directory(paths)
        if try !exists(folder) { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        _ = try Identity(folder, type: .typeDirectory)
        guard book.format == .txt, book.fileName == book.fileHash + ".txt",
              let source = paths.safeFileURL(named: book.fileName) else { throw conflict }
        let preview = try database.validateTXTAppend(book: book, original: original, incoming: incoming)
        var artwork: Cover?
        if let name = book.coverPath {
            guard let url = paths.coverURL(named: name) else { throw conflict }
            let identity = try Identity(url)
            artwork = Cover(name: name, hash: try BookImporter.sha256Hex(of: url), identity: identity)
        }
        let op = Journal(version: 1, token: UUID().uuidString.lowercased(), database: owner,
                         bookID: book.id, oldHash: book.fileHash, oldIdentity: try Identity(source),
                         newHash: preview.comparison.incomingHash, cover: artwork)
        guard try !op.checkCatalog(paths, database) else { throw conflict }
        let target = paths.fileURL(named: op.newFile)
        guard try !exists(target) else { throw conflict }
        var image: Data?
        if op.copyingCover, let old = paths.coverURL(named: book.coverPath),
           let new = paths.coverURL(named: op.newCover) {
            guard try !exists(new) else { throw conflict }
            image = try Data(contentsOf: old, options: .mappedIfSafe)
        }
        if let space = try fm.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize] as? NSNumber,
           space.int64Value < Int64(incoming.count) + Int64(image?.count ?? 0) {
            throw LibraryError.importFailed("可用空间不足，无法暂存新版。")
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(op).write(to: op.record(paths), options: .withoutOverwriting)
        let updated: Book
        do {
            if stopAfter == .recorded { throw Interrupted() }
            try stage(incoming, at: op.stagedText(paths), hash: op.newHash)
            if let image, let artwork { try stage(image, at: op.stagedCover(paths), hash: artwork.hash) }
            if stopAfter == .staged { throw Interrupted() }
            try Task.checkCancellation()
            // linkItem fails if a target already exists. Unlike move or copy,
            // recovery can also verify the identity of a published target.
            try fm.linkItem(at: op.stagedText(paths), to: target)
            if stopAfter == .textPublished { throw Interrupted() }
            if op.copyingCover, let url = paths.coverURL(named: op.newCover) {
                try fm.linkItem(at: op.stagedCover(paths), to: url)
            }
            if stopAfter == .filesPublished { throw Interrupted() }
            guard try !op.checkCatalog(paths, database) else { throw conflict }
            try check(target, digest: op.newHash, identity: Identity(op.stagedText(paths)))
            if op.copyingCover, let artwork, let url = paths.coverURL(named: op.newCover) {
                try check(url, digest: artwork.hash, identity: Identity(op.stagedCover(paths)))
            }
            updated = try database.applyTXTAppend(book: book, original: original, incoming: incoming,
                                                  fileName: op.newFile, coverPath: op.newCover)
            if stopAfter == .committed { throw Interrupted() }
        } catch {
            if !(error is Interrupted) { try? op.finish(paths, database) }
            throw error
        }
        // Once SQL has committed, cleanup failure must not be reported as a
        // failed update. The next recovery can retry and report pending items.
        try? op.finish(paths, database)
        return updated
    }

    /// Returns the number of unresolved records. Never guess if a restore,
    /// file change or external interruption invalidated the recorded identities.
    static func recover(paths: LibraryPaths, database: AppDatabase) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let folder = directory(paths)
        do {
            guard try exists(folder) else { return 0 }
            _ = try active(paths, database)
            _ = try Identity(folder, type: .typeDirectory)
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            var unresolved = 0
            for url in files where url.pathExtension == "json" {
                do {
                    _ = try Identity(url)
                    let op = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url))
                    try op.validate()
                    guard op.record(paths).lastPathComponent == url.lastPathComponent else { throw conflict }
                    try op.finish(paths, database)
                } catch {
                    unresolved += 1
                }
            }
            return unresolved
        } catch {
            return 1
        }
    }
}
