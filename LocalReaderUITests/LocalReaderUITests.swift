import XCTest

final class LocalReaderUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTestReset", "-uiTestSeed", "-readerExitMetrics"]
        if name.contains("testVaultTimeoutPrompt") || name.contains("testVaultPickerBatch") {
            app.launchArguments.append("-uiTestVaultTimeout")
        }
        if name.contains("testTXTLongPress") { app.launchArguments.append("-uiTestReaderGestures") }
        if name.contains("testShelfWidth") { app.launchArguments += ["-uiTestGallery", "-uiTestManyBooks"] }
        if name.contains("testOrganization") { app.launchArguments.append("-uiTestOrganization") }
        if name.contains("testBookImportPreview") { app.launchArguments.append("-uiTestTransfer") }
        if name.contains("testTXTRevisionConfirmation") {
            app.launchArguments.append("-uiTestRevision")
        }
        if name.contains("testGuideAndCoverWall") {
            app.launchArguments += ["-uiTestOnboarding", "-uiTestGallery"]
        }
        if name.contains("testOnboardingAndCaptureReadmeScreens") {
            app.launchArguments.append("-uiTestOnboarding")
        }
        app.launch()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(_ element: XCUIElement, timeout: TimeInterval = 6) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "元素不存在：\(element)")
        guard element.wait(for: \.isHittable, toEqual: true, timeout: timeout) else {
            return XCTFail("元素不可点击：\(element)")
        }
        element.tap()
    }

    private func tapShelfItem(_ item: XCUIElement) {
        guard item.waitForExistence(timeout: 20) else { return XCTFail("找不到书架元素：\(item)") }
        let tab = app.tabBars.firstMatch
        let navigation = app.navigationBars.firstMatch
        for _ in 0..<5 {
            let screen = app.frame
            let top = max(screen.minY + 64, navigation.exists ? navigation.frame.maxY : screen.minY) + 4
            let bottom = (tab.exists ? tab.frame.minY : screen.maxY - 34) - 4
            let y = item.frame.midY
            if y >= top && y <= bottom {
                tap(item)
                return
            }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let distance = min(screen.height * 0.32, abs(y - (top + bottom) / 2))
            let end = start.withOffset(CGVector(dx: 0, dy: y < top ? distance : -distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTFail("书架元素仍被遮挡：\(item)")
    }

    private func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval = 6) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: element
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed)
    }

    private func openBook(_ format: String) {
        let card = element("book-\(format)")
        tapShelfItem(card)
        XCTAssertTrue(element("reader-close").waitForExistence(timeout: 15), "阅读器未打开")
        XCTAssertTrue(element("reader-progress-label").waitForExistence(timeout: 8), "阅读器未显示阅读进度")
        XCTAssertFalse(element("reader-swipe-dismiss").exists)
    }

    private func openSettings() {
        let navBtn = element("library-settings")
        if navBtn.waitForExistence(timeout: 2) {
            tap(navBtn)
        } else {
            let tab = app.tabBars.buttons["设置"]
            XCTAssertTrue(tab.waitForExistence(timeout: 12))
            tab.tap()
        }
    }

    func testVaultPickerBatch() {
        let nav = app.navigationBars["我的书架"]
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 25))
        nav.staticTexts["我的书架"].firstMatch.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        let pin = element("vault-pin-field")
        tap(pin, timeout: 10)
        pin.typeText("7316")
        tap(element("vault-pin-submit"))
        XCTAssertTrue(app.navigationBars["私密书架"].waitForExistence(timeout: 10))
        openSettings()
        let picker = element("vault-select-import")
        for _ in 0..<5 where !picker.isHittable { app.swipeUp() }
        tap(picker)
        let sheet = app.navigationBars["从普通书架移入"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        tap(element("vault-candidate-txt"))
        tap(element("vault-candidate-pdf"))
        tap(sheet.buttons["移入 2 本"].firstMatch)
        tap(app.buttons["确认移入"].firstMatch)
        waitForDisappearance(sheet, timeout: 20)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testVaultTimeoutPrompt() {
        let nav = app.navigationBars["我的书架"]
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 25))
        nav.staticTexts["我的书架"].firstMatch.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        let pin = element("vault-pin-field")
        tap(pin, timeout: 10)
        pin.typeText("7316")
        tap(element("vault-pin-submit"))
        XCTAssertTrue(app.navigationBars["私密书架"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(pin.waitForExistence(timeout: 12))
        tap(app.buttons["取消"].firstMatch)
        XCTAssertTrue(nav.waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["私密书架"].exists)
    }

    func testOrganization() {
        let editor = element("import-note-field")
        tap(editor, timeout: 25)
        editor.typeText("summer")
        tap(app.buttons["保存"].firstMatch)
        waitForDisappearance(app.navigationBars["推荐语与感想"])
        openSettings()
        tap(element("organize-titles"))
        tap(app.buttons["扫描当前书架"])
        XCTAssertTrue(app.staticTexts["山海小记"].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        tap(element("organize-merge"))
        tap(element("merge-scan"))
        let match = app.staticTexts["《山海小记》【连载】"].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 12))
        captureScreenshot(named: "merge-scan")
        tap(match, timeout: 12)
        XCTAssertTrue(app.buttons["确认合并"].firstMatch.waitForExistence(timeout: 8))
        sleep(1)
        captureScreenshot(named: "merge-review")
        tap(app.buttons["确认合并"].firstMatch)
        XCTAssertTrue(app.staticTexts["已合并原件"].firstMatch.waitForExistence(timeout: 12))
    }

    func testDiscreetEntryAndOrdinarySettings() {
        openSettings()
        XCTAssertTrue(app.buttons["导出整库备份"].waitForExistence(timeout: 8))
        func checkOrdinaryLabels() {
            let named = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "私密", "保险箱")
            XCTAssertFalse(app.descendants(matching: .any).matching(named).firstMatch.exists)
        }
        checkOrdinaryLabels()
        let statsTab = app.tabBars.buttons["统计"]
        if statsTab.exists {
            statsTab.tap()
        } else {
            tap(element("settings-reading-stats"))
        }
        XCTAssertTrue(app.navigationBars["阅读统计"].waitForExistence(timeout: 12), app.debugDescription)
        checkOrdinaryLabels()
        XCTAssertFalse(element("stats-private-mode").exists)
        let dayCell = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "stats-heatmap-day-"))
            .firstMatch
        if dayCell.waitForExistence(timeout: 6) {
            dayCell.tap()
            XCTAssertTrue(dayCell.isSelected, "点击热力图日期后应进入选中态")
            app.swipeUp()
            XCTAssertTrue(element("stats-heatmap-detail-card").waitForExistence(timeout: 6), app.debugDescription)
        }
        let shelfTab = app.tabBars.buttons["书架"]
        if shelfTab.exists {
            shelfTab.tap()
        } else {
            let statsBack = app.navigationBars["阅读统计"].buttons.firstMatch
            if statsBack.exists { statsBack.tap() }
            closePanel(named: "设置与备份")
        }
        let nav = app.navigationBars["我的书架"]
        XCTAssertTrue(nav.waitForExistence(timeout: 6))
        nav.staticTexts["我的书架"].firstMatch.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(app.navigationBars["进入私密书架"].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["取消"].firstMatch)
        XCTAssertTrue(nav.waitForExistence(timeout: 6))
    }

    func testLowerHalfDismiss() {
        openBook("txt")
        let progress = element("reader-progress-label")
        let initial = progress.label
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.73))
        for _ in 0..<2 {
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -60)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
            XCTAssertTrue(element("reader-close").waitForExistence(timeout: 4), app.debugDescription)
            XCTAssertEqual(progress.label, initial)
        }
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)
        waitForDisappearance(element("reader-close"))
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 8))
    }

    func testPullDownBookmarkToggle() {
        openBook("txt")
        sleep(2)
        // 下拉书签手势只在工具栏隐藏时生效。
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        waitForDisappearance(element("reader-close"), timeout: 4)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let end = start.withOffset(CGVector(dx: 0, dy: 220))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        let bookmark = element("reader-bookmark")
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5), "未显示书签按钮")
        XCTAssertEqual(bookmark.label, "移除书签", "下拉一次后书签应已添加")
        captureScreenshot(named: "pulldown-bookmark-added")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        waitForDisappearance(element("reader-close"), timeout: 4)
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5), "未显示书签按钮")
        XCTAssertEqual(bookmark.label, "添加书签", "再次下拉后书签应已移除")
        captureScreenshot(named: "pulldown-bookmark-removed")
        closeReader()
    }

    private func closeReader() {
        let close = element("reader-close")
        if !close.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
            XCTAssertTrue(close.waitForExistence(timeout: 4))
        }
        tap(close, timeout: 4)
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 12), "未返回书架")
    }

    private func closePanel(named title: String) {
        let done = app.buttons["完成"].firstMatch
        tap(done, timeout: 4)
        waitForDisappearance(app.navigationBars[title])
    }

    private func searchCurrentBook(_ term: String) {
        let tool = element("reader-tool-search")
        tap(tool, timeout: 5)
        XCTAssertTrue(app.navigationBars["搜索本书"].waitForExistence(timeout: 6))
        let field = app.textFields["book-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        field.typeText(term)
        let searchButton = element("book-search-submit")
        tap(searchButton, timeout: 3)
        let hit = app.buttons.matching(identifier: "search-hit").firstMatch
        tap(hit, timeout: 10)
        waitForDisappearance(app.navigationBars["搜索本书"])
    }

    private func openBookInfo(_ format: String) {
        let menu = element("book-menu-\(format)")
        tapShelfItem(menu)
        let infoButton = app.buttons["书籍信息"].firstMatch
        tap(infoButton, timeout: 5)
        XCTAssertTrue(app.navigationBars["书籍信息"].waitForExistence(timeout: 6), "书籍信息页未打开")
        let notes = element("book-detail-export-notes")
        if !notes.exists || !notes.isHittable { app.swipeUp() }
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertEqual(notes.label, "导出本书书签与笔记")
        let reset = element("book-detail-reset-progress")
        if !reset.exists || !reset.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(reset.waitForExistence(timeout: 6), "缺少重置阅读进度按钮")
        XCTAssertEqual(reset.label, "重置阅读进度")
        XCTAssertTrue(reset.isHittable)
        closePanel(named: "书籍信息")
    }

    func testPermanentRewriteReloadsOpenTXT() {
        openBook("txt")
        tap(element("reader-tool-txt-rules"))
        let find = element("txt-quick-find")
        tap(find)
        find.typeText("出发")
        let replacement = element("txt-quick-replace")
        tap(replacement)
        replacement.typeText("Start")
        tap(element("txt-permanent-replace-preview"))
        tap(app.buttons["永久替换 1 处"].firstMatch, timeout: 12)
        XCTAssertTrue(app.staticTexts["已永久替换 1 处并更新本地文件。"].waitForExistence(timeout: 12))
        closePanel(named: "TXT 分章与净化")
        tap(element("reader-tool-toc"))
        XCTAssertTrue(element("toc-第一章 Start").waitForExistence(timeout: 8))
        XCTAssertFalse(element("toc-第一章 出发").exists)
    }

    func testReadingFlowAcrossAllFormats() {
        XCTAssertTrue(app.navigationBars["我的书架"].waitForExistence(timeout: 15))
        XCTAssertTrue(element("library-sort-filter").waitForExistence(timeout: 8), "书架未显示排序筛选入口")
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 15))
        XCTAssertTrue(element("book-epub").exists)
        XCTAssertTrue(element("book-pdf").exists)

        // TXT: open, TOC jump, hide/show chrome, bookmark, appearance panel.
        openBook("txt")
        XCTAssertTrue(app.staticTexts["山海小记"].waitForExistence(timeout: 6))
        tap(element("reader-tool-toc"))
        XCTAssertTrue(app.navigationBars["目录"].waitForExistence(timeout: 6))
        let firstChapter = element("toc-第一章 出发")
        tap(firstChapter, timeout: 5)
        waitForDisappearance(app.navigationBars["目录"])

        // The TXT reader flips pages on side taps and toggles chrome on center taps.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45)).tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        waitForDisappearance(element("reader-close"))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(element("reader-close").waitForExistence(timeout: 4))

        tap(element("reader-bookmark"))
        tap(element("reader-tool-notes"))
        XCTAssertTrue(app.navigationBars["书签与笔记"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "书签")).firstMatch.exists)
        closePanel(named: "书签与笔记")

        tap(element("reader-tool-appearance"))
        XCTAssertTrue(app.navigationBars["阅读外观"].waitForExistence(timeout: 6))
        let darkTheme = element("theme-dark")
        XCTAssertTrue(darkTheme.waitForExistence(timeout: 4))
        tap(darkTheme, timeout: 4)
        let fontSlider = app.sliders["appearance-font-size"].firstMatch
        if fontSlider.waitForExistence(timeout: 3) {
            fontSlider.adjust(toNormalizedSliderPosition: 0.8)
        }
        XCTAssertTrue(element("appearance-font-serif").exists, "外观面板缺少字体选择")
        XCTAssertTrue(element("appearance-paragraph-spacing").exists, "外观面板缺少段距滑杆")
        XCTAssertTrue(element("appearance-first-line-indent").exists, "外观面板缺少首行缩进开关")
        XCTAssertTrue(element("appearance-epub-layout").exists, "外观面板缺少多看式 EPUB 排版开关")
        closePanel(named: "阅读外观")
        closeReader()

        // Book info sheet opened from the TXT card menu.
        openBookInfo("txt")

        // EPUB: Readium rendering + TOC + in-book search.
        openBook("epub")
        sleep(4)
        tap(element("reader-tool-toc"))
        XCTAssertTrue(app.navigationBars["目录"].waitForExistence(timeout: 6))
        let epubChapter = element("toc-第一章 微光")
        tap(epubChapter, timeout: 8)
        waitForDisappearance(app.navigationBars["目录"])
        searchCurrentBook("BookIsle")
        closeReader()

        // PDF: PDFKit rendering + outline + page text search.
        openBook("pdf")
        sleep(2)
        tap(element("reader-tool-toc"))
        XCTAssertTrue(app.navigationBars["目录"].waitForExistence(timeout: 6))
        let pdfChapter = element("toc-第一章 观测笔记")
        tap(pdfChapter, timeout: 6)
        waitForDisappearance(app.navigationBars["目录"])
        searchCurrentBook("BookIsle")
        closeReader()

        // Settings sheet and backup entry points.
        openSettings()
        XCTAssertTrue(app.navigationBars["设置与备份"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["书库备份"].firstMatch.exists)
        XCTAssertTrue(app.buttons["导出整库备份"].firstMatch.exists)
        XCTAssertTrue(app.buttons["恢复整库备份…"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["读书笔记"].firstMatch.waitForExistence(timeout: 5), "设置页缺少读书笔记标题")
        let exportNotes = app.buttons["settings-export-notes"].firstMatch
        for _ in 0..<3 {
            if exportNotes.exists && exportNotes.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(exportNotes.waitForExistence(timeout: 5), "设置页缺少导出全部书签与笔记按钮")
        XCTAssertEqual(exportNotes.label, "导出全部书签与笔记")
        XCTAssertTrue(exportNotes.isHittable)
        let shelfTab = app.tabBars.buttons["书架"]
        if shelfTab.exists {
            shelfTab.tap()
        } else {
            closePanel(named: "设置与备份")
        }
    }

    func testPDFSearchFromReader() {
        openBook("pdf")
        searchCurrentBook("BookIsle")
        XCTAssertTrue(element("reader-progress-label").waitForExistence(timeout: 8))
        closeReader()
    }

    func testGlobalSearchFiltersAndOpensResult() {
        XCTAssertTrue(app.navigationBars["我的书架"].waitForExistence(timeout: 15))
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), "书架未显示全局搜索框")
        searchField.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        searchField.typeText("BookIsle")

        tap(element("search-all-content"), timeout: 6)
        let hit = element("global-search-hit")
        XCTAssertTrue(hit.waitForExistence(timeout: 12), "全局搜索没有返回结果")
        XCTAssertTrue(element("global-search-filter-all").exists)
        XCTAssertTrue(element("global-search-filter-pdf").exists)

        tap(element("global-search-filter-txt"), timeout: 4)
        XCTAssertTrue(
            app.staticTexts["该格式暂无结果"].firstMatch.waitForExistence(timeout: 4),
            "TXT 筛选应显示无结果提示"
        )
        tap(app.buttons["查看全部格式"].firstMatch, timeout: 4)
        XCTAssertTrue(hit.waitForExistence(timeout: 6))

        tap(element("global-search-filter-pdf"), timeout: 4)
        XCTAssertTrue(hit.waitForExistence(timeout: 6))
        tap(hit, timeout: 4)
        XCTAssertTrue(element("reader-close").waitForExistence(timeout: 15), "全局搜索结果未打开 PDF 阅读器")
        XCTAssertTrue(element("reader-progress-label").waitForExistence(timeout: 8))
    }

    private func captureScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testShelfAppearanceAndSelection() {
        let txt = element("book-txt")
        XCTAssertTrue(txt.waitForExistence(timeout: 24))
        let width = txt.frame.width
        captureScreenshot(named: "shelf-grid")
        tap(element("library-sort-filter"))
        tap(app.buttons["书架外观"].firstMatch)
        tap(element("shelf-mode-wall"))
        tap(app.segmentedControls.buttons["4 列"].firstMatch)
        tap(element("shelf-apply"))
        waitForDisappearance(element("shelf-apply"))
        XCTAssertLessThan(txt.frame.width, width)
        captureScreenshot(named: "shelf-wall")
        tap(element("library-batch-import"))
        tap(app.buttons["多选与批量操作"].firstMatch)
        tap(txt)
        for mode in ["list", "minimal"] {
            tap(element("library-selection-appearance"))
            tap(element("shelf-mode-\(mode)"))
            tap(element("shelf-apply"))
            waitForDisappearance(element("shelf-apply"))
            XCTAssertTrue(txt.label.hasSuffix("，已选中"), txt.label)
            XCTAssertGreaterThan(txt.frame.width, width)
            XCTAssertTrue(element("library-batch-cover").exists)
            captureScreenshot(named: "shelf-\(mode)")
        }
        tap(element("library-select-cancel"))
        openBookInfo("txt")
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(txt.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(txt.frame.width, width)
    }

    func testCoverPreviewCancelAndApply() {
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 24))
        for apply in [false, true] {
            tapShelfItem(element("book-menu-txt"))
            tap(app.buttons["更换封面"].firstMatch)
            tap(element("cover-editor-next"))
            if apply {
                captureScreenshot(named: "cover-preview")
                tap(element("cover-editor-apply"))
                tap(app.buttons["确认替换"].firstMatch)
            } else {
                tap(element("cover-editor-cancel"))
            }
            waitForDisappearance(element("cover-editor-cancel"), timeout: 14)
            XCTAssertTrue(element("book-txt").exists)
        }
        openBook("txt")
        closeReader()
    }

    func testEPUBReturnAfterTOCJump() {
        openBook("epub")
        tap(element("reader-tool-toc"))
        tap(element("toc-第二章 归途"), timeout: 12)
        waitForDisappearance(app.navigationBars["目录"])
        let back = element("reader-epub-return")
        tap(back, timeout: 12)
        waitForDisappearance(back)
        XCTAssertTrue(element("reader-progress-label").exists)
        closeReader()
    }

    func testEPUBPresetAndReturnToSharedSettings() {
        openBook("epub")
        sleep(4)
        for option in ["舒适", "恢复跟随 TXT"] {
            tap(element("reader-tool-appearance"))
            tap(element("appearance-epub-layout"), timeout: 12)
            tap(app.buttons[option].firstMatch)
            if option == "舒适" {
                XCTAssertTrue(element("epub-style-preview").waitForExistence(timeout: 6))
            } else {
                waitForDisappearance(element("epub-style-preview"))
            }
            closePanel(named: "阅读外观")
            sleep(4)
            XCTAssertTrue(element("reader-progress-label").exists)
            captureScreenshot(named: option == "舒适" ? "epub-comfort" : "epub-reset")
        }
        searchCurrentBook("BookIsle")
        closeReader()
    }

    func testEPUBOriginalFontSizeReset() {
        openBook("epub")
        sleep(4)
        tap(element("reader-tool-appearance"))
        XCTAssertTrue(app.navigationBars["阅读外观"].waitForExistence(timeout: 8))
        tap(element("appearance-epub-layout"), timeout: 10)
        let original = element("epub-preset-original")
        if original.waitForExistence(timeout: 3) {
            original.tap()
        } else {
            let option = app.buttons["原书"].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 3), "未找到原书预设选项")
            option.tap()
        }
        sleep(1)
        let slider = app.sliders["appearance-font-size"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 6), "缺少字号滑杆")
        for _ in 0..<3 where !slider.isHittable { app.swipeUp() }
        XCTAssertTrue(slider.isHittable, "字号滑杆不可操作")
        slider.adjust(toNormalizedSliderPosition: 0.8)
        let reset = element("appearance-epub-font-size-reset")
        XCTAssertTrue(reset.waitForExistence(timeout: 4), "调整字号后未出现恢复默认按钮")
        for _ in 0..<3 where !reset.isHittable { app.swipeUp() }
        XCTAssertTrue(reset.isHittable, "恢复默认按钮不可点击")
        let adjusted = slider.value as? String ?? ""
        XCTAssertTrue(adjusted.contains("pt") && !adjusted.contains("19"), "调整后字号应偏离 19 pt，实际 \(adjusted)")
        captureScreenshot(named: "epub-font-reset-visible")
        reset.tap()
        // SwiftUI 条件移除的按钮对 XCTNSPredicateExpectation 容易出现假阴性，这里直接轮询 exists。
        var resetHidden = false
        for _ in 0..<10 {
            if !reset.exists {
                resetHidden = true
                break
            }
            usleep(200_000)
        }
        XCTAssertTrue(resetHidden, "恢复默认后按钮应消失")
        let restored = slider.value as? String ?? ""
        XCTAssertTrue(restored.contains("19"), "恢复默认后字号应回到 19 pt，实际 \(restored)")
        captureScreenshot(named: "epub-font-reset-restored")
        closePanel(named: "阅读外观")
        closeReader()
    }

    func testLibraryStorageReport() {
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 25))
        openSettings()
        let storage = element("settings-storage")
        XCTAssertTrue(app.buttons["导出整库备份"].waitForExistence(timeout: 8))
        if !storage.exists || !storage.isHittable { app.swipeUp() }
        tap(storage)
        let total = element("storage-total")
        XCTAssertTrue(total.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["书籍原件"].exists)
        XCTAssertTrue(app.staticTexts["数据库"].exists)
        XCTAssertFalse(app.staticTexts["加密文件"].exists)
        captureScreenshot(named: "library-storage")
        tap(element("storage-refresh"))
        XCTAssertTrue(total.waitForExistence(timeout: 10))
    }

    func testBookImportPreview() {
        let apply = element("transfer-import-apply")
        XCTAssertTrue(app.staticTexts["本机进度"].waitForExistence(timeout: 35), app.debugDescription)
        XCTAssertTrue(app.staticTexts["存档进度"].exists)
        XCTAssertTrue(apply.isEnabled)
        captureScreenshot(named: "book-import-preview")
        tap(apply)
        tap(app.buttons["确认导入"].firstMatch)
        XCTAssertTrue(app.staticTexts["新增 0 本，合并 1 本，跳过 0 本，失败 0 本。"].waitForExistence(timeout: 12))
        tap(app.navigationBars["导入阅读存档"].buttons["完成"])
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 10))
    }

    func testShelfWidthAndDirectExport() throws {
        let cards = app.buttons.matching(identifier: "book-txt")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 60))
        func checkColumns() throws {
            // Lazy grids recycle offscreen cards. Read all frames from a single snapshot.
            let root = try app.snapshot()
            var frames: [CGRect] = []
            func visit(_ node: XCUIElementSnapshot) {
                if node.identifier == "book-txt", node.frame.intersects(root.frame) {
                    frames.append(node.frame)
                }
                for child in node.children { visit(child) }
            }
            visit(root)
            XCTAssertGreaterThanOrEqual(frames.count, 3)
            XCTAssertGreaterThan(frames.map(\.maxX).max() ?? 0, root.frame.width * 0.85)
        }
        try checkColumns()
        app.swipeUp()
        try checkColumns()
        app.swipeDown()
        try checkColumns()
        // The gallery has many identical identifiers. Pick a fully visible
        // menu near the middle instead of firstMatch on a recycled grid cell.
        let screen = app.frame
        let safe = screen.insetBy(dx: 4, dy: screen.height * 0.2)
        let menus = app.buttons.matching(identifier: "book-menu-txt").allElementsBoundByIndex
        let menu = try XCTUnwrap(menus.first { safe.contains($0.frame) && $0.isHittable })
        XCTAssertTrue(safe.contains(menu.frame))
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tap(app.buttons["导出本书与阅读数据"].firstMatch)
        XCTAssertTrue(element("transfer-export-mode").waitForExistence(timeout: 8))
    }

    func testTXTLongPressKeepsPageOnBothSides() {
        openBook("txt")
        let progress = element("reader-progress-label")
        let first = progress.label
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.47)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", first), object: progress)
        XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 8), .completed)
        let second = progress.label
        for side in [0.2, 0.8] {
            app.coordinate(withNormalizedOffset: CGVector(dx: side, dy: 0.46)).press(forDuration: 0.8)
            let highlight = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "划线 / 笔记")).firstMatch
            XCTAssertTrue(highlight.waitForExistence(timeout: 5))
            XCTAssertEqual(progress.label, second)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.58)).tap()
        }
    }

    func testBookExportChoices() {
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 25))
        tapShelfItem(element("book-menu-txt"))
        tap(app.buttons["书籍信息"].firstMatch)
        let transferBtn = element("book-detail-transfer")
        for _ in 0..<3 where !transferBtn.exists || !transferBtn.isHittable {
            app.swipeUp()
            usleep(250_000)
        }
        tap(transferBtn)
        let mode = element("transfer-export-mode")
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        XCTAssertFalse(element("transfer-export-progress").exists)
        mode.tap()
        tap(app.buttons["原书与数据"].firstMatch)
        let progress = element("transfer-export-progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 6))
        captureScreenshot(named: "book-export-options")
        tap(element("transfer-export-prepare"))
        XCTAssertTrue(app.buttons["准备分享"].waitForExistence(timeout: 6))
        tap(app.buttons["暂不分享"].firstMatch)
        waitForDisappearance(app.buttons["准备分享"].firstMatch)
        XCTAssertTrue(mode.exists)
    }

    func testTXTRevisionConfirmation() {
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 25))
        tapShelfItem(element("book-menu-txt"))
        tap(app.buttons["书籍信息"].firstMatch)
        let pick = element("txt-revision-pick")
        func revealAndTap(_ button: XCUIElement) {
            for _ in 0..<5 {
                if button.exists, button.isHittable, button.frame.midY < app.frame.height - 35 {
                    button.tap()
                    return
                }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.73))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.46))
                start.press(forDuration: 0.05, thenDragTo: end)
                usleep(300_000)
            }
            XCTFail("书籍信息中找不到更新操作")
        }
        XCTAssertTrue(app.navigationBars["书籍信息"].waitForExistence(timeout: 8))
        revealAndTap(pick)
        let review = app.navigationBars["核对 TXT 更新"]
        XCTAssertTrue(review.waitForExistence(timeout: 12), app.debugDescription)
        captureScreenshot(named: "txt-update-review")
        tap(review.buttons["取消"].firstMatch)
        waitForDisappearance(review)
        XCTAssertFalse(element("txt-open-append").exists)
        revealAndTap(pick)
        tap(element("txt-revision-apply"), timeout: 12)
        tap(app.buttons["确认更新"].firstMatch)
        waitForDisappearance(review, timeout: 12)
        let next = element("txt-open-append")
        revealAndTap(next)
        XCTAssertTrue(element("reader-close").waitForExistence(timeout: 14))
        tap(element("reader-tool-toc"))
        XCTAssertTrue(element("toc-第四章 新航线").waitForExistence(timeout: 8))
        tap(element("toc-第四章 新航线"))
        waitForDisappearance(app.navigationBars["目录"])
        searchCurrentBook("新航线")
        closeReader()
    }

    func testCaptureReaderScreens() {
        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 20))
        openBook("txt")
        sleep(1)
        captureScreenshot(named: "reader-txt")
        closeReader()

        openBook("epub")
        sleep(4)
        captureScreenshot(named: "reader-epub")
        closeReader()

        openBook("pdf")
        sleep(2)
        captureScreenshot(named: "reader-pdf")
        closeReader()
    }

    func testGuideAndCoverWall() {
        let skip = element("onboarding-skip")
        XCTAssertTrue(skip.waitForExistence(timeout: 15))
        sleep(2)
        captureScreenshot(named: "guide-night")
        tap(skip)
        waitForDisappearance(skip)
        let covers = app.buttons.matching(identifier: "book-txt")
        XCTAssertTrue(covers.firstMatch.waitForExistence(timeout: 12))
        sleep(2)
        XCTAssertGreaterThanOrEqual(covers.count, 6)
        captureScreenshot(named: "shelf-night")
        openSettings()
        let guide = element("settings-show-onboarding")
        for _ in 0..<4 where !guide.isHittable { app.swipeUp() }
        tap(guide)
        XCTAssertTrue(skip.waitForExistence(timeout: 8))
        tap(skip)
        waitForDisappearance(skip)
        XCTAssertTrue(guide.exists)
    }

    func testOnboardingAndCaptureReadmeScreens() {
        XCTAssertTrue(element("onboarding-next").waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["把第一本书放上书架"].waitForExistence(timeout: 5))
        sleep(1)
        captureScreenshot(named: "onboarding-1")
        tap(element("onboarding-next"))
        sleep(1)
        captureScreenshot(named: "onboarding-2")
        tap(element("onboarding-next"))
        sleep(1)
        captureScreenshot(named: "onboarding-3")
        tap(element("onboarding-next"))
        sleep(1)
        XCTAssertTrue(app.staticTexts["给书和笔记留个副本"].waitForExistence(timeout: 5))
        captureScreenshot(named: "onboarding-4")
        tap(element("onboarding-finish"))

        XCTAssertTrue(element("book-txt").waitForExistence(timeout: 15))
        sleep(1)
        captureScreenshot(named: "shelf-grid")

        tapShelfItem(element("book-menu-txt"))
        tap(app.buttons["更换封面"].firstMatch)
        XCTAssertTrue(element("cover-editor-next").waitForExistence(timeout: 12))
        sleep(2)
        captureScreenshot(named: "cover-editor")
        tap(element("cover-editor-cancel"))
        waitForDisappearance(element("cover-editor-cancel"), timeout: 10)

        openBook("txt")
        sleep(1)
        captureScreenshot(named: "reader-txt")
        tap(element("reader-tool-appearance"))
        let modeRow = element("appearance-page-turn-mode")
        XCTAssertTrue(modeRow.waitForExistence(timeout: 10))
        app.swipeUp()
        sleep(1)
        captureScreenshot(named: "reader-appearance")
        closePanel(named: "阅读外观")
        closeReader()

        openSettings()
        let storageRow = element("settings-storage")
        for _ in 0..<3 where !storageRow.exists || !storageRow.isHittable {
            app.swipeUp()
            usleep(250_000)
        }
        tap(storageRow, timeout: 10)
        XCTAssertTrue(element("storage-total").waitForExistence(timeout: 12))
        sleep(1)
        captureScreenshot(named: "storage")
    }

    func testV240FullFeaturesAndCaptureScreens() {
        // 1. TXT 阅读器：底栏上一章/下一章、进度条、方向锁定、纯黑仿真卷页 + 完读尾页
        openBook("txt")
        XCTAssertTrue(element("reader-prev-chapter").waitForExistence(timeout: 6), "缺少上一章按钮")
        XCTAssertTrue(element("reader-progress-slider").exists, "缺少进度滑杆")
        XCTAssertTrue(element("reader-next-chapter").exists, "缺少下一章按钮")
        sleep(1)
        captureScreenshot(named: "v240-01-txt-chrome")

        tap(element("reader-tool-appearance"))
        XCTAssertTrue(app.navigationBars["阅读外观"].waitForExistence(timeout: 8))
        let darkTheme = element("theme-dark")
        if darkTheme.waitForExistence(timeout: 4) {
            tap(darkTheme)
        }
        let scrollCount = 4
        var foundOrientation = element("appearance-reader-orientation").exists
        for _ in 0..<scrollCount where !foundOrientation {
            app.swipeUp()
            foundOrientation = element("appearance-reader-orientation").exists
        }
        XCTAssertTrue(foundOrientation, "阅读外观缺少阅读方向选择器")
        captureScreenshot(named: "v240-02-appearance-orientation")
        closePanel(named: "阅读外观")

        // 切到仿真翻页或直接点下一章到末页触发完读尾页
        for _ in 0..<4 {
            if element("reader-completion-overlay").exists { break }
            if element("reader-next-chapter").exists {
                tap(element("reader-next-chapter"))
                usleep(400_000)
            }
        }
        // 隐藏 HUD 后向右边缘轻点/拖拽翻至完读尾页
        if !element("reader-completion-overlay").exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
            usleep(300_000)
            for _ in 0..<8 {
                if element("reader-completion-overlay").exists { break }
                let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
                let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
                right.press(forDuration: 0.05, thenDragTo: left)
                usleep(450_000)
            }
        }
        if element("reader-completion-overlay").waitForExistence(timeout: 4) {
            captureScreenshot(named: "v240-03-completion")
            tap(element("completion-back-shelf"))
            XCTAssertTrue(element("book-txt").waitForExistence(timeout: 10))
        } else {
            captureScreenshot(named: "v240-03-txt-end-fallback")
            closeReader()
        }

        // 2. 书架顶部「继续阅读」横卡
        XCTAssertTrue(element("shelf-continue-reading-card").waitForExistence(timeout: 8), "书架顶部缺少继续阅读横卡")
        captureScreenshot(named: "v240-04-shelf-continue")

        tryPDFReflowAndThumbnails()

        // 4. 底部 4 Tab：统计（热力图按天点击详情）与笔记中心
        let statsTab = app.tabBars.buttons["统计"]
        XCTAssertTrue(statsTab.waitForExistence(timeout: 8))
        statsTab.tap()
        XCTAssertTrue(app.navigationBars["阅读统计"].waitForExistence(timeout: 10))
        let dayCell = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "stats-heatmap-day-"))
            .firstMatch
        if dayCell.waitForExistence(timeout: 6) {
            dayCell.tap()
            XCTAssertTrue(dayCell.isSelected, "热力图日期点击后应处于选中态")
            app.swipeUp()
            XCTAssertTrue(element("stats-heatmap-detail-card").waitForExistence(timeout: 6))
        }
        captureScreenshot(named: "v240-08-stats-heatmap")

        let notesTab = app.tabBars.buttons["笔记"]
        XCTAssertTrue(notesTab.waitForExistence(timeout: 6))
        notesTab.tap()
        XCTAssertTrue(element("notes-hub-search").waitForExistence(timeout: 8), "笔记中心缺少搜索框")
        captureScreenshot(named: "v240-09-notes-hub")
    }

    func testPDFReflowAndThumbnails() {
        tryPDFReflowAndThumbnails()
    }

    private func tryPDFReflowAndThumbnails() {
        // 3. PDF 类 KOReader 模式 + 文本重排 + 页面缩略图网格
        openBook("pdf")
        sleep(1)
        tap(element("reader-tool-appearance"))
        XCTAssertTrue(app.navigationBars["阅读外观"].waitForExistence(timeout: 8))
        var foundPDFLayout = element("appearance-pdf-layout-mode").exists
        for _ in 0..<3 where !foundPDFLayout {
            app.swipeUp()
            foundPDFLayout = element("appearance-pdf-layout-mode").exists
        }
        XCTAssertTrue(foundPDFLayout, "PDF 外观缺少排版模式选择条")
        captureScreenshot(named: "v240-05-pdf-appearance")
        let reflowBtn = app.buttons["文本重排"].firstMatch
        if reflowBtn.exists {
            reflowBtn.tap()
            usleep(300_000)
        }
        closePanel(named: "阅读外观")
        sleep(1)
        XCTAssertTrue(element("pdf-reflow-text-view").waitForExistence(timeout: 6), "PDF 未切换到文本重排视图")
        captureScreenshot(named: "v240-06-pdf-reflow")

        tap(element("reader-tool-toc"))
        XCTAssertTrue(element("toc-pdf-mode-picker").waitForExistence(timeout: 6), "PDF 目录缺少缩略图切换")
        let thumbBtn = app.buttons["页面缩略图"].firstMatch
        if thumbBtn.exists {
            thumbBtn.tap()
            sleep(1)
        }
        XCTAssertTrue(element("pdf-thumbnail-grid").waitForExistence(timeout: 6), "PDF 缩略图网格未显示")
        captureScreenshot(named: "v240-07-pdf-thumbnails")
        closePanel(named: "目录")
        closeReader()

    }
}
