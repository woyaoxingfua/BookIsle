import Foundation

/// Ranges and reader anchors use UTF-16 offsets into the unmodified text.
struct SearchMatcher {
    private let terms: [String]
    let overlap: Int

    init(_ query: String, conversion: ChineseConversionMode = .none) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var variants = term.isEmpty ? [] : [term]
        let inverse: ChineseConversionMode? = switch conversion {
        case .none: nil
        case .simplifiedToTraditional: .traditionalToSimplified
        case .traditionalToSimplified: .simplifiedToTraditional
        }
        if let inverse, !term.isEmpty {
            let other = ChineseVariantConverter.convert(term, mode: inverse)
            if !other.isEmpty, other != term { variants.append(other) }
        }
        terms = variants
        overlap = max(48, variants.map { $0.utf16.count }.max() ?? 0)
    }

    func matches(in text: NSString, from start: Int = 0, before end: Int? = nil, limit: Int) throws -> [NSRange] {
        guard limit > 0 else { return [] }
        var ranges: [Int: NSRange] = [:]
        for term in terms {
            var cursor = start
            var count = 0
            while cursor < text.length, count < limit {
                try Task.checkCancellation()
                let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                                       range: NSRange(location: cursor, length: text.length - cursor))
                guard range.location < (end ?? text.length), range.length > 0 else { break }
                ranges[range.location] = range
                count += 1
                cursor = NSMaxRange(range)
            }
        }
        return Array(ranges.values.sorted { $0.location < $1.location }.prefix(limit))
    }

    static func snippet(_ text: NSString, _ range: NSRange) -> String {
        let start = max(0, range.location - 28)
        let end = min(text.length, range.location + min(120, range.length) + 38)
        let safe = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        return (start > 0 ? "…" : "") + text.substring(with: safe).replacingOccurrences(of: "\n", with: " ")
            + (end < text.length ? "…" : "")
    }
}
