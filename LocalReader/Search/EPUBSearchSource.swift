import Foundation
import ReadiumShared

enum EPUBSearchSource {
    static func scan(url: URL, opened: Publication?, visit: SearchTextVisitor) async throws -> Bool {
        let publication: Publication
        if let opened { publication = opened } else { publication = try await BookImporter.openEPUB(url: url) }
        guard let iterator = publication.content()?.iterator() else { return false }
        var readable = false
        while true {
            try Task.checkCancellation()
            guard let element = try await iterator.next() else { break }
            // Readium joins inline segments within each textual element.
            guard let text = (element as? TextualContentElement)?.text,
                  text.contains(where: { !$0.isWhitespace }) else { continue }
            readable = true
            let title = element.locator.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let more = try await visit(title.isEmpty ? "正文" : title, text) {
                .epub(data: try element.locator.jsonData())
            }
            if !more { break }
        }
        return readable
    }
}
