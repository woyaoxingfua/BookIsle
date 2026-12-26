import Foundation

/// Preserve the publisher stylesheet for special content. Readium's broad
/// paragraph overrides also affect verse and tables, so the optional EPUB
/// presets target ordinary prose in the current reflowable resource only.
enum EPUBProseStyle {
    static func script(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.preset != .original else { return nil }

        let fallback = typography.fontFamily == .serif ? "serif" : "sans-serif"
        var family = fallback
        if let customFont, !customFont.isEmpty,
           customFont.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                || (48...57).contains($0) || $0 == 45 }) {
            family = "\"\(customFont)\", \(fallback)"
        }

        let excluded = """
        pre, code, kbd, samp, table, figure, figcaption, img, svg, math, aside, blockquote, nav,
        header, footer, address, ol, ul, dl, [role~="doc-footnote"], [role~="doc-endnote"],
        [role~="doc-endnotes"], [role~="doc-noteref"], [class*="title" i], [class*="caption" i],
        [class*="note" i], [class*="poem" i], [class*="poetry" i], [class*="stanza" i],
        [class*="verse" i], [class*="center" i], [class*="epigraph" i], [class*="code" i],
        [class*="歌词"], [class*="诗"], [style*="writing-mode" i], [style*="white-space" i],
        [style*="text-align" i], [align], [*|type~="verse"], [*|type~="poem"],
        [*|type~="footnote"], [*|type~="endnote"]
        """
        let css = """
        body p:not(:is(\(excluded))):not(:is(\(excluded)) p):not(:has(img, svg, br, code, audio, video, math, picture)) {
            font-family: \(family) !important;
            font-size: \(typography.fontSize)px !important;
            line-height: \(typography.lineHeight) !important;
            text-indent: \(typography.firstLineIndent ? 2 : 0)em !important;
            text-align: \(typography.justified ? "justify" : "start") !important;
            margin-block-start: 0 !important;
            margin-block-end: \(typography.paragraphSpacing)em !important;
            line-break: strict;
            orphans: 2;
            widows: 2;
        }
        body :is(h1,h2,h3,h4,h5,h6):has(+ p):not(:is(\(excluded)) *) {
            break-after: avoid;
            -webkit-column-break-after: avoid;
        }
        """

        guard let data = try? JSONEncoder().encode(css),
              let literal = String(data: data, encoding: .utf8)
        else { return nil }
        return """
        (function () {
            if (!document.head || !document.body || window.__lrProseStyle) return;
            const viewports = document.querySelectorAll('meta[name="viewport" i]');
            for (const viewport of viewports) {
                if (/(?:width|height)\\s*=\\s*[0-9]/i.test(viewport.content || '')) return;
            }
            if (getComputedStyle(document.body).writingMode !== 'horizontal-tb') return;
            const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
            style.textContent = \(literal);
            document.head.appendChild(style);
            window.__lrProseStyle = style;
        })();
        """
    }
}
