import CryptoKit
import Foundation

/// Prepare a separate session. The active session stays untouched until the
/// encrypted replacement snapshot is published by the main actor.
struct PrivateTXTAppend {
    let candidate: PrivateVaultSession
    let updated: Book
    private let snapshot: Data
    private let journal: Journal

    private struct Journal: Codable {
        let bookId: String
        let oldName: String
        let newName: String
        let oldHash: String
        let newHash: String
        let oldFileDigest: String
        let newFileDigest: String

        static func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        static func url(_ store: PrivateVaultStore) -> URL {
            store.paths.privateVaultDir.appendingPathComponent("pending-revision.bin")
        }

        static func read(_ store: PrivateVaultStore) throws -> Self? {
            let url = url(store)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let sealed = try Data(contentsOf: url)
            let data = try VaultCrypto.open(sealed, using: store.key)
            return try JSONDecoder().decode(Self.self, from: data)
        }

        func save(_ store: PrivateVaultStore) throws {
            let sealed = try VaultCrypto.seal(JSONEncoder().encode(self), using: store.key)
            try sealed.write(to: Self.url(store), options: .withoutOverwriting)
        }

        func finish(_ session: PrivateVaultSession) throws {
            let store = session.store
            guard LibraryPaths.isSafeFileName(oldName), LibraryPaths.isSafeFileName(newName),
                  oldName != newName, oldName.hasSuffix(".lrbook"), newName.hasSuffix(".lrbook"),
                  let book = try session.database.book(id: bookId),
                  book.format == .txt else { throw TXTAppendDatabaseError.fileConflict }
            let obsolete: String
            let digest: String
            let retainedDigest: String
            if book.fileName == newName, book.fileHash == newHash {
                obsolete = oldName
                digest = oldFileDigest
                retainedDigest = newFileDigest
            } else if book.fileName == oldName, book.fileHash == oldHash {
                obsolete = newName
                digest = newFileDigest
                retainedDigest = oldFileDigest
            } else {
                throw TXTAppendDatabaseError.staleBook
            }
            guard try !session.database.fetchBooks().contains(where: {
                $0.fileName.caseInsensitiveCompare(obsolete) == .orderedSame
            }) else { throw TXTAppendDatabaseError.fileConflict }
            let kept = store.filesDir.appendingPathComponent(book.fileName)
            let retired = store.filesDir.appendingPathComponent(obsolete)
            guard try Self.digest(Data(contentsOf: kept, options: .mappedIfSafe)) == retainedDigest else {
                throw TXTAppendDatabaseError.fileConflict
            }
            if FileManager.default.fileExists(atPath: retired.path) {
                let values = try retired.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      try Self.digest(Data(contentsOf: retired, options: .mappedIfSafe)) == digest else {
                    throw TXTAppendDatabaseError.fileConflict
                }
                try FileManager.default.removeItem(at: retired)
            }
            try FileManager.default.removeItem(at: Self.url(store))
        }
    }

    /// Called with a freshly opened session after authentication. Never infer
    /// the winning snapshot from the mere existence of a staged book file.
    static func recover(in session: PrivateVaultSession) throws {
        try Journal.read(session.store)?.finish(session)
    }

    static func prepare(in session: PrivateVaultSession, book: Book,
                        original: Data, incoming: Data) throws -> Self {
        let store = session.store
        try Task.checkCancellation()
        try session.persist()
        let candidate = try store.openSession()
        do {
            try recover(in: candidate)
            guard LibraryPaths.isSafeFileName(book.fileName) else { throw TXTAppendDatabaseError.fileConflict }
            let oldFile = store.filesDir.appendingPathComponent(book.fileName)
            let oldBytes = try Data(contentsOf: oldFile, options: .mappedIfSafe)
            guard try VaultCrypto.open(oldBytes, using: store.key) == original else {
                throw TXTAppendDatabaseError.staleBook
            }
            let newName = UUID().uuidString.lowercased() + ".lrbook"
            let updated = try candidate.database.applyTXTAppend(
                book: book, original: original, incoming: incoming, fileName: newName, coverPath: book.coverPath
            )
            let encrypted = try VaultCrypto.seal(incoming, using: store.key)
            let pending = Journal(
                bookId: book.id, oldName: book.fileName, newName: newName,
                oldHash: book.fileHash, newHash: updated.fileHash,
                oldFileDigest: Journal.digest(oldBytes), newFileDigest: Journal.digest(encrypted)
            )
            let dbCopy = candidate.directory.appendingPathComponent("revision.sqlite")
            defer { try? FileManager.default.removeItem(at: dbCopy) }
            try candidate.database.snapshot(to: dbCopy)
            let snapshot = try VaultCrypto.seal(Data(contentsOf: dbCopy), using: store.key)
            try Task.checkCancellation()
            let url = store.filesDir.appendingPathComponent(newName)
            guard !FileManager.default.fileExists(atPath: url.path) else { throw TXTAppendDatabaseError.fileConflict }
            try pending.save(store)
            do {
                try encrypted.write(to: url, options: .withoutOverwriting)
                guard try Journal.digest(Data(contentsOf: url, options: .mappedIfSafe)) == pending.newFileDigest else {
                    throw TXTAppendDatabaseError.fileConflict
                }
            } catch {
                try? pending.finish(session)
                throw error
            }
            return Self(candidate: candidate, updated: updated, snapshot: snapshot, journal: pending)
        } catch {
            candidate.closeAndCleanup()
            throw error
        }
    }

    func discard(keeping active: PrivateVaultSession) {
        candidate.closeAndCleanup()
        try? journal.finish(active)
    }

    /// Synchronous on purpose. Locking cannot race the snapshot replacement
    /// and installation of its matching session in AppEnvironment.
    func publish() throws {
        try snapshot.write(to: candidate.store.encryptedDatabaseURL, options: .atomic)
    }
}
