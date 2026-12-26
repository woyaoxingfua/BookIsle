import PDFKit
import ReadiumNavigator
import ReadiumZIPFoundation
import UIKit
import WebKit
import XCTest
@testable import LocalReader

final class EPUBTypographyTests: XCTestCase {
    @MainActor
    func testReadiumKeepsVisibleParagraphWhenChangingProfiles() async throws {
        let files = try await DemoFixtureBuilder.buildAll()
        let root = try XCTUnwrap(files.first).deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try await longEPUB(in: root)
        let reader = ReaderPreferences(theme: .dark)
        let center = ReaderCommandCenter()
        let initial = EPUBTypography(inheriting: reader).selecting(.compact)
        center.epubTypography = initial
        let location = #"{"href":"OEBPS/chapter2.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5}}"#
        let controller = EPUBReaderViewController(
            fileURL: url, initialLocator: .epub(data: Data(location.utf8)), preferences: reader, center: center,
            fontManager: CustomFontManager(paths: LibraryPaths(root: root)),
            onProgress: { _, _, _, _ in }, onSelection: { _ in }, onToggleChrome: {}
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        controller.view.layoutIfNeeded()
        let before = try await visibleParagraphs(controller, font: "18px")
        let first = try XCTUnwrap(before.first)
        XCTAssertNotEqual(first, "para0")
        XCTAssertEqual(center.epubIsFixedLayout, false)
        center.epubTypography = initial.selecting(.comfort)
        let after = try await visibleParagraphs(controller, font: "20px")
        XCTAssertTrue(after.contains(first), "调整前后的可见段落分别为 \(before) 与 \(after)")
    }

    private func longEPUB(in root: URL) async throws -> URL {
        let source = root.appendingPathComponent("epub-src", isDirectory: true)
        let chapter = source.appendingPathComponent("OEBPS/chapter2.xhtml")
        let paragraphs = (0..<120).map { index in
            "<p id=\"para\(index)\">第 \(index) 段。窗外的细雨落在灰色石板路上，旅行者背着行囊向前走。</p>"
        }.joined(separator: "\n")
        let html = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN">
          <head><title>第二章</title></head><body>\(paragraphs)</body>
        </html>
        """
        try html.write(to: chapter, atomically: true, encoding: .utf8)
        let url = root.appendingPathComponent("long.epub")
        let archive = try await Archive(url: url, accessMode: .create)
        for path in ["mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml",
                     "OEBPS/chapter1.xhtml", "OEBPS/chapter2.xhtml"] {
            try await archive.addEntry(with: path, fileURL: source.appendingPathComponent(path), compressionMethod: .none)
        }
        return url
    }

    @MainActor
    private func visibleParagraphs(_ controller: EPUBReaderViewController, font: String) async throws -> [String] {
        let script = """
        (() => {
            const paragraphs = Array.from(document.querySelectorAll('p[id^="para"]'));
            if (!paragraphs.length || getComputedStyle(paragraphs[0]).fontSize !== '\(font)') return [];
            return paragraphs.filter(p => Array.from(p.getClientRects()).some(r =>
                r.right > 1 && r.left < innerWidth - 1 && r.bottom > 1 && r.top < innerHeight - 1
            )).map(p => p.id);
        })();
        """
        var last: [String] = []
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
            guard let navigator = controller.children.first as? EPUBNavigatorViewController,
                  case let .success(value) = await navigator.evaluateJavaScript(script),
                  let visible = value as? [String], !visible.isEmpty else { continue }
            if last == visible, !visible.contains("para0") { return visible }
            last = visible
        }
        var diagnostic = controller.view.subviews.compactMap { ($0 as? UILabel)?.text }.joined()
        if let nav = controller.children.first as? EPUBNavigatorViewController {
            let result = await nav.evaluateJavaScript("""
            (() => JSON.stringify([document.title, document.querySelectorAll('p').length,
                document.querySelector('p') && getComputedStyle(document.querySelector('p')).fontSize,
                document.querySelector('meta[name=viewport]')?.content,
                getComputedStyle(document.body).writingMode, !!window.__lrProseStyle,
                innerWidth, innerHeight, scrollX, scrollY]))()
            """)
            diagnostic = String(describing: result)
        }
        XCTFail("未能取得 \(font) 第二章中段，最近可见段落为 \(last)；\(diagnostic)")
        return last
    }

    func testProfilesOnlyOverrideReflowableProse() throws {
        var reader = ReaderPreferences(theme: .dark, fontSize: 28)
        reader.pageTurnMode = .verticalScroll
        let baseline = EPUBTypography(inheriting: reader)
        let options: [(EPUBTypography.Preset, Double, Double, Double)] = [
            (.classic, 19, 1.45, 1), (.comfort, 20, 1.6, 1.1),
            (.compact, 18, 1.3, 0.8), (.novel, 20, 1.5, 0.9)
        ]
        for (preset, size, height, margins) in options {
            let profile = baseline.selecting(preset)
            XCTAssertEqual(profile.fontSize, size)
            XCTAssertEqual(profile.lineHeight, height)
            XCTAssertEqual(profile.justified, preset != .novel)
            let reflow = EPUBReaderViewController.makePreferences(
                from: reader, isFixedLayout: false, typography: profile
            )
            XCTAssertEqual(reflow.pageMargins, margins)
            XCTAssertEqual(reflow.scroll, true)
            XCTAssertEqual(reflow.publisherStyles, true)
            XCTAssertNil(reflow.fontFamily)
            XCTAssertNil(reflow.imageFilter)
            XCTAssertNil(reflow.paragraphIndent)
            XCTAssertEqual(reflow.backgroundColor?.rawValue, 0)
            let fixed = EPUBReaderViewController.makePreferences(
                from: reader, isFixedLayout: true, customFontFamilyName: "Demo", typography: profile
            )
            XCTAssertTrue(fixed.publisherStyles == true)
            XCTAssertFalse(fixed.scroll == true)
            XCTAssertNil(fixed.fontSize)
            XCTAssertNil(fixed.pageMargins)
            XCTAssertNil(fixed.fontFamily)
            XCTAssertNil(EPUBProseStyle.script(typography: profile, fixed: true, customFont: "Demo"))
        }
        let original = baseline.selecting(.original)
        let preferences = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, customFontFamilyName: "Demo", typography: original
        )
        XCTAssertNil(preferences.lineHeight)
        XCTAssertNil(preferences.pageMargins)
        XCTAssertNil(preferences.fontFamily)
        XCTAssertNil(EPUBProseStyle.script(typography: original, fixed: false, customFont: "Demo"))
        XCTAssertNil(EPUBProseStyle.script(typography: nil, fixed: false, customFont: nil))
    }

    @MainActor
    func testWebKitAppliesStyleToProseAndPreservesSpecialContent() async throws {
        let selected = EPUBTypography(inheriting: ReaderPreferences()).selecting(.comfort)
        let source = try XCTUnwrap(EPUBProseStyle.script(
            typography: selected, fixed: false, customFont: "LocalReaderFont-Demo"
        ))
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 720), configuration: configuration)
        let page = """
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>p {font:13px/18px serif; text-indent:4px} img {width:71px; height:42px}</style>
        </head><body role="doc-chapter"><h2>第一章</h2>
        <p id="main">“风轻云淡。”<em>旅程</em>由此开始。<sup><a href="#fn">1</a></sup></p>
        <div class="poem"><p>古诗</p></div><p>第一行<br>第二行</p>
        <table><tr><td><p>表格</p></td></tr></table>
        <p><code>let x = 1</code></p><p><img alt="插图"></p>
        <aside id="fn"><p>脚注</p></aside><p class="title">原书标题</p>
        </body></html>
        """
        let loaded = expectation(description: "local HTML navigation finished")
        let delegate = LocalHTMLDelegate(loaded)
        web.navigationDelegate = delegate
        web.loadHTMLString(page, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(delegate) {}
        let result = try await web.evaluateJavaScript("""
        (() => {
            const prose = getComputedStyle(document.querySelector('#main'));
            const image = getComputedStyle(document.querySelector('img'));
            return [prose.fontSize, prose.lineHeight, prose.textIndent, prose.textAlign, prose.fontFamily,
                    image.width, image.height, document.querySelector('em').textContent,
                    ...Array.from(document.querySelectorAll('p:not(#main)'), p => getComputedStyle(p).fontSize)];
        })();
        """)
        let metrics = try XCTUnwrap(result as? [String])
        XCTAssertEqual(Array(metrics.prefix(4)), ["20px", "32px", "40px", "justify"])
        XCTAssertTrue(metrics.dropFirst(4).first?.contains("LocalReaderFont-Demo") == true)
        XCTAssertEqual(Array(metrics.dropFirst(5).prefix(3)), ["71px", "42px", "旅程"])
        XCTAssertEqual(Array(metrics.dropFirst(8)), Array(repeating: "13px", count: 7))
    }

    func testLayoutProfilesRoundTripWithoutChangingReaderDefaults() throws {
        let suite = "test.epub.typography.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let inherited = ReaderPreferences(
            fontSize: 25, lineSpacing: 12, horizontalPadding: 33, paragraphSpacing: 9,
            firstLineIndent: false, textAlignment: .left, fontFamily: .sansSerif,
            epubEnhancedLayout: false
        )
        let stored = try JSONEncoder().encode(inherited)
        defaults.set(stored, forKey: "readerPreferences")
        XCTAssertNil(EPUBTypography.load(from: defaults))

        let inheritedValues = EPUBTypography(inheriting: inherited)
        XCTAssertEqual(inheritedValues.fontSize, 25)
        XCTAssertEqual(inheritedValues.lineHeight, 1.34, accuracy: 0.0001)
        XCTAssertEqual(inheritedValues.margins, 1.5)
        XCTAssertFalse(inheritedValues.firstLineIndent)
        XCTAssertFalse(inheritedValues.justified)

        let selected = inheritedValues.selecting(.comfort)
        let adjusted = selected.editing {
            $0.lineHeight = 1.75
            $0.fontFamily = .serif
        }
        XCTAssertEqual(adjusted.preset, .custom)
        XCTAssertEqual(adjusted.selecting(.comfort).lineHeight, 1.6)
        EPUBTypography.save(adjusted, to: defaults)
        XCTAssertEqual(EPUBTypography.load(from: defaults), adjusted)
        EPUBTypography.save(nil, to: defaults)
        XCTAssertNil(defaults.data(forKey: EPUBTypography.defaultsKey))
        XCTAssertEqual(defaults.data(forKey: "readerPreferences"), stored)

        defaults.set(Data("not JSON".utf8), forKey: EPUBTypography.defaultsKey)
        XCTAssertNil(EPUBTypography.load(from: defaults))
        let outsideRange = selected.editing {
            $0.fontSize = 700
            $0.margins = -1
            $0.paragraphSpacing = -4
            $0.lineHeight = 42
        }
        XCTAssertEqual(outsideRange.fontSize, 32)
        XCTAssertEqual(outsideRange.margins, 0.5)
        XCTAssertEqual(outsideRange.paragraphSpacing, 0)
        XCTAssertEqual(outsideRange.lineHeight, 2.4)
    }

    @MainActor
    func testWebKitCanvasAndOpenNoteFollowThemeChanges() throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 600))
        let note = FootnotePreviewView(frame: .zero)
        note.configure(title: "脚注", text: "一段测试", theme: .white, maxWidth: 320)
        note.present(animated: false)
        for theme in [ReaderTheme.dark, .paper, .dark] {
            EPUBReaderViewController.applyCanvasTheme(theme, to: web)
            note.applyTheme(theme)
            XCTAssertEqual(web.backgroundColor, theme.backgroundColor)
            XCTAssertEqual(web.scrollView.backgroundColor, theme.backgroundColor)
            // WebKit round-trips this value as 8-bit RGB, including grayscale black.
            func rgba8(_ color: UIColor) -> [Int] {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
                return [r, g, b, a].map { Int(($0 * 255).rounded()) }
            }
            let underPage = try XCTUnwrap(web.underPageBackgroundColor)
            XCTAssertEqual(rgba8(underPage), rgba8(theme.backgroundColor))
            if theme == .dark { XCTAssertEqual(rgba8(underPage), [0, 0, 0, 255]) }
            let noteText = try XCTUnwrap(note.subviews.first?.subviews.compactMap { $0 as? UITextView }.first)
            XCTAssertEqual(noteText.superview?.backgroundColor, theme.backgroundColor)
            XCTAssertEqual(noteText.textColor, theme.textColor)
            XCTAssertEqual(noteText.text, "一段测试")
            XCTAssertFalse(note.isHidden)
        }
    }

    @MainActor
    func testPDFNightFilterIsOptionalAndDoesNotReopenDocument() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 220, height: 300))
        try renderer.writePDF(to: file) { context in
            context.beginPage()
            UIColor.red.setFill()
            context.cgContext.fill(CGRect(x: 10, y: 10, width: 20, height: 40))
        }
        let original = try Data(contentsOf: file)
        var preferences = ReaderPreferences(theme: .dark)
        let controller = PDFReaderViewController(
            fileURL: file, initialLocator: nil, preferences: preferences, center: ReaderCommandCenter(),
            onProgress: { _, _, _, _ in }, onSelection: { _ in }, onToggleChrome: {}
        )
        controller.loadViewIfNeeded()
        let pdf = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? PDFView }.first)
        let document = try XCTUnwrap(pdf.document)
        let overlay = try XCTUnwrap(controller.view.subviews.first {
            $0.accessibilityIdentifier == "pdf-night-invert-overlay"
        })
        XCTAssertEqual(controller.view.backgroundColor, .black)
        XCTAssertEqual(pdf.backgroundColor, .black)
        XCTAssertTrue(overlay.isHidden)
        preferences.pdfNightInvertFilter = true
        controller.update(preferences: preferences)
        XCTAssertEqual(controller.view.backgroundColor, .black)
        XCTAssertEqual(pdf.backgroundColor, .white, "白底经差值滤镜后成为黑边")
        XCTAssertFalse(overlay.isHidden)
        preferences.theme = .paper
        controller.update(preferences: preferences)
        XCTAssertEqual(pdf.backgroundColor, ReaderTheme.paper.backgroundColor)
        XCTAssertTrue(overlay.isHidden)
        XCTAssertTrue(pdf.document === document)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
}

@MainActor
private final class LocalHTMLDelegate: NSObject, WKNavigationDelegate {
    let finished: XCTestExpectation

    init(_ finished: XCTestExpectation) {
        self.finished = finished
        super.init()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished.fulfill()
    }
}
