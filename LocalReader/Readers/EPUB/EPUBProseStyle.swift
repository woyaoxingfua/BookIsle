import Foundation

/// Preserve the publisher stylesheet for special content. Readium's broad
/// paragraph overrides also affect verse and tables, so the optional EPUB
/// presets target ordinary prose in the current reflowable resource only.
enum EPUBProseStyle {
    /// 单行选择器，避免多行字面量与 WebKit 对 XML 命名空间选择器的解析差异。
    private static let excludedProseSelector = #"[role~="heading"], [role~="doc-subtitle"], [role~="caption"], [role~="img"], [data-lr-display-text], pre, code, kbd, samp, table, figure, figcaption, img, svg, math, aside, blockquote, nav, header, footer, address, ol, ul, dl, [role~="doc-footnote"], [role~="doc-endnote"], [role~="doc-endnotes"], [role~="doc-noteref"], [class*="title" i], [class*="caption" i], [class*="note" i], [class*="poem" i], [class*="poetry" i], [class*="stanza" i], [class*="verse" i], [class*="center" i], [class*="epigraph" i], [class*="code" i], [class*="歌词"], [class*="诗"], [style*="writing-mode" i], [style*="white-space" i], [style*="text-align" i], [align], [*|type~="verse"], [*|type~="poem"], [*|type~="footnote"], [*|type~="endnote"], [data-lr-special], [class*="duokan-image"], [class*="biaoti" i], [class*="chatu" i], [class*="shici" i], [class*="yinwen" i], [class*="subtitle" i], [class*="dedication" i], [class*="author" i], [class*="quote" i], [class*="标题"], [class*="引文"], [class*="题记"], [class*="作者"], [class*="图注"]"#

    /// 解析正文应使用的字体族；自定义字体名仅接受 ASCII 字母数字与连字符。
    private static func resolvedFontFamily(typography: EPUBTypography, customFont: String?) -> String {
        let fallback = typography.fontFamily == .serif ? "serif" : "sans-serif"
        var family = fallback
        if let customFont, !customFont.isEmpty,
           customFont.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                || (48...57).contains($0) || $0 == 45 }) {
            family = "\"\(customFont)\", \(fallback)"
        }
        return family
    }

    // :is() keeps valid note selectors when the reader rejects XML namespaces.
    private static let mediaChildren = pureMedia + ", br"
    private static let pureMedia = #"img:not(:is(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img)), svg, code, audio, video, math, picture"#
    private static let proseSelector = """
    body:not([data-lr-art]) p:not(:is(\(excludedProseSelector))):not(:is(\(excludedProseSelector)) p):not(:has(\(mediaChildren))),
    body:not([data-lr-art]) div[data-lr-prose-div]
    """

    private struct StyleConfig: Encodable {
        let kind: String
        let css: String
        let excluded: String
        let media: String
    }

    private static func proseCSS(typography: EPUBTypography, customFont: String?) -> String {
        let family = resolvedFontFamily(typography: typography, customFont: customFont)
        return """
        \(proseSelector) {
            font-family: \(family) !important;
            font-size: \(typography.fontSize)px !important;
            line-height: \(typography.lineHeight) !important;
            text-indent: var(--lr-text-indent, \(typography.firstLineIndent ? 2 : 0)em) !important;
            text-align: \(typography.justified ? "justify" : "start") !important;
            margin-block-start: 0 !important;
            margin-block-end: \(typography.paragraphSpacing)em !important;
            line-break: strict;
            word-break: normal;
            overflow-wrap: anywhere;
            text-align-last: auto;
            text-justify: inter-character;
            text-wrap: pretty;
            hyphens: none;
            -webkit-hyphens: none;
            orphans: 2;
            widows: 2;
        }
        body:not([data-lr-art]) [data-lr-opening] + :is(h1,h2,h3,h4,h5,h6) + p:not([class],[style]) {
            padding-block-start: .5em;
        }
        body:not([data-lr-art]) :is(h1,h2,h3,h4,h5,h6):has(+ p):not(:is(\(excludedProseSelector)) *),
        body:not([data-lr-art]) :is(h1,h2,h3,h4,h5,h6):has(+ div[data-lr-prose-div]):not(:is(\(excludedProseSelector)) *) {
            break-after: avoid;
            -webkit-column-break-after: avoid;
        }
        """
    }

    /// 原书模式下仅覆盖正文字体：保留原书的字号、行高、段距、缩进与对齐。
    private static func fontOverrideCSS(typography: EPUBTypography, customFont: String?) -> String {
        let family = resolvedFontFamily(typography: typography, customFont: customFont)
        return """
        \(proseSelector) {
            font-family: \(family) !important;
        }
        """
    }

    /// 纯净排版：剥离原书定位、背景、强制字色与负边距，保留正文和插图。
    private static func pureLayoutCSS(typography: EPUBTypography, customFont: String?) -> String {
        let bodyRule: String
        if typography.preset == .original {
            let fontLine = typography.overridePublisherFont
                ? "font-family: \(resolvedFontFamily(typography: typography, customFont: customFont)) !important;\n"
                : ""
            bodyRule = """
            \(fontLine)font-size: \(typography.fontSize)px !important;
            line-height: 1.65 !important;
            margin-block: 0 0.6em !important;
            text-indent: 2em !important;
            text-align: justify !important;
            """
        } else {
            let family = resolvedFontFamily(typography: typography, customFont: customFont)
            bodyRule = """
            font-family: \(family) !important;
            font-size: \(typography.fontSize)px !important;
            line-height: \(typography.lineHeight) !important;
            margin-block: 0 \(typography.paragraphSpacing)em !important;
            text-indent: \(typography.firstLineIndent ? 2 : 0)em !important;
            text-align: \(typography.justified ? "justify" : "start") !important;
            line-break: strict;
            word-break: normal;
            overflow-wrap: anywhere;
            hyphens: none;
            -webkit-hyphens: none;
            """
        }

        let pureParagraph = """
        p:not(:where([role~="heading"],[role~="doc-subtitle"],[role~="caption"],[data-lr-display-text],figure *,aside *,table *,nav *,[role~="doc-footnote"] *,blockquote *,pre *)):not(:has(\(pureMedia)))
        """
        return """
        body:not([data-lr-art]) {
            background-image: none !important;
        }
        body:not([data-lr-art]) *:not([data-lr-content-bg]):not([data-lr-controls]):not([data-lr-controls] *):not([data-lr-notes]):not([data-lr-notes] *) {
            background-image: none !important;
            min-height: 0 !important;
        }
        body:not([data-lr-art]) *:not([data-lr-controls]):not([data-lr-controls] *):not([data-lr-notes]):not([data-lr-notes] *) {
            position: static !important;
            top: auto !important;
            right: auto !important;
            bottom: auto !important;
            left: auto !important;
            z-index: auto !important;
            float: none !important;
            clear: none !important;
            transform: none !important;
            background-color: transparent !important;
            box-shadow: none !important;
            text-shadow: none !important;
            max-width: 100% !important;
        }
        body:not([data-lr-art]) *:not(a):not(a *):not([data-lr-controls] *):not([data-lr-notes] *) {
            color: inherit !important;
        }
        body:not([data-lr-art]) :is(p, div, section, article, main, blockquote, h1, h2, h3, h4, h5, h6, figure, table, ul, ol, li, dl, dd, dt):not([data-lr-controls]):not([data-lr-notes]) {
            margin-inline: 0 !important;
        }
        body:not([data-lr-art]) :is(h1, h2, h3, h4, h5, h6) {
            line-height: 1.35 !important;
            margin-block: 1.1em 0.6em !important;
            text-indent: 0 !important;
            text-align: start !important;
            break-after: avoid;
            -webkit-column-break-after: avoid;
        }
        body:not([data-lr-art]) :is(\(pureParagraph), div[data-lr-prose-div]) {
            \(bodyRule)
        }
        body:not([data-lr-art]) blockquote {
            margin-block: 0.8em !important;
            margin-inline: 0 !important;
            padding-inline-start: 1em !important;
            border-inline-start: 3px solid currentColor !important;
        }
        body:not([data-lr-art]) blockquote p {
            text-indent: 0 !important;
            text-align: start !important;
        }
        body:not([data-lr-art]) pre {
            font-family: ui-monospace, Menlo, monospace !important;
            white-space: pre-wrap !important;
            overflow-x: auto !important;
            padding: 0.75em 1em !important;
            margin-block: 0.8em !important;
            text-indent: 0 !important;
            text-align: start !important;
            border: 1px solid currentColor !important;
            border-radius: 6px !important;
        }
        body:not([data-lr-art]) code {
            font-family: ui-monospace, Menlo, monospace !important;
            font-size: 0.9em !important;
        }
        body:not([data-lr-art]) pre code {
            font-size: inherit !important;
        }
        body:not([data-lr-art]) th, body:not([data-lr-art]) td {
            padding: 0.4em 0.6em !important;
            border-bottom: 1px solid currentColor !important;
            text-align: start !important;
        }
        body:not([data-lr-art]) th {
            font-weight: 600 !important;
        }
        body:not([data-lr-art]) :is(img, svg, picture):not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img) {
            max-width: 100% !important;
            height: auto !important;
            max-height: 80vh !important;
            object-fit: contain !important;
        }
        body:not([data-lr-art]) a.duokan-footnote img,
        body:not([data-lr-art]) a[role~="doc-noteref"] img,
        body:not([data-lr-art]) a[*|type~="noteref"] img {
            width: auto !important;
            height: 1em !important;
            max-width: none !important;
            max-height: 1em !important;
            vertical-align: super !important;
            object-fit: contain !important;
        }
        body:not([data-lr-art]) :is(ul, ol) {
            padding-inline-start: 1.5em !important;
        }
        body:not([data-lr-art]) table {
            border-collapse: collapse !important;
            width: auto !important;
            max-width: 100% !important;
        }
        """
    }

    /// 按互斥优先级选择唯一生效的排版样式配置。
    private static func makeConfig(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> StyleConfig? {
        guard !fixed, let typography else { return nil }
        if typography.pureLayout {
            return StyleConfig(
                kind: "pureLayout",
                css: pureLayoutCSS(typography: typography, customFont: customFont),
                excluded: excludedProseSelector,
                media: pureMedia
            )
        }
        if typography.preset == .original {
            guard typography.overridePublisherFont else { return nil }
            return StyleConfig(
                kind: "fontOverride",
                css: fontOverrideCSS(typography: typography, customFont: customFont),
                excluded: excludedProseSelector,
                media: mediaChildren
            )
        }
        return StyleConfig(
            kind: "prose",
            css: proseCSS(typography: typography, customFont: customFont),
            excluded: excludedProseSelector,
            media: mediaChildren
        )
    }

    private static func encodeConfig(_ config: StyleConfig?) -> String {
        guard let config,
              let data = try? JSONEncoder().encode(config),
              let json = String(data: data, encoding: .utf8) else {
            return #"{"kind":"none","css":"","excluded":"","media":""}"#
        }
        return json
    }

    static func runtimeConfigJSON(typography: EPUBTypography?, fixed: Bool, customFont: String?) -> String {
        encodeConfig(makeConfig(typography: typography, fixed: fixed, customFont: customFont))
    }

    static func runtimeApplyScript(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String {
        "window.__lrStyleEngine?.apply(\(runtimeConfigJSON(typography: typography, fixed: fixed, customFont: customFont)));"
    }

    /// Use one injection lifecycle for reflowable text. The engine swaps the shared stylesheet in place.
    private static func applyScript(_ config: StyleConfig) -> String {
        EPUBReaderScript.styleEngine + "\nwindow.__lrStyleEngine?.apply(\(encodeConfig(config)));"
    }

    /// Select one owner for text metrics before injecting into a spread.
    static func layoutScript(typography: EPUBTypography?, fixed: Bool, customFont: String?) -> String? {
        guard let config = makeConfig(typography: typography, fixed: fixed, customFont: customFont) else {
            return nil
        }
        return applyScript(config)
    }

    static func script(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.preset != .original else { return nil }
        let config = StyleConfig(
            kind: "prose",
            css: proseCSS(typography: typography, customFont: customFont),
            excluded: excludedProseSelector,
            media: mediaChildren
        )
        return applyScript(config)
    }

    static func fontOverrideScript(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.preset == .original,
              typography.overridePublisherFont, !typography.pureLayout else { return nil }
        let config = StyleConfig(
            kind: "fontOverride",
            css: fontOverrideCSS(typography: typography, customFont: customFont),
            excluded: excludedProseSelector,
            media: mediaChildren
        )
        return applyScript(config)
    }

    static func pureLayoutScript(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.pureLayout else { return nil }
        let config = StyleConfig(
            kind: "pureLayout",
            css: pureLayoutCSS(typography: typography, customFont: customFont),
            excluded: excludedProseSelector,
            media: pureMedia
        )
        return applyScript(config)
    }
}
