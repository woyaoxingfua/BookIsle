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
    }

    func selecting(_ choice: Preset) -> Self {
        var copy = self
        copy.preset = choice
        switch choice {
        case .original, .custom:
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

    private func clamped() -> Self {
        var copy = self
        copy.fontSize = min(max(fontSize, 14), 32)
        copy.lineHeight = min(max(lineHeight, 1), 2.4)
        copy.margins = min(max(margins, 0.5), 2)
        copy.paragraphSpacing = min(max(paragraphSpacing, 0), 1.8)
        return copy
    }

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return (try? JSONDecoder().decode(Self.self, from: data))?.clamped()
    }

    static func save(_ value: Self?, to defaults: UserDefaults = .standard) {
        guard let value else {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        if let data = try? JSONEncoder().encode(value.clamped()) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
