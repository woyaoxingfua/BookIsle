import Foundation

/// Layout choices apply to reflowable EPUBs only. A missing profile keeps the
/// previous shared reader settings, including the old publisher-styles switch.
struct EPUBTypography: Codable, Equatable {
    static let defaultsKey = "epubTypography.v1"

    enum Preset: String, Codable, CaseIterable {
        case original, classic, comfort, compact, novel, custom

        var title: String {
            switch self {
            case .original: return "原书"
            case .classic: return "经典"
            case .comfort: return "舒适"
            case .compact: return "紧凑"
            case .novel: return "网文"
            case .custom: return "自定义"
            }
        }
    }

    private(set) var preset: Preset
    var fontSize: Double
    var lineHeight: Double
    var margins: Double
    var paragraphSpacing: Double
    var firstLineIndent: Bool
    var justified: Bool
    var fontFamily: ReaderFontFamily
    var customFontID: String?
    /// 忽略原书定位、背景、强制字色等花哨样式，仅保留正文与插图。
    var pureLayout: Bool = false
    /// 原书模式下仅将正文字体替换为所选字体，保留其余原书排版。
    var overridePublisherFont: Bool = false

    init(inheriting base: ReaderPreferences) {
        let base = base.clamped()
        preset = .custom
        fontSize = base.fontSize
        lineHeight = 1.2 + (base.lineSpacing - 8) * 0.035
        margins = base.horizontalPadding / 22
        paragraphSpacing = base.paragraphSpacing / 10
        firstLineIndent = base.firstLineIndent
        justified = base.textAlignment == .justify
        fontFamily = base.fontFamily
        customFontID = base.customFontID
        pureLayout = false
        overridePublisherFont = false
    }

    private enum CodingKeys: String, CodingKey {
        case preset, fontSize, lineHeight, margins, paragraphSpacing
        case firstLineIndent, justified, fontFamily, customFontID, pureLayout
        case overridePublisherFont
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decode(Preset.self, forKey: .preset)
        fontSize = try container.decode(Double.self, forKey: .fontSize)
        lineHeight = try container.decode(Double.self, forKey: .lineHeight)
        margins = try container.decode(Double.self, forKey: .margins)
        paragraphSpacing = try container.decode(Double.self, forKey: .paragraphSpacing)
        firstLineIndent = try container.decode(Bool.self, forKey: .firstLineIndent)
        justified = try container.decode(Bool.self, forKey: .justified)
        fontFamily = try container.decode(ReaderFontFamily.self, forKey: .fontFamily)
        customFontID = try container.decodeIfPresent(String.self, forKey: .customFontID)
        // 旧版 JSON 不含 pureLayout，缺失时保持关闭以保证平滑升级。
        pureLayout = try container.decodeIfPresent(Bool.self, forKey: .pureLayout) ?? false
        // 旧版 JSON 不含 overridePublisherFont，缺失时默认不覆盖原书字体。
        overridePublisherFont = try container.decodeIfPresent(Bool.self, forKey: .overridePublisherFont) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(preset, forKey: .preset)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(lineHeight, forKey: .lineHeight)
        try container.encode(margins, forKey: .margins)
        try container.encode(paragraphSpacing, forKey: .paragraphSpacing)
        try container.encode(firstLineIndent, forKey: .firstLineIndent)
        try container.encode(justified, forKey: .justified)
        try container.encode(fontFamily, forKey: .fontFamily)
        try container.encodeIfPresent(customFontID, forKey: .customFontID)
        try container.encode(pureLayout, forKey: .pureLayout)
        try container.encode(overridePublisherFont, forKey: .overridePublisherFont)
    }

    func selecting(_ choice: Preset) -> Self {
        var copy = self
        copy.preset = choice
        switch choice {
        case .custom:
            return copy
        case .original:
            copy.fontSize = 19
            copy.overridePublisherFont = false
            return copy
        case .classic:
            (copy.fontSize, copy.lineHeight, copy.margins, copy.paragraphSpacing) = (19, 1.45, 1, 0.6)
        case .comfort:
            (copy.fontSize, copy.lineHeight, copy.margins, copy.paragraphSpacing) = (20, 1.6, 1.1, 0.85)
        case .compact:
            (copy.fontSize, copy.lineHeight, copy.margins, copy.paragraphSpacing) = (18, 1.3, 0.8, 0.3)
        case .novel:
            (copy.fontSize, copy.lineHeight, copy.margins, copy.paragraphSpacing) = (20, 1.5, 0.9, 1)
        }
        copy.firstLineIndent = true
        copy.justified = choice != .novel
        return copy
    }

    func editing(_ edit: (inout Self) -> Void) -> Self {
        var copy = self
        edit(&copy)
        copy.preset = .custom
        return copy.clamped()
    }

    /// 只修改指定属性并收敛到合法范围，保留当前预设（例如「原书」仍可调基础字号）。
    func editingPreservingPreset(_ edit: (inout Self) -> Void) -> Self {
        var copy = self
        edit(&copy)
        return copy.clamped()
    }

    private func clamped() -> Self {
        var copy = self
        copy.fontSize = min(max(fontSize, 14), 32)
        copy.lineHeight = min(max(lineHeight, 1), 2.4)
        copy.margins = min(max(margins, 0.5), 2)
        copy.paragraphSpacing = min(max(paragraphSpacing, 0), 1.8)
        return copy
    }

    static func installDefaultIfNeeded(in defaults: UserDefaults) {
        guard defaults.object(forKey: defaultsKey) == nil,
              defaults.object(forKey: "readerPreferences") == nil,
              !defaults.bool(forKey: "epubFollowTXT") else { return }
        save(EPUBTypography(inheriting: ReaderPreferences()).selecting(.original), to: defaults)
    }

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return (try? JSONDecoder().decode(Self.self, from: data))?.clamped()
    }

    static func save(_ value: Self?, to defaults: UserDefaults = .standard) {
        defaults.set(value == nil, forKey: "epubFollowTXT")
        guard let value else {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        if let data = try? JSONEncoder().encode(value.clamped()) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
