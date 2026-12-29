import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit

/// 将应用内阅读偏好与 EPUB 排版配置映射为 Readium 偏好，并负责自定义字体声明与划线装饰。
@MainActor
final class EPUBPreferencesMapper {
    private let fontManager: CustomFontManager
    private(set) var declaredFontIDs: Set<String> = []

    init(fontManager: CustomFontManager) {
        self.fontManager = fontManager
    }

    func makeCustomFontDeclarations(isFixedLayout: Bool) -> [AnyHTMLFontFamilyDeclaration] {
        guard !isFixedLayout else { return [] }
        declaredFontIDs = []
        var declarations: [AnyHTMLFontFamilyDeclaration] = []
        for face in fontManager.faces {
            guard
                let url = fontManager.fileURL(for: face),
                let fileURL = FileURL(url: url),
                declaredFontIDs.insert(face.id).inserted
            else { continue }
            let declaration = CSSFontFamilyDeclaration(
                fontFamily: FontFamily(rawValue: Self.epubFontFamilyName(for: face)),
                fontFaces: [
                    CSSFontFace(file: fileURL, style: .normal, weight: .standard(.normal)),
                ]
            )
            declarations.append(declaration.eraseToAnyHTMLFontFamilyDeclaration())
        }
        return declarations
    }

    func selectedFontID(preferences: ReaderPreferences, typography: EPUBTypography?) -> String? {
        guard let typography else { return preferences.customFontID }
        if typography.preset == .original && !typography.overridePublisherFont { return nil }
        return typography.customFontID
    }

    func customFontFamilyName(
        isFixedLayout: Bool,
        preferences: ReaderPreferences,
        typography: EPUBTypography?
    ) -> String? {
        guard
            !isFixedLayout,
            let id = selectedFontID(preferences: preferences, typography: typography),
            declaredFontIDs.contains(id),
            let face = fontManager.face(withID: id),
            fontManager.fileURL(for: face) != nil
        else { return nil }
        return Self.epubFontFamilyName(for: face)
    }

    func needsFontDeclarationReload(
        isFixedLayout: Bool,
        preferences: ReaderPreferences,
        typography: EPUBTypography?
    ) -> Bool {
        guard
            !isFixedLayout,
            let id = selectedFontID(preferences: preferences, typography: typography),
            let face = fontManager.face(withID: id),
            fontManager.fileURL(for: face) != nil
        else { return false }
        return !declaredFontIDs.contains(id)
    }

    func makePreferences(
        from preferences: ReaderPreferences,
        isFixedLayout: Bool,
        typography: EPUBTypography?
    ) -> EPUBPreferences {
        Self.makePreferences(
            from: preferences,
            isFixedLayout: isFixedLayout,
            customFontFamilyName: customFontFamilyName(
                isFixedLayout: isFixedLayout,
                preferences: preferences,
                typography: typography
            ),
            typography: typography
        )
    }

    nonisolated static func makePreferences(
        from preferences: ReaderPreferences,
        isFixedLayout: Bool,
        customFontFamilyName: String? = nil,
        typography: EPUBTypography? = nil
    ) -> EPUBPreferences {
        var prefs = EPUBPreferences()
        prefs.publisherStyles = true
        prefs.scroll = isFixedLayout ? false : preferences.pageTurnMode == .verticalScroll

        switch preferences.theme {
        case .dark:
            prefs.theme = .dark
        case .sepia, .paper:
            prefs.theme = .sepia
        case .white:
            prefs.theme = .light
        }
        if let bg = ReadiumNavigator.Color(uiColor: preferences.theme.backgroundColor) {
            prefs.backgroundColor = bg
        }
        if let fg = ReadiumNavigator.Color(uiColor: preferences.theme.textColor) {
            prefs.textColor = fg
        }
        guard !isFixedLayout else { return prefs }
        if let typography {
            // 保持 Readium 的全文与段落覆盖关闭，由 EPUBProseStyle 仅对正文段落应用所选指标。
            if typography.preset != .original {
                prefs.pageMargins = typography.margins
            } else if !typography.pureLayout && abs(typography.fontSize - 19.0) > 0.01 {
                // 原书模式仅调整基础字号；默认 19pt 保持零回归。
                prefs.fontSize = max(0.6, min(2.0, typography.fontSize / 19.0))
            }
            return prefs
        }

        // 继承模式逐字保留引入排版配置之前 Readium 的映射逻辑。
        prefs.publisherStyles = !preferences.epubEnhancedLayout
        prefs.fontSize = max(0.6, min(2.0, preferences.fontSize / 19.0))
        prefs.lineHeight = max(0.8, min(2.6, 1.2 + (preferences.lineSpacing - 8.0) * 0.035))
        prefs.pageMargins = max(0.5, min(2.0, preferences.horizontalPadding / 22.0))
        if let customFontFamilyName {
            prefs.fontFamily = FontFamily(rawValue: customFontFamilyName)
        } else {
            switch preferences.fontFamily {
            case .serif:
                prefs.fontFamily = .serif
            case .sansSerif, .rounded:
                // Readium 仅暴露通用字体族；圆体用最接近的无衬线字体替代。
                prefs.fontFamily = .sansSerif
            }
        }
        prefs.paragraphIndent = preferences.firstLineIndent ? 2.0 : 0.0
        prefs.paragraphSpacing = min(max(preferences.paragraphSpacing / 10.0, 0), 1.8)
        prefs.textAlign = preferences.textAlignment == .justify ? .justify : .left
        return prefs
    }

    nonisolated static func epubFontFamilyName(for face: CustomFontFace) -> String {
        let scalars = face.id.unicodeScalars.map { scalar -> String in
            if scalar.isASCII,
               (CharacterSet.alphanumerics.contains(scalar) || scalar.value == 45)
            {
                return String(scalar)
            }
            return "-"
        }.joined()
        return "LocalReaderFont-\(scalars)"
    }

    nonisolated static func tapAction(
        xFraction: CGFloat,
        preferences: ReaderPreferences,
        isFixedLayout: Bool
    ) -> ReaderTapAction {
        if preferences.pageTurnMode == .verticalScroll || isFixedLayout {
            return .toggleChrome
        }
        return ReaderTapZoneResolver.action(xFraction: xFraction, preset: preferences.pageTurnTapPreset)
    }

    /// Readium 上报的是当前 XHTML 文件可见部分的区间比例；忽略重排中的瞬时值，且不把滚动偏移当作页码。
    nonisolated static func sectionPage(_ range: ClosedRange<Double>) -> String? {
        let span = range.upperBound - range.lowerBound
        guard span > 0, range.lowerBound >= 0, range.upperBound <= 1 else { return nil }
        let count = (1 / span).rounded()
        let offset = (range.lowerBound / span).rounded()
        guard count >= 2, count <= 100_000, offset < count,
              abs(count - 1 / span) < 0.05, abs(offset - range.lowerBound / span) < 0.05 else { return nil }
        return "\(Int(offset) + 1) / \(Int(count))"
    }

    static func makeHighlightDecorations(
        from highlights: [Highlight],
        conversion: ChineseConversionMode
    ) -> [Decoration] {
        var decorations: [Decoration] = []
        for highlight in highlights {
            guard
                case let .epub(data) = highlight.locator,
                var locator = try? Locator(jsonData: data)
            else { continue }
            if conversion != .none {
                locator.text = Locator.Text(
                    after: locator.text.after.map { ChineseVariantConverter.convert($0, mode: conversion) },
                    before: locator.text.before.map { ChineseVariantConverter.convert($0, mode: conversion) },
                    highlight: locator.text.highlight.map { ChineseVariantConverter.convert($0, mode: conversion) }
                )
            }
            let style: Decoration.Style = highlight.style == .underline
                ? .underline(tint: highlight.color.uiColor.withAlphaComponent(0.9))
                : .highlight(tint: highlight.color.uiColor.withAlphaComponent(0.5))
            decorations.append(
                Decoration(
                    id: highlight.id,
                    locator: locator,
                    style: style
                )
            )
        }
        return decorations
    }
}
