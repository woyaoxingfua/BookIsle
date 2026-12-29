import CoreFoundation
import PDFKit
import ReadiumNavigator
import ReadiumZIPFoundation
import UIKit
import WebKit
import XCTest
@testable import LocalReader

final class EPUBTypographyTests: XCTestCase {
    @MainActor
    func testPublisherExtensionsAndNoteInteraction() async throws {
        let config = WKWebViewConfiguration()
        let probe = NoteProbe()
        config.userContentController.add(probe, name: EPUBReaderScript.messageHandlerName)
        for script in [EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: []),
                       EPUBReaderScript.makeUserScript(initialConversion: .none)] {
            config.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        let loaded = expectation(description: "publisher layout")
        let delegate = LocalHTMLDelegate(loaded)
        web.navigationDelegate = delegate
        web.loadHTMLString("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{padding:0 20px;margin:0}.banner{duokan-bleed:lefttopright}
        .intro{duokan-text-indent:0em;text-indent:2em}.verse p{text-align:center}</style>
        </head><body><div class="banner">卷首</div><p class="intro">引言</p>
        <div class="verse"><p>明月松间照</p></div><p>正文</p>
        <a href="#df-1" class="duokan-footnote"><img alt="注"></a>
        <ol class="duokan-footnote-content"><li id="df-1"><p><b>松间</b></p><p>第二段</p></li></ol>
        <div class="duokan-image-gallery">
          <div class="duokan-image-gallery-cell"><p>山</p></div>
          <div class="duokan-image-gallery-cell"><p>水</p></div>
        </div></body></html>
        """, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(delegate) {}
        let value = try await web.evaluateJavaScript("""
        (() => {
          const q = s => document.querySelector(s), style = s => getComputedStyle(q(s));
          q('[aria-label="下一张"]').click();
          q('a img').click();
          const rect = q('.banner').getBoundingClientRect();
          return [String(rect.left), String(rect.width), style('.intro').textIndent,
            style('.verse p').textAlign, style('ol').display, style('.duokan-image-gallery-cell').visibility,
            q('[aria-live]').textContent, String(document.body.hasAttribute('data-lr-art'))];
        })()
        """)
        XCTAssertEqual(value as? [String], ["0", "390", "0px", "center", "none", "hidden", "2 / 2", "false"])
        await fulfillment(of: [probe.opened], timeout: 5)
        XCTAssertEqual(probe.note?["text"] as? String, "松间\n第二段")
        let runs = probe.note?["runs"] as? [[String: Any]]
        XCTAssertEqual(runs?.first?["bold"] as? Bool, true)
        let preview = FootnotePreviewView(frame: .zero)
        preview.configure(title: "注", text: "松间\n第二段", theme: .paper, maxWidth: 340, runs: runs)
        let view = try XCTUnwrap(preview.subviews.first?.subviews.compactMap { $0 as? UITextView }.first)
        let font = view.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
    }

    func testEPUBPageNumberUsesActualVisibleFraction() {
        XCTAssertNil(EPUBReaderViewController.sectionPage(0...0))
        XCTAssertNil(EPUBReaderViewController.sectionPage(0...1))
        XCTAssertNil(EPUBReaderViewController.sectionPage(0.15...0.35))
        XCTAssertEqual(EPUBReaderViewController.sectionPage(0...0.2), "1 / 5")
        XCTAssertEqual(EPUBReaderViewController.sectionPage(0.4...0.6), "3 / 5")
        XCTAssertEqual(EPUBReaderViewController.sectionPage(0.8...1), "5 / 5")
    }

    func testChapterPreviewUsesResourceOffsetsAndInterpolatesOnlyMissingAnchors() {
        let bounds = EPUBReaderViewController.chapterBoundaries([0, 0.125, 0.125, nil, 0.875])
        XCTAssertEqual(bounds, [0, 0.125, 0.375, 0.625, 0.875])
        XCTAssertEqual(EPUBReaderViewController.chapterBoundaries([]), [])
        XCTAssertEqual(EPUBReaderViewController.chapterBoundaries([0]), [0])
        XCTAssertEqual(EPUBReaderViewController.chapterBoundaries([0, 1, nil]), [0, 1, 1])
        XCTAssertEqual(EPUBReaderViewController.chapterBoundaries([nil, nil]), [0, 0.5])
        let toc = bounds.enumerated().map { i, value in
            TOCEntry(epubProgression: value, id: String(i), title: String(i), depth: 0, locator: .epub(data: Data()))
        }
        XCTAssertEqual(ReaderChapterScrubber.previewTitle(in: toc, progression: 0.124), "0")
        XCTAssertEqual(ReaderChapterScrubber.previewTitle(in: toc, progression: 0.125), "1")
        XCTAssertEqual(ReaderChapterScrubber.previewTitle(in: toc, progression: 0.99), "4")
    }

    @MainActor
    func testBackgroundStyleArrivingAfterDocumentEnd() async throws {
        let config = WKWebViewConfiguration()
        // Apply the publisher style after the first inspection, before window.load.
        let script = EPUBReaderScript.artwork(variants: []) + """
        document.body.style.backgroundImage = 'url("plate.jpg")';
        """
        config.userContentController.addUserScript(WKUserScript(
            source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        let loaded = expectation(description: "late publisher style")
        let delegate = LocalHTMLDelegate(loaded)
        web.navigationDelegate = delegate
        web.loadHTMLString("<html><head></head><body><p>&#160;</p></body></html>", baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(delegate) {}
        let value = try await web.evaluateJavaScript("document.body.dataset.lrArt || '-'")
        XCTAssertEqual(value as? String, "background")
    }

    @MainActor
    func testStandaloneBackgroundArtworkVariantsAndSafety() async throws {
        let image = pngDataURI(width: 400, height: 600)
        let classA = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; }
        body.ver { background-image: url("\(image)"); background-size: 100% auto; background-repeat: no-repeat; }
        </style></head>
        <body class="ver"><h3 class="booktitle" title="t">　</h3><p>　<span>　</span></p><div class="chubanshe"></div></body></html>
        """)
        let a = try await classA.evaluateJavaScript("""
        (() => {
          const style = s => getComputedStyle(document.querySelector(s)).display;
          return [document.body.getAttribute('data-lr-art') || '-', style('.booktitle'), style('p'), style('.chubanshe'),
            String(document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1)];
        })()
        """)
        XCTAssertEqual(a as? [String], ["background", "none", "none", "none", "true"])

        let classB = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; }
        body.vo1 { background: #fff url("\(image)") no-repeat top center; background-size: cover; }
        tr, td { border: none; }
        </style></head>
        <body class="vo1"><h1 style="display:none" title="v"></h1><table class="vol-1"><tbody><tr><td>　</td><td>　</td></tr></tbody></table></body></html>
        """)
        let b = try await classB.evaluateJavaScript("""
        (() => {
          return [document.body.getAttribute('data-lr-art') || '-',
            getComputedStyle(document.querySelector('table')).display,
            String(document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1)];
        })()
        """)
        XCTAssertEqual(b as? [String], ["background", "none", "true"])

        func gridPage(_ style: String, body: String) -> String {
            """
            <!doctype html><html lang="zh"><head>
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <style>
            body { margin: 0; }
            body.grid { background-image: url("\(image)"); background-repeat: no-repeat; background-size: contain; }
            \(style)
            </style></head><body class="grid">\(body)</body></html>
            """
        }
        let negatives: [(String, String)] = [
            ("bordered table", gridPage("td { border: 1px solid #333; }",
                body: "<table><tbody><tr><td></td></tr></tbody></table>")),
            ("text table", gridPage("", body: "<table><tbody><tr><td>正文</td></tr></tbody></table>")),
            ("rule", gridPage("", body: "<hr/><p>　</p>")),
            ("child background", gridPage(".art { height: 160px; background-image: url(\"\(image)\"); }",
                body: "<div class=\"art\"></div><p>　</p>")),
        ]
        for (name, html) in negatives {
            let web = try await loadTestPage(html)
            let flagged = try await web.evaluateJavaScript("document.body.hasAttribute('data-lr-art')")
            XCTAssertEqual(flagged as? Bool, false, name)
        }
    }

    @MainActor
    func testTextPageBackgroundBlendsWithSepiaAndDarkThemes() async throws {
        let image = pngDataURI(width: 400, height: 600)
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh" style="--USER__appearance: readium-sepia-on; --USER__backgroundColor: #F5EDE0;"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; background-image: url("\(image)"); background-repeat: no-repeat; background-size: cover; }
        :root[style*="readium-sepia-on"] *:not(a) { color: inherit !important; background-color: transparent !important; }
        :root[style*="readium-night-on"] *:not(a) { color: inherit !important; background-color: transparent !important; }
        :root[style*="--USER__backgroundColor"] * { background-color: transparent !important; }
        </style></head>
        <body><p>正文段落，用于验证背景图与主题背景色混合。</p></body></html>
        """)
        let sepia = try await web.evaluateJavaScript("""
        (() => {
          const body = document.body, cs = getComputedStyle(body);
          return [body.hasAttribute('data-lr-bg') ? '1' : '0', cs.backgroundBlendMode, cs.backgroundColor];
        })()
        """)
        XCTAssertEqual(sepia as? [String], ["1", "multiply", "rgb(245, 237, 224)"])
        let night = try await web.evaluateJavaScript("""
        (() => {
          document.documentElement.setAttribute('style', '--USER__appearance: readium-night-on; --USER__backgroundColor: #121212;');
          const cs = getComputedStyle(document.body);
          return [document.body.hasAttribute('data-lr-bg') ? '1' : '0', cs.backgroundBlendMode, cs.backgroundColor];
        })()
        """)
        XCTAssertEqual(night as? [String], ["1", "multiply", "rgb(18, 18, 18)"])
    }

    @MainActor
    func testSepiaBodyImageBlendOverrideExcludesFootnotesAndKeepsDarkInkFilter() async throws {
        let image = pngDataURI(width: 240, height: 160)
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh" style="--USER__appearance: readium-sepia-on; --USER__backgroundColor: #F5EDE0;"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; background-image: url("\(image)"); background-repeat: no-repeat; background-size: cover; }
        :root[style*="readium-sepia-on"] img { mix-blend-mode: multiply; }
        </style></head>
        <body>
        <p>第一段正文，用于验证正文插图的混合模式。</p>
        <p>第二段正文，确保页面被识别为文字页而不是整页插图。</p>
        <p><img id="body-image" src="\(image)" alt="正文插图"></p>
        <p>第三段正文，继续提供足够的文字内容。</p>
        <p>脚注一<a id="duokan-note" class="duokan-footnote" href="#note-1"><img src="\(image)" alt="注"></a></p>
        <p>脚注二<a id="doc-note" role="doc-noteref" href="#note-2"><img src="\(image)" alt="注"></a></p>
        <p>脚注三<a id="type-note" href="#note-3"><img src="\(image)" alt="注"></a></p>
        </body></html>
        """)
        let state = """
        (() => {
          const note = document.querySelector('#type-note');
          // 合成 XHTML 命名空间属性，覆盖 a[*|type~="noteref"] 的排除分支。
          note.setAttributeNS('http://www.idpf.org/2007/ops', 'epub:type', 'noteref');
          const blend = selector => getComputedStyle(document.querySelector(selector)).mixBlendMode;
          return [
            blend('#body-image'),
            blend('#duokan-note img'),
            blend('#doc-note img'),
            blend('#type-note img'),
            String(document.body.hasAttribute('data-lr-art')),
          ];
        })()
        """
        let sepia = try await waitForJavaScript(web, state) {
            $0 == ["normal", "multiply", "multiply", "multiply", "false"]
        }
        XCTAssertEqual(sepia, ["normal", "multiply", "multiply", "multiply", "false"])
        XCTAssertEqual(sepia.first, "normal", "正文页普通插图不应参与背景底纹混合")

        let night = try await waitForJavaScript(web, """
        (() => {
          document.documentElement.setAttribute('style', '--USER__appearance: readium-night-on; --USER__backgroundColor: #121212;');
          const img = document.querySelector('#body-image');
          img.setAttribute('data-lr-dark-ink', '');
          const cs = getComputedStyle(img);
          return [cs.mixBlendMode, cs.filter, String(document.body.hasAttribute('data-lr-art'))];
        })()
        """) {
            $0.count == 3 && $0[1].contains("invert") && $0[1].contains("hue-rotate")
        }
        XCTAssertEqual(night.count, 3)
        XCTAssertEqual(night.first, "normal")
        let filter = night.indices.contains(1) ? night[1] : ""
        XCTAssertTrue(filter.contains("invert"), filter)
        XCTAssertTrue(filter.contains("hue-rotate"), filter)
        XCTAssertEqual(night.last, "false")
    }

    @MainActor
    func testTrailingRuleBlankPageTrimmingIsReversible() async throws {
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        :root { width: 320px; height: 300px; column-width: 320px; column-gap: 0; column-fill: auto; }
        body { margin: 0; }
        p { margin: 0; height: 300px; font-size: 16px; line-height: 20px; }
        hr { margin: 0; border: 0; border-top: 1px solid #333; }
        </style></head>
        <body><p>正文内容</p><hr/></body></html>
        """, width: 320, height: 300)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.addSubview(web)
        web.frame = CGRect(x: 0, y: 0, width: 320, height: 300)
        host.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }

        let state = """
        (() => {
          const hr = document.querySelector('hr'), root = document.documentElement;
          return [hr.hasAttribute('data-lr-tail-trim') ? '1' : '0',
            String(getComputedStyle(hr).display !== 'none'),
            String(root.scrollWidth <= root.clientWidth + 1)];
        })()
        """
        let initial = try await waitForJavaScript(web, state) { $0 == ["1", "false", "true"] }
        XCTAssertEqual(initial, ["1", "false", "true"])

        _ = try await web.evaluateJavaScript("""
        document.documentElement.style.height = '420px';
        window.dispatchEvent(new Event('resize'));
        """)
        let expanded = try await waitForJavaScript(web, state) { $0 == ["0", "true", "true"] }
        XCTAssertEqual(expanded, ["0", "true", "true"])

        try await waitForAnimationFrames(web, after: """
        document.documentElement.style.height = '300px';
        document.documentElement.style.setProperty('--USER__view', 'readium-scroll-on');
        window.dispatchEvent(new Event('resize'));
        """)
        let scrolling = try await web.evaluateJavaScript(state)
        XCTAssertEqual(scrolling as? [String], ["0", "true", "false"])
    }

    @MainActor
    func testGenericOpeningBannerSquareVsWideNegativeMarginAndCenterFloat() async throws {
        for (width, height, expected) in [(400, 200, "banner"), (200, 200, "square")] {
            let image = pngDataURI(width: width, height: height)
            let web = try await loadTestPage("""
            <!doctype html><html lang="zh"><head>
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <style>
            body { margin: 0; padding: 0 16px; }
            .custom-head { duokan-bleed: lefttopright; margin-top: -2em; }
            .custom-head img { display: block; }
            h2 { margin-top: -1em; font-size: 16px; }
            .centered { width: 100%; margin-left: 0.5em; }
            </style></head>
            <body>
            <div class="custom-head"><img src="\(image)" alt=""/></div>
            <h2>标题</h2>
            <p>正文。</p>
            <div class="duokan-float-center centered">居中内容</div>
            </body></html>
            """)
            let opening = """
            (() => {
              const head = document.querySelector('.custom-head');
              const heading = document.querySelector('h2');
              const float = document.querySelector('.duokan-float-center');
              const floatStyle = getComputedStyle(float);
              return [head.getAttribute('data-lr-opening') || '-',
                getComputedStyle(head).marginTop,
                getComputedStyle(heading).marginTop,
                floatStyle.marginLeft === floatStyle.marginRight ? '1' : '0',
                float.style.width];
            })()
            """
            let expectedResult = [expected, "0px", "-16px", "1", "auto"]
            let result = try await waitForJavaScript(web, opening) { $0 == expectedResult }
            XCTAssertEqual(result, expectedResult)
        }
    }

    @MainActor
    func testStandaloneArtworkUsesOneScreenPerPage() async throws {
        let files = try await DemoFixtureBuilder.buildAll()
        let root = try XCTUnwrap(files.first).deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("epub-src/OEBPS")
        let opf = source.appendingPathComponent("content.opf")
        let manifest = try String(contentsOf: opf, encoding: .utf8)
            .replacingOccurrences(of: "</metadata>", with: #"<meta name="duokan-body-font" content="DK-SONGTI"/></metadata>"#)
            .replacingOccurrences(of: #"<itemref idref="chapter1"/>"#, with: #"<itemref idref="chapter1" properties="duokan-page-fullscreen"/>"#)
            .replacingOccurrences(of: "</manifest>", with: """
          <item id="css" href="design.css" media-type="text/css; charset=utf-8"/>
          <item id="normal" href="front.jpg" media-type="image/jpeg"/>
          <item id="slim" href="front~slim.jpg" media-type="image/jpeg"/>
          <item id="text4" href="chapter4.xhtml" media-type="application/xhtml+xml"/>
          <item id="art2" href="chapter3.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
        """)
            .replacingOccurrences(of: "</spine>", with: #"<itemref idref="art2"/><itemref idref="text4"/></spine>"#)
        try manifest.write(to: opf, atomically: true, encoding: .utf8)
        for (name, height) in [("front.jpg", 160), ("front~slim.jpg", 264)] {
            let size = CGSize(width: 120, height: CGFloat(height))
            let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.8) { context in
                (height == 160 ? UIColor.blue : UIColor.orange).setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            try data.write(to: source.appendingPathComponent(name))
        }
        try """
        .poster {duokan-bleed:lefttopright;duokan-text-indent:0em;}
        body {margin:0 1%;line-height:130%}
        p {text-indent:2em}
        body.plate1, body.plate2 {background-size:cover;background-position:center;
          background-repeat:no-repeat;background-attachment:fixed}
        .biaoti {width:100%;duokan-bleed:lefttopright}
        h3 {color:#2b65ec;text-align:center}
        .num {background-color:#2b65ec;color:white;padding:5px;border-radius:10px}
        body.plate1 {background-image:url("front~slim.jpg")}
        body.plate2 {background-image:url("front.jpg")}
        """.write(
            to: source.appendingPathComponent("design.css"), atomically: true, encoding: .utf8)
        let cover = """
        <body><div class="poster"><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
          height="100%" width="100%" viewBox="0 0 120 160" preserveAspectRatio="xMidYMid meet">
          <image width="120" height="160" xlink:href="front.jpg"/></svg></div></body>
        """
        let art = """
        <body class=
        "plate1"><p class="placeholder">&#160;</p></body>
        """
        let chapter = """
        <body><div class="biaoti"><img src="front.jpg" alt=""/></div>
        <h3><span class="num">第一章</span><br/>雨中漫步</h3>
        <p id="prose">树叶落进水里，涟漪慢慢散开。<a class="duokan-footnote" href="#note"><img src="front.jpg" alt="注"/></a></p>
        <aside id="note">注释</aside></body>
        """
        for (index, body) in [cover, art, art.replacingOccurrences(of: "plate1", with: "plate2"), chapter].enumerated() {
            let html = """
            <html xmlns="http://www.w3.org/1999/xhtml" lang="zh-CN"><head><link rel="stylesheet" href="design.css"/><title>Artwork</title></head>\(body)</html>
            """
            try html.write(to: source.appendingPathComponent("chapter\(index + 1).xhtml"), atomically: true, encoding: .utf8)
        }
        let url = try await archiveFixture(in: root, extras: ["OEBPS/chapter4.xhtml", "OEBPS/chapter3.xhtml", "OEBPS/design.css", "OEBPS/front.jpg", "OEBPS/front~slim.jpg"])
        let center = ReaderCommandCenter()
        center.epubTypography = EPUBTypography(inheriting: ReaderPreferences()).selecting(.comfort)
        let controller = EPUBReaderViewController(
            fileURL: url, initialLocator: nil, preferences: ReaderPreferences(), center: center,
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
        let script = """
        (() => {
          const b = document.body, img = b.querySelector('image');
          return [b.dataset.lrArt || '-', b.offsetHeight, innerHeight, innerWidth,
                  document.documentElement.scrollWidth, img ? img.href.baseVal : getComputedStyle(b).backgroundSize,
                  document.querySelector('meta[name="lr-page"]')?.content || '-',
                  img ? getComputedStyle(b.firstElementChild).getPropertyValue('--lr-bleed').trim() : '-',
                  document.querySelector('meta[name="lr-body-font"]')?.content || '-',
                  b.querySelector('img[data-lr-frame]')?.naturalWidth || 0,
                  document.elementFromPoint(innerWidth * 0.9, innerHeight / 2)?.localName || '-'].join('|');
        })()
        """
        for (index, kind) in ["image", "background", "background"].enumerated() {
            let deadline = Date().addingTimeInterval(25)
            var last = ""
            var passed = false
            while Date() < deadline {
                try await Task.sleep(nanoseconds: 300_000_000)
                guard let navigator = controller.children.first as? EPUBNavigatorViewController,
                      case let .success(value) = await navigator.evaluateJavaScript(script),
                      let result = value as? String else { continue }
                last = result
                let fields = result.components(separatedBy: "|")
                guard fields.count == 11, fields[0] == kind, fields[1] == fields[2],
                      fields[2] == String(Int(window.bounds.height)), fields[3] == fields[4],
                      fields[5].hasSuffix(kind == "image" ? "front~slim.jpg" : (center.epubArtworkFill ? "cover" : "contain")) else { continue }
                guard center.epubShowsArtwork else {
                    last += " reader overlay still visible"
                    continue
                }
                XCTAssertFalse(["img", "svg", "image"].contains(fields[10]))
                if kind == "image" {
                    XCTAssertEqual(fields[6], "duokan-page-fullscreen")
                    XCTAssertEqual(fields[7], "lefttopright")
                    XCTAssertEqual(fields[8], "DK-SONGTI")
                    XCTAssertTrue(navigator.isShowingStandaloneArtwork)
                }
                if kind == "background" {
                    guard (Int(fields[9]) ?? 0) > 0 else { continue }
                }
                // Sample rendered pixels, since a correctly sized empty page can pass DOM checks.
                let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let cg = try XCTUnwrap(snapshot.cgImage)
                func sample(_ x: Int, _ y: Int) throws -> [UInt8] {
                    var pixel = [UInt8](repeating: 0, count: 4)
                    let patch = try XCTUnwrap(cg.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
                    pixel.withUnsafeMutableBytes { bytes in
                        let ctx = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                        ctx?.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    }
                    return pixel
                }
                let midX = cg.width / 2, midY = cg.height / 2
                var pixels = [try sample(midX, midY)]
                if center.epubArtworkFill {
                    pixels += try [sample(2, midY), sample(cg.width - 3, midY),
                                   sample(midX, 2), sample(midX, cg.height - 3)]
                }
                last += " pixels=\(pixels)"
                guard pixels.allSatisfy({ p in
                    index == 2 ? (p[2] > 180 && p[0] < 80) : (p[0] > 180 && p[2] < 80)
                }) else { continue }
                print("Artwork \(index) \(last)")
                let toggle = """
                (() => {
                  const frame = document.querySelector('svg[data-lr-frame],img[data-lr-frame]');
                  const mode = () => frame.getAttribute('preserveAspectRatio') || getComputedStyle(frame).objectFit;
                  const saved = window.__lrArtworkFill;
                  window.__lrSetArtworkFill(false);
                  const fit = mode();
                  window.__lrSetArtworkFill(true);
                  const fill = mode();
                  window.__lrSetArtworkFill(saved);
                  return [fit,fill,document.documentElement.scrollWidth === innerWidth].join('|');
                })()
                """
                let modes = await navigator.evaluateJavaScript(toggle)
                XCTAssertEqual(try modes.get() as? String, index == 0 ? "xMidYMid meet|xMidYMid slice|true" : "contain|cover|true")
                if index < 2 {
                    guard await navigator.goForward(options: .init()) else { continue }
                }
                passed = true
                break
            }
            if !passed { return XCTFail("Expected one \(kind) page, got \(last), bounds \(window.bounds)") }
        }
        let nav = try XCTUnwrap(controller.children.first as? EPUBNavigatorViewController)
        func waitForPage(_ page: String) async throws {
            let deadline = Date().addingTimeInterval(12)
            while Date() < deadline {
                if case let .epub(data) = center.currentLocator,
                   String(decoding: data, as: UTF8.self).contains(page),
                   nav.isReadyForPageTurn,
                   case let .success(path) = await nav.evaluateJavaScript("location.pathname"),
                   (path as? String)?.hasSuffix(page) == true { return }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            XCTFail("Page did not settle: \(page)")
        }
        try await waitForPage("chapter3.xhtml")
        var completions = 0
        center.onReachBookEnd = { completions += 1 }
        for _ in 0..<3 { center.stepPage(by: 1) }
        try await waitForPage("chapter4.xhtml")
        XCTAssertEqual(completions, 0)
        XCTAssertFalse(center.epubShowsArtwork)
        let details = await nav.evaluateJavaScript("""
        (() => {
          const css = q => getComputedStyle(document.querySelector(q));
          return [css('.num').color,css('.num').backgroundColor,css('h3').color,
            css('#prose').fontSize,css('#prose').lineBreak,css('#prose').overflowWrap,
            document.querySelector('.biaoti').hasAttribute('data-lr-special'),
            document.querySelector('.biaoti img').style.width].join('|');
        })()
        """)
        XCTAssertEqual(try details.get() as? String, "rgb(255, 255, 255)|rgb(43, 101, 236)|rgb(43, 101, 236)|20px|strict|anywhere|true|100%")
        let measured = await nav.evaluateJavaScript("""
        (() => {
          const art = document.querySelector('.biaoti img').getBoundingClientRect();
          const first = document.querySelector('#prose').getClientRects()[0];
          return [String(innerHeight), String(art.height <= innerHeight * 0.421),
                  String(first.x < innerWidth && first.y < innerHeight)];
        })()
        """)
        let content = try XCTUnwrap(try measured.get() as? [String])
        let safe = window.safeAreaInsets
        let expected = Int(window.bounds.height - safe.top - safe.bottom - 52)
        XCTAssertEqual(content, [String(expected), "true", "true"])
        center.jump(toProgression: 0)
        try await waitForPage("chapter1.xhtml")
        XCTAssertNotNil(center.epubReturnLocation)
        center.returnFromEPUBJump?()
        try await waitForPage("chapter4.xhtml")
        XCTAssertNil(center.epubReturnLocation)
    }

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
        for _ in 0..<20 where center.epubSectionPage == nil {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNotNil(center.epubSectionPage)
        XCTAssertNotEqual(first, "para0")
        XCTAssertEqual(center.epubIsFixedLayout, false)
        center.epubTypography = initial.selecting(.comfort)
        let after = try await visibleParagraphs(controller, font: "20px")
        let resized = try XCTUnwrap(controller.children.first as? EPUBNavigatorViewController)
        let pages = await resized.evaluateJavaScript("Math.round(document.documentElement.scrollWidth / innerWidth)")
        let total = try XCTUnwrap(try pages.get() as? Int)
        for _ in 0..<20 where center.epubSectionPage?.hasSuffix(" / \(total)") != true {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(center.epubSectionPage?.hasSuffix(" / \(total)") == true)
        XCTAssertTrue(after.contains(first), "调整前后的可见段落分别为 \(before) 与 \(after)")
        center.epubTypography = initial.selecting(.original)
        _ = try await visibleParagraphs(controller, font: "18px")
        let navigator = try XCTUnwrap(controller.children.first as? EPUBNavigatorViewController)
        let result = await navigator.evaluateJavaScript("""
        (() => {
          const style = getComputedStyle(document.querySelector('#para0'));
          return [style.textIndent, style.textAlign, style.lineBreak, String(document.querySelectorAll('p').length)];
        })()
        """)
        XCTAssertEqual(try result.get() as? [String], ["36px", "justify", "strict", "120"])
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
        return try await archiveFixture(in: root, extras: [])
    }

    private func archiveFixture(in root: URL, extras: [String]) async throws -> URL {
        let source = root.appendingPathComponent("epub-src", isDirectory: true)
        let url = root.appendingPathComponent("long.epub")
        let archive = try await Archive(url: url, accessMode: .create)
        for path in ["mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/nav.xhtml",
                     "OEBPS/chapter1.xhtml", "OEBPS/chapter2.xhtml"] + extras {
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

    @MainActor
    private func pngDataURI(width: Int, height: Int, color: UIColor = .systemOrange) -> String {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return "data:image/png;base64," + data.base64EncodedString()
    }

    @MainActor
    private func loadTestPage(
        _ html: String,
        width: CGFloat = 390,
        height: CGFloat = 800,
        noteProbe: NoteProbe? = nil,
        scripts: [String] = [EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: [])]
    ) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        if let noteProbe {
            config.userContentController.add(noteProbe, name: EPUBReaderScript.messageHandlerName)
        }
        for script in scripts {
            config.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height), configuration: config)
        let loaded = expectation(description: "local HTML loaded")
        let delegate = LocalHTMLDelegate(loaded)
        web.navigationDelegate = delegate
        web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(delegate) {}
        return web
    }

    @MainActor
    private func waitForJavaScript(
        _ web: WKWebView,
        timeout: TimeInterval = 5,
        _ script: String,
        matches: ([String]) -> Bool
    ) async throws -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        var last = [String]()
        while Date() < deadline {
            let value = try await web.evaluateJavaScript(script)
            last = value as? [String] ?? []
            if matches(last) { return last }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return last
    }

    @MainActor
    private func waitForAnimationFrames(_ web: WKWebView, after script: String) async throws {
        _ = try await web.evaluateJavaScript(script + """
        ;
        document.documentElement.dataset.lrTestFrame = '0';
        requestAnimationFrame(() => requestAnimationFrame(() => {
          document.documentElement.dataset.lrTestFrame = '1';
        }));
        """)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let value = try await web.evaluateJavaScript("document.documentElement.dataset.lrTestFrame || ''")
            if value as? String == "1" { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Timed out waiting for animation frames")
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

    func testFreshInstallUsesPublisherLayoutAndHonorsExplicitReset() throws {
        let suite = "test.epub.default.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        EPUBTypography.installDefaultIfNeeded(in: defaults)
        XCTAssertEqual(EPUBTypography.load(from: defaults)?.preset, .original)
        EPUBTypography.save(nil, to: defaults)
        EPUBTypography.installDefaultIfNeeded(in: defaults)
        XCTAssertNil(EPUBTypography.load(from: defaults))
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

    // MARK: - 通用 EPUB 兼容性回归

    func testOriginalPresetFontSizePureLayoutAndLegacyDecoding() throws {
        let base = EPUBTypography(inheriting: ReaderPreferences())
        let original = base.selecting(.original)
        XCTAssertEqual(original.preset, .original)
        XCTAssertEqual(base.selecting(.compact).selecting(.original).fontSize, 19)

        let larger = original.editingPreservingPreset { $0.fontSize = 23 }
        XCTAssertEqual(larger.preset, .original)
        XCTAssertEqual(larger.fontSize, 23)
        let clamped = original.editingPreservingPreset { $0.fontSize = 99 }
        XCTAssertEqual(clamped.preset, .original)
        XCTAssertEqual(clamped.fontSize, 32)

        let reader = ReaderPreferences()
        let defaultPrefs = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: original
        )
        XCTAssertNil(defaultPrefs.fontSize)
        XCTAssertTrue(defaultPrefs.publisherStyles == true)

        let largePrefs = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: larger
        )
        XCTAssertEqual(try XCTUnwrap(largePrefs.fontSize), 23.0 / 19.0, accuracy: 0.0001)
        XCTAssertTrue(largePrefs.publisherStyles == true)

        let smaller = original.editingPreservingPreset { $0.fontSize = 15 }
        XCTAssertEqual(smaller.preset, .original)
        let smallPrefs = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: smaller
        )
        XCTAssertEqual(try XCTUnwrap(smallPrefs.fontSize), 15.0 / 19.0, accuracy: 0.0001)
        XCTAssertTrue(smallPrefs.publisherStyles == true)

        let pure = larger.editingPreservingPreset { $0.pureLayout = true }
        XCTAssertEqual(pure.preset, .original)
        XCTAssertNil(EPUBProseStyle.script(typography: pure, fixed: false, customFont: nil))
        XCTAssertNotNil(EPUBProseStyle.pureLayoutScript(typography: pure, fixed: false, customFont: nil))
        XCTAssertNil(EPUBProseStyle.pureLayoutScript(typography: pure, fixed: true, customFont: nil))
        XCTAssertNil(EPUBProseStyle.pureLayoutScript(typography: original, fixed: false, customFont: nil))
        let purePrefs = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: pure
        )
        XCTAssertNil(purePrefs.fontSize)

        let legacy = #"{"preset":"classic","fontSize":19,"lineHeight":1.45,"margins":1,"paragraphSpacing":0.6,"firstLineIndent":true,"justified":true,"fontFamily":"serif"}"#
        let decoded = try JSONDecoder().decode(EPUBTypography.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.preset, .classic)
        XCTAssertFalse(decoded.pureLayout)
    }

    @MainActor
    func testDivProseCompatibilityMarksLeafDivs() async throws {
        let typography = EPUBTypography(inheriting: ReaderPreferences()).selecting(.comfort)
        let prose = try XCTUnwrap(EPUBProseStyle.script(
            typography: typography, fixed: false, customFont: nil
        ))
        let image = pngDataURI(width: 20, height: 20)
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>div { font: 13px/18px serif; text-indent: 4px; }</style>
        </head><body>
        <h2 id="heading">标题</h2>
        <div id="leaf">第一段正文。</div>
        <div id="wrapper"><p>段落</p></div>
        <div class="title">标题样式</div>
        <div class="poem">诗句</div>
        <div class="duokan-image-single">图片说明</div>
        <div id="media"><img src="\(image)" alt="图"/></div>
        </body></html>
        """, scripts: [
            EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: []), prose
        ])
        let script = """
        (() => {
          const leaf = document.querySelector('#leaf');
          const cs = getComputedStyle(leaf);
          return [leaf.hasAttribute('data-lr-prose-div') ? '1' : '0',
            cs.fontSize, cs.lineHeight, cs.textIndent,
            ...['#wrapper', '.title', '.poem', '.duokan-image-single', '#media'].map(s =>
              document.querySelector(s).hasAttribute('data-lr-prose-div') ? '1' : '0')];
        })()
        """
        let expected = ["1", "20px", "32px", "40px", "0", "0", "0", "0", "0"]
        let result = try await waitForJavaScript(web, script) { $0 == expected }
        XCTAssertEqual(result, expected)
    }

    @MainActor
    func testStandaloneArtworkSVGMetadataAndSlimVariant() async throws {
        let imageURI = pngDataURI(width: 300, height: 800)
        let base64 = try XCTUnwrap(imageURI.components(separatedBy: ",").last)
        let imageData = try XCTUnwrap(Data(base64Encoded: base64))
        let html = """
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        </head><body><div class="poster">
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
          height="100%" width="100%" viewBox="0 0 120 160" preserveAspectRatio="xMidYMid meet">
          <title>封面</title><desc>说明</desc>
          <defs><linearGradient id="g"></linearGradient></defs>
          <image width="120" height="160" xlink:href="front.jpg"/>
        </svg></div></body></html>
        """
        let config = WKWebViewConfiguration()
        let handler = SyntheticBookSchemeHandler(html: html, image: imageData)
        config.setURLSchemeHandler(handler, forURLScheme: "lrbook")
        config.userContentController.addUserScript(WKUserScript(
            source: EPUBReaderScript.artwork(variants: ["front~slim.jpg"]),
            injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        let loaded = expectation(description: "synthetic book loaded")
        let delegate = LocalHTMLDelegate(loaded)
        web.navigationDelegate = delegate
        web.load(URLRequest(url: try XCTUnwrap(URL(string: "lrbook://book/chapter.xhtml"))))
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(delegate) {}
        withExtendedLifetime(handler) {}
        let script = """
        (() => {
          const body = document.body;
          const svg = body.querySelector('svg');
          const image = svg && Array.from(svg.children).find(el => el.localName === 'image');
          return [body.getAttribute('data-lr-art') || '-',
            svg ? getComputedStyle(svg).display : '-',
            image ? (image.href && image.href.baseVal) || '' : '-'];
        })()
        """
        let result = try await waitForJavaScript(web, timeout: 10, script) {
            $0.count == 3 && $0[0] == "image" && $0[1] == "block"
                && $0[2].hasSuffix("/front~slim.jpg")
        }
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[0], "image")
        XCTAssertEqual(result[1], "block")
        XCTAssertTrue(result[2].hasSuffix("/front~slim.jpg"))
    }

    @MainActor
    func testStandaloneArtworkRejectsSVGWithPath() async throws {
        let web = try await loadTestPage("""
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        </head><body>
        <svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 10 10">
        <title>标题</title><path d="M0 0 L10 10"/></svg>
        </body></html>
        """)
        let flagged = try await web.evaluateJavaScript("document.body.hasAttribute('data-lr-art')")
        XCTAssertEqual(flagged as? Bool, false)
    }

    @MainActor
    func testBodyChildBackgroundHostArtworkAndGuards() async throws {
        let large = pngDataURI(width: 400, height: 600)
        let page = """
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; }
        .plate { width: 100vw; height: 100vh; background-image: url("\(large)");
          background-size: contain; background-repeat: no-repeat; background-position: center; }
        </style></head><body><div class="plate"></div></body></html>
        """
        let web = try await loadTestPage(page)
        let script = """
        (() => {
          const plate = document.querySelector('.plate');
          const frame = document.querySelector('body > img[data-lr-frame]');
          return [document.body.getAttribute('data-lr-art') || '-',
            plate ? getComputedStyle(plate).backgroundImage : 'missing',
            frame ? String(frame.naturalWidth) : '0'];
        })()
        """
        let expected = ["background", "none", "400"]
        let result = try await waitForJavaScript(web, timeout: 8, script) { $0 == expected }
        XCTAssertEqual(result, expected)

        let small = pngDataURI(width: 100, height: 100)
        let smallWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body { margin: 0; } .plate { width: 100px; height: 100px;
          background-image: url("\(small)"); background-size: contain; }</style>
        </head><body><div class="plate"></div></body></html>
        """)
        try await Task.sleep(nanoseconds: 500_000_000)
        let smallFlagged = try await smallWeb.evaluateJavaScript(
            "document.body.hasAttribute('data-lr-art')")
        XCTAssertEqual(smallFlagged as? Bool, false)

        let borderedWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body { margin: 0; } .plate { width: 100vw; height: 100vh;
          border: 1px solid #333; background-image: url("\(large)");
          background-size: contain; background-repeat: no-repeat; }</style>
        </head><body><div class="plate"></div></body></html>
        """)
        let borderedFlagged = try await borderedWeb.evaluateJavaScript(
            "document.body.hasAttribute('data-lr-art')")
        XCTAssertEqual(borderedFlagged as? Bool, false)
    }

    @MainActor
    func testMixedPageKeepsTextIllustrationAndFootnoteInOriginalAndPureLayouts() async throws {
        let plate = pngDataURI(width: 360, height: 480)
        let marker = pngDataURI(width: 16, height: 16, color: .systemBlue)
        let html = """
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body { margin: 0 } #paragraph { font-size: 17px }</style>
        </head><body>
        <p id="paragraph">正文仍然可以阅读。<a role="doc-noteref" href="#fn1"><img src="\(marker)" alt="注"></a></p>
        <figure><img id="plate" src="\(plate)" alt="插图"><figcaption>图注保留</figcaption></figure>
        <aside role="doc-footnote" id="fn1">随文脚注</aside>
        </body></html>
        """
        for pure in [false, true] {
            let original = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
                .editingPreservingPreset {
                    $0.pureLayout = pure
                    if pure { $0.fontSize = 22 }
                }
            var scripts = [EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: [])]
            if pure {
                scripts.append(try XCTUnwrap(EPUBProseStyle.pureLayoutScript(
                    typography: original, fixed: false, customFont: nil
                )))
            }
            scripts.append(EPUBReaderScript.makeUserScript(initialConversion: .none))
            let probe = NoteProbe()
            let web = try await loadTestPage(html, noteProbe: probe, scripts: scripts)
            let expected = ["false", "正文仍然可以阅读。", pure ? "22px" : "17px", "图注保留", "true", "true"]
            let result = try await waitForJavaScript(web, """
            (() => {
              const p = document.querySelector('#paragraph');
              const visible = img => img.naturalWidth > 0 && img.getBoundingClientRect().height > 0 &&
                getComputedStyle(img).visibility === 'visible';
              return [String(document.body.hasAttribute('data-lr-art')), p.innerText.trim(),
                getComputedStyle(p).fontSize, document.querySelector('figcaption').innerText.trim(),
                String(visible(document.querySelector('#plate'))), String(visible(p.querySelector('a img')))];
            })()
            """) { $0 == expected }
            XCTAssertEqual(result, expected, "pureLayout = \(pure)")
            _ = try await web.evaluateJavaScript("document.querySelector('#paragraph a img').click(); true")
            await fulfillment(of: [probe.opened], timeout: 5)
            withExtendedLifetime(web) {}
            XCTAssertEqual(probe.note?["text"] as? String, "随文脚注", "pureLayout = \(pure)")
        }
    }

    @MainActor
    private func backgroundPageScripts(pure: Bool) throws -> [String] {
        var scripts = [EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: [])]
        if pure {
            let typography = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
                .editingPreservingPreset { $0.pureLayout = true }
            scripts.append(try XCTUnwrap(EPUBProseStyle.pureLayoutScript(
                typography: typography, fixed: false, customFont: nil
            )))
        }
        scripts.append(EPUBReaderScript.makeUserScript(initialConversion: .none))
        return scripts
    }

    @MainActor
    func testNestedBackgroundWithHiddenImageAndLatePureLayoutStyle() async throws {
        let image = pngDataURI(width: 400, height: 600)
        let icon = pngDataURI(width: 16, height: 16)
        let css = "#plate { min-height: 100vh; background: url('\(image)') center / contain no-repeat; }"
        for (pure, delayed) in [(false, false), (true, false), (true, true)] {
            var scripts = try backgroundPageScripts(pure: pure)
            // Simulate publisher CSS becoming available after all document-end scripts, before load.
            if delayed {
                scripts.append("""
                (() => {
                  const style = document.createElement('style');
                  style.textContent = "\(css)";
                  document.head.appendChild(style);
                })()
                """)
            }
            let web = try await loadTestPage("""
            <!doctype html><html lang="zh"><head>
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <style>body { margin: 0 } \(delayed ? "" : css)</style></head>
            <body><main><section><div id="plate"></div></section>
              <div style="display:none"><img src="\(icon)" alt="占位"></div>
            </main></body></html>
            """, scripts: scripts)
            let expected = ["background", "1", "400", "true"]
            let state = try await waitForJavaScript(web, """
            (() => {
              const frames = document.querySelectorAll('body > img[data-lr-frame]');
              const frame = frames[0];
              return [document.body.dataset.lrArt || '-', String(frames.length),
                String(frame?.naturalWidth || 0), String(!!frame && frame.getBoundingClientRect().height > 0)];
            })()
            """) { $0 == expected }
            XCTAssertEqual(state, expected, "pure = \(pure), delayed = \(delayed)")
        }
    }

    @MainActor
    func testBackgroundWithLinkCaptionOrMultipleLayersKeepsPublisherContent() async throws {
        let image = pngDataURI(width: 400, height: 600)
        let layer = pngDataURI(width: 320, height: 480, color: .systemBlue)
        let cases = [
            ("link", ##"<a href="#next" aria-label="下一章" style="display:block;width:32px;height:32px"></a>"##, ""),
            ("caption", "<figcaption>本页图注</figcaption>", ""),
            ("layers", "", ", url('\(layer)')")
        ]
        for (name, content, extraLayer) in cases {
            let web = try await loadTestPage("""
            <!doctype html><html lang="zh"><head>
            <meta name="viewport" content="width=device-width,initial-scale=1">
            <style>#plate { min-height: 480px; background-image: url('\(image)')\(extraLayer);
              background-repeat: no-repeat; background-size: contain; }</style></head>
            <body><figure id="plate">\(content)</figure></body></html>
            """, scripts: try backgroundPageScripts(pure: false))
            // An unattached WKWebView can suspend animation frames. Decode the
            // same image and yield an event turn before checking for takeover.
            let decoded = try await web.callAsyncJavaScript("""
                const probe = new Image();
                probe.src = src;
                await probe.decode();
                await new Promise(resolve => setTimeout(resolve, 0));
                return probe.naturalWidth;
                """, arguments: ["src": image], in: nil, contentWorld: .page)
            XCTAssertEqual(decoded as? Int, 400)
            let result = try await web.evaluateJavaScript("""
            (() => {
              const plate = document.querySelector('#plate');
              const child = plate.firstElementChild;
              return !document.body.hasAttribute('data-lr-art') && !document.querySelector('[data-lr-frame]') &&
                getComputedStyle(plate).backgroundImage !== 'none' &&
                (child || plate).getBoundingClientRect().height > 0;
            })()
            """)
            XCTAssertEqual(result as? Bool, true, name)
        }
    }

    @MainActor
    func testPureLayoutPreservesMixedPageContentBackgroundButRemovesDecorations() async throws {
        let image = pngDataURI(width: 360, height: 160)
        let tile = pngDataURI(width: 8, height: 8, color: .systemBlue)
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
          body { margin: 0 }
          div { min-height: 160px; background: url('\(image)') center / contain no-repeat; }
          #content { position:absolute; top:0; z-index:5 }
          #broken { font-size:9px }
          #texture { background: url('\(tile)') repeat; }
        </style></head><body>
          <p id="broken">正文中的插图<br>应当保留。</p>
          <div id="content" role="img" aria-label="正文插图"></div>
          <div id="texture"></div><div id="ornament" aria-hidden="true"></div>
        </body></html>
        """, scripts: try backgroundPageScripts(pure: true))
        let expected = ["false", "true", "true", "none", "none", "static", "19px"]
        let state = try await waitForJavaScript(web, """
        (() => {
          const bg = id => getComputedStyle(document.getElementById(id)).backgroundImage;
          return [String(document.body.hasAttribute('data-lr-art')), String(bg('content') !== 'none'),
            String(document.getElementById('content').getBoundingClientRect().height >= 160),
            bg('texture'), bg('ornament'), getComputedStyle(document.querySelector('#content')).position,
            getComputedStyle(document.querySelector('#broken')).fontSize];
        })()
        """) { $0 == expected }
        XCTAssertEqual(state, expected)
    }


    @MainActor
    func testDisplayTextCuesPreserveAnonymousTitlesWithoutExcludingShortProse() async throws {
        let html = """
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body { font-size: 16px } .x7 { font-size: 26px; text-align: center; }
        [role="heading"] { font-size: 23px } .x8 { font-size: 13px }</style></head>
        <body><div class="x7">章首</div><p role="heading">小标题</p><p class="x8">短句。</p></body></html>
        """
        for pure in [false, true] {
            let typography = EPUBTypography(inheriting: ReaderPreferences()).selecting(.comfort)
                .editingPreservingPreset { $0.pureLayout = pure }
            var scripts = [EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: [])]
            let layout = try XCTUnwrap(EPUBProseStyle.layoutScript(
                typography: typography, fixed: false, customFont: nil))
            XCTAssertTrue(layout.contains(pure ? "applyPureLayout" : "applyProse"))
            XCTAssertNil(EPUBProseStyle.layoutScript(typography: typography, fixed: true, customFont: nil))
            scripts.append(layout)
            let web = try await loadTestPage(html, scripts: scripts)
            let sizes = try await web.evaluateJavaScript("""
            Array.from(document.body.children, el => getComputedStyle(el).fontSize).slice(0, 3)
            """)
            XCTAssertEqual(sizes as? [String], ["26px", "23px", "20px"])
        }
    }

    @MainActor
    func testPureLayoutStripsPublisherDecorationAndKeepsArtwork() async throws {
        let image = pngDataURI(width: 400, height: 200)
        let decoration = pngDataURI(width: 60, height: 60, color: .systemBlue)
        let original = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
            .editingPreservingPreset {
                $0.fontSize = 22
                $0.pureLayout = true
            }
        let pure = try XCTUnwrap(EPUBProseStyle.pureLayoutScript(
            typography: original, fixed: false, customFont: nil
        ))
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; color: rgb(17, 17, 17); }
        .bad { position: absolute; left: 40px; margin-left: -30px; color: rgb(255, 0, 0);
          background-color: rgb(1, 2, 3); background-image: url("\(decoration)"); min-height: 500px; }
        #pic { width: 400px; height: 100px; }
        </style></head>
        <body>
        <p id="text" class="bad">正文内容</p>
        <p><img id="pic" src="\(image)" alt="插图"/></p>
        </body></html>
        """, scripts: [
            EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: []), pure
        ])
        let script = """
        (() => {
          const text = document.querySelector('#text');
          const cs = getComputedStyle(text);
          const img = document.querySelector('#pic');
          const ic = getComputedStyle(img);
          const rect = img.getBoundingClientRect();
          const ratioOk = img.naturalWidth > 0 && img.naturalHeight > 0 && rect.height > 0 &&
            Math.abs((rect.width / rect.height) / (img.naturalWidth / img.naturalHeight) - 1) <= 0.1;
          const pureCss = window.__lrPureLayoutStyle ? window.__lrPureLayoutStyle.textContent : '';
          const imageRuleOk = pureCss.includes('max-width: 100% !important;') &&
            pureCss.includes('height: auto !important;');
          return [cs.position, cs.marginLeft, cs.backgroundImage, cs.backgroundColor,
            cs.color, cs.fontSize, cs.textIndent,
            String(imageRuleOk), ic.objectFit, String(ratioOk), text.textContent];
        })()
        """
        let expected = [
            "static", "0px", "none", "rgba(0, 0, 0, 0)", "rgb(17, 17, 17)",
            "22px", "44px", "true", "contain", "true", "正文内容"
        ]
        let result = try await waitForJavaScript(web, script) { $0 == expected }
        XCTAssertEqual(result, expected)

        let artworkPage = """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        </head><body>
        <svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%" viewBox="0 0 120 160">
        <image width="120" height="160" href="cover.png"/></svg>
        </body></html>
        """
        let artWeb = try await loadTestPage(artworkPage, scripts: [
            EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: []), pure
        ])
        let artResult = try await waitForJavaScript(artWeb, """
        (() => {
          const svg = document.querySelector('svg');
          const cs = getComputedStyle(svg);
          return [document.body.getAttribute('data-lr-art') || '-', cs.maxWidth,
            String(Math.round(svg.getBoundingClientRect().height) === innerHeight)];
        })()
        """) { $0 == ["image", "none", "true"] }
        XCTAssertEqual(artResult, ["image", "none", "true"])
    }

    @MainActor
    func testImageAspectPreservationAndWideTableProtection() async throws {
        let image = pngDataURI(width: 400, height: 200)
        let longCell = Array(repeating: "超长表格内容", count: 24).joined()
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; padding: 0 16px; }
        #distorted { width: 300px; height: 600px; }
        td { white-space: nowrap; }
        </style></head>
        <body>
        <p>正文内容</p>
        <img id="distorted" src="\(image)" alt="变形插图"/>
        <table id="wide"><tbody><tr><td>\(longCell)</td></tr></tbody></table>
        </body></html>
        """)
        let script = """
        (() => {
          const img = document.querySelector('#distorted');
          const r = img.getBoundingClientRect();
          const table = document.querySelector('#wide');
          const ratioOk = img.naturalWidth > 0 && img.naturalHeight > 0 && r.height > 0 &&
            Math.abs((r.width / r.height) / (img.naturalWidth / img.naturalHeight) - 1) <= 0.1;
          return [img.hasAttribute('data-lr-aspect-fix') ? '1' : '0',
            String(ratioOk), String(r.height),
            table.hasAttribute('data-lr-wide-table') ? '1' : '0',
            getComputedStyle(table).overflowX];
        })()
        """
        let result = try await waitForJavaScript(web, script) {
            $0.count == 5 && $0[0] == "1" && $0[1] == "true" && $0[3] == "1" && $0[4] == "auto"
        }
        XCTAssertEqual(result.count, 5)
        XCTAssertEqual(result[0], "1")
        XCTAssertEqual(result[1], "true")
        XCTAssertEqual(Double(result[2]) ?? 0, 150, accuracy: 5)
        XCTAssertEqual(result[3], "1")
        XCTAssertEqual(result[4], "auto")
    }

    func testPublisherCSSNormalizeConvertsGBKAndPreservesBytes() throws {
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let source = """
        @charset "gbk";
        .poem { duokan-bleed: lefttopright; duokan-text-indent: 0em; }
        /* 中文注释 */
        """
        let gbkData = try XCTUnwrap(source.data(using: gbEncoding))
        XCTAssertNil(String(data: gbkData, encoding: .utf8))
        let normalized = EPUBPublisherCSS.normalize(gbkData)
        let text = try XCTUnwrap(String(data: normalized, encoding: .utf8))
        XCTAssertTrue(text.hasPrefix("@charset \"utf-8\";"))
        XCTAssertTrue(text.contains("--lr-bleed: lefttopright"))
        XCTAssertTrue(text.contains("--lr-text-indent: 0em"))
        XCTAssertFalse(text.contains("duokan-"))
        XCTAssertTrue(text.contains("中文注释"))

        let passthrough = """
        @charset "gbk";
        .plain { color: red; }
        /* 中文内容 */
        """
        let passthroughData = try XCTUnwrap(passthrough.data(using: gbEncoding))
        XCTAssertEqual(EPUBPublisherCSS.normalize(passthroughData), passthroughData)

        let leading = Data("duokan-bleed:left;body{duokan-text-indent:2em}".utf8)
        let leadingText = try XCTUnwrap(String(
            data: EPUBPublisherCSS.normalize(leading), encoding: .utf8
        ))
        XCTAssertEqual(leadingText, "--lr-bleed:left;body{--lr-text-indent:2em}")
    }

    // MARK: - 1.0.2 (build 49) 加固与体验升级回归

    func testOverridePublisherFontBackwardCompatibleAndResetOnOriginal() throws {
        let legacy = #"{"preset":"classic","fontSize":19,"lineHeight":1.45,"margins":1,"paragraphSpacing":0.6,"firstLineIndent":true,"justified":true,"fontFamily":"serif"}"#
        let decoded = try JSONDecoder().decode(EPUBTypography.self, from: Data(legacy.utf8))
        XCTAssertFalse(decoded.overridePublisherFont)

        let base = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
        let toggled = base.editingPreservingPreset {
            $0.overridePublisherFont = true
            $0.fontSize = 24
        }
        XCTAssertEqual(toggled.preset, .original)
        XCTAssertTrue(toggled.overridePublisherFont)
        XCTAssertEqual(toggled.fontSize, 24)

        let reset = toggled.selecting(.original)
        XCTAssertEqual(reset.preset, .original)
        XCTAssertFalse(reset.overridePublisherFont)
        XCTAssertEqual(reset.fontSize, 19)

        let roundTripped = try JSONDecoder().decode(
            EPUBTypography.self, from: try JSONEncoder().encode(toggled)
        )
        XCTAssertTrue(roundTripped.overridePublisherFont)
        XCTAssertEqual(roundTripped, toggled)
    }

    func testOriginalFontSizeResetRestoresDefaultWhileKeepingOverrideFontAndPureLayout() throws {
        let reader = ReaderPreferences()
        let original = EPUBTypography(inheriting: reader).selecting(.original)
        let adjusted = original.editingPreservingPreset {
            $0.fontSize = 24
            $0.overridePublisherFont = true
        }
        XCTAssertEqual(adjusted.preset, .original)
        XCTAssertTrue(adjusted.overridePublisherFont)
        XCTAssertEqual(adjusted.fontSize, 24)
        let adjustedPrefs = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: adjusted
        )
        XCTAssertEqual(try XCTUnwrap(adjustedPrefs.fontSize), 24.0 / 19.0, accuracy: 0.0001)
        XCTAssertTrue(adjustedPrefs.publisherStyles == true)

        // 模拟原书字号行的「恢复默认」按钮：仅将字号恢复为 19，不切换预设、不改其他开关。
        let restored = adjusted.editingPreservingPreset { $0.fontSize = 19 }
        XCTAssertEqual(restored.preset, .original)
        XCTAssertTrue(restored.overridePublisherFont)
        XCTAssertEqual(restored.fontSize, 19)
        XCTAssertFalse(restored.pureLayout)
        let restoredPrefs = EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: restored
        )
        XCTAssertNil(restoredPrefs.fontSize)
        XCTAssertTrue(restoredPrefs.publisherStyles == true)

        // 纯净排版开启时本就不注入 Readium 字号，恢复默认也不应改动该开关。
        let pure = adjusted.editingPreservingPreset { $0.pureLayout = true }
        XCTAssertNil(EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: pure
        ).fontSize)
        let pureRestored = pure.editingPreservingPreset { $0.fontSize = 19 }
        XCTAssertEqual(pureRestored.preset, .original)
        XCTAssertTrue(pureRestored.overridePublisherFont)
        XCTAssertTrue(pureRestored.pureLayout)
        XCTAssertEqual(pureRestored.fontSize, 19)
        XCTAssertNil(EPUBReaderViewController.makePreferences(
            from: reader, isFixedLayout: false, typography: pureRestored
        ).fontSize)
    }

    func testFontOverrideScriptOnlySetsFontFamilyAndRespectsPureLayout() throws {
        let base = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
        let override = base.editingPreservingPreset { $0.overridePublisherFont = true }
        let script = try XCTUnwrap(EPUBProseStyle.fontOverrideScript(
            typography: override, fixed: false, customFont: "LocalReaderFont-Demo"
        ))
        XCTAssertTrue(script.contains("font-family"))
        XCTAssertFalse(script.contains("font-size"))
        XCTAssertFalse(script.contains("line-height"))
        XCTAssertNil(EPUBProseStyle.fontOverrideScript(
            typography: base, fixed: false, customFont: nil
        ))

        let pure = override.editingPreservingPreset { $0.pureLayout = true }
        XCTAssertNil(EPUBProseStyle.fontOverrideScript(
            typography: pure, fixed: false, customFont: nil
        ))
        let pureScript = try XCTUnwrap(EPUBProseStyle.pureLayoutScript(
            typography: pure, fixed: false, customFont: "LocalReaderFont-Demo"
        ))
        XCTAssertTrue(pureScript.contains("font-family"))
    }

    func testPublisherLayoutIncludesDarkInkProtectionAndGalleryPayload() {
        let layout = EPUBReaderScript.publisherLayout
        XCTAssertTrue(layout.contains("data-lr-dark-ink"))
        XCTAssertTrue(layout.contains("invert(0.88)"))
        XCTAssertTrue(layout.contains("markDarkInkImages"))

        let script = EPUBReaderScript.makeUserScript(initialConversion: .none)
        XCTAssertTrue(script.contains("__lrGalleryItems"))
        XCTAssertTrue(script.contains("items.push"))
        XCTAssertTrue(script.contains("payload.items"))
        XCTAssertTrue(script.contains("payload.index"))
    }

    func testPublisherLayoutOverridesSepiaBodyImageBlendAndPreservesDarkInk() {
        let layout = EPUBReaderScript.publisherLayout
        let rule = #":root[style*="readium-sepia-on"] body:not([data-lr-art]) img:not(a.duokan-footnote img, a[role~="doc-noteref"] img, a[*|type~="noteref"] img) { mix-blend-mode: normal !important; }"#
        XCTAssertTrue(layout.contains(rule), "正文页普通插图需要覆盖 Readium 的 sepia multiply 混合")
        XCTAssertTrue(layout.contains("background-blend-mode:multiply !important;"), "文字页背景的混合规则应保留")

        let darkInkRule = #":root[style*="readium-night-on"] body:not([data-lr-art]) img[data-lr-dark-ink]"#
        XCTAssertTrue(layout.contains(darkInkRule))
        XCTAssertTrue(layout.contains("filter: invert(0.88) hue-rotate(180deg);"))
        XCTAssertTrue(layout.contains(#"body:not([data-lr-art]) img[data-lr-aspect-fix] { height:auto !important; }"#))
    }

    func testEmbeddedImagePathResolutionHandlesDuplicateBasenames() {
        let duplicates = ["ch1/images/1.png", "ch2/images/1.png", "OEBPS/images/cover.png"]
        XCTAssertEqual(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "OEBPS/images/cover.png", documentHref: nil, resourceHrefs: duplicates),
            "OEBPS/images/cover.png"
        )
        XCTAssertEqual(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "images/1.png", documentHref: "ch1/chapter.xhtml", resourceHrefs: duplicates),
            "ch1/images/1.png"
        )
        XCTAssertEqual(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "images/1.png", documentHref: "lrbook://book/ch2/chapter.xhtml", resourceHrefs: duplicates),
            "ch2/images/1.png"
        )
        XCTAssertEqual(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "local/book/OEBPS/images/cover.png",
                documentHref: "OEBPS/chapter.xhtml",
                resourceHrefs: ["OEBPS/images/cover.png"]),
            "OEBPS/images/cover.png"
        )
        XCTAssertEqual(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "local/OEBPS/images/cover.png",
                documentHref: nil,
                resourceHrefs: ["OEBPS/images/cover.png"]),
            "OEBPS/images/cover.png"
        )
        XCTAssertEqual(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "ch1/../images/1.png",
                documentHref: "ch1/chapter.xhtml",
                resourceHrefs: ["images/1.png"]),
            "images/1.png"
        )

        XCTAssertNil(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "images/1.png",
                documentHref: nil,
                resourceHrefs: ["ch1/images/1.png", "ch2/images/1.png"])
        )
        XCTAssertNil(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "../secret.png",
                documentHref: "ch1/chapter.xhtml",
                resourceHrefs: ["secret.png"])
        )
        XCTAssertNil(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "ch1/../../secret.png",
                documentHref: "ch1/chapter.xhtml",
                resourceHrefs: ["secret.png"])
        )
        XCTAssertNil(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "/../secret.png",
                documentHref: nil,
                resourceHrefs: ["secret.png"])
        )
        XCTAssertNil(
            EPUBReaderViewController.resolveEmbeddedImageHref(
                src: "../evil.png",
                documentHref: nil,
                resourceHrefs: ["../evil.png"])
        )
    }

    @MainActor
    func testSplitPipelineMediaFixerAndTailTrimInWKWebView() async throws {
        let image = pngDataURI(width: 400, height: 200)
        let longCell = Array(repeating: "超长表格内容", count: 24).joined()
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; padding: 0 20px; }
        .banner { duokan-bleed: lefttopright; margin-top: -2em; }
        #distorted { width: 300px; height: 600px; }
        td { white-space: nowrap; }
        </style></head>
        <body>
        <div class="banner">卷首</div>
        <p>正文内容，保持文字页识别。</p>
        <img id="distorted" src="\(image)" alt="变形插图">
        <p>更多正文内容。</p>
        <table id="wide"><tbody><tr><td>\(longCell)</td></tr></tbody></table>
        </body></html>
        """)
        let script = """
        (() => {
          const banner = document.querySelector('.banner');
          const rect = banner.getBoundingClientRect();
          const img = document.querySelector('#distorted');
          const table = document.querySelector('#wide');
          return [
            String(banner.hasAttribute('data-lr-special')),
            String(rect.left),
            String(Math.round(rect.width)),
            String(img.hasAttribute('data-lr-aspect-fix')),
            String(table.hasAttribute('data-lr-wide-table'))
          ];
        })()
        """
        let expected = ["true", "0", "390", "true", "true"]
        let result = try await waitForJavaScript(web, script) { $0 == expected }
        XCTAssertEqual(result, expected)
    }

    @MainActor
    func testImageZoomViewControllerGalleryInitializationAndClamping() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let single = ImageZoomViewController(image: image, caption: "合成图注")
        XCTAssertEqual(single.itemCount, 1)
        XCTAssertEqual(single.currentIndex, 0)

        let items = [
            EPUBImageGalleryItem(image: image, src: "a.png", caption: "第一张"),
            EPUBImageGalleryItem(image: nil, src: "b.png", caption: "第二张"),
            EPUBImageGalleryItem(image: nil, src: "c.png", caption: "第三张"),
        ]
        let gallery = ImageZoomViewController(items: items, initialIndex: 2)
        XCTAssertEqual(gallery.itemCount, 3)
        XCTAssertEqual(gallery.currentIndex, 2)

        let upper = ImageZoomViewController(items: items, initialIndex: 99)
        XCTAssertEqual(upper.itemCount, 3)
        XCTAssertEqual(upper.currentIndex, 2)

        let lower = ImageZoomViewController(items: items, initialIndex: -5)
        XCTAssertEqual(lower.itemCount, 3)
        XCTAssertEqual(lower.currentIndex, 0)

        let empty = ImageZoomViewController(items: [])
        XCTAssertEqual(empty.itemCount, 1)
        XCTAssertEqual(empty.currentIndex, 0)
        empty.loadViewIfNeeded()
        XCTAssertEqual(empty.itemCount, 1)
        XCTAssertEqual(empty.currentIndex, 0)
    }

    @MainActor
    func testStyleEngineHotSwapAndRevertInWKWebView() async throws {
        let image = pngDataURI(width: 200, height: 120)
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; font: 15px/1.4 serif; }
        p { margin: 0 }
        #content { width: 200px; height: 120px; background: url("\(image)") center / contain no-repeat; }
        figcaption { font-size: 12px; }
        .poem p { text-align: center; }
        </style></head><body>
        <p id="main">正文段落</p>
        <div id="leaf">独立正文</div>
        <div class="title">章标题</div>
        <div class="poem"><p id="poem">诗句一</p></div>
        <figure id="figure"><img id="pic" src="\(image)" alt="图"><figcaption id="caption">图注</figcaption></figure>
        <div id="content" role="img" aria-label="插图"></div>
        </body></html>
        """, scripts: [
            EPUBReaderScript.publisherLayout,
            EPUBReaderScript.artwork(variants: []),
            EPUBReaderScript.styleEngine
        ])
        let stateScript = """
        (() => {
          const styles = document.querySelectorAll('#lr-typography-style');
          const el = styles[0] || null;
          const p = getComputedStyle(document.querySelector('#main'));
          const caption = document.querySelector('#caption');
          const captionStyle = getComputedStyle(caption);
          const leaf = document.querySelector('#leaf');
          const content = document.querySelector('#content');
          const figure = document.querySelector('#figure');
          const img = document.querySelector('#pic');
          return [
            String(styles.length),
            el ? el.id : '-',
            String(!!el && el.parentNode === document.head),
            String(!!el && window.__lrProseStyle === el),
            String(!!el && window.__lrFontOverrideStyle === el),
            String(!!el && window.__lrPureLayoutStyle === el),
            (window.__lrProseStyle ? '1' : '0') + (window.__lrFontOverrideStyle ? '1' : '0') + (window.__lrPureLayoutStyle ? '1' : '0'),
            p.fontSize,
            p.lineHeight,
            p.fontFamily,
            captionStyle.fontSize,
            String(leaf.hasAttribute('data-lr-prose-div')),
            String(content.hasAttribute('data-lr-content-bg')),
            String(figure.children[0] === img && figure.children[1] === caption && figure.children.length === 2),
            caption.textContent,
            document.querySelector('#poem').textContent
          ];
        })()
        """
        let baselineValue = try await web.evaluateJavaScript(stateScript)
        let baseline = try XCTUnwrap(baselineValue as? [String])
        XCTAssertEqual(Array(baseline.prefix(7)), ["0", "-", "false", "false", "false", "false", "000"])
        XCTAssertEqual(baseline[10], "12px")

        // Check both literal return and actual WKWebView hot-swap safety.
        let classic = EPUBTypography(inheriting: ReaderPreferences()).selecting(.classic)
        let appliedClassic = try await web.evaluateJavaScript(EPUBProseStyle.runtimeApplyScript(
            typography: classic, fixed: false, customFont: nil
        ))
        XCTAssertEqual(appliedClassic as? Bool, true)
        let prose = try await waitForJavaScript(web, stateScript) {
            $0.count == 16 && $0[0] == "1" && $0[7] == "19px"
        }
        XCTAssertEqual(Array(prose.prefix(3)), ["1", "lr-typography-style", "true"])
        XCTAssertEqual(Array(prose[3...6]), ["true", "false", "false", "100"])
        XCTAssertNotEqual(prose[8], baseline[8])
        XCTAssertEqual(prose[10], "12px")
        XCTAssertEqual(prose[11], "true")
        XCTAssertEqual(prose[12], "false")
        XCTAssertEqual(prose[13], "true")
        XCTAssertEqual(Array(prose[14...15]), ["图注", "诗句一"])

        let pure = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
            .editingPreservingPreset {
                $0.pureLayout = true
                $0.fontSize = 22
            }
        let appliedPure = try await web.evaluateJavaScript(EPUBProseStyle.runtimeApplyScript(
            typography: pure, fixed: false, customFont: nil
        ))
        XCTAssertEqual(appliedPure as? Bool, true)
        let pureState = try await waitForJavaScript(web, stateScript) {
            $0.count == 16 && $0[0] == "1" && $0[7] == "22px"
        }
        XCTAssertEqual(Array(pureState[3...6]), ["false", "false", "true", "001"])
        XCTAssertNotEqual(pureState[8], baseline[8])
        XCTAssertEqual(pureState[10], "12px")
        XCTAssertEqual(pureState[11], "true")
        XCTAssertEqual(pureState[12], "true")
        XCTAssertEqual(pureState[13], "true")
        XCTAssertEqual(Array(pureState[14...15]), ["图注", "诗句一"])

        let override = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
            .editingPreservingPreset { $0.overridePublisherFont = true }
        let appliedOverride = try await web.evaluateJavaScript(EPUBProseStyle.runtimeApplyScript(
            typography: override, fixed: false, customFont: "LocalReaderFont-Demo"
        ))
        XCTAssertEqual(appliedOverride as? Bool, true)
        let overrideState = try await waitForJavaScript(web, stateScript) {
            $0.count == 16 && $0[0] == "1" && $0[9].contains("LocalReaderFont-Demo")
        }
        XCTAssertEqual(Array(overrideState[3...6]), ["false", "true", "false", "010"])
        XCTAssertEqual(overrideState[7], baseline[7])
        XCTAssertEqual(overrideState[8], baseline[8])
        XCTAssertEqual(overrideState[10], "12px")
        XCTAssertEqual(overrideState[12], "false")
        XCTAssertEqual(overrideState[13], "true")

        let clearedFlag = try await web.evaluateJavaScript(EPUBProseStyle.runtimeApplyScript(
            typography: nil, fixed: false, customFont: nil
        ))
        XCTAssertEqual(clearedFlag as? Bool, true)
        let cleared = try await waitForJavaScript(web, stateScript) {
            $0.count == 16 && $0[0] == "0"
        }
        XCTAssertEqual(Array(cleared.prefix(7)), ["0", "-", "false", "false", "false", "false", "000"])
        XCTAssertEqual(cleared[7], baseline[7])
        XCTAssertEqual(cleared[8], baseline[8])
        XCTAssertEqual(cleared[9], baseline[9])
        XCTAssertEqual(cleared[10], "12px")
        XCTAssertEqual(cleared[11], "false")
        XCTAssertEqual(cleared[12], "false")
        XCTAssertEqual(cleared[13], "true")
        XCTAssertEqual(Array(cleared[14...15]), ["图注", "诗句一"])
    }

    @MainActor
    func testAsyncBackgroundArtworkPostsArtworkStateMessage() async throws {
        let image = pngDataURI(width: 400, height: 600)
        let config = WKWebViewConfiguration()
        let probe = ArtworkStateProbe()
        config.userContentController.add(probe, name: EPUBReaderScript.messageHandlerName)
        for script in [EPUBReaderScript.publisherLayout, EPUBReaderScript.styleEngine] {
            config.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        let loaded = expectation(description: "synthetic background page loaded")
        let delegate = LocalHTMLDelegate(loaded)
        web.navigationDelegate = delegate
        web.loadHTMLString("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body { margin: 0 }</style></head>
        <body><main><section><div class="plate"></div></section></main></body></html>
        """, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(delegate) {}

        let applied = try await web.evaluateJavaScript("""
        window.__lrStyleEngine.apply({
          kind: 'pureLayout',
          css: 'body:not([data-lr-art]) p { font-size: 24px !important; }',
          excluded: '',
          media: 'img'
        });
        """)
        XCTAssertEqual(applied as? Bool, true)
        let styleReady = try await web.evaluateJavaScript("""
        (() => {
          const style = document.querySelector('#lr-typography-style');
          return !!style && window.__lrPureLayoutStyle === style;
        })()
        """)
        XCTAssertEqual(styleReady as? Bool, true)

        let css = ".plate { min-height: 240px; background: url('\(image)') center / contain no-repeat; }"
        _ = try await web.callAsyncJavaScript("""
            const style = document.createElement('style');
            style.textContent = css;
            document.head.appendChild(style);
            return true;
            """, arguments: ["css": css], in: nil, contentWorld: .page)
        _ = try await web.callAsyncJavaScript(
            EPUBReaderScript.artwork(variants: []) + "\nreturn true;",
            arguments: [String: Any](), in: nil, contentWorld: .page
        )

        await fulfillment(of: [probe.received], timeout: 10)
        XCTAssertEqual(probe.messages.first?["type"] as? String, "artworkState")
        XCTAssertEqual(probe.messages.first?["active"] as? Bool, true)
        let stateValue = try await web.evaluateJavaScript("""
        (() => {
          const styles = document.querySelectorAll('#lr-typography-style');
          return [document.body.dataset.lrArt || '-', String(styles.length),
                  String(!!window.__lrPureLayoutStyle)];
        })()
        """)
        XCTAssertEqual(stateValue as? [String], ["background", "0", "false"])
    }

    @MainActor
    func testPureLayoutProtectsBlockquotePreCodeAndTableHeader() async throws {
        let typography = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
            .editingPreservingPreset {
                $0.pureLayout = true
                $0.fontSize = 22
            }
        let pure = try XCTUnwrap(EPUBProseStyle.pureLayoutScript(
            typography: typography, fixed: false, customFont: nil
        ))
        XCTAssertTrue(pure.contains("blockquote *,pre *"))
        XCTAssertTrue(pure.contains("body:not([data-lr-art]) blockquote p {"))
        XCTAssertTrue(pure.contains("body:not([data-lr-art]) pre code {"))
        let web = try await loadTestPage("""
        <!doctype html><html lang="zh"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        body { margin: 0; font-family: serif; }
        p { font-size: 13px; text-indent: 4px; }
        </style></head>
        <body>
        <p id="prose">普通正文段落内容，用于验证纯净排版样式。</p>
        <blockquote id="quote"><p id="quote-p">引用段落内容。</p></blockquote>
        <pre id="pre"><code id="pre-code">let value = 1</code></pre>
        <table><thead><tr><th id="th">表头</th></tr></thead>
        <tbody><tr><td id="td">单元格</td></tr></tbody></table>
        <p id="code-p">行内 <code id="inline-code">x = 1</code> 代码</p>
        </body></html>
        """, scripts: [
            EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: []), pure
        ])
        let script = """
        (() => {
          const style = id => getComputedStyle(document.getElementById(id));
          const mono = css => css.fontFamily.toLowerCase().includes('monospace') ||
            css.fontFamily.includes('Menlo');
          const start = css => css.textAlign === 'start' || css.textAlign === 'left';
          const prose = style('prose'), quote = style('quote'), quoteP = style('quote-p');
          const pre = style('pre'), preCode = style('pre-code'), th = style('th'), td = style('td');
          const inlineCode = style('inline-code');
          return [
            prose.fontSize, prose.textIndent, prose.textAlign,
            quote.borderLeftWidth, quote.borderLeftStyle,
            String(parseFloat(quote.paddingLeft) > 0), String(parseFloat(quote.marginTop) > 0),
            quoteP.textIndent, String(start(quoteP)),
            String(mono(pre)), pre.whiteSpace, pre.overflowX,
            String(parseFloat(pre.paddingTop) > 0), String(parseFloat(pre.marginTop) > 0),
            pre.borderTopWidth, pre.borderTopStyle, pre.borderRadius, pre.textIndent, String(start(pre)),
            String(mono(preCode)), String(preCode.fontSize === pre.fontSize), preCode.textIndent,
            String(mono(inlineCode)),
            th.fontWeight, String(parseFloat(th.paddingTop) > 0), String(parseFloat(th.paddingLeft) > 0),
            th.borderBottomWidth, String(start(th)),
            String(parseFloat(td.paddingTop) > 0), String(parseFloat(td.paddingLeft) > 0),
            td.borderBottomWidth, String(start(td))
          ];
        })()
        """
        let expected = [
            "22px", "44px", "justify",
            "3px", "solid", "true", "true",
            "0px", "true",
            "true", "pre-wrap", "auto", "true", "true", "1px", "solid", "6px", "0px", "true",
            "true", "true", "0px",
            "true",
            "600", "true", "true", "1px", "true",
            "true", "true", "1px", "true"
        ]
        let result = try await waitForJavaScript(web, script) { $0 == expected }
        XCTAssertEqual(result, expected)
    }

    @MainActor
    func testVerticalRLArtworkAndTypographySafety() async throws {
        let image = pngDataURI(width: 400, height: 600)
        let scripts = [EPUBReaderScript.publisherLayout, EPUBReaderScript.artwork(variants: [])]

        // 竖排单图独立图页：一屏铺满并支持 cover/contain 切换。
        let imageWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <style>html, body { margin: 0; writing-mode: vertical-rl; }</style></head>
        <body><img id="art" src="\(image)" alt=""></body></html>
        """, scripts: scripts)
        let imageState = try await waitForJavaScript(imageWeb, timeout: 8, """
        (() => {
          const img = document.querySelector('#art');
          return [document.body.getAttribute('data-lr-art') || '-', String(img.naturalWidth)];
        })()
        """) { $0.count == 2 && $0[0] == "image" && $0[1] == "400" }
        XCTAssertEqual(imageState, ["image", "400"])
        for fill in [true, false] {
            let result = try await imageWeb.evaluateJavaScript("""
            (() => {
              window.__lrSetArtworkFill(\(fill ? "true" : "false"));
              const img = document.querySelector('#art');
              const rect = img.getBoundingClientRect(), css = getComputedStyle(img);
              return [String(Math.round(rect.width - innerWidth)), String(Math.round(rect.height - innerHeight)),
                String(Math.round(rect.x)), String(Math.round(rect.y)),
                css.objectFit, css.mixBlendMode, getComputedStyle(document.body).writingMode];
            })()
            """)
            XCTAssertEqual(result as? [String],
                ["0", "0", "0", "0", fill ? "cover" : "contain", "normal", "vertical-rl"])
        }

        // 竖排纯背景图独立图页。
        let backgroundWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <style>
        html, body { margin: 0; writing-mode: vertical-rl; }
        body { background-image: url("\(image)"); background-repeat: no-repeat;
          background-size: contain; background-position: center; }
        </style></head>
        <body><p>&#12288;</p></body></html>
        """, scripts: scripts)
        let backgroundState = try await waitForJavaScript(backgroundWeb, timeout: 8, """
        (() => {
          const frame = document.querySelector('body > img[data-lr-frame]');
          return [document.body.getAttribute('data-lr-art') || '-',
            String(frame ? frame.naturalWidth : 0)];
        })()
        """) { $0 == ["background", "400"] }
        XCTAssertEqual(backgroundState, ["background", "400"])
        for fill in [true, false] {
            let result = try await backgroundWeb.evaluateJavaScript("""
            (() => {
              window.__lrSetArtworkFill(\(fill ? "true" : "false"));
              const frame = document.querySelector('body > img[data-lr-frame]');
              const rect = frame.getBoundingClientRect(), css = getComputedStyle(frame);
              return [String(Math.round(rect.width - innerWidth)), String(Math.round(rect.height - innerHeight)),
                String(Math.round(rect.x)), String(Math.round(rect.y)), css.objectFit,
                getComputedStyle(document.body).writingMode];
            })()
            """)
            XCTAssertEqual(result as? [String],
                ["0", "0", "0", "0", fill ? "cover" : "contain", "vertical-rl"])
        }

        // 反例：带可见图注的竖排图片页不被接管。
        let captionWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <style>html, body { margin: 0; writing-mode: vertical-rl; }</style></head>
        <body><figure><img id="art" src="\(image)" alt=""><figcaption id="cap">竖排图注</figcaption></figure></body></html>
        """, scripts: scripts)
        _ = try await waitForJavaScript(captionWeb, timeout: 5, """
        (() => [String(document.querySelector('#art').naturalWidth)])()
        """) { $0 == ["400"] }
        try await Task.sleep(nanoseconds: 200_000_000)
        let captionState = try await captionWeb.evaluateJavaScript("""
        (() => {
          const cap = document.querySelector('#cap');
          return [String(document.body.hasAttribute('data-lr-art')),
            String(!document.querySelector('[data-lr-frame]')),
            String(cap.getBoundingClientRect().height > 0), cap.textContent];
        })()
        """)
        XCTAssertEqual(captionState as? [String], ["false", "true", "true", "竖排图注"])

        // 竖排文档允许 StyleEngine 应用排版，并正确标记中文标题。
        let comfort = EPUBTypography(inheriting: ReaderPreferences()).selecting(.comfort)
        let applyVertical = EPUBProseStyle.runtimeApplyScript(
            typography: comfort, fixed: false, customFont: nil)
        let textWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <style>html, body { margin: 0; writing-mode: vertical-rl; }</style></head>
        <body><h1 id="vertical-title">竖排标题</h1>
        <p id="prose">竖排正文内容，用于验证排版样式可在竖排文档中正常应用。</p></body></html>
        """, scripts: [
            EPUBReaderScript.publisherLayout,
            EPUBReaderScript.artwork(variants: []),
            EPUBReaderScript.styleEngine,
            applyVertical
        ])
        let textState = try await waitForJavaScript(textWeb, timeout: 5, """
        (() => {
          const title = document.querySelector('#vertical-title');
          const prose = document.querySelector('#prose');
          return [String(title.hasAttribute('data-lr-ink')),
            String(!!document.querySelector('#lr-typography-style')),
            String(!!window.__lrProseStyle),
            getComputedStyle(prose).fontSize,
            getComputedStyle(document.body).writingMode];
        })()
        """) { $0 == ["true", "true", "true", "20px", "vertical-rl"] }
        XCTAssertEqual(textState, ["true", "true", "true", "20px", "vertical-rl"])

        // 竖排末尾分隔线不被 trimTrailingBlankPage 误裁。
        let trimWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <style>
        html { width: 390px; height: 300px; writing-mode: vertical-rl;
          column-width: 300px; column-gap: 0; column-fill: auto; }
        body { margin: 0; writing-mode: vertical-rl; }
        p { margin: 0; width: 600px; height: 300px; font-size: 16px; line-height: 20px; }
        hr { margin: 0; border: 0; border-top: 1px solid #333; }
        </style></head>
        <body><p>竖排正文内容</p><hr id="rule"></body></html>
        """, width: 390, height: 300)
        let trimState = try await trimWeb.evaluateJavaScript("""
        (() => {
          window.__lrTypographyEnhance.trimTrailingBlankPage();
          const hr = document.querySelector('#rule');
          return [String(hr.hasAttribute('data-lr-tail-trim')),
            String(getComputedStyle(hr).display !== 'none'),
            getComputedStyle(document.body).writingMode];
        })()
        """)
        XCTAssertEqual(trimState as? [String], ["false", "true", "vertical-rl"])

        // 竖排 Readium CSS 与横排一致保留标题及图注护色。
        let testFile = URL(fileURLWithPath: #filePath)
        let cssURL = testFile.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(
                "Vendor/Readium/Sources/Navigator/EPUB/Assets/Static/readium-css/cjk-vertical/ReadiumCSS-after.css")
        let css = try String(contentsOf: cssURL, encoding: .utf8)
        XCTAssertEqual(
            css.components(separatedBy: ":not(:where([data-lr-ink],[data-lr-ink] *))").count - 1, 3)
        XCTAssertTrue(css.contains(
            #":root[style*="readium-sepia-on"] *:not(a):not(:where([data-lr-ink],[data-lr-ink] *)) {"#))
        XCTAssertTrue(css.contains(
            #":root[style*="--USER__backgroundColor"] *:not(:where([data-lr-ink],[data-lr-ink] *)) {"#))
        XCTAssertTrue(css.contains(
            #":root[style*="--USER__textColor"] *:not(h1):not(h2):not(h3):not(h4):not(h5):not(h6):not(pre):not(:where([data-lr-ink],[data-lr-ink] *)) {"#))
    }

    @MainActor
    func testEmptyAnchorFootnoteExtractionAndGuard() async throws {
        let bridge = EPUBReaderScript.makeUserScript(initialConversion: .none)
        let cases: [(String, String, String)] = [
            ("wrapped",
             ##"<li id="wrap"><a id="fn-empty"></a>这是包裹式空锚点脚注正文。</li><p><a href="#fn-empty" role="doc-noteref">1</a></p>"##,
             "这是包裹式空锚点脚注正文。"),
            ("backlink",
             ##"<p><a id="fn-back" role="doc-backlink" href="#ref">↩</a>仅回链锚点脚注正文。</p><p><a href="#fn-back" role="doc-noteref">2</a></p>"##,
             "仅回链锚点脚注正文。"),
            ("sibling",
             ##"<a id="fn-sib"></a><p>紧邻兄弟段落脚注正文。</p><p><a href="#fn-sib" role="doc-noteref">3</a></p>"##,
             "紧邻兄弟段落脚注正文。"),
            ("section-guard",
             ##"<a id="fn-bad"></a><section><h2>下一章</h2><p>不应被吞并的正文</p></section><p><a href="#fn-bad" role="doc-noteref">4</a></p>"##,
             ""),
            ("container-guard",
             ##"<div class="container"><a id="fn-bad2"></a><h2>标题</h2><p>长正文</p></div><p><a href="#fn-bad2" role="doc-noteref">5</a></p>"##,
             ""),
        ]
        for (name, body, expected) in cases {
            let probe = NoteProbe()
            let web = try await loadTestPage("""
            <!doctype html><html lang="zh"><head><meta charset="utf-8"></head>
            <body>\(body)</body></html>
            """, noteProbe: probe, scripts: [bridge])
            _ = try await web.evaluateJavaScript("""
            document.querySelector('a[role="doc-noteref"]').click(); true
            """)
            await fulfillment(of: [probe.opened], timeout: 5)
            XCTAssertEqual(probe.note?["text"] as? String, expected, name)
            withExtendedLifetime(web) {}
        }
    }

    @MainActor
    func testNonChineseHeadingInkAndReflowableViewportMeta() async throws {
        let inkWeb = try await loadTestPage("""
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <style>body { margin: 0; }</style></head>
        <body>
        <h1 id="title">Chapter One</h1>
        <figure><figcaption id="caption">Plate One</figcaption></figure>
        <div class="chapter-title" id="wrapped"><p>Nested paragraph in title</p></div>
        <p>English body copy for layout detection.</p>
        </body></html>
        """)
        let inkState = try await inkWeb.evaluateJavaScript("""
        (() => [
          String(document.querySelector('#title').hasAttribute('data-lr-ink')),
          String(document.querySelector('#caption').hasAttribute('data-lr-ink')),
          String(document.querySelector('#wrapped').hasAttribute('data-lr-ink')),
          String(!!document.querySelector('[data-lr-typography-style]'))
        ])()
        """)
        XCTAssertEqual(inkState as? [String], ["true", "true", "false", "false"])

        let comfort = EPUBTypography(inheriting: ReaderPreferences()).selecting(.comfort)
        let viewportWeb = try await loadTestPage("""
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <meta name="viewport" content="width=600, height=800">
        <style>body { margin: 0; } p { font-size: 15px; }</style></head>
        <body><p id="prose">正文内容，用于验证可重排文档不因数值 viewport 元信息拒绝排版样式。</p></body></html>
        """, scripts: [
            EPUBReaderScript.publisherLayout,
            EPUBReaderScript.styleEngine
        ])
        let applied = try await viewportWeb.evaluateJavaScript(
            EPUBProseStyle.runtimeApplyScript(typography: comfort, fixed: false, customFont: nil))
        XCTAssertEqual(applied as? Bool, true)
        let viewportState = try await waitForJavaScript(viewportWeb, timeout: 5, """
        (() => {
          const prose = getComputedStyle(document.querySelector('#prose'));
          return [String(!!document.querySelector('#lr-typography-style')),
            String(!!window.__lrProseStyle), prose.fontSize,
            String(document.body.hasAttribute('data-lr-art'))];
        })()
        """) { $0 == ["true", "true", "20px", "false"] }
        XCTAssertEqual(viewportState, ["true", "true", "20px", "false"])

        let pure = EPUBTypography(inheriting: ReaderPreferences()).selecting(.original)
            .editingPreservingPreset { $0.pureLayout = true }
        XCTAssertNil(EPUBProseStyle.layoutScript(typography: comfort, fixed: true, customFont: nil))
        XCTAssertNil(EPUBProseStyle.layoutScript(typography: pure, fixed: true, customFont: nil))
        XCTAssertNil(EPUBProseStyle.pureLayoutScript(typography: pure, fixed: true, customFont: nil))
    }
}

@MainActor
private final class ArtworkStateProbe: NSObject, WKScriptMessageHandler {
    let received = XCTestExpectation(description: "artwork state message")
    var messages: [[String: Any]] = []

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any],
              payload["type"] as? String == "artworkState" else { return }
        messages.append(payload)
        if messages.count == 1 { received.fulfill() }
    }
}

@MainActor
private final class NoteProbe: NSObject, WKScriptMessageHandler {
    let opened = XCTestExpectation(description: "footnote popover")
    var note: [String: Any]?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any], payload["type"] as? String == "footnote" else { return }
        note = payload
        opened.fulfill()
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

/// 用内存中的 HTML 与图片响应自定义 scheme，测试样本全部为合成数据。
private final class SyntheticBookSchemeHandler: NSObject, WKURLSchemeHandler {
    private let html: Data
    private let image: Data

    init(html: String, image: Data) {
        self.html = Data(html.utf8)
        self.image = image
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }
        let isHTML = url.pathExtension == "xhtml" || url.pathExtension == "html"
        let body = isHTML ? html : image
        let response = URLResponse(
            url: url,
            mimeType: isHTML ? "text/html" : "image/png",
            expectedContentLength: body.count,
            textEncodingName: isHTML ? "utf-8" : nil
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(body)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
