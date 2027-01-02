import Foundation
import ReadiumShared
import SwiftUI

/// Capture one shelf. Decryption, metadata reads and scanning run off the main actor.
struct SearchLibrary {
    let database: AppDatabase
    let paths: LibraryPaths
    let session: PrivateVaultSession?

    func scan(_ book: Book, matcher: SearchMatcher, limit: Int, publication: Publication? = nil,
              receive: ([SearchHit]) async throws -> Void) async throws -> SearchEngine.Outcome {
        try Task.checkCancellation()
        let temporary = try publication == nil ? session?.temporarySearchURL(for: book) : nil
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        let url = temporary ?? paths.fileURL(named: book.fileName)
        var document = try database.searchDocument(for: book, url: url)
        document.publication = publication
        return try await SearchEngine.scan(document, matcher: matcher, limit: limit, receive: receive)
    }
}

@MainActor
final class SearchCoordinator: ObservableObject {
    @Published private(set) var hits: [SearchHit] = []
    @Published private(set) var running = false
    @Published private(set) var message: String?
    @Published private(set) var started = false
    private var task: Task<Void, Never>?

    func reset() {
        stop()
        hits = []
        message = nil
        started = false
    }

    func stop() {
        task?.cancel()
        task = nil
        if running { message = "已停止搜索" }
        running = false
    }

    func start(_ query: String, books: [Book], environment: AppEnvironment, publication: Publication? = nil) {
        reset()
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let library = environment.searchLibrary
        let revision = environment.searchRevision
        let matcher = SearchMatcher(query, conversion: environment.preferences.chineseConversion)
        let limit = 500
        running = true
        started = true
        task = Task { [weak self, weak environment] in
            var failures = 0
            var unreadable = 0
            for (index, book) in books.enumerated() {
                guard !Task.isCancelled, environment?.searchRevision == revision, let self else { return }
                self.message = books.count > 1 ? "正在搜索 \(index + 1)/\(books.count)" : "正在搜索…"
                do {
                    let result = try await library.scan(book, matcher: matcher, limit: limit - self.hits.count,
                                                        publication: publication) { batch in
                        try Task.checkCancellation()
                        guard environment?.searchRevision == revision else { throw CancellationError() }
                        self.hits.append(contentsOf: batch)
                    }
                    if !result.hasText { unreadable += 1 }
                } catch is CancellationError {
                    return
                } catch {
                    failures += 1
                }
                guard !Task.isCancelled, environment?.searchRevision == revision else { return }
                if self.hits.count >= limit { break }
            }
            guard !Task.isCancelled, environment?.searchRevision == revision, let self else { return }
            self.running = false
            self.task = nil
            var notes: [String] = []
            if self.hits.count >= limit { notes.append("仅显示前 \(limit) 条，请缩小搜索范围") }
            if failures > 0 { notes.append("\(failures) 本无法读取") }
            if unreadable > 0 { notes.append("\(unreadable) 本没有可搜索的文字") }
            self.message = notes.isEmpty ? nil : notes.joined(separator: " · ")
        }
    }
}

struct SearchProgress: View {
    @ObservedObject var search: SearchCoordinator

    var body: some View {
        if let message = search.message {
            HStack {
                if search.running { ProgressView().controlSize(.small) }
                Text(message).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if search.running { Button("停止") { search.stop() } }
            }
        }
    }
}
