import Foundation

/// Capture one shelf. Decryption, metadata reads and scanning run off the main actor.
struct SearchLibrary {
    let database: AppDatabase
    let paths: LibraryPaths
    let session: PrivateVaultSession?

    func scan(_ book: Book, matcher: SearchMatcher, limit: Int, reader: OpenSearchBook? = nil,
              receive: ([SearchHit]) async throws -> Void) async throws -> SearchEngine.Outcome {
        try Task.checkCancellation()
        let temporary = try reader == nil ? session?.temporarySearchURL(for: book) : nil
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        let url = reader?.file ?? temporary ?? paths.fileURL(named: book.fileName)
        var document = try database.searchDocument(for: book, url: url)
        document.reader = reader
        return try await SearchEngine.scan(document, matcher: matcher, limit: limit, receive: receive)
    }
}

extension AppDatabase {
    func searchDocument(for book: Book, url: URL) throws -> SearchDocument {
        guard book.format == .txt else { return SearchDocument(book: book, url: url) }
        return try SearchDocument(book: book, url: url, chapters: chapters(bookId: book.id),
                                  index: txtIndex(bookId: book.id))
    }
}
