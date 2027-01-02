import ReadiumShared
import SwiftUI
import UIKit

struct ReaderTextSelection {
    let locator: ReadingLocator
    let quote: String
    let txtRangeStart: Int?
    let txtRangeEnd: Int?
    let pdfRects: [PDFRect]?
    let pdfStartPage: Int?
    let pdfStartCharOffset: Int?
    let pdfEndPage: Int?
    let pdfEndCharOffset: Int?
    let pdfPageRects: [PDFPageRect]?

    init(
        locator: ReadingLocator,
        quote: String,
        txtRangeStart: Int?,
        txtRangeEnd: Int?,
        pdfRects: [PDFRect]?,
        pdfStartPage: Int? = nil,
        pdfStartCharOffset: Int? = nil,
        pdfEndPage: Int? = nil,
        pdfEndCharOffset: Int? = nil,
        pdfPageRects: [PDFPageRect]? = nil
    ) {
        self.locator = locator
        self.quote = quote
        self.txtRangeStart = txtRangeStart
        self.txtRangeEnd = txtRangeEnd
        self.pdfRects = pdfRects
        self.pdfStartPage = pdfStartPage
        self.pdfStartCharOffset = pdfStartCharOffset
        self.pdfEndPage = pdfEndPage
        self.pdfEndCharOffset = pdfEndCharOffset
        self.pdfPageRects = pdfPageRects
    }
}

@MainActor
final class ReaderCommandCenter: ObservableObject {
    @Published var toc: [TOCEntry] = []
    @Published var currentLocator: ReadingLocator?
    @Published var progression: Double = 0
    @Published var currentTitle: String = ""
    @Published var currentExcerpt: String = ""
    @Published var highlights: [Highlight] = []
    @Published var bookmarks: [Bookmark] = []
    @Published var epubIsFixedLayout: Bool?
    @Published var epubReturnLocation: ReadingLocator?
    weak var searchPublication: Publication?
    weak var searchPDF: PDFDocumentWorker?
    var returnFromEPUBJump: (() -> Void)?
    @Published var epubSectionPage: String?
    @Published var epubShowsArtwork = false
    @Published var epubArtworkFill = UserDefaults.standard.object(forKey: "reader.epubArtworkFill") as? Bool ?? true {
        didSet { UserDefaults.standard.set(epubArtworkFill, forKey: "reader.epubArtworkFill") }
    }
    @Published var epubTypography: EPUBTypography? = EPUBTypography.load()
    @Published var currentTXTChapterIndex: Int?
    @Published var currentTXTChapterRangeUTF16: Range<Int>?
    var currentTXTAbsoluteRangeUTF16: Range<Int>?

    var jumpHandler: ((ReadingLocator) -> Void)?
    var jumpToProgressionHandler: ((Double) -> Void)?
    var stepPageHandler: ((Int) -> Bool)?
    var smoothScrollHandler: ((CGFloat) -> Bool)?
    var onReachBookEnd: (() -> Void)?

    func jump(to locator: ReadingLocator) {
        jumpHandler?(locator)
    }

    func jump(toProgression progression: Double) {
        let clamped = min(max(progression, 0), 1)
        jumpToProgressionHandler?(clamped)
    }

    @discardableResult
    func stepPage(by delta: Int) -> Bool {
        stepPageHandler?(delta) ?? false
    }

    @discardableResult
    func smoothScroll(by points: CGFloat) -> Bool {
        smoothScrollHandler?(points) ?? false
    }

    func matchingBookmark(at locator: ReadingLocator, in bookmarks: [Bookmark]) -> Bookmark? {
        if case let .txt(current) = locator,
           let chapterIndex = currentTXTChapterIndex,
           let chapterRange = currentTXTChapterRangeUTF16
        {
            return bookmarks.first { bookmark in
                guard case let .txt(saved) = bookmark.locator else { return false }
                if let absolute = saved.currentAbsoluteUTF16,
                   let visible = currentTXTAbsoluteRangeUTF16,
                   current.currentAbsoluteUTF16 == visible.lowerBound {
                    return visible.contains(absolute)
                }
                return saved.chapterIndex == chapterIndex
                    && chapterRange.lowerBound <= saved.utf16Offset
                    && saved.utf16Offset < chapterRange.upperBound
            }
        }
        return bookmarks.first { $0.locator == locator }
    }
}

extension ReaderTheme {
    var backgroundColor: UIColor {
        switch self {
        case .paper: return UIColor(red: 0.957, green: 0.933, blue: 0.882, alpha: 1)
        case .white: return .white
        case .sepia: return UIColor(red: 0.941, green: 0.878, blue: 0.753, alpha: 1)
        case .dark: return .black
        }
    }

    var textColor: UIColor {
        switch self {
        case .paper: return UIColor(red: 0.161, green: 0.153, blue: 0.137, alpha: 1)
        case .white: return UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1)
        case .sepia: return UIColor(red: 0.278, green: 0.208, blue: 0.141, alpha: 1)
        case .dark: return UIColor(red: 0.827, green: 0.827, blue: 0.839, alpha: 1)
        }
    }

    var secondaryTextColor: UIColor {
        textColor.withAlphaComponent(0.58)
    }

    var swiftUIBackground: Color { Color(uiColor: backgroundColor) }
    var swiftUIText: Color { Color(uiColor: textColor) }
    var swiftUISecondary: Color { Color(uiColor: secondaryTextColor) }
}

extension ReaderFontFamily {
    func uiFont(size: CGFloat) -> UIFont {
        switch self {
        case .serif:
            if let songti = UIFont(name: "Songti SC", size: size) {
                return songti
            }
            if let songti = UIFont(name: "STSongti-SC-Regular", size: size) {
                return songti
            }
            return systemFont(size: size, design: .serif)
        case .sansSerif:
            return .systemFont(ofSize: size, weight: .regular)
        case .rounded:
            return systemFont(size: size, design: .rounded)
        }
    }

    private func systemFont(size: CGFloat, design: UIFontDescriptor.SystemDesign) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .regular)
        guard let descriptor = base.fontDescriptor.withDesign(design) else {
            return base
        }
        return UIFont(descriptor: descriptor, size: size)
    }
}

extension ReaderTextAlignment {
    var nsTextAlignment: NSTextAlignment {
        switch self {
        case .justify: return .justified
        case .left: return .left
        }
    }
}

enum ReaderChapterScrubber {
    static func progression(of entry: TOCEntry, index: Int, count: Int) -> Double {
        switch entry.locator {
        case let .txt(loc): return loc.progression
        case let .epub(data):
            if let progress = entry.epubProgression { return progress }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let locs = obj["locations"] as? [String: Any],
               let total = locs["totalProgression"] as? Double {
                return total
            }
            return count <= 1 ? 0 : Double(index) / Double(count - 1)
        case let .pdf(loc): return loc.progression
        }
    }

    static func currentChapterIndex(in toc: [TOCEntry], progression: Double) -> Int? {
        guard !toc.isEmpty else { return nil }
        let clamped = min(max(progression, 0), 1)
        var best = 0
        for (idx, entry) in toc.enumerated() {
            let tolerance = entry.epubProgression == nil ? 0.002 : 0.0000001
            if Self.progression(of: entry, index: idx, count: toc.count) <= clamped + tolerance {
                best = idx
            } else {
                break
            }
        }
        return best
    }

    static func adjacentChapter(in toc: [TOCEntry], progression: Double, delta: Int) -> TOCEntry? {
        guard !toc.isEmpty, delta != 0,
              let current = currentChapterIndex(in: toc, progression: progression) else { return nil }
        let target = current + delta
        guard toc.indices.contains(target) else { return nil }
        return toc[target]
    }

    static func previewTitle(in toc: [TOCEntry], progression: Double) -> String? {
        guard let idx = currentChapterIndex(in: toc, progression: progression), toc.indices.contains(idx) else {
            return nil
        }
        return toc[idx].title
    }
}

extension HighlightColor {
    var uiColor: UIColor {
        switch self {
        case .yellow: return UIColor(red: 0.98, green: 0.80, blue: 0.24, alpha: 1)
        case .green: return UIColor(red: 0.50, green: 0.82, blue: 0.55, alpha: 1)
        case .blue: return UIColor(red: 0.48, green: 0.72, blue: 0.98, alpha: 1)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}
