import Foundation

/// Pure range calculations used by TXT/PDF cross-page highlights and tests.
enum TXTGlobalHighlightSlicer {
    static func slices(globalRange: NSRange, pageRanges: [NSRange]) -> [NSRange] {
        guard globalRange.length > 0 else { return [] }
        return pageRanges.compactMap { page in
            let intersection = NSIntersectionRange(globalRange, page)
            guard intersection.length > 0 else { return nil }
            return NSRange(
                location: intersection.location - page.location,
                length: intersection.length
            )
        }
    }
}

struct PDFPageCharSlice: Equatable {
    let pageIndex: Int
    let range: NSRange
}

enum PDFHighlightRangeResolver {
    /// Resolves persisted `(startPage, startCharOffset) -> (endPage, endCharOffset)`
    /// anchors into per-page character ranges. End offset is exclusive.
    static func slices(
        startPage: Int,
        startCharOffset: Int,
        endPage: Int,
        endCharOffset: Int,
        pageLengths: [Int: Int]
    ) -> [PDFPageCharSlice] {
        guard startPage <= endPage, !pageLengths.isEmpty else { return [] }
        var result: [PDFPageCharSlice] = []
        for pageIndex in startPage...endPage {
            guard let length = pageLengths[pageIndex], length > 0 else { continue }
            let lower = pageIndex == startPage ? min(max(startCharOffset, 0), length) : 0
            let upper: Int
            if pageIndex == endPage {
                upper = min(max(endCharOffset, 0), length)
            } else {
                upper = length
            }
            guard upper > lower else { continue }
            result.append(
                PDFPageCharSlice(
                    pageIndex: pageIndex,
                    range: NSRange(location: lower, length: upper - lower)
                )
            )
        }
        return result
    }
}

enum ReaderDictionarySupport {
    static func normalizedTerm(from raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }
}
