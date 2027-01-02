import PDFKit

enum PDFSearchSource {
    static func scan(url: URL, visit: SearchTextVisitor) async throws -> Bool {
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { throw LibraryError.invalidPDF }
        guard !document.isLocked else { throw LibraryError.drmProtected }
        let total = document.pageCount
        var readable = false
        for index in 0..<total {
            try Task.checkCancellation()
            let pageText = autoreleasepool { document.page(at: index)?.string }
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
