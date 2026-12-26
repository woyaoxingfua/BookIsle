import CryptoKit
import Foundation

struct SerialHeader {
    let end: Int
    let identity: String

    // Match edition counters only in short metadata lines. Never omit a chapter,
    // introduction or a changed paragraph to make an update pass.
    static func parse(_ text: String) -> Self? {
        let head = String(text.prefix(512)) as NSString
        let range = NSRange(location: 0, length: head.length)
        guard let match = counter.firstMatch(in: head as String, range: range) else { return nil }
        let line = head.lineRange(for: match.range)
        let label = head.substring(with: line)
        guard line.length <= 200, label.hasSuffix("\n"),
              head.substring(to: NSMaxRange(line)).range(
                of: #"(?im)^\h*(?:第[一二三四五六七八九十百千万零〇两0-9０-９]+[章回节卷]|chapter\h+[0-9]+)"#,
                options: .regularExpression) == nil,
              label.range(of: #"[。！？；]"#, options: .regularExpression) == nil,
              label.contains("《") || label.contains("连载") || label.contains("整理") ||
              label.contains("排版") || label.contains("更新") || label.contains("作者") else { return nil }
        let end = NSMaxRange(line)
        let prefix = head.substring(to: end) as NSString
        let identity = prefix.replacingCharacters(in: match.range(at: 1), with: "#")
        return Self(end: end, identity: identity)
    }

    private static let counter = try! NSRegularExpression(
        pattern: #"(?:[0-9]{1,7}\h*[_～~—至\-]|更新至第?|共|全)\h*([0-9]{1,7})(?=\h*(?:章|回|节|连载|完结|[+＋_]|$))"#,
        options: [.anchorsMatchLines])

    static func alignment(_ old: String, _ new: String) -> Alignment? {
        guard let a = parse(old), let b = parse(new),
              a.identity.utf16.elementsEqual(b.identity.utf16) else { return nil }
        let n = old.utf16.count - a.end
        guard n >= 128, new.utf16.count - b.end > n,
              new.utf16.dropFirst(b.end).starts(with: old.utf16.dropFirst(a.end)),
              (new as NSString).rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
                options: [], range: NSRange(location: b.end + n, length: new.utf16.count - b.end - n)).location != NSNotFound
        else { return nil }
        return Alignment(oldStart: a.end, shift: b.end - a.end)
    }

    struct Alignment: Equatable {
        let oldStart: Int
        let shift: Int
    }
}

/// One user-selected original, in memory only. Compare the same plaintext bytes whose
/// hashes are checked. The caller owns the library/session and must drop this on lock.
struct TXTAppendReview {
    enum Outcome: Equatable {
        case identicalFile
        case identicalText
        case shorter
        case changedPrefix(firstDifferenceUTF16: Int)
        case whitespaceOnly
        // Even a complete match needs confirmation. Short prefixes, uncertain encodings,
        // multiple matches and conflicts with other books require review in the caller.
        case appendCandidate
    }

    struct Comparison {
        let originalHash: String
        let incomingHash: String
        let originalUTF16: Int
        let incomingUTF16: Int
        let outcome: Outcome

        var header: SerialHeader.Alignment?
        var changedLine: String?
        var appendStart: Int { originalUTF16 + (header?.shift ?? 0) }

        var appendedUTF16: Range<Int>? {
            outcome == .appendCandidate ? appendStart..<incomingUTF16 : nil
        }
    }

    enum ReviewError: Error {
        case originalHashMismatch
    }

    let originalHash: String
    let anchors: TXTAnchorResolver

    init(original: Data, expectedOriginalHash: String, chapters: [TXTChapter]) throws {
        try Task.checkCancellation()
        let hash = Self.digest(original)
        guard hash == expectedOriginalHash else { throw ReviewError.originalHashMismatch }
        originalHash = hash
        anchors = TXTAnchorResolver(normalizedText: try Self.decode(original), chapters: chapters)
    }

    func compare(incoming: Data) throws -> Comparison {
        try Task.checkCancellation()
        let hash = Self.digest(incoming)
        let old = anchors.text
        func result(_ outcome: Outcome, _ length: Int) -> Comparison {
            Comparison(originalHash: originalHash, incomingHash: hash, originalUTF16: old.length,
                       incomingUTF16: length, outcome: outcome)
        }
        guard hash != originalHash else { return result(.identicalFile, old.length) }
        let new = try Self.decode(incoming)
        let length = new.utf16.count
        guard length >= old.length else { return result(.shorter, length) }

        // String equality and hasPrefix accept canonical equivalence. Locator offsets
        // require the exact UTF-16 sequence, even across a new combining mark at EOF.
        for (offset, pair) in zip((old as String).utf16, new.utf16).enumerated() {
            if offset.isMultiple(of: 65536) { try Task.checkCancellation() }
            if pair.0 != pair.1 {
                if offset < 1024, let header = SerialHeader.alignment(old as String, new) {
                    var match = result(.appendCandidate, length)
                    match.header = header
                    return match
                }
                // Only the on-screen review receives this short, transient context.
                func excerpt(_ text: NSString) -> String {
                    let start = max(0, offset - 8)
                    let range = NSRange(location: start, length: min(18, text.length - start))
                    return text.substring(with: text.rangeOfComposedCharacterSequences(for: range))
                        .replacingOccurrences(of: "\n", with: "↵")
                        .replacingOccurrences(of: "\t", with: "⇥")
                }
                var changed = result(.changedPrefix(firstDifferenceUTF16: offset), length)
                changed.changedLine = "原书　\(excerpt(old))\n新版　\(excerpt(new as NSString))"
                return changed
            }
        }
        guard length > old.length else { return result(.identicalText, length) }
        let tail = NSRange(location: old.length, length: length - old.length)
        let content = (new as NSString).rangeOfCharacter(
            from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: tail
        )
        return result(content.location == NSNotFound ? .whitespaceOnly : .appendCandidate, length)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func decode(_ data: Data) throws -> String {
        guard !data.isEmpty else { throw LibraryError.emptyFile }
        let text = TXTParser.normalize(try TXTParser.decode(data: data))
        guard text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil else {
            throw LibraryError.emptyFile
        }
        try Task.checkCancellation()
        return text
    }
}

/// Pure conversion for one normalized TXT revision. No chapter-rule identity was
/// recorded in legacy locators, so a chapter index on its own is never evidence.
struct TXTAnchorResolver {
    enum Evidence: Equatable {
        case absolute
        case chapterAndProgress
        case highlightRangeAndQuote
    }

    enum Uncertainty: Equatable {
        case incompatibleLocator
        case invalidPosition
        case unverifiedChapter
        case possibleLastPage
        case inconsistentProgress
        case unverifiedHighlight
    }

    enum Resolution: Equatable {
        case unread
        case verified(absoluteUTF16: Int, evidence: Evidence)
        case needsConfirmation(Uncertainty)
    }

    fileprivate let text: NSString
    private let chapters: [TXTChapter]

    init(normalizedText: String, chapters: [TXTChapter]) {
        let source = normalizedText as NSString
        text = source
        // TXTChapterDetector may omit a short metadata prefix. Require a contiguous
        // table from the first heading through EOF, without assuming it starts at 0.
        var next = chapters.first?.startUTF16 ?? 0
        for (index, chapter) in chapters.enumerated() {
            guard chapter.index == index, chapter.startUTF16 == next,
                  Self.isBoundary(next, in: source), chapter.lengthUTF16 > 0,
                  chapter.lengthUTF16 <= source.length - next else {
                self.chapters = []
                return
            }
            next += chapter.lengthUTF16
        }
        self.chapters = next == source.length ? chapters : []
    }

    /// Pass nil only when no progress was recorded, never for a decoding failure.
    /// Supply absoluteUTF16 only after verifying its normalization version and book.
    func resolve(_ locator: ReadingLocator?, absoluteUTF16: Int? = nil) -> Resolution {
        guard let locator else { return absoluteUTF16 == nil ? .unread : .needsConfirmation(.invalidPosition) }
        guard case let .txt(target) = locator else { return .needsConfirmation(.incompatibleLocator) }
        if !target.isLegacy {
            guard let stored = target.currentAbsoluteUTF16 else { return .needsConfirmation(.incompatibleLocator) }
            guard validPosition(stored), absoluteUTF16 == nil || absoluteUTF16 == stored else {
                return .needsConfirmation(.invalidPosition)
            }
            return .verified(absoluteUTF16: stored, evidence: .absolute)
        }
        if let absoluteUTF16 {
            guard validPosition(absoluteUTF16) else { return .needsConfirmation(.invalidPosition) }
            return .verified(absoluteUTF16: absoluteUTF16, evidence: .absolute)
        }
        guard (0...1).contains(target.progression), target.utf16Offset >= 0 else {
            return .needsConfirmation(.invalidPosition)
        }
        // reportCurrentPage emits 1.0 for the *start* of the last visible page.
        guard target.progression != 1 else { return .needsConfirmation(.possibleLastPage) }
        guard chapters.indices.contains(target.chapterIndex) else { return .needsConfirmation(.unverifiedChapter) }
        let chapter = chapters[target.chapterIndex]
        guard target.utf16Offset < chapter.lengthUTF16 else { return .needsConfirmation(.unverifiedChapter) }
        let start = chapter.startUTF16 + target.utf16Offset
        guard validPosition(start) else { return .needsConfirmation(.invalidPosition) }
        guard target.progression == Double(start) / Double(text.length) else {
            return .needsConfirmation(.inconsistentProgress)
        }
        return .verified(absoluteUTF16: start, evidence: .chapterAndProgress)
    }

    func resolve(highlight: Highlight) -> Resolution {
        guard case let .txt(target) = highlight.locator else { return .needsConfirmation(.incompatibleLocator) }
        guard let start = highlight.txtRangeStart, let end = highlight.txtRangeEnd,
              validPosition(start), start < end, Self.isBoundary(end, in: text),
              target.isLegacy || target.currentAbsoluteUTF16 == start,
              target.progression == Double(start) / Double(text.length),
              end - start == highlight.quote.utf16.count,
              text.substring(with: NSRange(location: start, length: end - start))
                .utf16.elementsEqual(highlight.quote.utf16) else {
            // Sanitized/traditionalized display quotes may differ from the raw text.
            return .needsConfirmation(.unverifiedHighlight)
        }
        return .verified(absoluteUTF16: start, evidence: .highlightRangeAndQuote)
    }

    /// Preview a confirmed old offset in the incoming revision, without writing it.
    func locator(at absoluteUTF16: Int) -> TXTLocator? {
        guard validPosition(absoluteUTF16) else { return nil }
        var low = 0, high = chapters.count
        while low < high {
            let mid = low + (high - low) / 2
            if chapters[mid].startUTF16 <= absoluteUTF16 { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let chapter = chapters[low - 1]
        return TXTLocator(chapterIndex: chapter.index, utf16Offset: absoluteUTF16 - chapter.startUTF16,
                          progression: Double(absoluteUTF16) / Double(text.length), absoluteUTF16: absoluteUTF16)
    }

    private func validPosition(_ offset: Int) -> Bool {
        offset < text.length && Self.isBoundary(offset, in: text)
    }

    private static func isBoundary(_ offset: Int, in source: NSString) -> Bool {
        guard offset >= 0, offset <= source.length else { return false }
        return offset == source.length || !(0xDC00...0xDFFF).contains(source.character(at: offset))
    }
}
