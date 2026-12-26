import XCTest
import UIKit
@testable import LocalReader

@MainActor
final class TXTPaginationIntegrityTests: XCTestCase {
    private func makeTempTXT(name: String, content: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lr-page-integrity-\(name)-\(UUID().uuidString).txt")
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeSampleNovelText() -> String {
        """
        第1章 魔炎初燃，仙子待辱（修）
        　　“真正的贪婪，始于看见美好，却无法忍受她不属于自己。”
        　　——于是问题来了，是压抑情感继续远观，还是……成为她新的主人？
        　　——
        　　——
        　　众所周知，修仙界古往今来，最不缺容貌倾城的仙子。
        　　但若论绝色，剑宗的慕雪仪慕仙子当之无愧冠绝群芳，被天下修士公认为当今修仙界第一美人。
        　　她不仅容色绝世，气质更是清冷如霜，一袭白衣胜雪，静立时宛如月华凝就，清辉流转。
        　　但容貌并非她最耀眼之处，她身怀亿万中无一的天灵根，修道仅二十载，修为便已臻至结丹后期。
        　　再加上她天生剑心通明，对剑道有着与生俱来的领悟。常人苦修数十载难窥门径的剑意，于她不过一念之间。
        　　如此集绝世美貌与惊世天资于一身的仙子，自然引得无数男修神魂颠倒，甘为裙下之臣。
        　　其中，要数苏锐最为痴迷。
        　　这位平庸的筑基初期弟子，对慕雪仪爱得死去活来，夜不能寐，脑海中尽是她曼妙的身姿。
        　　起初，他自知资质平平，不敢奢望染指这云巅之上的仙女，唯有远远爱慕。
        　　然而，当他亲眼目睹慕雪仪与宗门天骄、同样天资卓绝的大师兄李承轩渐生情愫，亲密无间时，他心中的爱意扭曲成疯狂的邪念。
        　　那高高在上，清冷如仙的慕雪仪，原来也会对男人动凡心？
        　　想到终有一天，她也会如世间寻常女子一般，褪去罗裳，被男人压在身下婉转承欢，露出动情的媚态，苏锐的心底骤然涌出极度的不甘与愤怒。
        　　既然她注定要属于某个男人，那这个男人……为什么不能是自己？！
        """
    }

    private func makeLargeNovelText(chapters count: Int) -> String {
        var blocks: [String] = []
        for idx in 1...count {
            blocks.append("第\(idx)章 长卷测试\(idx)")
            for p in 1...18 {
                blocks.append("第\(idx)章第\(p)段：山间薄雾缓缓散去，晨光照在青石台阶上。少年提起行囊，沿着曲折的小路向远处走去，耳边传来溪水击打卵石的清脆声响，心中默默记下沿途每一处转折与标记。")
            }
        }
        return blocks.joined(separator: "\n")
    }

    private func makeController(
        url: URL,
        chapters: [TXTChapter],
        preferences: ReaderPreferences,
        safeArea: UIEdgeInsets = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0),
        size: CGSize = CGSize(width: 393, height: 852),
        blockIndex: TXTBlockIndex? = nil
    ) -> (TXTReaderViewController, UIWindow) {
        let center = ReaderCommandCenter()
        let vc = TXTReaderViewController(
            fileURL: url,
            chapters: chapters,
            initialLocator: nil,
            preferences: preferences,
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {},
            chapterConfig: .default,
            renderRules: [],
            fontManager: nil,
            blockIndex: blockIndex
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = vc
        vc.additionalSafeAreaInsets = safeArea
        window.makeKeyAndVisible()
        vc.view.frame = CGRect(origin: .zero, size: size)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        return (vc, window)
    }

    private func waitForCondition(timeout: TimeInterval = 5.0, _ predicate: @escaping () -> Bool) {
        let exp = expectation(description: "condition")
        let start = Date()
        func poll() {
            if predicate() {
                exp.fulfill()
            } else if Date().timeIntervalSince(start) >= timeout {
                exp.fulfill()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
            }
        }
        poll()
        wait(for: [exp], timeout: timeout + 1.0)
    }

    private func pagedTextView(in vc: TXTReaderViewController) -> UITextView? {
        vc.debugPageContainerView.subviews.compactMap { $0 as? UITextView }.first
    }

    private func verticalTextView(in vc: TXTReaderViewController) -> UITextView? {
        vc.view.subviews.compactMap { $0 as? UITextView }.first
    }

    func testAllPagesCoverTextWithoutGapsAndFitInsideTextView() throws {
        let text = makeSampleNovelText()
        let url = try makeTempTXT(name: "sample", content: text)
        defer { try? FileManager.default.removeItem(at: url) }
        let parsed = try TXTParser.parse(data: Data(text.utf8), fileName: "sample.txt")

        let configs: [(fontSize: Double, lineSpacing: Double, paragraphSpacing: Double, family: ReaderFontFamily, header: Bool, footer: Bool)] = [
            (20, 8, 12, .sansSerif, true, true),
            (22, 10, 14, .sansSerif, true, true),
            (24, 10, 16, .sansSerif, true, true),
            (18, 6, 10, .serif, true, true),
            (20, 8, 12, .rounded, true, true),
            (16, 4, 6, .sansSerif, false, false),
        ]

        var clippedFindings: [String] = []
        var rangeFindings: [String] = []

        for cfg in configs {
            var prefs = ReaderPreferences()
            prefs.pageTurnMode = .instant
            prefs.fontSize = cfg.fontSize
            prefs.lineSpacing = cfg.lineSpacing
            prefs.paragraphSpacing = cfg.paragraphSpacing
            prefs.fontFamily = cfg.family
            prefs.horizontalPadding = 22
            prefs.showReaderHeader = cfg.header
            prefs.showReaderFooter = cfg.footer

            let (vc, window) = makeController(url: url, chapters: parsed.chapters, preferences: prefs)
            defer { window.isHidden = true }
            waitForCondition { vc.debugPageCount > 0 }
            XCTAssertGreaterThan(vc.debugPageCount, 0)

            let tv = try XCTUnwrap(pagedTextView(in: vc))
            let totalLen = (text as NSString).length
            var coveredRanges: [NSRange] = []

            for pageIdx in 0..<vc.debugPageCount {
                if pageIdx > 0 {
                    vc.debugTurnPage(by: 1)
                }
                vc.view.layoutIfNeeded()
                tv.layoutIfNeeded()
                tv.layoutManager.ensureLayout(for: tv.textContainer)

                guard let pageRange = vc.debugCurrentPageRange else {
                    XCTFail("Missing pageRange at page \(pageIdx)")
                    continue
                }
                coveredRanges.append(pageRange)

                let lm = tv.layoutManager
                let totalGlyphs = lm.numberOfGlyphs
                let visibleGlyphRange = lm.glyphRange(for: tv.textContainer)
                if totalGlyphs > 0 && visibleGlyphRange.length < totalGlyphs {
                    let missingRange = NSRange(location: NSMaxRange(visibleGlyphRange), length: totalGlyphs - NSMaxRange(visibleGlyphRange))
                    let missingChars = lm.characterRange(forGlyphRange: missingRange, actualGlyphRange: nil)
                    let missingText = ((tv.text ?? "") as NSString).substring(with: missingChars)
                    clippedFindings.append("cfg(\(cfg.fontSize),\(cfg.family)) p\(pageIdx)/\(vc.debugPageCount): DROPPED \(missingRange.length) glyphs: '\(missingText.prefix(30))'")
                } else if totalGlyphs > 0 {
                    let lastGlyph = totalGlyphs - 1
                    let usedRect = lm.lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                    let lineRect = lm.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                    if usedRect.maxY > tv.bounds.height + 0.01 {
                        clippedFindings.append("cfg(\(cfg.fontSize),\(cfg.family)) p\(pageIdx)/\(vc.debugPageCount): usedMaxY=\(usedRect.maxY) > tvHeight=\(tv.bounds.height) lineMaxY=\(lineRect.maxY)")
                    }
                }
            }

            // 校验所有分页拼接后完整覆盖原文且无重叠空洞
            var cursor = 0
            for (idx, r) in coveredRanges.enumerated() {
                if r.location != cursor {
                    rangeFindings.append("cfg(\(cfg.fontSize),\(cfg.family)) p\(idx): expected start \(cursor), got \(r.location)")
                }
                cursor = NSMaxRange(r)
            }
            if cursor != totalLen {
                rangeFindings.append("cfg(\(cfg.fontSize),\(cfg.family)): ended at \(cursor), expected \(totalLen)")
            }
        }

        XCTAssertTrue(rangeFindings.isEmpty, "分页范围存在空洞或重叠：\n\(rangeFindings.joined(separator: "\n"))")
        XCTAssertTrue(clippedFindings.isEmpty, "分页存在被 UITextView 丢弃或裁切的文字：\n\(clippedFindings.joined(separator: "\n"))")
    }

    func testLargeWindowedTXTPaginationAcrossWindowsHasNoGapsOrClipping() throws {
        let text = makeLargeNovelText(chapters: 40)
        let data = Data(text.utf8)
        XCTAssertGreaterThan(data.count, 96 * 1024, "测试文本必须大于 96KB 以触发窗口化")
        let url = try makeTempTXT(name: "large", content: text)
        defer { try? FileManager.default.removeItem(at: url) }
        let parsed = try TXTParser.parse(data: data, fileName: "large.txt")
        let index = TXTBlockIndex.build(data: data, normalized: text)
        XCTAssertNotNil(index)

        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .instant
        prefs.fontSize = 20
        prefs.lineSpacing = 8
        prefs.paragraphSpacing = 12
        prefs.horizontalPadding = 22
        prefs.showReaderHeader = true
        prefs.showReaderFooter = true

        let (vc, window) = makeController(url: url, chapters: parsed.chapters, preferences: prefs, blockIndex: index)
        defer { window.isHidden = true }
        waitForCondition { vc.debugPageCount > 0 }

        let tv = try XCTUnwrap(pagedTextView(in: vc))
        let totalLen = (text as NSString).length
        var cursor = 0
        var steps = 0
        let maxSteps = 500
        var visitedWindows = Set<NSRange>()

        while steps < maxSteps {
            waitForCondition { !vc.debugPending && vc.debugPageCount > 0 }
            vc.view.layoutIfNeeded()
            tv.layoutIfNeeded()
            tv.layoutManager.ensureLayout(for: tv.textContainer)
            visitedWindows.insert(vc.debugWindow)

            guard let pageRange = vc.debugCurrentPageRange else {
                XCTFail("Missing pageRange at step \(steps)")
                break
            }
            XCTAssertEqual(pageRange.location, cursor, "步骤 \(steps)（窗口 \(vc.debugWindow)）存在空洞或重叠：期望 \(cursor)，实际 \(pageRange.location)")
            cursor = NSMaxRange(pageRange)

            let lm = tv.layoutManager
            let totalGlyphs = lm.numberOfGlyphs
            if totalGlyphs > 0 {
                let visible = lm.glyphRange(for: tv.textContainer)
                XCTAssertEqual(visible.length, totalGlyphs, "步骤 \(steps) 有字形被 UITextView 丢弃：visible=\(visible.length)/\(totalGlyphs)")
                let usedMaxY = lm.lineFragmentUsedRect(forGlyphAt: totalGlyphs - 1, effectiveRange: nil).maxY
                XCTAssertLessThanOrEqual(usedMaxY, tv.bounds.height + 0.01, "步骤 \(steps) 末行超出可视高度：\(usedMaxY) > \(tv.bounds.height)")
            }

            if cursor >= totalLen {
                break
            }
            let prevWindow = vc.debugWindow
            let prevPage = vc.debugCurrentPageIndex
            vc.debugTurnPage(by: 1)
            waitForCondition { !vc.debugPending && (vc.debugWindow != prevWindow || vc.debugCurrentPageIndex != prevPage) }
            steps += 1
        }

        XCTAssertGreaterThan(visitedWindows.count, 1, "应跨越至少 2 个窗口")
        XCTAssertEqual(cursor, totalLen, "翻阅全部窗口后应精确覆盖原文末尾")
    }

    func testVerticalScrollFrameIsClippedBetweenHeaderAndFooter() throws {
        let text = makeSampleNovelText() + "\n" + makeSampleNovelText()
        let url = try makeTempTXT(name: "vertical", content: text)
        defer { try? FileManager.default.removeItem(at: url) }
        let parsed = try TXTParser.parse(data: Data(text.utf8), fileName: "vertical.txt")

        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .verticalScroll
        prefs.fontSize = 20
        prefs.lineSpacing = 8
        prefs.paragraphSpacing = 12
        prefs.horizontalPadding = 22
        prefs.showReaderHeader = true
        prefs.showReaderFooter = true

        let safeTop: CGFloat = 59
        let safeBottom: CGFloat = 34
        let height: CGFloat = 852
        let (vc, window) = makeController(
            url: url,
            chapters: parsed.chapters,
            preferences: prefs,
            safeArea: UIEdgeInsets(top: safeTop, left: 0, bottom: safeBottom, right: 0),
            size: CGSize(width: 393, height: height)
        )
        defer { window.isHidden = true }
        waitForCondition { vc.debugIsVerticalScrollMode && !vc.debugVerticalText.isEmpty }

        let vtv = try XCTUnwrap(verticalTextView(in: vc))
        XCTAssertTrue(vtv.clipsToBounds, "verticalTextView 必须开启裁剪以防正文溢出到页眉/页脚")
        XCTAssertGreaterThanOrEqual(vtv.frame.minY, safeTop + 34 - 0.01, "顶部应为状态栏和页眉留出净空，当前 minY=\(vtv.frame.minY)")
        XCTAssertLessThanOrEqual(vtv.frame.maxY, height - (safeBottom + 30) + 0.01, "底部应为页脚和 Home 指示条留出净空，当前 maxY=\(vtv.frame.maxY)")
    }

    func testTXTShortPrefixBeforeFirstChapterIsNotDroppedInPagedMode() throws {
        let prefix = "书名：短前言测试\n作者：测试君\n一段简短简介。\n\n"
        XCTAssertLessThanOrEqual(prefix.trimmingCharacters(in: .whitespacesAndNewlines).count, 72)
        let text = prefix + "第1章 开始\n正文第一段内容，确保分页模式从头开始不丢任何文字。\n第二段内容继续延伸。"
        let url = try makeTempTXT(name: "short-prefix", content: text)
        defer { try? FileManager.default.removeItem(at: url) }

        let detected = TXTChapterDetector.detect(in: text, config: .default)
        XCTAssertEqual(detected.chapters.first?.title, "第1章 开始", "目录检测规则应保持不变")
        XCTAssertGreaterThan(detected.chapters.first?.startUTF16 ?? 0, 0)

        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .instant
        let (vc, window) = makeController(url: url, chapters: detected.chapters, preferences: prefs)
        defer { window.isHidden = true }
        waitForCondition { vc.debugPageCount > 0 }

        let totalLen = (text as NSString).length
        var cursor = 0
        var collectedFirstPageText = ""
        for idx in 0..<vc.debugPageCount {
            if idx > 0 { vc.debugTurnPage(by: 1) }
            let range = try XCTUnwrap(vc.debugCurrentPageRange)
            XCTAssertEqual(range.location, cursor, "第 \(idx) 页范围应无缝衔接")
            if idx == 0 {
                collectedFirstPageText = (pagedTextView(in: vc)?.text ?? "")
            }
            cursor = NSMaxRange(range)
        }
        XCTAssertTrue(collectedFirstPageText.contains("短前言测试"), "第 0 页必须包含书首 1-72 字短前言")
        XCTAssertTrue(collectedFirstPageText.contains("一段简短简介"), "第 0 页必须包含简介内容")
        XCTAssertEqual(cursor, totalLen, "所有页应完整覆盖从 0 到末尾的全部文字")
    }

    func testEPUBTapZoneRoutingRespectsModeAndPreset() {
        var prefs = ReaderPreferences()
        prefs.pageTurnMode = .coverSmooth
        prefs.pageTurnTapPreset = .classic
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.1, preferences: prefs, isFixedLayout: false), .previousPage)
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.5, preferences: prefs, isFixedLayout: false), .toggleChrome)
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.9, preferences: prefs, isFixedLayout: false), .nextPage)

        prefs.pageTurnTapPreset = .rightHand
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.5, preferences: prefs, isFixedLayout: false), .nextPage)
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.25, preferences: prefs, isFixedLayout: false), .toggleChrome)

        prefs.pageTurnTapPreset = .leftHand
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.5, preferences: prefs, isFixedLayout: false), .previousPage)
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.75, preferences: prefs, isFixedLayout: false), .toggleChrome)

        // 固定版式或上下滚动模式下始终仅切换工具栏
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.1, preferences: prefs, isFixedLayout: true), .toggleChrome)
        prefs.pageTurnMode = .verticalScroll
        XCTAssertEqual(EPUBReaderViewController.tapAction(xFraction: 0.9, preferences: prefs, isFixedLayout: false), .toggleChrome)
    }

    func testPDFReflowIsClippedInsideSafeAreaAndTwoColumnJumpResetsQuadrant() throws {
        // 生成一个 2 页最小 PDF
        let pdfURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lr-pdf-check-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: pdfURL) }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600))
        let pdfData = renderer.pdfData { ctx in
            for i in 1...2 {
                ctx.beginPage()
                let s = "第 \(i) 页测试正文内容，用于验证文本重排安全区裁切与双栏跳页象限重置。" as NSString
                s.draw(in: CGRect(x: 24, y: 24, width: 352, height: 552), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        try pdfData.write(to: pdfURL)

        var prefs = ReaderPreferences()
        prefs.pdfDisplayLayoutMode = .textReflow
        let center = ReaderCommandCenter()
        let vc = PDFReaderViewController(
            fileURL: pdfURL,
            initialLocator: nil,
            preferences: prefs,
            center: center,
            onProgress: { _, _, _, _ in },
            onSelection: { _ in },
            onToggleChrome: {}
        )
        let safeTop: CGFloat = 59
        let safeBottom: CGFloat = 34
        let height: CGFloat = 852
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: height))
        window.rootViewController = vc
        vc.additionalSafeAreaInsets = UIEdgeInsets(top: safeTop, left: 0, bottom: safeBottom, right: 0)
        window.makeKeyAndVisible()
        vc.view.frame = CGRect(x: 0, y: 0, width: 393, height: height)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        defer { window.isHidden = true }

        let reflow = vc.debugReflowTextViewForTesting
        XCTAssertTrue(reflow.clipsToBounds, "PDF 文本重排视图必须开启裁剪")
        XCTAssertGreaterThanOrEqual(reflow.frame.minY, vc.view.safeAreaInsets.top + 3.9, "PDF 重排顶部应避开安全区与页眉")
        XCTAssertLessThanOrEqual(reflow.frame.maxY, height - vc.view.safeAreaInsets.bottom - 3.9, "PDF 重排底部应避开安全区与页脚")

        // 切换双栏模式，模拟停在象限 3 后跳页应重置为 0
        var twoCol = prefs
        twoCol.pdfDisplayLayoutMode = .twoColumnSplit
        vc.update(preferences: twoCol)
        vc.debugSetColumnQuadrantForTesting(3)
        XCTAssertEqual(vc.debugCurrentColumnQuadrantForTesting, 3)
        center.jump(to: .pdf(PDFLocator(pageIndex: 1, progression: 1.0)))
        XCTAssertEqual(vc.debugCurrentColumnQuadrantForTesting, 0, "双栏模式跳页后应重置回第 0 象限")
    }
}
