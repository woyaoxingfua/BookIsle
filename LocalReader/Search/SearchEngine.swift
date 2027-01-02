import ReadiumShared
import Foundation

/// Immutable input for one scan. No reader views or database handles in the matcher.
struct SearchDocument {
    let book: Book
    let url: URL
    let chapters: [TXTChapter]
    let index: TXTBlockIndex?
    var publication: Publication?

    init(book: Book, url: URL, chapters: [TXTChapter] = [], index: TXTBlockIndex? = nil) {
        self.book = book
        self.url = url
        self.chapters = chapters
        self.index = index
    }
}

extension AppDatabase {
    func searchDocument(for book: Book, url: URL) throws -> SearchDocument {
        guard book.format == .txt else { return SearchDocument(book: book, url: url) }
        return try SearchDocument(book: book, url: url, chapters: chapters(bookId: book.id),
                                  index: txtIndex(bookId: book.id))
    }
}

enum SearchEngine {
    struct Outcome {
        let count: Int
        let hasText: Bool
    }

    /// Awaiting the receiver bounds pending UI updates and keeps cancellation structured.
    static func scan(_ document: SearchDocument, matcher: SearchMatcher, limit: Int,
                     receive: ([SearchHit]) async throws -> Void) async throws -> Outcome {
        try Task.checkCancellation()
        guard limit > 0 else { return Outcome(count: 0, hasText: false) }
        let book = document.book
        var pending: [SearchHit] = []
        var count = 0
        var last = ContinuousClock.now

        func emit(_ title: String, _ snippet: String, _ locator: ReadingLocator) async throws {
            try Task.checkCancellation()
            pending.append(SearchHit(id: "\(book.id)-\(count)", bookId: book.id, bookTitle: book.title,
                                     format: book.format, title: title, snippet: snippet, locator: locator))
            count += 1
            if count == 1 || pending.count >= 20 || last.duration(to: .now) >= .milliseconds(80) {
                try await receive(pending)
                pending.removeAll(keepingCapacity: true)
                last = .now
            }
        }

        func visit(_ title: String, _ text: String, _ locator: () throws -> ReadingLocator) async throws -> Bool {
            let body = text as NSString
            let matches = try matcher.matches(in: body, limit: limit - count)
            if !matches.isEmpty {
                let target = try locator()
                for range in matches {
                    try await emit(title, SearchMatcher.snippet(body, range), target)
                }
            }
            return count < limit
        }

        let readable: Bool
        switch book.format {
        case .txt:
            let source = try TXTSource(url: document.url, index: document.index)
            readable = source.length > 0
            try await TXTSearchSource(source: source, chapters: document.chapters)
                .scan(matcher: matcher, limit: limit, emit: emit)
        case .pdf:
            readable = try await PDFSearchSource.scan(url: document.url, visit: visit)
        case .epub:
            readable = try await EPUBSearchSource.scan(url: document.url, opened: document.publication, visit: visit)
        }
        try Task.checkCancellation()
        if !pending.isEmpty { try await receive(pending) }
        return Outcome(count: count, hasText: readable)
    }
}

typealias SearchTextVisitor = (String, String, () throws -> ReadingLocator) async throws -> Bool
