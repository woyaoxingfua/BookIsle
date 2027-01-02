import Combine
import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit
import WebKit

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

@MainActor
final class EPUBReaderViewController: UIViewController, EPUBNavigatorDelegate, EPUBWebBridgeDelegate {
    private let fileURL: URL
    private let initialLocator: ReadingLocator?
    private let center: ReaderCommandCenter
    private let preferencesMapper: EPUBPreferencesMapper
    private let bridgeCoordinator = EPUBWebBridgeCoordinator()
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
        self.preferencesMapper = EPUBPreferencesMapper(fontManager: fontManager)
        self.onProgress = onProgress
        self.onSelection = onSelection
        self.onToggleChrome = onToggleChrome
        super.init(nibName: nil, bundle: nil)
        bridgeCoordinator.delegate = self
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
                self?.bridgeCoordinator.applyArtworkFitToAll(fill)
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
            bridgeCoordinator.applyCanvasThemeToAll(preferences.theme)
        }
        if previous.chineseConversion != preferences.chineseConversion {
            bridgeCoordinator.applyVariantToAll(preferences.chineseConversion)
            applyHighlights()
        }
        if let navigator {
            if previous.showReaderHeader != preferences.showReaderHeader ||
                previous.showReaderFooter != preferences.showReaderFooter {
                navigator.refreshReadingInsets()
            }
            if previous.customFontID != preferences.customFontID,
               preferencesMapper.needsFontDeclarationReload(
                   isFixedLayout: isFixedLayout,
                   preferences: preferences,
                   typography: center.epubTypography
               )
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

    // MARK: - 打开与安装

    private func openPublication() async {
        do {
            let result = try await EPUBPublicationLoader.open(fileURL: fileURL, initialLocator: initialLocator)
            guard !Task.isCancelled else { return }
            self.publication = result.publication
            center.searchPublication = result.publication
            isFixedLayout = result.isFixedLayout
            center.epubIsFixedLayout = isFixedLayout
            EPUBNavigatorViewController.contentRuleLists = result.contentRuleLists
            await installNavigator(publication: result.publication, at: result.initialLocator)
        } catch is CancellationError {
            return
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func installNavigator(publication: Publication, at location: Locator?) async {
        var config = EPUBNavigatorViewController.Configuration()
        config.fontFamilyDeclarations = preferencesMapper.makeCustomFontDeclarations(isFixedLayout: isFixedLayout)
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
            bridgeCoordinator.resetLoadedWebViews()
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
            let entries = await EPUBPublicationLoader.loadTOC(publication: publication)
            if !Task.isCancelled { center.toc = entries }
        }
        // 首个可见 DOM 元素可能只有 CSS 选择器而没有百分比，替换导航器后等待 Readium 布局回调。
        if !replacing, !Task.isCancelled, self.navigator === navigator,
           let locator = navigator.currentLocation {
            report(locator)
        }
    }

    private func showError(_ message: String) {
        loadingIndicator.stopAnimating()
        loadingIndicator.isHidden = true
        loadingLabel.isHidden = false
        loadingLabel.text = message
    }

    // MARK: - 偏好与划线

    private func makePreferences() -> EPUBPreferences {
        preferencesMapper.makePreferences(
            from: preferences,
            isFixedLayout: isFixedLayout,
            typography: center.epubTypography
        )
    }

    private func applyHighlights() {
        guard let decorator = navigator as? DecorableNavigator else { return }
        let decorations = EPUBPreferencesMapper.makeHighlightDecorations(
            from: center.highlights,
            conversion: preferences.chineseConversion
        )
        decorator.apply(decorations: decorations, in: "highlights")
    }

    // MARK: - 翻页、跳转与进度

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
        // 等待已在 Readium 内部进行的导航完成，并丢弃过期的进度条查询。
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

    // MARK: - EPUBNavigatorDelegate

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

    func navigator(_ navigator: Navigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {}

    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        guard !isFixedLayout else { return nil }
        var inset = view.window?.safeAreaInsets ?? view.safeAreaInsets
        let minimum: CGFloat = view.traitCollection.verticalSizeClass == .compact ? 12 : 16
        inset.top = max(minimum, inset.top + (preferences.showReaderHeader ? 28 : 0))
        inset.bottom = max(minimum, inset.bottom + (preferences.showReaderFooter ? 24 : 0))
        return inset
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

    func navigator(_ navigator: any ViewportObservingNavigator, viewportDidChange viewport: NavigatorViewport?) {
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
        bridgeCoordinator.setupUserScripts(on: userContentController)
    }

    // MARK: - EPUBWebBridgeDelegate

    var bridgeIsFixedLayout: Bool { isFixedLayout }
    var bridgePreferences: ReaderPreferences { preferences }
    var bridgeTypography: EPUBTypography? { center.epubTypography }
    var bridgeArtworkFill: Bool { center.epubArtworkFill }
    var bridgePublication: Publication? { publication }
    var bridgeCustomFontFamilyName: String? {
        preferencesMapper.customFontFamilyName(
            isFixedLayout: isFixedLayout,
            preferences: preferences,
            typography: center.epubTypography
        )
    }

    func bridgeDidUpdateArtworkState(_ active: Bool, for webView: WKWebView) {
        navigator?.updateStandaloneArtwork(active, for: webView)
    }

    func bridgeDidReceiveFootnote(label: String, text: String, runs: [[String: Any]]?) {
        showFootnote(title: label, htmlOrText: text, isHTML: false, runs: runs)
    }

    func bridgeDidReceiveImagePayload(_ body: [String: Any]) {
        handleImageMessage(body)
    }

    // MARK: - 排版刷新

    private func applyTypographyUpdate() {
        guard !isFixedLayout, let navigator else { return }
        if preferencesMapper.needsFontDeclarationReload(
            isFixedLayout: isFixedLayout,
            preferences: preferences,
            typography: center.epubTypography
        ) {
            reloadTypography()
            return
        }
        typographyUpdateTask?.cancel()
        typographyUpdateTask = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let anchor = self.isNavigatorReady ? await navigator.firstVisibleElementLocator() : nil
            guard !Task.isCancelled, self.navigator === navigator else { return }
            let customFont = self.preferencesMapper.customFontFamilyName(
                isFixedLayout: self.isFixedLayout,
                preferences: self.preferences,
                typography: self.center.epubTypography
            )
            await self.bridgeCoordinator.applyRuntimeStyleToAll(
                typography: self.center.epubTypography,
                customFont: customFont
            )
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
        // 作用域样式表或字体声明真正变化时需要新建导航器：复用出版物，并在旧 DOM 销毁前记录元素位置，
        // 无法取得元素位置时退回当前页。
        isNavigatorReady = false
        openTask?.cancel()
        openTask = Task { [weak self, weak previous] in
            guard let previous else { return }
            let element = await previous.firstVisibleElementLocator()
            guard !Task.isCancelled, let self, self.navigator === previous else { return }
            await self.installNavigator(publication: publication, at: element ?? previous.currentLocation)
        }
    }

    // MARK: - 脚注与图片

    private func showFootnote(title: String?, htmlOrText: String, isHTML: Bool, runs: [[String: Any]]? = nil) {
        let plain = isHTML ? EPUBWebBridgeCoordinator.plainText(fromHTML: htmlOrText) : htmlOrText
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
        let clickedImage = (body["dataURL"] as? String).flatMap { EPUBPublicationLoader.image(fromDataURL: $0) }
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

    private func loadEmbeddedImage(from src: String, documentHref: String? = nil) async -> UIImage? {
        let publication = self.publication
        let resolvedDocumentHref = documentHref ?? navigator?.currentLocation?.href.string
        let loaded = await EPUBPublicationLoader.loadEmbeddedImage(
            from: src,
            documentHref: resolvedDocumentHref,
            in: publication
        )
        if src.hasPrefix("data:image/") { return loaded }
        return self.publication === publication ? loaded : nil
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

    // MARK: - 选区操作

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

    // MARK: - 兼容静态转发（供测试与既有调用零改动使用）

    nonisolated static func chapterBoundaries(_ starts: [Double?]) -> [Double] {
        EPUBPublicationLoader.chapterBoundaries(starts)
    }

    nonisolated static func tapAction(
        xFraction: CGFloat,
        preferences: ReaderPreferences,
        isFixedLayout: Bool
    ) -> ReaderTapAction {
        EPUBPreferencesMapper.tapAction(
            xFraction: xFraction,
            preferences: preferences,
            isFixedLayout: isFixedLayout
        )
    }

    nonisolated static func epubFontFamilyName(for face: CustomFontFace) -> String {
        EPUBPreferencesMapper.epubFontFamilyName(for: face)
    }

    nonisolated static func makePreferences(
        from preferences: ReaderPreferences,
        isFixedLayout: Bool,
        customFontFamilyName: String? = nil,
        typography: EPUBTypography? = nil
    ) -> EPUBPreferences {
        EPUBPreferencesMapper.makePreferences(
            from: preferences,
            isFixedLayout: isFixedLayout,
            customFontFamilyName: customFontFamilyName,
            typography: typography
        )
    }

    nonisolated static func sectionPage(_ range: ClosedRange<Double>) -> String? {
        EPUBPreferencesMapper.sectionPage(range)
    }

    static func applyCanvasTheme(_ theme: ReaderTheme, to webView: WKWebView) {
        EPUBWebBridgeCoordinator.applyCanvasTheme(theme, to: webView)
    }

    nonisolated static func resolveEmbeddedImageHref(
        src: String,
        documentHref: String?,
        resourceHrefs: [String]
    ) -> String? {
        EPUBPublicationLoader.resolveEmbeddedImageHref(
            src: src,
            documentHref: documentHref,
            resourceHrefs: resourceHrefs
        )
    }
}
