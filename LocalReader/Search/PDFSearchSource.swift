import Foundation

enum PDFSearchSource {
    static func scan(url: URL, opened: PDFDocumentWorker?, visit: SearchTextVisitor) async throws -> Bool {
        guard let document = opened ?? PDFDocumentWorker(url: url, password: nil) else { throw LibraryError.invalidPDF }
        let total = await document.pageCount
        guard total > 0 else { throw LibraryError.invalidPDF }
        var readable = false
        for index in 0..<total {
            try Task.checkCancellation()
            let pageText = await document.text(on: index)
            guard let text = pageText, text.contains(where: { !$0.isWhitespace }) else { continue }
            readable = true
            let more = try await visit("第 \(index + 1) 页", text) {
                .pdf(PDFLocator(pageIndex: index, progression: Double(index) / Double(total)))
            }
            if !more { break }
        }
        return readable
    }
}
