import Foundation

enum BookFormat: String, Codable, CaseIterable, Hashable {
    case txt
    case epub
    case pdf

    var displayName: String {
        switch self {
        case .txt: return "TXT"
        case .epub: return "EPUB"
        case .pdf: return "PDF"
        }
    }

    var systemImage: String {
        switch self {
        case .txt: return "doc.plaintext"
        case .epub: return "book.closed"
        case .pdf: return "doc.richtext"
        }
    }
}

struct Book: Identifiable, Hashable, Codable {
    let id: String
    var title: String
    var author: String
    let format: BookFormat
    let fileHash: String
    let fileName: String
    let fileSize: Int64
    var coverPath: String?
    var coverRecipe: LibraryCoverRecipe? = nil
    var txtAppendStartUTF16: Int? = nil
    var isFinished: Bool { txtAppendStartUTF16 == nil && progression >= 0.999 }
    let addedAt: Date
    var lastOpenedAt: Date?
    var progression: Double
    var isPinned: Bool = false
    var importNote: String? = nil
}

extension Book {
    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case author
        case format
        case fileHash
        case fileName
        case fileSize
        case coverPath
        case coverRecipe
        case txtAppendStartUTF16
        case addedAt
        case lastOpenedAt
        case progression
        case isPinned
        case importNote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decode(String.self, forKey: .author)
        format = try container.decode(BookFormat.self, forKey: .format)
        fileHash = try container.decode(String.self, forKey: .fileHash)
        fileName = try container.decode(String.self, forKey: .fileName)
        fileSize = try container.decode(Int64.self, forKey: .fileSize)
        coverPath = try container.decodeIfPresent(String.self, forKey: .coverPath)
        coverRecipe = try container.decodeIfPresent(LibraryCoverRecipe.self, forKey: .coverRecipe)
        txtAppendStartUTF16 = try container.decodeIfPresent(Int.self, forKey: .txtAppendStartUTF16)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
        lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        progression = try container.decode(Double.self, forKey: .progression)
        importNote = try container.decodeIfPresent(String.self, forKey: .importNote)
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }
}

struct TXTChapter: Codable, Hashable {
    let index: Int
    let title: String
    let startUTF16: Int
    let lengthUTF16: Int

    var endUTF16: Int { startUTF16 + lengthUTF16 }
}

struct TXTLocator: Codable, Hashable {
    // v1 addresses TXTParser.normalize output in UTF-16, before display rules.
    static let currentNormalizationVersion = 1

    var chapterIndex: Int
    var utf16Offset: Int
    var progression: Double
    let absoluteUTF16: Int?
    let normalizationVersion: Int?

    init(chapterIndex: Int, utf16Offset: Int, progression: Double, absoluteUTF16: Int? = nil) {
        self.chapterIndex = chapterIndex
        self.utf16Offset = utf16Offset
        self.progression = progression
        self.absoluteUTF16 = absoluteUTF16
        normalizationVersion = absoluteUTF16 == nil ? nil : Self.currentNormalizationVersion
    }

    var isLegacy: Bool { absoluteUTF16 == nil && normalizationVersion == nil }

    var currentAbsoluteUTF16: Int? {
        guard normalizationVersion == Self.currentNormalizationVersion,
              let absoluteUTF16, absoluteUTF16 >= 0 else { return nil }
        return absoluteUTF16
    }
}

struct PDFLocator: Codable, Hashable {
    var pageIndex: Int
    var progression: Double
}

struct PDFRect: Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

enum ReadingLocator: Codable, Hashable {
    case txt(TXTLocator)
    case epub(data: Data)
    case pdf(PDFLocator)

    var progression: Double {
        switch self {
        case let .txt(locator):
            return locator.progression
        case .epub:
            if let decoded = try? JSONDecoder().decode(ReadiumLocatorEnvelope.self, from: epubData) {
                return decoded.totalProgression ?? decoded.progression ?? 0
            }
            return 0
        case let .pdf(locator):
            return locator.progression
        }
    }

    var epubData: Data {
        if case let .epub(data) = self { return data }
        return Data()
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    static func decode(_ data: Data) throws -> ReadingLocator {
        try JSONDecoder().decode(ReadingLocator.self, from: data)
    }
}

/// Lightweight projection of Readium's Locator JSON. It is only used to read
/// progress values without coupling the domain model to Readium.
struct ReadiumLocatorEnvelope: Decodable {
    let locations: Locations?

    struct Locations: Decodable {
        let totalProgression: Double?
        let progression: Double?
    }

    var totalProgression: Double? { locations?.totalProgression }
    var progression: Double? { locations?.progression }
}

enum HighlightColor: String, Codable, CaseIterable, Hashable {
    case yellow
    case green
    case blue

    var displayName: String {
        switch self {
        case .yellow: return "黄"
        case .green: return "绿"
        case .blue: return "蓝"
        }
    }
}

struct Bookmark: Identifiable, Hashable, Codable {
    let id: String
    let bookId: String
    let locator: ReadingLocator
    var title: String
    var excerpt: String
    let createdAt: Date

    init(
        id: String = UUID().uuidString,
        bookId: String,
        locator: ReadingLocator,
        title: String,
        excerpt: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.locator = locator
        self.title = title
        self.excerpt = excerpt
        self.createdAt = createdAt
    }
}

struct Highlight: Identifiable, Hashable, Codable {
    let id: String
    let bookId: String
    let locator: ReadingLocator
    var quote: String
    var color: HighlightColor
    var style: HighlightStyle
    var note: String
    var txtRangeStart: Int?
    var txtRangeEnd: Int?
    var pdfRects: [PDFRect]?
    var pdfStartPage: Int?
    var pdfStartCharOffset: Int?
    var pdfEndPage: Int?
    var pdfEndCharOffset: Int?
    var pdfPageRects: [PDFPageRect]?
    let createdAt: Date
    var updatedAt: Date

    init(
        id: String = UUID().uuidString,
        bookId: String,
        locator: ReadingLocator,
        quote: String,
        color: HighlightColor = .yellow,
        note: String = "",
        txtRangeStart: Int? = nil,
        txtRangeEnd: Int? = nil,
        pdfRects: [PDFRect]? = nil,
        style: HighlightStyle = .highlight,
        pdfStartPage: Int? = nil,
        pdfStartCharOffset: Int? = nil,
        pdfEndPage: Int? = nil,
        pdfEndCharOffset: Int? = nil,
        pdfPageRects: [PDFPageRect]? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bookId = bookId
        self.locator = locator
        self.quote = quote
        self.color = color
        self.style = style
        self.note = note
        self.txtRangeStart = txtRangeStart
        self.txtRangeEnd = txtRangeEnd
        self.pdfRects = pdfRects
        self.pdfStartPage = pdfStartPage
        self.pdfStartCharOffset = pdfStartCharOffset
        self.pdfEndPage = pdfEndPage
        self.pdfEndCharOffset = pdfEndCharOffset
        self.pdfPageRects = pdfPageRects
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum HighlightStyle: String, Codable, CaseIterable, Hashable {
    case highlight
    case underline

    var displayName: String {
        switch self {
        case .highlight: return "高亮"
        case .underline: return "下划线"
        }
    }
}

struct PDFPageRect: Codable, Hashable {
    var pageIndex: Int
    var rect: PDFRect
}

struct BookCollection: Identifiable, Hashable, Codable {
    let id: String
    var name: String
    let createdAt: Date
    var updatedAt: Date
}

struct TOCEntry: Identifiable, Hashable {
    // Cache the chapter boundary for slider previews without decoding JSON on every drag.
    var epubProgression: Double? = nil
    let id: String
    let title: String
    let depth: Int
    let locator: ReadingLocator
}

struct SearchHit: Identifiable, Hashable {
    let id: String
    let bookId: String
    let bookTitle: String
    let format: BookFormat
    let title: String
    let snippet: String
    let locator: ReadingLocator?
}

struct SearchSegment {
    let title: String
    let text: String
    let locator: ReadingLocator
}

enum ReaderTheme: String, Codable, CaseIterable, Hashable {
    case paper
    case white
    case sepia
    case dark

    var displayName: String {
        switch self {
        case .paper: return "纸白"
        case .white: return "纯白"
        case .sepia: return "暖黄"
        case .dark: return "纯黑"
        }
    }
}

enum ReaderFontFamily: String, Codable, CaseIterable, Hashable {
    case serif
    case sansSerif
    case rounded

    var displayName: String {
        switch self {
        case .serif: return "宋体"
        case .sansSerif: return "黑体"
        case .rounded: return "圆体"
        }
    }
}

enum ChineseConversionMode: String, Codable, CaseIterable, Hashable {
    case none
    case simplifiedToTraditional
    case traditionalToSimplified

    var displayName: String {
        switch self {
        case .none: return "关闭"
        case .simplifiedToTraditional: return "简 → 繁"
        case .traditionalToSimplified: return "繁 → 简"
        }
    }
}

enum PageTurnTapPreset: String, Codable, CaseIterable, Hashable {
    case classic
    case rightHand
    case leftHand

    var displayName: String {
        switch self {
        case .classic: return "经典左右"
        case .rightHand: return "右手单手"
        case .leftHand: return "左手单手"
        }
    }
}

enum PageTurnMode: String, Codable, CaseIterable, Hashable {
    case pageCurl
    case coverSmooth
    case slide
    case verticalScroll
    case instant

    var displayName: String {
        switch self {
        case .pageCurl: return "仿真"
        case .coverSmooth: return "覆盖"
        case .slide: return "平移"
        case .verticalScroll: return "上下"
        case .instant: return "无动画"
        }
    }
}

enum ReaderTextAlignment: String, Codable, CaseIterable, Hashable {
    case justify
    case left

    var displayName: String {
        switch self {
        case .justify: return "两端对齐"
        case .left: return "左对齐"
        }
    }
}

enum ReaderOrientationPreference: String, Codable, CaseIterable, Identifiable {
    case system
    case portrait
    case landscape

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .portrait: return "锁定竖屏"
        case .landscape: return "锁定横屏"
        }
    }
}

enum PDFDisplayLayoutMode: String, Codable, CaseIterable, Identifiable {
    case fitWidthScroll
    case singlePageHorizontal
    case continuousVertical
    case textReflow
    case twoColumnSplit

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fitWidthScroll: return "适应宽度"
        case .singlePageHorizontal: return "左右单页"
        case .continuousVertical: return "连续滚动"
        case .textReflow: return "文本重排"
        case .twoColumnSplit: return "双栏论文"
        }
    }
}

struct ReaderPreferences: Codable, Equatable {
    var theme: ReaderTheme = .paper
    var fontSize: Double = 19
    var lineSpacing: Double = 8
    var horizontalPadding: Double = 22
    var paragraphSpacing: Double = 6
    var firstLineIndent: Bool = true
    var textAlignment: ReaderTextAlignment = .justify
    var fontFamily: ReaderFontFamily = .serif
    var epubEnhancedLayout: Bool = true
    var customFontID: String? = nil
    var pageTurnTapPreset: PageTurnTapPreset = .classic
    var pageTurnMode: PageTurnMode = .coverSmooth
    var chineseConversion: ChineseConversionMode = .none
    var pdfAutoCropWhitespace: Bool = false
    var pdfNightInvertFilter: Bool = false
    var showReaderHeader: Bool = true
    var showReaderFooter: Bool = true
    var nightDimOpacity: Double = 0
    var nightWarmFilter: Bool = false
    var autoTurnIntervalSeconds: Double = 8
    var activeCustomThemeID: String? = nil
    var readerOrientation: ReaderOrientationPreference = .system
    var pdfDisplayLayoutMode: PDFDisplayLayoutMode = .fitWidthScroll
    var pdfWarmPaperFilter: Bool = true
    var autoScrollSpeed: Double = 36

    func clamped() -> ReaderPreferences {
        var copy = self
        copy.fontSize = min(max(fontSize, 14), 32)
        copy.lineSpacing = min(max(lineSpacing, 2), 16)
        copy.horizontalPadding = min(max(horizontalPadding, 12), 44)
        copy.paragraphSpacing = min(max(paragraphSpacing, 0), 16)
        copy.nightDimOpacity = min(max(nightDimOpacity, 0), 0.65)
        copy.autoTurnIntervalSeconds = min(max(autoTurnIntervalSeconds, 2), 60)
        copy.autoScrollSpeed = min(max(autoScrollSpeed, 12), 140)
        return copy
    }
}

extension ReaderPreferences {
    private enum CodingKeys: String, CodingKey {
        case theme
        case fontSize
        case lineSpacing
        case horizontalPadding
        case paragraphSpacing
        case firstLineIndent
        case textAlignment
        case fontFamily
        case epubEnhancedLayout
        case customFontID
        case pageTurnTapPreset
        case pageTurnMode
        case chineseConversion
        case pdfAutoCropWhitespace
        case pdfNightInvertFilter
        case showReaderHeader
        case showReaderFooter
        case nightDimOpacity
        case nightWarmFilter
        case autoTurnIntervalSeconds
        case activeCustomThemeID
        case readerOrientation
        case pdfDisplayLayoutMode
        case pdfWarmPaperFilter
        case autoScrollSpeed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ReaderPreferences()
        theme = try container.decodeIfPresent(ReaderTheme.self, forKey: .theme) ?? defaults.theme
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? defaults.fontSize
        lineSpacing = try container.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? defaults.lineSpacing
        horizontalPadding = try container.decodeIfPresent(Double.self, forKey: .horizontalPadding) ?? defaults.horizontalPadding
        paragraphSpacing = try container.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? defaults.paragraphSpacing
        firstLineIndent = try container.decodeIfPresent(Bool.self, forKey: .firstLineIndent) ?? defaults.firstLineIndent
        textAlignment = try container.decodeIfPresent(ReaderTextAlignment.self, forKey: .textAlignment) ?? defaults.textAlignment
        fontFamily = try container.decodeIfPresent(ReaderFontFamily.self, forKey: .fontFamily) ?? defaults.fontFamily
        epubEnhancedLayout = try container.decodeIfPresent(Bool.self, forKey: .epubEnhancedLayout) ?? defaults.epubEnhancedLayout
        customFontID = try container.decodeIfPresent(String.self, forKey: .customFontID)
        pageTurnTapPreset = try container.decodeIfPresent(PageTurnTapPreset.self, forKey: .pageTurnTapPreset) ?? defaults.pageTurnTapPreset
        pageTurnMode = try container.decodeIfPresent(PageTurnMode.self, forKey: .pageTurnMode) ?? defaults.pageTurnMode
        chineseConversion = try container.decodeIfPresent(ChineseConversionMode.self, forKey: .chineseConversion) ?? defaults.chineseConversion
        pdfAutoCropWhitespace = try container.decodeIfPresent(Bool.self, forKey: .pdfAutoCropWhitespace) ?? defaults.pdfAutoCropWhitespace
        pdfNightInvertFilter = try container.decodeIfPresent(Bool.self, forKey: .pdfNightInvertFilter) ?? defaults.pdfNightInvertFilter
        showReaderHeader = try container.decodeIfPresent(Bool.self, forKey: .showReaderHeader) ?? defaults.showReaderHeader
        showReaderFooter = try container.decodeIfPresent(Bool.self, forKey: .showReaderFooter) ?? defaults.showReaderFooter
        nightDimOpacity = try container.decodeIfPresent(Double.self, forKey: .nightDimOpacity) ?? defaults.nightDimOpacity
        nightWarmFilter = try container.decodeIfPresent(Bool.self, forKey: .nightWarmFilter) ?? defaults.nightWarmFilter
        autoTurnIntervalSeconds = try container.decodeIfPresent(Double.self, forKey: .autoTurnIntervalSeconds) ?? defaults.autoTurnIntervalSeconds
        activeCustomThemeID = try container.decodeIfPresent(String.self, forKey: .activeCustomThemeID)
        readerOrientation = try container.decodeIfPresent(ReaderOrientationPreference.self, forKey: .readerOrientation) ?? defaults.readerOrientation
        pdfDisplayLayoutMode = try container.decodeIfPresent(PDFDisplayLayoutMode.self, forKey: .pdfDisplayLayoutMode) ?? defaults.pdfDisplayLayoutMode
        pdfWarmPaperFilter = try container.decodeIfPresent(Bool.self, forKey: .pdfWarmPaperFilter) ?? defaults.pdfWarmPaperFilter
        autoScrollSpeed = try container.decodeIfPresent(Double.self, forKey: .autoScrollSpeed) ?? defaults.autoScrollSpeed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(theme, forKey: .theme)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(lineSpacing, forKey: .lineSpacing)
        try container.encode(horizontalPadding, forKey: .horizontalPadding)
        try container.encode(paragraphSpacing, forKey: .paragraphSpacing)
        try container.encode(firstLineIndent, forKey: .firstLineIndent)
        try container.encode(textAlignment, forKey: .textAlignment)
        try container.encode(fontFamily, forKey: .fontFamily)
        try container.encode(epubEnhancedLayout, forKey: .epubEnhancedLayout)
        try container.encodeIfPresent(customFontID, forKey: .customFontID)
        try container.encode(pageTurnTapPreset, forKey: .pageTurnTapPreset)
        try container.encode(pageTurnMode, forKey: .pageTurnMode)
        try container.encode(chineseConversion, forKey: .chineseConversion)
        try container.encode(pdfAutoCropWhitespace, forKey: .pdfAutoCropWhitespace)
        try container.encode(pdfNightInvertFilter, forKey: .pdfNightInvertFilter)
        try container.encode(showReaderHeader, forKey: .showReaderHeader)
        try container.encode(showReaderFooter, forKey: .showReaderFooter)
        try container.encode(nightDimOpacity, forKey: .nightDimOpacity)
        try container.encode(nightWarmFilter, forKey: .nightWarmFilter)
        try container.encode(autoTurnIntervalSeconds, forKey: .autoTurnIntervalSeconds)
        try container.encodeIfPresent(activeCustomThemeID, forKey: .activeCustomThemeID)
        try container.encode(readerOrientation, forKey: .readerOrientation)
        try container.encode(pdfDisplayLayoutMode, forKey: .pdfDisplayLayoutMode)
        try container.encode(pdfWarmPaperFilter, forKey: .pdfWarmPaperFilter)
        try container.encode(autoScrollSpeed, forKey: .autoScrollSpeed)
    }
}

struct BackupManifest: Codable {
    let formatVersion: Int
    let appVersion: String
    let exportedAt: Date
    let bookCount: Int
    let databaseFileName: String
    let filesDirectoryName: String
    let coversDirectoryName: String
    let includesPrivateVault: Bool?
    let privateVaultFileName: String?
    let privateVaultBookCount: Int?
    let fontsDirectoryName: String?
    let rulesDirectoryName: String?
    let themesDirectoryName: String?

    init(
        formatVersion: Int,
        appVersion: String,
        exportedAt: Date,
        bookCount: Int,
        databaseFileName: String,
        filesDirectoryName: String,
        coversDirectoryName: String,
        includesPrivateVault: Bool? = nil,
        privateVaultFileName: String? = nil,
        privateVaultBookCount: Int? = nil,
        fontsDirectoryName: String? = nil,
        rulesDirectoryName: String? = nil,
        themesDirectoryName: String? = nil
    ) {
        self.formatVersion = formatVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.bookCount = bookCount
        self.databaseFileName = databaseFileName
        self.filesDirectoryName = filesDirectoryName
        self.coversDirectoryName = coversDirectoryName
        self.includesPrivateVault = includesPrivateVault
        self.privateVaultFileName = privateVaultFileName
        self.privateVaultBookCount = privateVaultBookCount
        self.fontsDirectoryName = fontsDirectoryName
        self.rulesDirectoryName = rulesDirectoryName
        self.themesDirectoryName = themesDirectoryName
    }
}

enum LibraryError: LocalizedError {
    case unsupportedFormat(String)
    case emptyFile
    case invalidTextEncoding
    case invalidPDF
    case passwordProtectedPDF
    case invalidEPUB(String)
    case drmProtected
    case invalidBackup(String)
    case importFailed(String)
    case privateVault(String)
    case collection(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(ext):
            return "不支持 .\(ext) 文件，首版仅支持 TXT、EPUB 和 PDF。"
        case .emptyFile:
            return "文件为空，无法导入。"
        case .invalidTextEncoding:
            return "无法识别 TXT 编码，请转换为 UTF-8。"
        case .invalidPDF:
            return "PDF 文件损坏或无法读取。"
        case .passwordProtectedPDF:
            return "暂不支持带密码的 PDF，请先解除密码后再导入。"
        case let .invalidEPUB(reason):
            return "EPUB 文件损坏或格式不受支持：\(reason)"
        case .drmProtected:
            return "暂不支持带 DRM 的 EPUB。"
        case let .invalidBackup(reason):
            return "备份文件无效：\(reason)"
        case let .importFailed(reason):
            return "导入失败：\(reason)"
        case let .privateVault(reason):
            return "隐私保险箱：\(reason)"
        case let .collection(reason):
            return "合集：\(reason)"
        }
    }
}
