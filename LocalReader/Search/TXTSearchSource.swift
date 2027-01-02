import Foundation

struct TXTSearchSource {
    let source: TXTSource
    let chapters: [TXTChapter]

    /// Own matches by their start, using lookahead across both mapped blocks and chapter boundaries.
    func scan(matcher: SearchMatcher, limit: Int,
              emit: (String, String, ReadingLocator) async throws -> Void) async throws {
        var chapter = 0
        var remaining = limit
        var next = 0
        let width = max(32 * 1024, matcher.overlap)
        for offset in stride(from: 0, to: source.length, by: width) {
            try Task.checkCancellation()
            let base = max(0, offset - 48)
            let end = min(source.length, offset + width)
            let size = min(source.length, end + matcher.overlap + 40) - base
            let text = source.substring(with: NSRange(location: base, length: size)) as NSString
            guard text.length == size else { throw CocoaError(.fileReadCorruptFile) }
            let ranges = try matcher.matches(in: text, from: max(next, offset) - base,
                                             before: end - base, limit: remaining)
            for range in ranges {
                let absolute = base + range.location
                while chapter + 1 < chapters.count, chapters[chapter + 1].startUTF16 <= absolute {
                    chapter += 1
                }
                let current = chapters.isEmpty ? nil : chapters[chapter]
                let target = TXTLocator(chapterIndex: current?.index ?? 0,
                                        utf16Offset: max(0, absolute - (current?.startUTF16 ?? 0)),
                                        progression: Double(absolute) / Double(source.length),
                                        absoluteUTF16: absolute)
                try await emit(current?.title ?? "正文", SearchMatcher.snippet(text, range), .txt(target))
                next = absolute + range.length
                remaining -= 1
                if remaining == 0 { return }
            }
        }
    }
}
