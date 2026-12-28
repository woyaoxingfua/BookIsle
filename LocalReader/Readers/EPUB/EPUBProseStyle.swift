import Foundation

/// Preserve the publisher stylesheet for special content. Readium's broad
/// paragraph overrides also affect verse and tables, so the optional EPUB
/// presets target ordinary prose in the current reflowable resource only.
enum EPUBProseStyle {
    /// 单行选择器，避免多行字面量与 WebKit 对 XML 命名空间选择器的解析差异。
    private static let excludedProseSelector = #"pre, code, kbd, samp, table, figure, figcaption, img, svg, math, aside, blockquote, nav, header, footer, address, ol, ul, dl, [role~="doc-footnote"], [role~="doc-endnote"], [role~="doc-endnotes"], [role~="doc-noteref"], [class*="title" i], [class*="caption" i], [class*="note" i], [class*="poem" i], [class*="poetry" i], [class*="stanza" i], [class*="verse" i], [class*="center" i], [class*="epigraph" i], [class*="code" i], [class*="歌词"], [class*="诗"], [style*="writing-mode" i], [style*="white-space" i], [style*="text-align" i], [align], [*|type~="verse"], [*|type~="poem"], [*|type~="footnote"], [*|type~="endnote"], [data-lr-special], [class*="duokan-image"], [class*="biaoti" i], [class*="chatu" i], [class*="shici" i], [class*="yinwen" i], [class*="subtitle" i], [class*="dedication" i], [class*="author" i], [class*="quote" i], [class*="标题"], [class*="引文"], [class*="题记"], [class*="作者"], [class*="图注"]"#

    private static func jsonLiteral(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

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

    /// 给叶级正文 `<div>` 打标，兼容以 `<div>` 承载正文的网文/老式 EPUB。
    private static func leafProseDivMarker() -> String {
        guard let literal = jsonLiteral(excludedProseSelector) else { return "" }
        return #"""
        const markProseDivs = () => {
          const body = document.body;
          if (!body || body.hasAttribute('data-lr-art')) return;
          const excludedProse = \#(literal);
          const fallbackExcluded = excludedProse.split(',').filter(s => !s.includes('[*|')).join(',');
          const blockChildren = 'p,div,h1,h2,h3,h4,h5,h6,ul,ol,li,dl,table,blockquote,pre,hr,figure,section,article,aside,nav,header,footer,main,form,details';
          const mediaChildren = 'img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img), svg, br, code, audio, video, math, picture';
          const blank = /[\s\u00a0\u200b-\u200d\ufeff\u3000]+/g;
          for (const div of Array.from(body.querySelectorAll('div'))) {
            try {
              if (div.closest('[data-lr-opening], a, button')) continue;
              let excludedMatch = false;
              try {
                excludedMatch = div.matches(excludedProse) || !!div.closest(excludedProse);
              } catch (_) {
                try {
                  excludedMatch = div.matches(fallbackExcluded) || !!div.closest(fallbackExcluded);
                } catch (_) {}
              }
              if (excludedMatch) continue;
              if (div.querySelector(blockChildren)) continue;
              if (div.querySelector(mediaChildren)) continue;
              if (!(div.textContent || '').replace(blank, '')) continue;
              div.setAttribute('data-lr-prose-div', '');
            } catch (_) {}
          }
        };
        markProseDivs();
        """#
    }

    static func script(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.preset != .original else { return nil }

        let family = resolvedFontFamily(typography: typography, customFont: customFont)

        let excluded = excludedProseSelector
        let css = """
        body p:not(:is(\(excluded))):not(:is(\(excluded)) p):not(:has(img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img), svg, br, code, audio, video, math, picture)),
        body div[data-lr-prose-div] {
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
        body [data-lr-opening] + :is(h1,h2,h3,h4,h5,h6) + p:not([class],[style]) {
            padding-block-start: .5em;
        }
        body :is(h1,h2,h3,h4,h5,h6):has(+ p):not(:is(\(excluded)) *),
        body :is(h1,h2,h3,h4,h5,h6):has(+ div[data-lr-prose-div]):not(:is(\(excluded)) *) {
            break-after: avoid;
            -webkit-column-break-after: avoid;
        }
        """

        guard let literal = jsonLiteral(css) else { return nil }
        return """
        (function applyProse() {
            if (!document.head || !document.body || window.__lrProseStyle) return;
            if (document.readyState !== 'complete' &&
                Array.from(document.querySelectorAll('link[rel~="stylesheet" i]')).some(l => !l.sheet && !l.disabled)) {
                window.addEventListener('load', applyProse, {once:true});
                return;
            }
            const viewports = document.querySelectorAll('meta[name="viewport" i]');
            for (const viewport of viewports) {
                if (/(?:width|height)\\s*=\\s*[0-9]/i.test(viewport.content || '')) return;
            }
            if (getComputedStyle(document.body).writingMode !== 'horizontal-tb') return;
            const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
            style.textContent = \(literal);
            document.head.appendChild(style);
            \(leafProseDivMarker())
            window.__lrProseStyle = style;
        })();
        """
    }

    /// 原书模式下仅覆盖正文字体：保留原书的字号、行高、段距、缩进与对齐。
    static func fontOverrideScript(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.preset == .original,
              typography.overridePublisherFont, !typography.pureLayout else { return nil }

        let family = resolvedFontFamily(typography: typography, customFont: customFont)
        let excluded = excludedProseSelector
        let css = """
        body:not([data-lr-art]) p:not(:is(\(excluded))):not(:is(\(excluded)) p):not(:has(img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img), svg, br, code, audio, video, math, picture)),
        body:not([data-lr-art]) div[data-lr-prose-div] {
            font-family: \(family) !important;
        }
        """

        guard let literal = jsonLiteral(css) else { return nil }
        return """
        (function applyFontOverride() {
            if (!document.head || !document.body || window.__lrFontOverrideStyle) return;
            if (document.readyState !== 'complete' &&
                Array.from(document.querySelectorAll('link[rel~="stylesheet" i]')).some(l => !l.sheet && !l.disabled)) {
                window.addEventListener('load', applyFontOverride, {once:true});
                return;
            }
            const viewports = document.querySelectorAll('meta[name="viewport" i]');
            for (const viewport of viewports) {
                if (/(?:width|height)\\s*=\\s*[0-9]/i.test(viewport.content || '')) return;
            }
            if (getComputedStyle(document.body).writingMode !== 'horizontal-tb') return;
            \(leafProseDivMarker())
            const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
            style.textContent = \(literal);
            document.head.appendChild(style);
            window.__lrFontOverrideStyle = style;
        })();
        """
    }

    /// 纯净排版：剥离原书定位、背景、强制字色与负边距，保留正文和插图。
    static func pureLayoutScript(
        typography: EPUBTypography?,
        fixed: Bool,
        customFont: String?
    ) -> String? {
        guard !fixed, let typography, typography.pureLayout else { return nil }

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

        let css = """
        body:not([data-lr-art]) {
            background-image: none !important;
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
            background-image: none !important;
            background-color: transparent !important;
            box-shadow: none !important;
            text-shadow: none !important;
            max-width: 100% !important;
            min-height: 0 !important;
        }
        body:not([data-lr-art]) *:not(a):not(a *):not([data-lr-controls] *):not([data-lr-notes] *) {
            color: inherit !important;
        }
        body:not([data-lr-art]) :is(p, div, section, article, main, blockquote, h1, h2, h3, h4, h5, h6, figure, table, ul, ol, li, dl, dd, dt):not([data-lr-controls]):not([data-lr-notes]) {
            margin-left: 0 !important;
            margin-right: 0 !important;
        }
        body:not([data-lr-art]) p,
        body:not([data-lr-art]) div[data-lr-prose-div] {
            margin-block-start: 0 !important;
            margin-block-end: 0 !important;
        }
        body:not([data-lr-art]) :is(h1, h2, h3, h4, h5, h6) {
            margin-block-start: 0 !important;
            margin-block-end: 0 !important;
        }
        body:not([data-lr-art]) :is(h1, h2, h3, h4, h5, h6) {
            line-height: 1.35 !important;
            margin-block: 1.1em 0.6em !important;
            text-indent: 0 !important;
            text-align: start !important;
            break-after: avoid;
            -webkit-column-break-after: avoid;
        }
        body:not([data-lr-art]) :is(p, div[data-lr-prose-div]) {
            \(bodyRule)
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

        guard let literal = jsonLiteral(css) else { return nil }
        return """
        (function applyPureLayout() {
            if (!document.head || !document.body || window.__lrPureLayoutStyle) return;
            if (document.readyState !== 'complete' &&
                Array.from(document.querySelectorAll('link[rel~="stylesheet" i]')).some(l => !l.sheet && !l.disabled)) {
                window.addEventListener('load', applyPureLayout, {once:true});
                return;
            }
            const viewports = document.querySelectorAll('meta[name="viewport" i]');
            for (const viewport of viewports) {
                if (/(?:width|height)\\s*=\\s*[0-9]/i.test(viewport.content || '')) return;
            }
            if (getComputedStyle(document.body).writingMode !== 'horizontal-tb') return;
            \(leafProseDivMarker())
            const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
            style.textContent = \(literal);
            document.head.appendChild(style);
            window.__lrPureLayoutStyle = style;
        })();
        """
    }
}
