import Combine
import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import SwiftUI
import UIKit
import WebKit

@MainActor
enum LocalReaderWebPolicy {
    private static var cachedRuleList: WKContentRuleList?
    private static var fallbackAttempted = false
    private(set) static var isBlockingRuleActive = false

    static func remoteBlockingRuleList() async -> WKContentRuleList? {
        if let cachedRuleList {
            return cachedRuleList
        }
        let identifier = "LocalReaderBlockRemoteResources"
        let fallbackIdentifier = "LocalReaderBlockRemoteResourcesFallback"
        let rules = """
        [
          {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}}
        ]
        """
        var resolved: WKContentRuleList?
        do {
            resolved = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: rules
            )
        } catch {
            NSLog("LocalReaderWebPolicy：编译离线防线规则失败：%@", String(describing: error))
            resolved = try? await WKContentRuleListStore.default().contentRuleList(
                forIdentifier: identifier
            )
        }
        if resolved == nil {
            fallbackAttempted = true
            let fallbackRules = """
            [
              {"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}
            ]
            """
            do {
                resolved = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: fallbackIdentifier,
                    encodedContentRuleList: fallbackRules
                )
            } catch {
                NSLog("LocalReaderWebPolicy：兜底离线防线规则编译失败：%@", String(describing: error))
                isBlockingRuleActive = false
                return nil
            }
        }
        guard let resolved else {
            isBlockingRuleActive = false
            return nil
        }
        cachedRuleList = resolved
        isBlockingRuleActive = true
        return resolved
    }
}

struct EPUBReaderView: UIViewControllerRepresentable {
    let fileURL: URL
    let initialLocator: ReadingLocator?
    let preferences: ReaderPreferences
    let center: ReaderCommandCenter
    let fontManager: CustomFontManager
    let onProgress: (ReadingLocator, Double, String, String) -> Void
    let onSelection: (ReaderTextSelection) -> Void
    let onToggleChrome: () -> Void

    func makeUIViewController(context: Context) -> EPUBReaderViewController {
        EPUBReaderViewController(
            fileURL: fileURL,
            initialLocator: initialLocator,
            preferences: preferences,
            center: center,
            fontManager: fontManager,
            onProgress: onProgress,
            onSelection: onSelection,
            onToggleChrome: onToggleChrome
        )
    }

    func updateUIViewController(_ controller: EPUBReaderViewController, context: Context) {
        controller.update(preferences: preferences)
        controller.updateCallbacks(
            onProgress: onProgress,
            onSelection: onSelection,
            onToggleChrome: onToggleChrome
        )
    }
}

private final class EPUBReaderMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: EPUBReaderViewController?

    init(owner: EPUBReaderViewController) {
        self.owner = owner
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let owner else { return }
        MainActor.assumeIsolated {
            owner.handleScriptMessage(message)
        }
    }
}

@MainActor
final class EPUBReaderViewController: UIViewController, EPUBNavigatorDelegate {
    private let fileURL: URL
    private let initialLocator: ReadingLocator?
    private let center: ReaderCommandCenter
    private let fontManager: CustomFontManager
    private var preferences: ReaderPreferences
    private var onProgress: (ReadingLocator, Double, String, String) -> Void
    private var onSelection: (ReaderTextSelection) -> Void
    private var onToggleChrome: () -> Void

    private var publication: Publication?
    private var navigator: EPUBNavigatorViewController?
    private var isFixedLayout = false
    private var openTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var isNavigatorReady = false
    private var pendingJumpLocator: Locator?
    private var jumpTask: Task<Void, Never>?
    private var typographyUpdateTask: Task<Void, Never>?
    private var imageLoadTask: Task<Void, Never>?
    private var turningPage = false
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private let loadingLabel = UILabel()
    private var footnoteView: FootnotePreviewView?
    private var messageProxy: EPUBReaderMessageProxy?
    private var loadedWebViews = NSHashTable<WKWebView>.weakObjects()
    private var declaredFontIDs: Set<String> = []
    private var lastFootnoteTitle = "脚注"
    private var lastFootnoteText = ""

    init(
        fileURL: URL,
        initialLocator: ReadingLocator?,
        preferences: ReaderPreferences,
        center: ReaderCommandCenter,
        fontManager: CustomFontManager,
        onProgress: @escaping (ReadingLocator, Double, String, String) -> Void,
        onSelection: @escaping (ReaderTextSelection) -> Void,
        onToggleChrome: @escaping () -> Void
    ) {
        self.fileURL = fileURL
        self.initialLocator = initialLocator
        self.preferences = preferences
        self.center = center
        self.fontManager = fontManager
        self.onProgress = onProgress
        self.onSelection = onSelection
        self.onToggleChrome = onToggleChrome
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = preferences.theme.backgroundColor

        loadingIndicator.color = preferences.theme.secondaryTextColor
        loadingIndicator.startAnimating()
        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingLabel.text = "正在打开 EPUB…"
        loadingLabel.font = .systemFont(ofSize: 15)
        loadingLabel.textColor = preferences.theme.secondaryTextColor
        loadingLabel.textAlignment = .center
        loadingLabel.numberOfLines = 0
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingIndicator)
        view.addSubview(loadingLabel)
        NSLayoutConstraint.activate([
            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -16),
            loadingLabel.topAnchor.constraint(equalTo: loadingIndicator.bottomAnchor, constant: 12),
            loadingLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            loadingLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
        ])

        let preview = FootnotePreviewView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.onClose = { [weak self] in
            self?.lastFootnoteText = ""
        }
        view.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            preview.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            preview.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -92),
        ])
        footnoteView = preview

        center.jumpHandler = { [weak self] locator in
            self?.jump(to: locator)
        }
        center.returnFromEPUBJump = { [weak self] in
            guard let self, let target = self.center.epubReturnLocation else { return }
            self.jump(to: target, returning: true)
        }
        center.jumpToProgressionHandler = { [weak self] fraction in
            guard let self, let publication = self.publication, fraction.isFinite else { return }
            let clamped = min(max(fraction, 0), 1)
            self.scheduleJump {
                if let location = await publication.locate(progression: clamped) { return location }
                guard let idx = ReaderChapterScrubber.currentChapterIndex(in: self.center.toc, progression: clamped),
                      self.center.toc.indices.contains(idx),
                      case let .epub(data) = self.center.toc[idx].locator else { return nil }
                return try? Locator(jsonData: data)
            }
        }
        center.stepPageHandler = { [weak self] delta in
            guard let self, delta != 0, self.navigator != nil else { return false }
            Task { @MainActor [weak self] in await self?.turnPage(forward: delta > 0) }
            return true
        }

        center.$highlights
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyHighlights()
            }
            .store(in: &cancellables)

        center.$epubArtworkFill
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] fill in
                guard let self else { return }
                for web in self.loadedWebViews.allObjects {
                    self.applyArtworkFit(fill, to: web)
                }
            }
            .store(in: &cancellables)

        center.$epubTypography
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyTypographyUpdate() }
            .store(in: &cancellables)

        openTask = Task { [weak self] in
            await self?.openPublication()
        }
    }

    deinit {
        jumpTask?.cancel()
        typographyUpdateTask?.cancel()
        openTask?.cancel()
        imageLoadTask?.cancel()
    }

    func update(preferences newPreferences: ReaderPreferences) {
        let clamped = newPreferences.clamped()
        guard clamped != preferences else { return }
        let previous = preferences
        preferences = clamped
        guard isViewLoaded else { return }
        view.backgroundColor = preferences.theme.backgroundColor
        loadingIndicator.color = preferences.theme.secondaryTextColor
        loadingLabel.textColor = preferences.theme.secondaryTextColor
        if previous.theme != preferences.theme {
            footnoteView?.applyTheme(preferences.theme)
            navigator?.view.backgroundColor = preferences.theme.backgroundColor
            for webView in loadedWebViews.allObjects {
                Self.applyCanvasTheme(preferences.theme, to: webView)
            }
        }
        if previous.chineseConversion != preferences.chineseConversion {
            applyVariantToLoadedWebViews()
            applyHighlights()
        }
        if let navigator {
            if previous.showReaderHeader != preferences.showReaderHeader ||
                previous.showReaderFooter != preferences.showReaderFooter {
                navigator.refreshReadingInsets()
            }
            if previous.customFontID != preferences.customFontID,
               needsFontDeclarationReload()
            {
                reloadTypography()
                return
            }
            navigator.submitPreferences(makePreferences())
        }
    }

    func updateCallbacks(
        onProgress: @escaping (ReadingLocator, Double, String, String) -> Void,
        onSelection: @escaping (ReaderTextSelection) -> Void,
        onToggleChrome: @escaping () -> Void
    ) {
        self.onProgress = onProgress
        self.onSelection = onSelection
        self.onToggleChrome = onToggleChrome
    }

    // MARK: - Open

    private func openPublication() async {
        let httpClient = LocalOnlyHTTPClient()
        let retriever = AssetRetriever(httpClient: httpClient)
        let parser = DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: retriever,
            pdfFactory: DefaultPDFDocumentFactory()
        )
        let opener = PublicationOpener(parser: parser)

        guard let absoluteURL = AnyURL(url: fileURL).absoluteURL else {
            showError("无效的 EPUB 文件地址。")
            return
        }
        let retrieveResult = await retriever.retrieve(
            url: absoluteURL,
            hints: FormatHints(mediaType: .epub)
        )
        guard !Task.isCancelled else { return }
        let asset: Asset
        switch retrieveResult {
        case let .success(value):
            asset = value
        case let .failure(error):
            showError("无法打开 EPUB：\(String(describing: error))")
            return
        }

        let openResult = await opener.open(asset: asset, allowUserInteraction: false)
        guard !Task.isCancelled else { return }
        let publication: Publication
        switch openResult {
        case let .success(value):
            publication = value
        case let .failure(error):
            showError("EPUB 解析失败：\(String(describing: error))")
            return
        }
        if publication.isRestricted {
            showError("该 EPUB 受 DRM 保护，暂不支持打开。")
            return
        }
        self.publication = publication
        isFixedLayout = publication.metadata.layout == .fixed

        center.epubIsFixedLayout = isFixedLayout
        var decodedInitial: Locator?
        if let initialLocator, case let .epub(data) = initialLocator {
            decodedInitial = try? Locator(jsonData: data)
        }

        let blockingRuleList = await LocalReaderWebPolicy.remoteBlockingRuleList()
        guard !Task.isCancelled else { return }
        EPUBNavigatorViewController.contentRuleLists = blockingRuleList.map { [$0] } ?? []
        await installNavigator(publication: publication, at: decodedInitial)
    }

    private func installNavigator(publication: Publication, at location: Locator?) async {
        var config = EPUBNavigatorViewController.Configuration()
        config.fontFamilyDeclarations = isFixedLayout ? [] : makeCustomFontDeclarations()
        config.preferences = makePreferences()
        config.editingActions = EditingAction.defaultActions + [
            EditingAction(title: "划线 / 笔记", action: #selector(handleAddHighlightAction)),
            EditingAction(title: "词典", action: #selector(handleDictionaryAction)),
        ]
        config.contentInset = [
            .compact: (top: 12, bottom: 12),
            .regular: (top: 16, bottom: 16),
        ]

        let navigator: EPUBNavigatorViewController
        do {
            navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: location,
                config: config
            )
        } catch {
            showError("无法渲染 EPUB：\(error.localizedDescription)")
            return
        }
        let replacing = self.navigator != nil
        typographyUpdateTask?.cancel()
        if let previous = self.navigator {
            previous.delegate = nil
            previous.willMove(toParent: nil)
            previous.view.removeFromSuperview()
            previous.removeFromParent()
            loadedWebViews.removeAllObjects()
            footnoteView?.dismiss(animated: false)
        }
        navigator.delegate = self
        navigator.onStandaloneArtworkStateChange = { [weak self] isArtwork in
            guard let self else { return }
            self.center.epubShowsArtwork = isArtwork
            if isArtwork { self.center.epubSectionPage = nil }
        }
        self.navigator = navigator

        addChild(navigator)
        navigator.view.backgroundColor = preferences.theme.backgroundColor
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(navigator.view, at: 0)
        navigator.didMove(toParent: self)
        loadingIndicator.stopAnimating()
        loadingIndicator.isHidden = true
        loadingLabel.isHidden = true

        navigator.addObserver(
            .tap { [weak self] event in
                guard let self, let navigator = self.navigator else { return false }
                let width = navigator.view.bounds.width
                let fraction = width > 0 ? event.location.x / width : 0.5
                switch Self.tapAction(
                    xFraction: fraction,
                    preferences: self.preferences,
                    isFixedLayout: self.isFixedLayout
                ) {
                case .previousPage:
                    await self.turnPage(forward: false)
                case .nextPage:
                    await self.turnPage(forward: true)
                case .toggleChrome:
                    self.onToggleChrome()
                }
                return true
            }
        )
        if let decorator = navigator as? DecorableNavigator {
            decorator.observeDecorationInteractions(inGroup: "highlights") { [weak self] event in
                guard let self else { return }
                guard let highlight = self.center.highlights.first(where: { $0.id == event.decoration.id }) else { return }
                self.center.jump(to: highlight.locator)
            }
        }

        applyHighlights()
        isNavigatorReady = true
        if let pending = pendingJumpLocator {
            pendingJumpLocator = nil
            _ = await navigator.go(to: pending)
        }
        if !replacing || center.toc.isEmpty {
            await loadTOC(publication: publication)
        }
        // The first visible DOM element may carry only a CSS selector, not a
        // percentage. Wait for Readium's post-layout callback on replacements.
        if !replacing, !Task.isCancelled, self.navigator === navigator,
           let locator = navigator.currentLocation {
            report(locator)
        }
    }

    private func loadTOC(publication: Publication) async {
        var entries: [TOCEntry] = []
        var serial = 0
        var starts = [String: Double]()
        if case let .success(groups) = await publication.positionsByReadingOrder() {
            for group in groups {
                if let first = group.first, let value = first.locations.totalProgression,
                   (0...1).contains(value) {
                    starts[first.href.string] = value
                }
            }
        }
        var boundaries = [Double?]()

        func visit(_ links: [ReadiumShared.Link], depth: Int) async {
            for link in links {
                guard !Task.isCancelled else { return }
                if let locator = await publication.locate(link),
                   let data = try? locator.jsonData()
                {
                    serial += 1
                    boundaries.append(locator.locations.totalProgression ?? starts[locator.href.string])
                    let title = (link.title ?? locator.title ?? "未命名")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    entries.append(
                        TOCEntry(
                            id: "epub-\(serial)",
                            title: title.isEmpty ? "未命名" : title,
                            depth: depth,
                            locator: .epub(data: data)
                        )
                    )
                }
                if !link.children.isEmpty {
                    await visit(link.children, depth: depth + 1)
                }
            }
        }

        await visit(publication.manifest.tableOfContents, depth: 0)
        if !Task.isCancelled {
            let progress = Self.chapterBoundaries(boundaries)
            for index in entries.indices { entries[index].epubProgression = progress[index] }
            center.toc = entries
        }
    }

    /// Keep exact resource starts. Subsections in one file lack byte offsets,
    /// so only their preview positions are interpolated. Jumps retain the anchors.
    nonisolated static func chapterBoundaries(_ starts: [Double?]) -> [Double] {
        guard !starts.isEmpty else { return [] }
        var result = [Double](repeating: 0, count: starts.count)
        var base = 0
        result[0] = starts[0].flatMap { (0...1).contains($0) ? $0 : nil } ?? 0
        for index in 1...starts.count {
            let next = index == starts.count ? 1.0 : starts[index]
            guard let next, next <= 1, next > result[base] || index == starts.count else { continue }
            for i in (base + 1)..<index {
                result[i] = result[base] + (next - result[base]) * Double(i - base) / Double(index - base)
            }
            if index < starts.count {
                result[index] = next
                base = index
            }
        }
        return result
    }

    private func showError(_ message: String) {
        loadingIndicator.stopAnimating()
        loadingIndicator.isHidden = true
        loadingLabel.isHidden = false
        loadingLabel.text = message
    }

    // MARK: - Preferences & Highlights

    private func makePreferences() -> EPUBPreferences {
        Self.makePreferences(
            from: preferences,
            isFixedLayout: isFixedLayout,
            customFontFamilyName: customFontFamilyNameForCurrentSelection(),
            typography: center.epubTypography
        )
    }

    private func makeCustomFontDeclarations() -> [AnyHTMLFontFamilyDeclaration] {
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

    private var selectedFontID: String? {
        guard let typography = center.epubTypography else { return preferences.customFontID }
        if typography.preset == .original && !typography.overridePublisherFont { return nil }
        return typography.customFontID
    }

    private func customFontFamilyNameForCurrentSelection() -> String? {
        guard
            !isFixedLayout,
            let id = selectedFontID,
            declaredFontIDs.contains(id),
            let face = fontManager.face(withID: id),
            fontManager.fileURL(for: face) != nil
        else { return nil }
        return Self.epubFontFamilyName(for: face)
    }

    private func needsFontDeclarationReload() -> Bool {
        guard
            !isFixedLayout,
            let id = selectedFontID,
            let face = fontManager.face(withID: id),
            fontManager.fileURL(for: face) != nil
        else { return false }
        return !declaredFontIDs.contains(id)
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
            // Keep Readium's document-wide font and paragraph overrides off.
            // EPUBProseStyle applies the chosen metrics only to body paragraphs.
            if typography.preset != .original {
                prefs.pageMargins = typography.margins
            } else if !typography.pureLayout && abs(typography.fontSize - 19.0) > 0.01 {
                // 原书模式仅调整基础字号；默认 19pt 保持零回归。
                prefs.fontSize = max(0.6, min(2.0, typography.fontSize / 19.0))
            }
            return prefs
        }

        // Inherited mode retains the pre-profile Readium mapping verbatim.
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
                // Readium exposes generic families only; sans-serif is the closest
                // match for the rounded sans family used in the reader UI.
                prefs.fontFamily = .sansSerif
            }
        }
        prefs.paragraphIndent = preferences.firstLineIndent ? 2.0 : 0.0
        prefs.paragraphSpacing = min(max(preferences.paragraphSpacing / 10.0, 0), 1.8)
        prefs.textAlign = preferences.textAlignment == .justify ? .justify : .left
        return prefs
    }

    private func applyHighlights() {
        guard let decorator = navigator as? DecorableNavigator else { return }
        var decorations: [Decoration] = []
        for highlight in center.highlights {
            guard
                case let .epub(data) = highlight.locator,
                var locator = try? Locator(jsonData: data)
            else { continue }
            if preferences.chineseConversion != .none {
                let mode = preferences.chineseConversion
                locator.text = Locator.Text(
                    after: locator.text.after.map { ChineseVariantConverter.convert($0, mode: mode) },
                    before: locator.text.before.map { ChineseVariantConverter.convert($0, mode: mode) },
                    highlight: locator.text.highlight.map { ChineseVariantConverter.convert($0, mode: mode) }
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
        decorator.apply(decorations: decorations, in: "highlights")
    }

    // MARK: - Navigation & progress

    private func turnPage(forward: Bool) async {
        guard !turningPage, isNavigatorReady, let navigator, navigator.isReadyForPageTurn else { return }
        turningPage = true
        defer { turningPage = false }
        let options = NavigatorGoOptions(animated: !UIAccessibility.isReduceMotionEnabled)
        if forward {
            let moved = await navigator.goForward(options: options)
            if !moved, self.navigator === navigator, navigator.isOnLastLoadedSpread {
                center.onReachBookEnd?()
            }
        } else {
            _ = await navigator.goBackward(options: options)
        }
    }

    private func jump(to locator: ReadingLocator, returning: Bool = false) {
        guard case let .epub(data) = locator, let decoded = try? Locator(jsonData: data) else { return }
        scheduleJump(returning: returning) { decoded }
    }

    private func scheduleJump(returning: Bool = false, resolve: @escaping @MainActor () async -> Locator?) {
        // Let a navigation already inside Readium finish. Discard stale slider lookups.
        let previous = jumpTask
        previous?.cancel()
        jumpTask = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled, let target = await resolve(), !Task.isCancelled, let self else { return }
            guard self.isNavigatorReady, let navigator = self.navigator else {
                self.pendingJumpLocator = target
                return
            }
            let origin = self.center.currentLocator
            guard await navigator.go(to: target), self.navigator === navigator else { return }
            if returning {
                self.center.epubReturnLocation = nil
            } else if let origin {
                self.center.epubReturnLocation = origin
            }
        }
    }

    private func report(_ locator: Locator) {
        center.epubShowsArtwork = navigator?.isShowingStandaloneArtwork == true
        guard let data = try? locator.jsonData() else { return }
        let progression = min(max(locator.locations.totalProgression ?? locator.locations.progression ?? 0, 0), 1)
        let title = locator.title ?? "正文"
        let excerpt = String((locator.text.highlight ?? "").prefix(90))
        center.currentLocator = .epub(data: data)
        center.progression = progression
        center.currentTitle = title
        center.currentExcerpt = excerpt
        onProgress(.epub(data: data), progression, title, excerpt)
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        report(locator)
    }

    func navigator(_ navigator: Navigator, didJumpTo locator: Locator) {}

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
        guard presentedViewController == nil else { return }
        let web = ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil && url.user == nil
        let alert = UIAlertController(title: web ? "在浏览器中打开外部链接？" : "不支持此链接",
                                      message: web ? url.absoluteString : "此链接无法在阅读器中打开。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if web {
            alert.addAction(UIAlertAction(title: "打开", style: .default) { _ in UIApplication.shared.open(url) })
        }
        present(alert, animated: true)
    }

    func navigator(
        _ navigator: Navigator,
        shouldNavigateToNoteAt link: ReadiumShared.Link,
        content: String,
        referrer: String?
    ) -> Bool {
        showFootnote(title: referrer, htmlOrText: content, isHTML: true)
        return false
    }

    func navigator(
        _ navigator: Navigator,
        didFailToLoadResourceAt href: RelativeURL,
        withError error: ReadError
    ) {}

    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        guard !isFixedLayout else { return nil }
        var inset = view.window?.safeAreaInsets ?? view.safeAreaInsets
        let minimum: CGFloat = view.traitCollection.verticalSizeClass == .compact ? 12 : 16
        inset.top = max(minimum, inset.top + (preferences.showReaderHeader ? 28 : 0))
        inset.bottom = max(minimum, inset.bottom + (preferences.showReaderFooter ? 24 : 0))
        return inset
    }

    /// Readium reports the visible fraction of the current XHTML file.
    /// Ignore transient measurements while repaginating and never label scroll offsets as pages.
    nonisolated static func sectionPage(_ range: ClosedRange<Double>) -> String? {
        let span = range.upperBound - range.lowerBound
        guard span > 0, range.lowerBound >= 0, range.upperBound <= 1 else { return nil }
        let count = (1 / span).rounded()
        let offset = (range.lowerBound / span).rounded()
        guard count >= 2, count <= 100_000, offset < count,
              abs(count - 1 / span) < 0.05, abs(offset - range.lowerBound / span) < 0.05 else { return nil }
        return "\(Int(offset) + 1) / \(Int(count))"
    }

    func navigator(_ navigator: VisualNavigator, presentationDidChange presentation: VisualNavigatorPresentation) {}

    func navigator(_ navigator: VisualNavigator, didTapAt point: CGPoint) {}

    func navigator(_ navigator: VisualNavigator, didPressKey event: KeyEvent) {}

    func navigator(_ navigator: VisualNavigator, didReleaseKey event: KeyEvent) {}

    func navigator(_ navigator: VisualNavigator, shouldNavigateToLink link: ReadiumShared.Link) -> Bool {
        true
    }

    func navigator(_ navigator: SelectableNavigator, shouldShowMenuForSelection selection: Selection) -> Bool {
        true
    }

    func navigator(
        _ navigator: SelectableNavigator,
        canPerformAction action: EditingAction,
        for selection: Selection
    ) -> Bool {
        true
    }

    func navigator(
        _ navigator: any ViewportObservingNavigator,
        viewportDidChange viewport: NavigatorViewport?
    ) {
        center.epubShowsArtwork = self.navigator?.isShowingStandaloneArtwork == true
        if let viewport, viewport.resources.count == 1, let resource = viewport.resources.first,
           !isFixedLayout, !center.epubShowsArtwork, preferences.pageTurnMode != .verticalScroll {
            center.epubSectionPage = Self.sectionPage(resource.progression)
        } else {
            center.epubSectionPage = nil
        }
    }

    func navigator(
        _ navigator: EPUBNavigatorViewController,
        setupUserScripts userContentController: WKUserContentController
    ) {
        if messageProxy == nil {
            messageProxy = EPUBReaderMessageProxy(owner: self)
        }
        if let messageProxy {
            userContentController.removeScriptMessageHandler(forName: EPUBReaderScript.messageHandlerName)
            userContentController.add(messageProxy, name: EPUBReaderScript.messageHandlerName)
        }
        if !isFixedLayout {
            userContentController.addUserScript(WKUserScript(
                source: EPUBReaderScript.publisherLayout,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
            let variants = publication?.resources.compactMap { link -> String? in
                guard link.href.contains("~slim."),
                      let url = URLComponents(string: link.href), url.scheme == nil, url.host == nil,
                      BatchImportService.isSafeArchivePath(url.path) else { return nil }
                return url.path
            } ?? []
            userContentController.addUserScript(WKUserScript(
                source: EPUBReaderScript.artwork(variants: variants, fill: center.epubArtworkFill),
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
            userContentController.addUserScript(WKUserScript(
                source: EPUBReaderScript.styleEngine,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
            userContentController.addUserScript(WKUserScript(
                source: EPUBProseStyle.runtimeApplyScript(
                    typography: center.epubTypography,
                    fixed: false,
                    customFont: customFontFamilyNameForCurrentSelection()
                ),
                injectionTime: .atDocumentEnd, forMainFrameOnly: true
            ))
        }
        let script = WKUserScript(
            source: EPUBReaderScript.makeUserScript(initialConversion: preferences.chineseConversion),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(script)
    }

    // MARK: - Injected WebKit bridge

    fileprivate func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        guard message.name == EPUBReaderScript.messageHandlerName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String
        else { return }
        switch type {
        case "ready":
            if let webView = message.webView {
                loadedWebViews.add(webView)
                applyArtworkFit(center.epubArtworkFill, to: webView)
                Self.applyCanvasTheme(preferences.theme, to: webView)
                applyVariant(to: webView)
                if !isFixedLayout {
                    let styleScript = EPUBProseStyle.runtimeApplyScript(
                        typography: center.epubTypography,
                        fixed: false,
                        customFont: customFontFamilyNameForCurrentSelection()
                    )
                    webView.evaluateJavaScript(styleScript, completionHandler: nil)
                }
            }
        case "artworkState":
            guard let webView = message.webView, let active = body["active"] as? Bool else { return }
            navigator?.updateStandaloneArtwork(active, for: webView)
        case "footnote":
            let label = body["label"] as? String ?? ""
            let text = body["text"] as? String ?? ""
            showFootnote(title: label, htmlOrText: text, isHTML: false, runs: body["runs"] as? [[String: Any]])
        case "image":
            handleImageMessage(body)
        default:
            break
        }
    }

    // WebKit has its own background below the document during page changes
    // and overscroll. Do not invert or recolor a publisher's images.
    static func applyCanvasTheme(_ theme: ReaderTheme, to webView: WKWebView) {
        let color = theme.backgroundColor
        webView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    private static func jsVariantCode(_ mode: ChineseConversionMode) -> String {
        switch mode {
        case .none: return "none"
        case .simplifiedToTraditional: return "s2t"
        case .traditionalToSimplified: return "t2s"
        }
    }

    private func applyArtworkFit(_ fill: Bool, to webView: WKWebView) {
        let script = "window.__lrSetArtworkFill?.(\(fill ? "true" : "false"))"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func applyVariant(to webView: WKWebView) {
        let code = Self.jsVariantCode(preferences.chineseConversion)
        let script = "window.__lrApplyVariant && window.__lrApplyVariant('\(code)');"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func applyVariantToLoadedWebViews() {
        for case let webView as WKWebView in loadedWebViews.allObjects {
            applyVariant(to: webView)
        }
    }

    private func applyTypographyUpdate() {
        guard !isFixedLayout, let navigator else { return }
        if needsFontDeclarationReload() {
            reloadTypography()
            return
        }
        typographyUpdateTask?.cancel()
        typographyUpdateTask = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let anchor = self.isNavigatorReady ? await navigator.firstVisibleElementLocator() : nil
            guard !Task.isCancelled, self.navigator === navigator else { return }
            let script = EPUBProseStyle.runtimeApplyScript(
                typography: self.center.epubTypography,
                fixed: false,
                customFont: self.customFontFamilyNameForCurrentSelection()
            )
            for webView in self.loadedWebViews.allObjects {
                _ = try? await webView.evaluateJavaScript(script)
            }
            guard !Task.isCancelled, self.navigator === navigator else { return }
            navigator.submitPreferences(self.makePreferences())
            if let anchor {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled, self.navigator === navigator else { return }
                _ = await navigator.evaluateJavaScript(
                    "new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))"
                )
                guard !Task.isCancelled, self.navigator === navigator else { return }
                _ = await navigator.go(to: anchor, options: NavigatorGoOptions(animated: false))
            }
        }
    }

    private func reloadTypography() {
        guard !isFixedLayout, let previous = navigator, let publication else { return }
        // A real change to the scoped stylesheet or font declarations needs a
        // fresh navigator. Reuse the publication and capture the element locator
        // before the old DOM goes away, falling back to the current page.
        isNavigatorReady = false
        openTask?.cancel()
        openTask = Task { [weak self, weak previous] in
            guard let previous else { return }
            let element = await previous.firstVisibleElementLocator()
            guard !Task.isCancelled, let self, self.navigator === previous else { return }
            await self.installNavigator(publication: publication, at: element ?? previous.currentLocation)
        }
    }

    private func showFootnote(title: String?, htmlOrText: String, isHTML: Bool, runs: [[String: Any]]? = nil) {
        let plain = isHTML ? Self.plainText(fromHTML: htmlOrText) : htmlOrText
        let converted = ChineseVariantConverter.convert(plain, mode: preferences.chineseConversion)
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? "脚注" : "脚注 · \(trimmedTitle)"
        lastFootnoteTitle = displayTitle
        lastFootnoteText = converted
        let width = max(view.bounds.width - 32, 220)
        footnoteView?.configure(
            title: displayTitle,
            text: converted,
            theme: preferences.theme,
            maxWidth: width,
            runs: runs, conversion: preferences.chineseConversion
        )
        footnoteView?.present()
    }

    private func handleImageMessage(_ body: [String: Any]) {
        let caption = body["caption"] as? String
        let docHref = body["documentHref"] as? String
        let clickedImage = (body["dataURL"] as? String).flatMap { Self.image(fromDataURL: $0) }
        let rawItems = body["items"] as? [[String: Any]] ?? []
        var items: [EPUBImageGalleryItem] = rawItems.compactMap { entry in
            guard let src = entry["src"] as? String, !src.isEmpty else { return nil }
            return EPUBImageGalleryItem(image: nil, src: src, caption: entry["caption"] as? String)
        }
        let rawIndex = (body["index"] as? Int) ?? (body["index"] as? NSNumber)?.intValue ?? 0
        if !items.isEmpty {
            let index = min(max(rawIndex, 0), items.count - 1)
            if let clickedImage {
                let existing = items[index]
                items[index] = EPUBImageGalleryItem(
                    image: clickedImage, src: existing.src, caption: existing.caption
                )
                presentImageGallery(items: items, initialIndex: index, documentHref: docHref)
            } else if let src = body["src"] as? String {
                imageLoadTask?.cancel()
                imageLoadTask = Task { [weak self] in
                    guard let self else { return }
                    let image = await self.loadEmbeddedImage(from: src, documentHref: docHref)
                    guard !Task.isCancelled, self.viewIfLoaded?.window != nil else { return }
                    if let image {
                        var updated = items
                        let existing = updated[index]
                        updated[index] = EPUBImageGalleryItem(
                            image: image, src: existing.src, caption: existing.caption
                        )
                        self.presentImageGallery(items: updated, initialIndex: index, documentHref: docHref)
                    } else {
                        self.presentImageUnavailableAlert()
                    }
                }
            }
            return
        }
        if let clickedImage {
            presentImageZoom(clickedImage, caption: caption)
        } else if let src = body["src"] as? String {
            imageLoadTask?.cancel()
            imageLoadTask = Task { [weak self] in
                await self?.openEmbeddedImage(src, caption: caption, documentHref: docHref)
            }
        }
    }

    /// 归一化相对归档路径：解析 `.` / `..` 分量并拒绝任何越界路径。
    nonisolated private static func normalizeArchivePath(_ raw: String) -> String? {
        var resolved: [Substring] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !resolved.isEmpty else { return nil }
                resolved.removeLast()
            } else {
                resolved.append(part)
            }
        }
        let joined = resolved.joined(separator: "/")
        return joined.isEmpty ? nil : joined
    }

    /// 优先按精确路径与当前文档相对路径解析书内图片，避免跨目录同名文件冲突。
    nonisolated static func resolveEmbeddedImageHref(
        src: String,
        documentHref: String?,
        resourceHrefs: [String]
    ) -> String? {
        guard !src.isEmpty, let components = URLComponents(string: src) else { return nil }
        guard let candidate = normalizeArchivePath(components.path) else { return nil }
        let safeResources: [(raw: String, path: String)] = resourceHrefs.compactMap { href in
            guard let parts = URLComponents(string: href),
                  parts.scheme == nil, parts.host == nil,
                  BatchImportService.isSafeArchivePath(parts.path) else { return nil }
            return (href, parts.path)
        }
        let exact = safeResources.filter { $0.path == candidate }
        if exact.count == 1 { return exact[0].raw }
        if let documentHref, !documentHref.isEmpty,
           let docPath = URLComponents(string: documentHref)?.path {
            let trimmedDocPath = docPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let docDir = (trimmedDocPath as NSString).deletingLastPathComponent
            if !docDir.isEmpty {
                let relativeCandidate = src.hasPrefix("/") ? candidate : (docDir + "/" + candidate)
                if let normalized = normalizeArchivePath(relativeCandidate) {
                    let relMatches = safeResources.filter { $0.path == normalized }
                    if relMatches.count == 1 { return relMatches[0].raw }
                }
            }
            // 若 src 来自 Readium 本地服务带前缀 URL，且 candidate 包含 docDir 同根路径，
            // 尝试剥离前缀至首个匹配的清单目录。
            let candidateComponents = candidate.split(separator: "/").map(String.init)
            if candidateComponents.count > 1 {
                let dirPrefix = docDir.split(separator: "/").first.map(String.init) ?? ""
                if !dirPrefix.isEmpty, let idx = candidateComponents.firstIndex(of: dirPrefix) {
                    let sliced = candidateComponents[idx...].joined(separator: "/")
                    let slicedMatches = safeResources.filter { $0.path == sliced }
                    if slicedMatches.count == 1 { return slicedMatches[0].raw }
                }
            }
        }
        let suffixMatches = safeResources.filter { candidate.hasSuffix("/" + $0.path) }
        if suffixMatches.count == 1 { return suffixMatches[0].raw }
        return nil
    }

    /// 仅将消息中的本地路径匹配到唯一清单资源并安全读取，绝不直接请求消息 URL。
    private func loadEmbeddedImage(from src: String, documentHref: String? = nil) async -> UIImage? {
        if src.hasPrefix("data:image/") {
            guard src.utf8.count <= 22_000_000 else { return nil }
            return Self.image(fromDataURL: src)
        }
        guard let publication else { return nil }
        guard let href = Self.resolveEmbeddedImageHref(
            src: src,
            documentHref: documentHref ?? navigator?.currentLocation?.href.string,
            resourceHrefs: publication.resources.map(\.href)
        ), let link = publication.resources.first(where: { $0.href == href }),
           let resource = publication.get(link) else { return nil }
        let limit: UInt64 = 16 * 1024 * 1024
        guard case let .success(bytes) = await resource.read(range: 0..<(limit + 1)),
              bytes.count <= limit, let image = UIImage(data: bytes),
              self.publication === publication else { return nil }
        return image
    }

    private func openEmbeddedImage(_ src: String, caption: String?, documentHref: String? = nil) async {
        guard viewIfLoaded?.window != nil else { return }
        if let image = await loadEmbeddedImage(from: src, documentHref: documentHref) {
            guard !Task.isCancelled, viewIfLoaded?.window != nil else { return }
            presentImageZoom(image, caption: caption)
        } else {
            presentImageUnavailableAlert()
        }
    }

    private func presentImageUnavailableAlert() {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "无法放大图片", message: "书内图片不可用或过大。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    private func presentImageZoom(_ image: UIImage, caption: String?) {
        guard presentedViewController == nil else { return }
        let viewer = ImageZoomViewController(image: image, caption: caption)
        present(viewer, animated: true)
    }

    private func presentImageGallery(
        items: [EPUBImageGalleryItem],
        initialIndex: Int,
        documentHref: String? = nil
    ) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let viewer = ImageZoomViewController(
            items: items,
            initialIndex: initialIndex,
            imageLoader: { [weak self] src in
                guard let self else { return nil }
                return await self.loadEmbeddedImage(from: src, documentHref: documentHref)
            }
        )
        present(viewer, animated: true)
    }

    private static func image(fromDataURL dataURL: String) -> UIImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let base64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: [.ignoreUnknownCharacters]) else {
            return nil
        }
        return UIImage(data: data)
    }

    private static func plainText(fromHTML html: String) -> String {
        var text = html
        text = text.replacingOccurrences(
            of: "<br\\s*/?>|</p>|</div>|</li>|</h[1-6]>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func handleAddHighlightAction() {
        guard let navigator, let selection = navigator.currentSelection else { return }
        guard let data = try? selection.locator.jsonData() else { return }
        let quote = selection.locator.text.highlight ?? ""
        navigator.clearSelection()
        onSelection(
            ReaderTextSelection(
                locator: .epub(data: data),
                quote: quote,
                txtRangeStart: nil,
                txtRangeEnd: nil,
                pdfRects: nil
            )
        )
    }

    @objc private func handleDictionaryAction() {
        guard let navigator, let selection = navigator.currentSelection else { return }
        let quote = selection.locator.text.highlight ?? ""
        navigator.clearSelection()
        let term = ReaderDictionarySupport.normalizedTerm(from: quote)
        guard !term.isEmpty, presentedViewController == nil else { return }
        present(UIReferenceLibraryViewController(term: term), animated: true)
    }
}
