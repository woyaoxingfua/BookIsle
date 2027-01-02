import CoreFoundation
import Foundation

struct ParsedTXT {
    let title: String
    let author: String
    let text: String
    let chapters: [TXTChapter]
    let segments: [SearchSegment]
}

enum TXTParser {
    private static let commonChinese: Set<Character> = Set(
        "的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经十三之进着等部度家电力里如水化高自二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天政四日那社义事平形相全表间样与关各重新线内数正心反你明看原又么利比或但质气第向道命此变条只没结解问意建月公无系军很情者最立代想已通并提直题程展五果料象员革位入常文总次品式活设及管特件长求老头基资边流路级少图山统接知较将组见计别她手角期根论运农指几九区强放决西被干做必战先回则任取据处队南给色光门即保治北造百规热领七海口东导器压志世金增争济阶油思术极交受联什认六共权收证改清己美再采转更单风切打白教速花带安场身车例真务具万每目至达走积示议声报斗完类八离华名确才科张信马节话米整空元况今集温传土许步群广石记需段研界拉林律叫且究观越织装影算低持音众书布复容儿须际商非验连断深难近矿千周委素技备半办青省列习响约支般史感劳便团往酸历市克何除消构府称太准精值号率族维划选标写存候毛亲快效斯院查江型眼王按格养易置派层片始却专状育厂京识适属圆包火住调满县局照参红细引听该铁价严"
        + "龍鳳臺灣繁體字測試這們個來時說會為對實現體閱讀書頁聲機會學習與經歷關係網絡語詞彙豐富龍馬精神鳳凰臺灣風雲閱讀經典繁體中文開始結束"
    )

    static func parse(data: Data, fileName: String, config: TXTChapterRuleConfig = .default, buildSearchIndex: Bool = true) throws -> ParsedTXT {
        guard !data.isEmpty else { throw LibraryError.emptyFile }
        let decoded = try decode(data: data)
        let text = normalize(decoded)
        guard text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil else {
            throw LibraryError.emptyFile
        }

        let fallbackTitle = (fileName as NSString).deletingPathExtension
        let title = fallbackTitle.isEmpty ? "未命名" : fallbackTitle
        let author = detectAuthor(in: text) ?? "未知作者"
        let chapters = TXTChapterDetector.detect(in: text, config: config).chapters
        let segments = buildSearchIndex ? makeSearchSegments(text: text, chapters: chapters) : []

        return ParsedTXT(
            title: title,
            author: author,
            text: text,
            chapters: chapters,
            segments: segments
        )
    }

    static func normalizedText(contentsOf url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else { throw LibraryError.emptyFile }
        let text = normalize(try decode(data: data))
        guard text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil else {
            throw LibraryError.emptyFile
        }
        return text
    }

    static func decode(data: Data) throws -> String {
        let bytes = [UInt8](data.prefix(4))

        if bytes.starts(with: [0xEF, 0xBB, 0xBF]),
           let text = String(data: data.dropFirst(3), encoding: .utf8) {
            return text
        }
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]),
           let text = String(data: data.dropFirst(4), encoding: .utf32LittleEndian) {
            return text
        }
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]),
           let text = String(data: data.dropFirst(4), encoding: .utf32BigEndian) {
            return text
        }
        if bytes.starts(with: [0xFF, 0xFE]),
           let text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
            return text
        }
        if bytes.starts(with: [0xFE, 0xFF]),
           let text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
            return text
        }
        if let text = String(data: data, encoding: .utf8), isPlausibleText(text) {
            return text
        }

        if let detected = detectFoundationEncoding(data: data),
           let text = String(data: data, encoding: detected),
           isPlausibleText(text)
        {
            return text
        }

        var candidates: [String] = []
        for encoding in [chineseEncoding(CFStringEncodings.GB_18030_2000), chineseEncoding(CFStringEncodings.big5)] {
            if let text = String(data: data, encoding: encoding), isPlausibleText(text) {
                candidates.append(text)
            }
        }
        if let best = candidates.max(by: { chineseScore($0) < chineseScore($1) }),
           chineseScore(best) > 0 {
            return best
        }
        if let bestUTF16 = decodeBOMLessUTF16(data: data) {
            return bestUTF16
        }
        throw LibraryError.invalidTextEncoding
    }

    static func chineseEncoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(encoding.rawValue)
            )
        )
    }

    static func normalize(_ input: String) -> String {
        // Avoid four whole-book Foundation substitutions for ordinary UTF-8.
        let source = input as NSString
        let special = CharacterSet(charactersIn: "\r\u{FEFF}\u{0000}")
        guard source.rangeOfCharacter(from: special).location != NSNotFound else { return input }
        let output = NSMutableString(string: input)
        for (from, to) in [("\r\n", "\n"), ("\r", "\n"), ("\u{FEFF}", ""), ("\u{0000}", "")] {
            output.replaceOccurrences(of: from, with: to, options: .literal,
                                      range: NSRange(location: 0, length: output.length))
        }
        return output as String
    }

    private static func isPlausibleText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let scalars = text.unicodeScalars
        let sampleCount = scalars.prefix(2000).count
        guard sampleCount > 0 else { return false }
        var bad = 0
        var index = 0
        for scalar in scalars {
            if index >= sampleCount { break }
            index += 1
            if scalar.value == 0 { bad += 1; continue }
            if scalar.value < 0x20, ![9, 10, 13].contains(scalar.value) {
                bad += 1
            }
        }
        return Double(bad) / Double(sampleCount) < 0.02
    }

    private static func chineseScore(_ text: String) -> Int {
        var score = 0
        for character in text.prefix(4000) {
            if commonChinese.contains(character) { score += 1 }
            if character == "，" || character == "。" || character == "“" || character == "”" { score += 1 }
        }
        return score
    }

    private static func detectFoundationEncoding(data: Data) -> String.Encoding? {
        var converted: NSString?
        var lossy = ObjCBool(false)
        let raw = NSString.stringEncoding(
            for: data,
            encodingOptions: nil,
            convertedString: &converted,
            usedLossyConversion: &lossy
        )
        guard raw != 0, !lossy.boolValue else { return nil }
        let allowed: [String.Encoding] = [
            chineseEncoding(CFStringEncodings.GB_18030_2000),
            chineseEncoding(CFStringEncodings.big5),
            .utf16, .utf16LittleEndian, .utf16BigEndian,
            .utf32, .utf32LittleEndian, .utf32BigEndian,
        ]
        return allowed.first { $0.rawValue == raw }
    }

    private static func decodeBOMLessUTF16(data: Data) -> String? {
        guard data.count >= 4, data.count.isMultiple(of: 2) else { return nil }
        let candidates = [String.Encoding.utf16LittleEndian, .utf16BigEndian].compactMap { encoding -> (String, Int)? in
            guard let text = String(data: data, encoding: encoding), isPlausibleText(text) else {
                return nil
            }
            let score = naturalTextScore(text)
            let threshold = max(3, text.unicodeScalars.prefix(4000).count / 10)
            return score >= threshold ? (text, score) : nil
        }
        return candidates.max(by: { $0.1 < $1.1 })?.0
    }

    private static func naturalTextScore(_ text: String) -> Int {
        var score = 0
        for scalar in text.unicodeScalars.prefix(4000) {
            if commonChinese.contains(Character(String(scalar))) {
                score += 2
            } else if scalar.value == 0x0A || scalar.value == 0x0D || scalar.value == 0x09
                || (0x20 ... 0x7E).contains(scalar.value)
            {
                score += 1
            } else if "，。！？；：、“”‘’（）《》".unicodeScalars.contains(scalar) {
                score += 1
            }
        }
        return score
    }

    static func makeSearchSegments(text: String, chapters: [TXTChapter]) -> [SearchSegment] {
        let nsText = text as NSString
        let total = max(nsText.length, 1)
        let targetLength = 800
        let minimumSplit = 300
        var segments: [SearchSegment] = []

        for chapter in chapters {
            let safeStart = min(max(chapter.startUTF16, 0), nsText.length)
            let safeLength = min(max(chapter.lengthUTF16, 0), nsText.length - safeStart)
            guard safeLength > 0 else { continue }
            let chapterRange = NSRange(location: safeStart, length: safeLength)
            let body = nsText.substring(with: chapterRange) as NSString
            var cursor = 0

            while cursor < body.length {
                var end = min(cursor + targetLength, body.length)
                if end < body.length {
                    let searchStart = min(cursor + minimumSplit, end)
                    let searchRange = NSRange(location: searchStart, length: end - searchStart)
                    let newline = body.range(of: "\n", options: .backwards, range: searchRange)
                    if newline.location != NSNotFound {
                        end = NSMaxRange(newline)
                    } else {
                        let composed = body.rangeOfComposedCharacterSequence(at: max(cursor, end - 1))
                        end = min(body.length, max(cursor + 1, NSMaxRange(composed)))
                    }
                }

                let localRange = NSRange(location: cursor, length: max(0, end - cursor))
                let chunk = body.substring(with: localRange)
                if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let absoluteStart = safeStart + cursor
                    segments.append(
                        SearchSegment(
                            title: chapter.title,
                            text: chunk,
                            locator: .txt(
                                TXTLocator(
                                    chapterIndex: chapter.index,
                                    utf16Offset: cursor,
                                    progression: Double(absoluteStart) / Double(total),
                                    absoluteUTF16: absoluteStart
                                )
                            )
                        )
                    )
                }
                guard end > cursor else { break }
                cursor = end
            }
        }
        return segments
    }

    private static func detectAuthor(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "(?:作者|作\\s*者)\\s*[:：]\\s*([^\\n]{1,30})"
        ) else { return nil }
        let ns = text as NSString
        let searchRange = NSRange(location: 0, length: min(ns.length, 12000))
        guard let match = regex.firstMatch(in: text, range: searchRange), match.numberOfRanges > 1 else {
            return nil
        }
        let author = ns.substring(with: match.range(at: 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "：:，,。.;；[]【】"))
        return author.isEmpty ? nil : String(author.prefix(30))
    }

    private static func detectChapters(in text: String) -> [TXTChapter] {
        TXTChapterDetector.detect(in: text, config: .default).chapters
    }
}

// Byte offsets are valid only for the immutable imported UTF-8 file. No text
// is stored here. The index lives in the same library database as the book.
struct TXTBlockIndex: Codable, Sendable {
    struct Cut: Codable, Sendable {
        let byte: Int
        let utf16: Int
    }
    let cuts: [Cut]

    // An absent encoding denotes the original UTF-8 v1 format.
    var encodingID: UInt?
    var encoding: String.Encoding { String.Encoding(rawValue: encodingID ?? String.Encoding.utf8.rawValue) }

    func valid(for size: Int) -> Bool {
        cuts.count >= 2 && cuts.first?.byte == 0 && cuts.first?.utf16 == 0 &&
        cuts.last?.byte == size && zip(cuts, cuts.dropFirst()).allSatisfy {
            $0.byte < $1.byte && $0.utf16 < $1.utf16 && $1.utf16 <= size * 2
        }
    }

    static func build(data: Data, normalized: String) -> TXTBlockIndex? {
        let expected = normalized as NSString
        return scan(data: data, length: expected.length) { offset, chunk in
            expected.substring(with: NSRange(location: offset, length: chunk.utf16.count)).utf16.elementsEqual(chunk.utf16)
        }
    }

    // Old imports have no encoding field. Check the stored text and UTF-16 extent
    // before accepting a candidate. Never materialize a whole decoded book here.
    static func scan(data: Data, length: Int, matches: (Int, String) -> Bool) -> TXTBlockIndex? {
        guard data.count > 96 * 1024, length > 0 else { return nil }
        let encodings: [String.Encoding] = [.utf8, .utf16LittleEndian, .utf16BigEndian,
            TXTParser.chineseEncoding(.GB_18030_2000), TXTParser.chineseEncoding(.big5),
            .utf32LittleEndian, .utf32BigEndian]
        for encoding in encodings {
            if Task.isCancelled { return nil }
            if let index = scan(data, encoding, length, matches) { return index }
        }
        return nil
    }

    private static func scan(_ data: Data, _ encoding: String.Encoding, _ length: Int,
                             _ matches: (Int, String) -> Bool) -> TXTBlockIndex? {
        var cuts = [Cut(byte: 0, utf16: 0)]
        var start = 0, units = 0
        while start < data.count {
            guard !Task.isCancelled else { return nil }
            // Decode with lookahead so CRLF, surrogate pairs and composed characters
            // straddling the target cut stay together.
            let limit = min(data.count, start + 20480)
            var end = limit
            var raw: String?
            repeat {
                raw = String(data: data[start..<end], encoding: encoding)
                if raw != nil { break }
                end -= 1
            } while limit < data.count && limit - end < 4
            guard let raw else { return nil }
            let ns = raw as NSString
            var chunk = raw
            if ns.length > 4096 {
                let newline = ns.range(of: "\n", options: .backwards, range: NSRange(location: 3584, length: 512))
                let stop = newline.location == NSNotFound
                    ? NSMaxRange(ns.rangeOfComposedCharacterSequence(at: 4095)) : NSMaxRange(newline)
                chunk = ns.substring(to: stop)
                guard let bytes = chunk.data(using: encoding), !bytes.isEmpty,
                      data[start..<end].starts(with: bytes) else { return nil }
                end = start + bytes.count
            }
            let text = TXTParser.normalize(chunk)
            let count = text.utf16.count
            guard count > 0, units + count <= length, matches(units, text) else { return nil }
            units += count
            cuts.append(Cut(byte: end, utf16: units))
            start = end
        }
        guard units == length else { return nil }
        return TXTBlockIndex(cuts: cuts, encodingID: encoding.rawValue)
    }

    func block(at offset: Int) -> Int {
        var lo = 0, hi = cuts.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if cuts[mid].utf16 <= offset { lo = mid } else { hi = mid }
        }
        return lo
    }
}

// Small files and unsupported encodings retain the legacy decoder.
struct TXTSource: @unchecked Sendable {
    let index: TXTBlockIndex?
    private let data: Data
    private let decoded: NSString
    var length: Int { index?.cuts.last?.utf16 ?? decoded.length }

    init(text: String) {
        index = nil
        data = Data()
        decoded = text as NSString
    }

    init(url: URL, index: TXTBlockIndex?) throws {
        if let index, index.cuts.count >= 2,
           index.cuts.first?.byte == 0, index.cuts.first?.utf16 == 0,
           zip(index.cuts, index.cuts.dropFirst()).allSatisfy({ $0.byte < $1.byte && $0.utf16 < $1.utf16 }),
           let mapped = try? Data(contentsOf: url, options: .mappedIfSafe),
           index.cuts.last?.byte == mapped.count {
            data = mapped
            self.index = index
            decoded = ""
        } else {
            self.index = nil
            data = Data()
            decoded = try TXTParser.normalizedText(contentsOf: url) as NSString
        }
    }

    func substring(with range: NSRange) -> String {
        guard let index, range.length > 0 else { return range.length == 0 ? "" : decoded.substring(with: range) }
        let start = index.cuts[index.block(at: range.location)]
        let end = index.cuts[index.block(at: NSMaxRange(range) - 1) + 1]
        let text = TXTParser.normalize(String(data: data[start.byte..<end.byte], encoding: index.encoding) ?? "")
        let local = NSRange(location: range.location - start.utf16, length: range.length)
        guard NSMaxRange(local) <= text.utf16.count else { return "" }
        return (text as NSString).substring(with: local)
    }

    var fullText: String { substring(with: NSRange(location: 0, length: length)) }

    func fallbackCut(at mark: Int) -> Int {
        let search = NSRange(location: mark - 512, length: 512)
        let newline = decoded.range(of: "\n", options: .backwards, range: search)
        return newline.location == NSNotFound
            ? decoded.rangeOfComposedCharacterSequence(at: mark).location : NSMaxRange(newline)
    }
}
