import Combine
import SwiftUI
import UIKit

// A stationary finger must never become a page tap when UIKit finishes selecting text.
final class TXTPageTap: UITapGestureRecognizer {
    private var down: TimeInterval?
    static func isShortTap(duration: TimeInterval, hasSelection: Bool) -> Bool {
        !hasSelection && duration >= 0 && duration < 0.25
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        down = touches.first?.timestamp
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let down, let up = touches.first?.timestamp,
              Self.isShortTap(duration: up - down, hasSelection: false) else {
            state = .failed
            return
        }
        super.touchesEnded(touches, with: event)
    }
}

struct TXTReaderView: UIViewControllerRepresentable {
    let exitMotion: ReaderExitMotion
    let fileURL: URL
    let chapters: [TXTChapter]
    let blockIndex: TXTBlockIndex?
    let initialLocator: ReadingLocator?
    let preferences: ReaderPreferences
    let center: ReaderCommandCenter
    let chapterConfig: TXTChapterRuleConfig
    let renderRules: [TXTRenderRule]
    let fontManager: CustomFontManager
    var customTheme: CustomReaderTheme? = nil
    var customThemeImage: UIImage? = nil
    let onProgress: (ReadingLocator, Double, String, String) -> Void
    let onSelection: (ReaderTextSelection) -> Void
    let onToggleChrome: () -> Void
    var bookTitle: String = ""
    var chromeVisible: Bool = false

    func makeUIViewController(context: Context) -> TXTReaderViewController {
        let controller = TXTReaderViewController(
            fileURL: fileURL,
            chapters: chapters,
            initialLocator: initialLocator,
            preferences: preferences,
            center: center,
            onProgress: onProgress,
            onSelection: onSelection,
            onToggleChrome: onToggleChrome,
            chapterConfig: chapterConfig,
            renderRules: renderRules,
            fontManager: fontManager,
            blockIndex: blockIndex,
            customTheme: customTheme,
            customThemeImage: customThemeImage,
            bookTitle: bookTitle,
            chromeVisible: chromeVisible
        )
        exitMotion.txtReader = controller
        return controller
    }

    func updateUIViewController(_ controller: TXTReaderViewController, context: Context) {
        controller.update(preferences: preferences, customTheme: customTheme, customThemeImage: customThemeImage)
        controller.updateRules(chapterConfig: chapterConfig, renderRules: renderRules)
        controller.update(chromeVisible: chromeVisible)
        controller.updateCallbacks(
            onProgress: onProgress,
            onSelection: onSelection,
            onToggleChrome: onToggleChrome
        )
    }
}

final class TXTReaderViewController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate, UIScrollViewDelegate, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    static let nativeCurlPanGestureName = "BookIsleNativeCurlPan"

    private struct Page {
        let chapterIndex: Int
        let chapterTitle: String
        let renderedRange: NSRange
        let originalRange: NSRange
    }

    private struct ParagraphInfo {
        let range: NSRange
        let isBlank: Bool
        let isChapterHeading: Bool
    }

    private let fileURL: URL
    private let importedChapters: [TXTChapter]
    private let initialLocator: ReadingLocator?
    private let center: ReaderCommandCenter
    private var fontManager: CustomFontManager?

    private var preferences: ReaderPreferences
    private var customTheme: CustomReaderTheme?
    private var customThemeImage: UIImage?
    private let bookTitle: String
    private var chromeVisible: Bool

    private var activeBackgroundColor: UIColor {
        customTheme?.backgroundUIColor ?? preferences.theme.backgroundColor
    }

    private var activeTextColor: UIColor {
        customTheme?.textUIColor ?? preferences.theme.textColor
    }

    private var activeSecondaryTextColor: UIColor {
        customTheme?.secondaryTextUIColor ?? preferences.theme.secondaryTextColor
    }
    private var chapterConfig: TXTChapterRuleConfig
    private var renderRules: [TXTRenderRule]
    private var onProgress: (ReadingLocator, Double, String, String) -> Void
    private var onSelection: (ReaderTextSelection) -> Void
    private var onToggleChrome: () -> Void

    // Only this reader owns plaintext and its window index, including vault books.
    private var windowRange = NSRange(location: 0, length: 0)
    private var boundaries: [Int: Int] = [:]
    private var renderedCache: [NSRange: SanitizedTXT] = [:]
    private var loadTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var prefetch: Task<Void, Never>?
    private var changingWindow = false
    private var anchorLineDelta: CGFloat?
    private var followsScroll = false
    private var pagingVertically = false
    private var touchBeganAt: CFTimeInterval = 0
    private var selectionDuringTouch = false
    private var scrollRemainder: CGFloat = 0
    private var lastScrollSample: CFTimeInterval = 0
    private var lastSampleY: CGFloat = -.infinity
    private enum WindowTransition {
        case turn(Int)
        case jump
    }
    private var windowTransition: WindowTransition?
    private var pageCache: [Int: NSAttributedString] = [:]
    private var pendingOffset: Int?
    private var indexedConfig: TXTChapterRuleConfig?
    private var windowed = false

    deinit {
        loadTask?.cancel()
        renderTask?.cancel()
        prefetch?.cancel()
        chromeTimer?.invalidate()
        chromeTimer = nil
        NotificationCenter.default.removeObserver(self)
    }
    private let blockIndex: TXTBlockIndex?
    private var source = TXTSource(text: "")
    private var sanitized: SanitizedTXT?
    private var nsRendered = "" as NSString
    private var resolvedChapters: [TXTChapter] = []
    private var pages: [Page] = []
    private var renderedParagraphs: [ParagraphInfo] = []
    private var currentPageIndex = 0
    private var contentRect = CGRect.zero
    private var holdingExitLayout = false
    private var deferredWindow: (() -> Void)?
    private var activeCoverSnapshot: UIView?
    private var activeCoverDimView: UIView?
    private var activeCurlView: TXTPageCurlTransitionView?
    private var activePageAnimator: UIViewPropertyAnimator?
    private var hasPendingPageReport = false
    private var coverAnimationToken = 0
    private var interactivePan: UIPanGestureRecognizer?
    private var dragOriginPageIndex: Int?
    private var dragTargetPageIndex: Int?
    private var dragDelta = 0
    private var dragCrossWindow = false
    private var dragReachEnd = false
    private var isInteractiveDragging = false
    private var lastVerticalSignature = ""
    private var highlights: [Highlight] = []
    private var hasPositioned = false
    private var cancellables = Set<AnyCancellable>()
    private var lastReportedVerticalOffset = -1
    private var crossPageAnchor: NSRange?

    private let pageContainer = UIView()
    private let backgroundImageView = UIImageView()
    private let textView = UITextView(usingTextLayoutManager: false)
    private let pageStatusChrome = TXTPageStatusChromeView()
    private let offscreenPageTextView = UITextView(usingTextLayoutManager: false)
    private let offscreenChromeView = TXTPageStatusChromeView()
    private let measureTextView = UITextView(usingTextLayoutManager: false)
    private let singlePageMeasureView = UITextView(usingTextLayoutManager: false)
    private let verticalTextView = UITextView(usingTextLayoutManager: false)
    private let messageLabel = UILabel()
    private let crossPageHintLabel = UILabel()
    private var curlImageCache: [Int: UIImage] = [:]
    private var curlPVC: UIPageViewController?
    private var curlHarvestedGestures: [UIGestureRecognizer] = []
    private weak var pageTapGesture: TXTPageTap?
    private var isCurlTransitioning = false
    private var isCurlProgrammatic = false
    private var curlTransitionToken = 0
    private var curlWatchdogToken = 0
    private var curlPanStartPageIndex = 0
    private var chromeTimer: Timer?
    private var batteryMonitoringWasEnabled = false
    private var isBatteryMonitoringActive = false
    private var lastBatteryLevel: Float = -1
    private var lastTimeText: String = TXTPageChromeSnapshot.formattedTime()

    init(
        fileURL: URL,
        chapters: [TXTChapter],
        initialLocator: ReadingLocator?,
        preferences: ReaderPreferences,
        center: ReaderCommandCenter,
        onProgress: @escaping (ReadingLocator, Double, String, String) -> Void,
        onSelection: @escaping (ReaderTextSelection) -> Void,
        onToggleChrome: @escaping () -> Void,
        chapterConfig: TXTChapterRuleConfig = .default,
        renderRules: [TXTRenderRule] = [],
        fontManager: CustomFontManager? = nil,
        blockIndex: TXTBlockIndex? = nil,
        customTheme: CustomReaderTheme? = nil,
        customThemeImage: UIImage? = nil,
        bookTitle: String = "",
        chromeVisible: Bool = false
    ) {
        self.fileURL = fileURL
        self.blockIndex = blockIndex
        self.customTheme = customTheme
        self.customThemeImage = customThemeImage
        self.bookTitle = bookTitle
        self.chromeVisible = chromeVisible
        self.importedChapters = chapters
        self.initialLocator = initialLocator
        self.preferences = preferences.clamped()
        self.center = center
        self.onProgress = onProgress
        self.onSelection = onSelection
        self.onToggleChrome = onToggleChrome
        self.chapterConfig = chapterConfig.clamped()
        self.renderRules = renderRules
        self.fontManager = fontManager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = activeBackgroundColor
        pageContainer.isOpaque = true
        pageContainer.backgroundColor = activeBackgroundColor
        backgroundImageView.contentMode = .scaleAspectFill
        backgroundImageView.clipsToBounds = true
        backgroundImageView.isUserInteractionEnabled = false
        backgroundImageView.frame = pageContainer.bounds
        backgroundImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        applyCustomBackgroundImage()
        pageContainer.addSubview(backgroundImageView)
        view.addSubview(verticalTextView)
        view.addSubview(pageContainer)

        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center
        messageLabel.font = .systemFont(ofSize: 16)
        messageLabel.textColor = preferences.theme.secondaryTextColor
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
        ])

        crossPageHintLabel.translatesAutoresizingMaskIntoConstraints = false
        crossPageHintLabel.font = .systemFont(ofSize: 12, weight: .medium)
        crossPageHintLabel.textColor = .white
        crossPageHintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        crossPageHintLabel.layer.cornerRadius = 12
        crossPageHintLabel.layer.masksToBounds = true
        crossPageHintLabel.numberOfLines = 0
        crossPageHintLabel.textAlignment = .center
        crossPageHintLabel.isHidden = true
        view.addSubview(crossPageHintLabel)
        NSLayoutConstraint.activate([
            crossPageHintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            crossPageHintLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 74),
            crossPageHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            crossPageHintLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
        ])

        configureTextView(textView, scrollEnabled: false)
        pageContainer.addSubview(textView)
        pageStatusChrome.isHidden = true
        pageContainer.addSubview(pageStatusChrome)
        // 离屏测量视图与显示视图共享相同的 TextKit 1 与字体替换管线，避免分页行高失配。
        configureTextView(measureTextView, scrollEnabled: false)
        configureTextView(singlePageMeasureView, scrollEnabled: false)
        configureTextView(offscreenPageTextView, scrollEnabled: false)
        configureTextView(verticalTextView, scrollEnabled: true)
        verticalTextView.isHidden = true
        verticalTextView.delegate = self

        let tap = TXTPageTap(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        pageContainer.addGestureRecognizer(tap)
        pageTapGesture = tap

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        swipeLeft.cancelsTouchesInView = false
        swipeLeft.delegate = self
        pageContainer.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        swipeRight.cancelsTouchesInView = false
        swipeRight.delegate = self
        pageContainer.addGestureRecognizer(swipeRight)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleInteractivePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        pageContainer.addGestureRecognizer(pan)
        tap.require(toFail: pan)
        interactivePan = pan

        let verticalTap = TXTPageTap(target: self, action: #selector(handleVerticalTap(_:)))
        verticalTap.cancelsTouchesInView = false
        verticalTap.delegate = self
        verticalTextView.addGestureRecognizer(verticalTap)

        highlights = center.highlights
        center.$highlights
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                guard let self else { return }
                self.pageCache.removeAll()
                self.curlImageCache.removeAll()
                self.highlights = value
                if self.preferences.pageTurnMode == .verticalScroll {
                    let anchor = self.hasPositioned ? self.currentOriginalOffset() : nil
                    self.buildVerticalText(anchorOriginal: anchor, resetSelection: false)
                } else {
                    self.renderCurrentPage(resetSelection: false)
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(self, selector: #selector(capturePosition),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleDeviceBatteryLevelDidChange),
            name: UIDevice.batteryLevelDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppDidBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleAppWillResignActive(_:)),
            name: UIApplication.willResignActiveNotification, object: nil)
        center.jumpHandler = { [weak self] locator in
            self?.jump(to: locator)
        }
        center.jumpToProgressionHandler = { [weak self] fraction in
            guard let self, self.source.length > 0 else { return }
            let clamped = min(max(fraction, 0), 1)
            let target = min(max(Int((clamped * Double(self.source.length)).rounded()), 0), self.source.length - 1)
            let chapter = self.resolvedChapters.last(where: { $0.startUTF16 <= target }) ?? self.resolvedChapters.first
            let chapterIndex = chapter?.index ?? 0
            let chapterOffset = max(0, target - (chapter?.startUTF16 ?? 0))
            self.jump(to: .txt(TXTLocator(
                chapterIndex: chapterIndex,
                utf16Offset: chapterOffset,
                progression: clamped,
                absoluteUTF16: target
            )))
        }
        center.stepPageHandler = { [weak self] delta in
            self?.stepPage(by: delta) ?? false
        }
        center.smoothScrollHandler = { [weak self] points in
            guard let self, self.preferences.pageTurnMode == .verticalScroll, points > 0 else { return false }
            let scroll = self.verticalTextView
            guard scroll.selectedRange.length == 0 else { return false }
            if scroll.isTracking || scroll.isDragging || scroll.isDecelerating || self.pagingVertically {
                self.scrollRemainder = 0
                return true
            }
            let adjusted = self.verticalTextView.adjustedContentInset
            let minY = -adjusted.top
            let maxY = max(minY, self.verticalTextView.contentSize.height - self.verticalTextView.bounds.height + adjusted.bottom)
            let currentY = self.verticalTextView.contentOffset.y
            guard currentY < maxY - 2 else {
                if self.windowed && NSMaxRange(self.windowRange) < self.source.length {
                    if self.pendingOffset == nil {
                        self.shiftWindowIfNeeded(top: max(NSMaxRange(self.windowRange) - 1, 0))
                    }
                    return true
                }
                self.center.onReachBookEnd?()
                return false
            }
            // UIKit rounds offsets to device pixels. Carry the rounding error to the next frame.
            let desired = min(maxY, currentY + points + self.scrollRemainder)
            let windowBefore = self.windowRange
            scroll.setContentOffset(CGPoint(x: 0, y: desired), animated: false)
            self.scrollRemainder = windowBefore == self.windowRange ? min(1, max(-1, desired - scroll.contentOffset.y)) : 0
            return true
        }

        loadDocument()
    }

    private func configureTextView(_ view: UITextView, scrollEnabled: Bool) {
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = scrollEnabled
        view.contentInsetAdjustmentBehavior = .never
        view.clipsToBounds = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.maximumNumberOfLines = 0
        view.textContainer.lineBreakMode = .byWordWrapping
        view.layoutManager.usesFontLeading = true
        if !scrollEnabled {
            // 禁止容器高度截断字形，防止段末不可见的 paragraphSpacing 导致整行被丢弃。
            view.textContainer.widthTracksTextView = false
            view.textContainer.heightTracksTextView = false
        }
        view.adjustsFontForContentSizeCategory = false
        view.dataDetectorTypes = []
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.spellCheckingType = .no
        view.delegate = self
    }

    // A transformed SwiftUI parent can change the reported safe area even
    // when the screen never changed size. Keep real text geometry untouched
    // until the spring has completely returned to the original transform.
    func holdLayoutForExit() {
        guard !holdingExitLayout else { return }
        capturePosition()
        cancelCoverTransitionIfNeeded()
        holdingExitLayout = true
        updateNativeCurlGestureEnabled()
        #if DEBUG
        debugExitLayoutPasses = 0
        debugExitProgressReports = 0
        debugDeferredExitLayouts = 0
        #endif
    }

    func resumeLayoutAfterExit() {
        guard holdingExitLayout else { return }
        holdingExitLayout = false
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-readerExitMetrics") {
            print("TXT exit: deferred=\(debugDeferredExitLayouts) reloads=\(debugExitLayoutPasses) reports=\(debugExitProgressReports)")
        }
        #endif
        if let pending = deferredWindow {
            deferredWindow = nil
            pending()
        }
        // Also handles genuine changes (e.g. rotation) which happened while
        // dragging. A normal rebound compares equal and does no TextKit work.
        viewIfLoaded?.setNeedsLayout()
        updateNativeCurlGestureEnabled()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        beginChromeUpdates()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncNativeCurlController()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopChromeUpdates()
        capturePosition()
    }

    private func beginChromeUpdates() {
        guard isViewLoaded else { return }
        if !isBatteryMonitoringActive {
            batteryMonitoringWasEnabled = UIDevice.current.isBatteryMonitoringEnabled
            isBatteryMonitoringActive = true
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        chromeTimer?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.refreshChromeStatus()
        }
        RunLoop.main.add(timer, forMode: .common)
        chromeTimer = timer
        refreshChromeStatus()
    }

    private func stopChromeUpdates() {
        chromeTimer?.invalidate()
        chromeTimer = nil
        guard isBatteryMonitoringActive else { return }
        isBatteryMonitoringActive = false
        if !batteryMonitoringWasEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = false
        }
    }

    private func refreshChromeStatus() {
        guard isViewLoaded else { return }
        let level = UIDevice.current.batteryLevel
        let newTime = TXTPageChromeSnapshot.formattedTime()
        let oldPercent = TXTPageChromeSnapshot.batteryPercent(for: lastBatteryLevel)
        let newPercent = TXTPageChromeSnapshot.batteryPercent(for: level)
        let changed = newTime != lastTimeText || newPercent != oldPercent
        lastBatteryLevel = level
        lastTimeText = newTime
        guard changed else { return }
        curlImageCache.removeAll()
        updateCurrentPageStatusChrome()
    }

    @objc private func handleDeviceBatteryLevelDidChange() {
        guard isBatteryMonitoringActive else { return }
        refreshChromeStatus()
    }

    @objc private func handleAppDidBecomeActive(_ notification: Notification) {
        beginChromeUpdates()
    }

    @objc private func handleAppWillResignActive(_ notification: Notification) {
        stopChromeUpdates()
    }

    @objc private func capturePosition() {
        guard !holdingExitLayout else { return }
        if preferences.pageTurnMode == .verticalScroll {
            reportVerticalProgress(force: true)
        } else if !isInteractiveDragging {
            flushPendingPageReportIfNeeded()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if holdingExitLayout {
            #if DEBUG
            debugDeferredExitLayouts += 1
            #endif
            return
        }
        guard source.length > 0, sanitized != nil else { return }
        let changed = updateContentRect()
        if changed || !hasPositioned {
            let anchor = hasPositioned ? currentOriginalOffset() : nil
            reloadCurrentLayout(anchorOriginal: anchor, resetSelection: false)
        }
        updateCurrentPageStatusChrome()
        syncNativeCurlController()
    }

    private func applyCustomBackgroundImage() {
        curlImageCache.removeAll()
        if let theme = customTheme, let image = customThemeImage {
            backgroundImageView.image = image
            backgroundImageView.alpha = CGFloat(min(max(theme.backgroundImageOpacity, 0.1), 1.0))
            backgroundImageView.isHidden = false
        } else {
            backgroundImageView.image = nil
            backgroundImageView.isHidden = true
        }
    }

    func update(preferences newPreferences: ReaderPreferences, customTheme newCustomTheme: CustomReaderTheme? = nil, customThemeImage newImage: UIImage? = nil) {
        let clamped = newPreferences.clamped()
        let themeChanged = newCustomTheme != customTheme || ((newImage == nil) != (customThemeImage == nil))
        guard (clamped != preferences || themeChanged), isViewLoaded else { return }
        let anchor = hasPositioned && source.length > 0 ? currentOriginalOffset() : nil
        let rerender = preferences.chineseConversion != clamped.chineseConversion
            || preferences.pageTurnMode != clamped.pageTurnMode
        preferences = clamped
        customTheme = newCustomTheme
        customThemeImage = newImage
        cancelCoverTransitionIfNeeded()
        curlImageCache.removeAll()
        view.backgroundColor = activeBackgroundColor
        pageContainer.backgroundColor = activeBackgroundColor
        pageContainer.isOpaque = true
        applyCustomBackgroundImage()
        messageLabel.textColor = activeSecondaryTextColor
        guard source.length > 0 else {
            updateCurrentPageStatusChrome()
            syncNativeCurlController()
            return
        }
        _ = updateContentRect()
        if rerender {
            rebuildDocument(anchorOriginal: anchor, resetSelection: false)
        } else {
            reloadCurrentLayout(anchorOriginal: anchor, resetSelection: false)
        }
        updateCurrentPageStatusChrome()
    }

    func update(chromeVisible newValue: Bool) {
        guard newValue != chromeVisible else { return }
        chromeVisible = newValue
        curlImageCache.removeAll()
        guard isViewLoaded else { return }
        updateCurrentPageStatusChrome()
        updateNativeCurlGestureEnabled()
    }

    func updateRules(chapterConfig newChapterConfig: TXTChapterRuleConfig, renderRules newRenderRules: [TXTRenderRule]) {
        let clampedConfig = newChapterConfig.clamped()
        guard clampedConfig != chapterConfig || newRenderRules != renderRules, isViewLoaded else { return }
        let anchor = hasPositioned && source.length > 0 ? currentOriginalOffset() : nil
        chapterConfig = clampedConfig
        renderRules = newRenderRules
        guard source.length > 0 else { return }
        rebuildDocument(anchorOriginal: anchor, resetSelection: false)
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

    // MARK: - Document

    private func loadDocument() {
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        windowed = size > 96 * 1024
        if windowed {
            messageLabel.text = "正在打开…"
            let url = fileURL
            let index = blockIndex
            loadTask = Task { [weak self] in
                do {
                    let source = try await Task.detached(priority: .userInitiated) {
                        try TXTSource(url: url, index: index)
                    }.value
                    guard !Task.isCancelled else { return }
                    self?.install(source)
                } catch { self?.showError(error) }
            }
        } else {
            do { install(try TXTSource(url: fileURL, index: nil)) }
            catch { showError(error) }
        }
    }

    private func showError(_ error: Error) {
        textView.isHidden = true
        verticalTextView.isHidden = true
        messageLabel.isHidden = false
        messageLabel.text = "无法打开 TXT：\(error.localizedDescription)"
    }

    private func install(_ source: TXTSource) {
        self.source = source
        _ = updateContentRect()
        rebuildDocument(anchorOriginal: nil, resetSelection: true)
        view.setNeedsLayout()
    }

    private func installChapters(_ chapters: [TXTChapter]) {
        indexedConfig = chapterConfig
        let originalLength = source.length
        resolvedChapters = chapters.filter { $0.startUTF16 < originalLength }
        if resolvedChapters.isEmpty {
            resolvedChapters = [TXTChapter(index: 0, title: "全文", startUTF16: 0, lengthUTF16: originalLength)]
        }
        let total = Double(max(originalLength, 1))
        center.toc = resolvedChapters.map { chapter in
            TOCEntry(
                id: "txt-\(chapter.index)",
                title: chapter.title,
                depth: 0,
                locator: .txt(
                    TXTLocator(
                        chapterIndex: chapter.index,
                        utf16Offset: 0,
                        progression: Double(chapter.startUTF16) / total,
                        absoluteUTF16: chapter.startUTF16
                    )
                )
            )
        }
    }

    private func rebuildDocument(anchorOriginal: Int?, resetSelection: Bool) {
        renderTask?.cancel()
        prefetch?.cancel()
        renderedCache.removeAll()
        let config = chapterConfig
        if indexedConfig != config {
            if indexedConfig == nil && config.isDefault && !importedChapters.isEmpty {
                installChapters(importedChapters)
            } else if windowed {
                let document = self.source
                renderTask = Task { [weak self] in
                    let chapters = await Task.detached(priority: .userInitiated) {
                        TXTChapterDetector.detect(in: document.fullText, config: config).chapters
                    }.value
                    guard !Task.isCancelled, let self else { return }
                    self.installChapters(chapters)
                    self.display(at: anchorOriginal ?? self.initialOffset, reset: resetSelection)
                }
                return
            } else {
                installChapters(TXTChapterDetector.detect(in: source.fullText, config: config).chapters)
            }
        }
        display(at: anchorOriginal ?? initialOffset, reset: resetSelection)
    }

    private var initialOffset: Int {
        initialLocator.flatMap(globalOriginalOffset) ?? 0
    }

    // A deterministic cut shared by both neighbours, preferably after a paragraph.
    private func boundary(_ index: Int) -> Int {
        if let cached = boundaries[index] { return cached }
        let mark = index * 4096
        guard mark > 0 else { return 0 }
        guard mark < source.length else { return source.length }
        let cut = source.fallbackCut(at: mark)
        boundaries[index] = cut
        return cut
    }

    private func range(around offset: Int) -> NSRange {
        guard windowed else { return NSRange(location: 0, length: source.length) }
        let overlap = preferences.pageTurnMode == .verticalScroll ? 1 : 0
        if let index = source.index {
            let block = index.block(at: offset)
            let start = index.cuts[max(0, block - overlap)].utf16
            let end = index.cuts[min(index.cuts.count - 1, block + overlap + 1)].utf16
            return NSRange(location: start, length: end - start)
        }
        var index = offset / 4096
        while boundary(index + 1) <= offset { index += 1 }
        let start = boundary(index - overlap)
        return NSRange(location: start, length: boundary(index + 1 + overlap) - start)
    }

    private func extendTailWindowIfNeeded(at index: Int, anchor: Int, resetSelection: Bool, transition: WindowTransition?) -> Bool {
        guard windowed,
              preferences.pageTurnMode != .verticalScroll,
              pendingOffset == nil,
              pages.indices.contains(index),
              index == pages.count - 1,
              NSMaxRange(windowRange) < source.length
        else { return false }

        let windowEnd = NSMaxRange(windowRange)
        let pageStart = pages[index].originalRange.location
        let chapterEnd: Int
        if let chapter = resolvedChapters.last(where: { $0.startUTF16 <= pageStart }) {
            chapterEnd = chapter.startUTF16 + chapter.lengthUTF16
        } else if let firstChapter = resolvedChapters.first {
            chapterEnd = firstChapter.startUTF16
        } else {
            chapterEnd = source.length
        }
        // A short page at a real chapter boundary is intentional. Only extend
        // when this chapter still has original text in the next storage block.
        guard chapterEnd > windowEnd else { return false }

        let safeAnchor = min(max(anchor, windowRange.location), windowEnd - 1)
        let base = range(around: safeAnchor)
        let following = range(around: windowEnd)
        let start = max(windowRange.location, base.location)
        let end = max(windowEnd, NSMaxRange(following))
        let extended = NSRange(location: start, length: end - start)
        guard extended != windowRange,
              extended.length > 0,
              NSLocationInRange(safeAnchor, extended)
        else { return false }

        display(at: safeAnchor, reset: resetSelection, transition: transition, requestedRange: extended)
        return true
    }

    private func display(
        at offset: Int,
        reset: Bool,
        direction: Int = 1,
        followingScroll: Bool = false,
        transition: WindowTransition? = nil,
        requestedRange: NSRange? = nil
    ) {
        windowTransition = transition
        followsScroll = followingScroll
        guard offset >= 0, offset < source.length else { return }
        let slice = requestedRange ?? range(around: offset)
        renderTask?.cancel()
        deferredWindow = nil
        pendingOffset = offset
        if let cached = renderedCache[slice] {
            apply(cached, slice: slice, offset: offset, reset: reset, direction: direction)
            return
        }
        let document = self.source
        let rules = renderRules
        let mode = preferences.chineseConversion
        if !windowed {
            apply(TXTRenderSanitizer.sanitize(text: document.substring(with: slice), rules: rules, conversion: mode),
                  slice: slice, offset: offset, reset: reset, direction: direction)
            return
        }
        renderTask = Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) {
                TXTRenderSanitizer.sanitize(text: document.substring(with: slice), rules: rules, conversion: mode)
            }.value
            guard !Task.isCancelled else { return }
            self?.apply(rendered, slice: slice, offset: offset, reset: reset, direction: direction)
        }
    }

    private func apply(_ rendered: SanitizedTXT, slice: NSRange, offset: Int, reset: Bool, direction: Int) {
        if holdingExitLayout {
            deferredWindow = { [weak self] in
                self?.apply(rendered, slice: slice, offset: offset, reset: reset, direction: direction)
            }
            return
        }
        pendingOffset = nil
        var anchor = offset
        if followsScroll {
            followsScroll = false
            // Re-read both coordinates together after background rendering. A reversal
            // or new text selection supersedes the outstanding window request.
            guard preferences.pageTurnMode == .verticalScroll, verticalTextView.selectedRange.length == 0,
                  let live = currentOriginalOffset(), NSLocationInRange(live, slice),
                  range(around: live) == slice else {
                if let live = currentOriginalOffset() { shiftWindowIfNeeded(top: live) }
                return
            }
            anchor = live
            let lm = verticalTextView.layoutManager
            if nsRendered.length > 0, lm.numberOfGlyphs > 0 {
                let safeChar = min(max(visibleRenderedRange().location, 0), nsRendered.length - 1)
                let glyph = lm.glyphIndexForCharacter(at: safeChar)
                if glyph < lm.numberOfGlyphs {
                    let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    anchorLineDelta = verticalTextView.contentOffset.y - line.minY
                }
            }
        }
        defer { anchorLineDelta = nil }
        let next = direction > 0 ? NSMaxRange(slice) : slice.location - 1
        let hasNext = next >= 0 && next < source.length
        if rendered.renderedText.isEmpty && hasNext {
            display(at: next, reset: reset, direction: direction, transition: windowTransition)
            return
        }
        changingWindow = true
        pagingVertically = false
        defer { changingWindow = false }
        messageLabel.isHidden = true
        windowRange = slice
        sanitized = rendered
        nsRendered = rendered.renderedText as NSString
        renderedParagraphs = buildParagraphInfos(in: rendered.renderedText, sanitized: rendered)
        _ = updateContentRect()
        reloadCurrentLayout(anchorOriginal: anchor, resetSelection: reset)
        guard windowed else { return }
        if renderedCache.count >= 4 { renderedCache.removeAll() }
        renderedCache[slice] = rendered
        prefetch?.cancel()
        let vertical = preferences.pageTurnMode == .verticalScroll
        let edge = direction > 0 ? NSMaxRange(slice) - 1 : slice.location
        guard hasNext else { return }
        let adjacent = range(around: vertical ? edge : next)
        guard renderedCache[adjacent] == nil else { return }
        let document = self.source
        let rules = renderRules
        let mode = preferences.chineseConversion
        prefetch = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                TXTRenderSanitizer.sanitize(text: document.substring(with: adjacent), rules: rules, conversion: mode)
            }.value
            guard !Task.isCancelled else { return }
            self?.renderedCache[adjacent] = result
        }
    }

    private var visibleChapters: ArraySlice<TXTChapter> {
        var low = 0, high = resolvedChapters.count
        while low < high {
            let mid = (low + high) / 2
            if resolvedChapters[mid].startUTF16 <= windowRange.location { low = mid + 1 }
            else { high = mid }
        }
        return resolvedChapters[max(0, low - 1)...].prefix { $0.startUTF16 < NSMaxRange(windowRange) }
    }

    private func localRange(_ global: NSRange) -> NSRange {
        let clipped = NSIntersectionRange(global, windowRange)
        guard clipped.length > 0 else { return NSRange(location: 0, length: 0) }
        return NSRange(location: clipped.location - windowRange.location, length: clipped.length)
    }

    private func sanitizedHeadingTitles() -> Set<String> {
        var titles = Set<String>()
        for chapter in visibleChapters {
            let rendered = TXTRenderSanitizer.sanitize(
                text: chapter.title,
                rules: renderRules,
                conversion: preferences.chineseConversion
            ).renderedText
            let trimmed = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                titles.insert(trimmed)
            }
        }
        return titles
    }

    private func buildParagraphInfos(in renderedText: String, sanitized: SanitizedTXT) -> [ParagraphInfo] {
        let ns = renderedText as NSString
        guard ns.length > 0 else { return [] }
        let chapterTitles = sanitizedHeadingTitles()
        var result: [ParagraphInfo] = []
        var cursor = 0
        while cursor < ns.length {
            let remaining = NSRange(location: cursor, length: ns.length - cursor)
            let newlineRange = ns.range(of: "\n", options: [], range: remaining)
            let contentEnd = newlineRange.location == NSNotFound ? ns.length : newlineRange.location
            let paragraphEnd = newlineRange.location == NSNotFound ? ns.length : NSMaxRange(newlineRange)
            let contentRange = NSRange(location: cursor, length: contentEnd - cursor)
            let trimmed = ns.substring(with: contentRange)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(
                ParagraphInfo(
                    range: NSRange(location: cursor, length: paragraphEnd - cursor),
                    isBlank: trimmed.isEmpty,
                    isChapterHeading: !trimmed.isEmpty && chapterTitles.contains(trimmed)
                )
            )
            cursor = paragraphEnd
        }
        return result
    }

    private func updateContentRect() -> Bool {
        let insets = view.safeAreaInsets
        let horizontal = CGFloat(preferences.horizontalPadding)
        let top = insets.top + (preferences.showReaderHeader ? 34 : 12)
        let bottom = insets.bottom + (preferences.showReaderFooter ? 30 : 12)
        if preferences.pageTurnMode == .verticalScroll {
            let width = max(view.bounds.width, 1)
            let visibleHeight = max(view.bounds.height - top - bottom, 1)
            let signature = "\(width)-\(visibleHeight)-\(top)-\(bottom)-\(horizontal)"
            let changed = signature != lastVerticalSignature
            lastVerticalSignature = signature
            if changed {
                // 将滚动视图本身裁切在页眉与页脚之间的安全净空区，防止正文滚入状态栏/页眉/页脚下方重叠。
                verticalTextView.frame = CGRect(x: 0, y: top, width: width, height: visibleHeight)
                verticalTextView.textContainerInset = UIEdgeInsets(top: 0, left: horizontal, bottom: 0, right: horizontal)
            }
            pageContainer.isHidden = true
            verticalTextView.isHidden = false
            return changed
        }
        verticalTextView.isHidden = true
        pageContainer.isHidden = false
        let width = view.bounds.width - horizontal * 2
        let height = view.bounds.height - top - bottom
        guard width > 40, height > 80 else { return false }
        let newRect = CGRect(x: horizontal, y: top, width: floor(width), height: floor(height))
        let changed = newRect != contentRect
        contentRect = newRect
        // 不能通过 frame 判断容器尺寸：pageContainer 在拖动或翻页动画中带有 transform，
        // 此时 frame 是变换后的外接矩形，直接赋值为 view.bounds 会改写 center 并破坏跟手位置。
        let sizeChanged = pageContainer.bounds.size != view.bounds.size
        if sizeChanged {
            // 横竖屏旋转等尺寸变化发生时，先结束正在进行的跟手/过渡动画，避免旧 transform 错位。
            if isInteractiveDragging || activePageAnimator != nil {
                cancelCoverTransitionIfNeeded()
            }
            if !isInteractiveDragging, activePageAnimator == nil, pageContainer.transform == .identity {
                pageContainer.bounds = CGRect(origin: .zero, size: view.bounds.size)
                pageContainer.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            }
        } else if !isInteractiveDragging, activePageAnimator == nil, pageContainer.transform == .identity {
            // 尺寸未变时仅在安全状态下校正中心，绝不触碰正在拖动或动画中的容器。
            let targetCenter = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            if pageContainer.center != targetCenter {
                pageContainer.center = targetCenter
            }
        }
        // 拖动/翻页动画期间保持子视图与 pageContainer 的相对布局，避免打断 transform。
        let layoutIsSafe = !isInteractiveDragging
            && activePageAnimator == nil
            && pageContainer.transform == .identity
            && pageContainer.bounds.size == view.bounds.size
        if layoutIsSafe {
            backgroundImageView.frame = pageContainer.bounds
            pageStatusChrome.frame = pageContainer.bounds
            textView.frame = contentRect
            textView.textContainer.size = CGSize(width: contentRect.width, height: CGFloat.greatestFiniteMagnitude)
        }
        let containerChanged = sizeChanged
        if changed || containerChanged {
            curlImageCache.removeAll()
            updateCurrentPageStatusChrome()
        }
        return changed
    }

    func chromeInfo(forPageIndex index: Int) -> TXTPageChromeSnapshot {
        let originalLength = max(source.length, 1)
        let page = pages.indices.contains(index) ? pages[index] : nil
        let chapterTitle = page?.chapterTitle ?? ""
        let title = chapterTitle.isEmpty ? (bookTitle.isEmpty ? "正文" : bookTitle) : chapterTitle
        let progression: Double
        if let page {
            if index == pages.count - 1 && NSMaxRange(windowRange) == originalLength {
                progression = 1.0
            } else {
                progression = Double(page.originalRange.location) / Double(originalLength)
            }
        } else {
            progression = 0
        }
        let clamped = min(max(progression, 0), 1)
        let progressionText = "\(Int((clamped * 100).rounded()))%"
        let batteryPercent = TXTPageChromeSnapshot.batteryPercent(for: lastBatteryLevel)
        let batterySymbolName = lastBatteryLevel >= 0
            ? TXTPageChromeSnapshot.batterySymbolName(for: lastBatteryLevel)
            : nil
        return TXTPageChromeSnapshot(
            title: title,
            progressionText: progressionText,
            timeText: lastTimeText,
            batteryPercent: batteryPercent,
            batterySymbolName: batterySymbolName,
            showHeader: chromeVisible ? false : preferences.showReaderHeader,
            showFooter: chromeVisible ? false : preferences.showReaderFooter,
            horizontalPadding: CGFloat(preferences.horizontalPadding),
            safeAreaInsets: isViewLoaded ? view.safeAreaInsets : .zero,
            secondaryColor: activeSecondaryTextColor
        )
    }

    func updateCurrentPageStatusChrome() {
        guard isViewLoaded else { return }
        guard preferences.pageTurnMode != .verticalScroll, pages.indices.contains(currentPageIndex) else {
            pageStatusChrome.isHidden = true
            return
        }
        pageStatusChrome.apply(chromeInfo(forPageIndex: currentPageIndex), bounds: pageContainer.bounds)
        pageStatusChrome.isHidden = false
    }

    private func currentOriginalOffset() -> Int? {
        guard let sanitized, source.length > 0 else { return nil }
        if preferences.pageTurnMode == .verticalScroll {
            let renderedOffset = visibleRenderedRange().location
            return mappedOriginalOffset(renderedOffset: renderedOffset, sanitized: sanitized)
        }
        guard pages.indices.contains(currentPageIndex) else { return nil }
        return pages[currentPageIndex].originalRange.location
    }

    private func mappedOriginalOffset(renderedOffset: Int, sanitized: SanitizedTXT) -> Int {
        let originalLength = sanitized.originalLength
        guard originalLength > 0 else { return 0 }
        let clamped = min(max(renderedOffset, 0), max(sanitized.originalMap.count - 1, 0))
        let mapped = sanitized.originalMap.indices.contains(clamped) ? sanitized.originalMap[clamped] : 0
        return windowRange.location + min(max(mapped, 0), originalLength - 1)
    }

    private func reloadCurrentLayout(anchorOriginal: Int?, resetSelection: Bool) {
        guard let sanitized else { return }
        curlImageCache.removeAll()
        #if DEBUG
        if holdingExitLayout { debugExitLayoutPasses += 1 }
        #endif
        if preferences.pageTurnMode == .verticalScroll {
            pages = []
            buildVerticalText(anchorOriginal: anchorOriginal, resetSelection: resetSelection)
            hasPositioned = true
            updateCurrentPageStatusChrome()
            syncNativeCurlForCurrentPage()
        } else {
            guard contentRect.width > 20, contentRect.height > 20 else { return }
            pageCache.removeAll(keepingCapacity: true)
            let rebuilt = buildPages(sanitized: sanitized)
            guard !rebuilt.isEmpty else {
                pages = []
                messageLabel.isHidden = false
                if sanitized.renderedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !renderRules.isEmpty {
                    messageLabel.text = "当前内容已被净化规则隐藏，可翻页或调整净化规则。"
                } else {
                    messageLabel.text = "当前页面尺寸过小，无法排版。"
                }
                updateCurrentPageStatusChrome()
                syncNativeCurlForCurrentPage()
                return
            }
            messageLabel.isHidden = true
            pages = rebuilt
            var targetOffset = anchorOriginal
            if targetOffset == nil, !hasPositioned, let initialLocator {
                targetOffset = globalOriginalOffset(for: initialLocator)
            }
            hasPositioned = true
            currentPageIndex = pageIndex(forOriginalOffset: targetOffset ?? 0)
            let visibleAnchor = targetOffset ?? pages[currentPageIndex].originalRange.location
            if extendTailWindowIfNeeded(
                at: currentPageIndex,
                anchor: visibleAnchor,
                resetSelection: resetSelection,
                transition: windowTransition
            ) {
                syncNativeCurlForCurrentPage()
                updateCurrentPageStatusChrome()
                return
            }
            let transition = windowTransition
            windowTransition = nil
            switch transition {
            case .turn(let direction):
                animateTurn(to: currentPageIndex, delta: direction)
            case .jump:
                renderJump()
            case nil:
                renderCurrentPage(resetSelection: resetSelection)
                reportCurrentPage()
            }
            syncNativeCurlForCurrentPage()
            updateCurrentPageStatusChrome()
        }
    }

    private func buildPages(sanitized: SanitizedTXT) -> [Page] {
        guard !resolvedChapters.isEmpty else { return [] }
        let width = contentRect.width
        let height = contentRect.height
        let originalLength = source.length
        var result: [Page] = []

        measureTextView.textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        singlePageMeasureView.textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        defer {
            measureTextView.attributedText = nil
            singlePageMeasureView.attributedText = nil
        }

        func singlePageOverflows(rendered: NSRange) -> Bool {
            let pageAttr = makeAttributedString(
                renderedRange: rendered,
                applyHighlights: false,
                sanitized: sanitized
            )
            singlePageMeasureView.attributedText = pageAttr
            let lm = singlePageMeasureView.layoutManager
            lm.ensureLayout(for: singlePageMeasureView.textContainer)
            let count = lm.numberOfGlyphs
            guard count > 0 else { return false }
            let firstRect = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let lastRect = lm.lineFragmentRect(forGlyphAt: count - 1, effectiveRange: nil)
            let lastUsed = lm.lineFragmentUsedRect(forGlyphAt: count - 1, effectiveRange: nil)
            let visualBottom = max(lastUsed.maxY, lastRect.minY + lastUsed.height) - firstRect.minY
            return visualBottom > height - 0.5
        }

        func paginate(originalRange: NSRange, chapterIndex: Int, chapterTitle: String, skipWhitespaceOnly: Bool) {
            guard originalRange.length > 0 else { return }
            let renderedRange = sanitized.renderedRange(forOriginal: originalRange)
            guard renderedRange.length > 0, renderedRange.location < nsRendered.length else { return }
            let safeRenderedRange = NSRange(
                location: renderedRange.location,
                length: min(renderedRange.length, nsRendered.length - renderedRange.location)
            )
            if skipWhitespaceOnly {
                let textSlice = nsRendered.substring(with: safeRenderedRange)
                guard !textSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            }
            let attributed = makeAttributedString(
                renderedRange: safeRenderedRange,
                applyHighlights: false,
                sanitized: sanitized
            )
            // 使用离屏 UITextView 触发与实际显示完全一致的字体替换与 TextKit 1 排版。
            measureTextView.attributedText = attributed
            let layoutManager = measureTextView.layoutManager
            layoutManager.ensureLayout(for: measureTextView.textContainer)

            let glyphCount = layoutManager.numberOfGlyphs
            guard glyphCount > 0 else { return }

            var pageGlyphStart = 0
            var lastLineStartGlyph = 0
            var pageTop: CGFloat?
            var glyph = 0

            @discardableResult
            func emitPage(glyphEnd: Int, fallbackGlyphEnd: Int?) -> Int {
                guard glyphEnd > pageGlyphStart else { return glyphEnd }
                var chosenEnd = glyphEnd
                var charRange = layoutManager.characterRange(
                    forGlyphRange: NSRange(location: pageGlyphStart, length: chosenEnd - pageGlyphStart),
                    actualGlyphRange: nil
                )
                guard charRange.length > 0 else { return chosenEnd }
                var rendered = NSRange(
                    location: safeRenderedRange.location + charRange.location,
                    length: charRange.length
                )
                // 若本页跨页断段（末字符不是换行）且包含多行，用独立离屏视图校验防止标点避头尾导致多折 1 行溢出。
                if let fallback = fallbackGlyphEnd, fallback > pageGlyphStart, rendered.length > 0 {
                    let lastUnit = nsRendered.character(at: NSMaxRange(rendered) - 1)
                    if lastUnit != 0x0A, singlePageOverflows(rendered: rendered) {
                        chosenEnd = fallback
                        charRange = layoutManager.characterRange(
                            forGlyphRange: NSRange(location: pageGlyphStart, length: chosenEnd - pageGlyphStart),
                            actualGlyphRange: nil
                        )
                        guard charRange.length > 0 else { return chosenEnd }
                        rendered = NSRange(
                            location: safeRenderedRange.location + charRange.location,
                            length: charRange.length
                        )
                    }
                }
                let mapped = sanitized.originalRange(forRendered: rendered)
                let start = min(max(windowRange.location + mapped.location, 0), originalLength - 1)
                let end = min(max(windowRange.location + NSMaxRange(mapped), start + 1), originalLength)
                result.append(
                    Page(
                        chapterIndex: chapterIndex,
                        chapterTitle: chapterTitle,
                        renderedRange: rendered,
                        originalRange: NSRange(location: start, length: max(1, end - start))
                    )
                )
                return chosenEnd
            }

            while glyph < glyphCount {
                var lineGlyphRange = NSRange(location: 0, length: 0)
                let lineRect = layoutManager.lineFragmentRect(
                    forGlyphAt: glyph,
                    effectiveRange: &lineGlyphRange
                )
                let usedRect = layoutManager.lineFragmentUsedRect(
                    forGlyphAt: glyph,
                    effectiveRange: nil
                )
                let lineEnd = min(max(NSMaxRange(lineGlyphRange), glyph + 1), glyphCount)
                if pageTop == nil { pageTop = lineRect.minY }
                let visualBottom = max(usedRect.maxY, lineRect.minY + usedRect.height) - (pageTop ?? lineRect.minY)

                if visualBottom > height - 0.5, glyph > pageGlyphStart {
                    let nextStart = emitPage(
                        glyphEnd: glyph,
                        fallbackGlyphEnd: lastLineStartGlyph > pageGlyphStart ? lastLineStartGlyph : nil
                    )
                    pageGlyphStart = nextStart
                    lastLineStartGlyph = nextStart
                    glyph = nextStart
                    pageTop = layoutManager.lineFragmentRect(forGlyphAt: min(glyph, glyphCount - 1), effectiveRange: nil).minY
                    continue
                }
                lastLineStartGlyph = glyph
                glyph = lineEnd
            }
            if pageGlyphStart < glyphCount {
                let nextStart = emitPage(
                    glyphEnd: glyphCount,
                    fallbackGlyphEnd: lastLineStartGlyph > pageGlyphStart ? lastLineStartGlyph : nil
                )
                if nextStart < glyphCount {
                    emitPage(glyphEnd: glyphCount, fallbackGlyphEnd: nil)
                }
            }
        }

        // 若首个章节前存在 1-72 字短前言/简介（未达到分章检测建章阈值），
        // 直接并入首章开头一起排版，既不丢字也不产生只有几行字的孤立空白页。
        let firstChapter = resolvedChapters.first
        let hasShortPrefix = (firstChapter?.startUTF16 ?? 0) > 0
        var handledPrefix = false

        for chapter in visibleChapters {
            var originalRange = localRange(NSRange(location: chapter.startUTF16, length: chapter.lengthUTF16))
            if hasShortPrefix, !handledPrefix, chapter.index == firstChapter?.index, let first = firstChapter {
                let prefixOriginal = localRange(NSRange(location: 0, length: first.startUTF16))
                if prefixOriginal.length > 0 {
                    let end = max(NSMaxRange(prefixOriginal), NSMaxRange(originalRange))
                    originalRange = NSRange(location: prefixOriginal.location, length: end - prefixOriginal.location)
                    handledPrefix = true
                }
            }
            paginate(
                originalRange: originalRange,
                chapterIndex: chapter.index,
                chapterTitle: chapter.title,
                skipWhitespaceOnly: false
            )
        }
        // 极端情况下当前窗口仅包含短前言且尚未到达首章标题，兜底单独排版。
        if hasShortPrefix, !handledPrefix, let first = firstChapter {
            let prefixOriginal = localRange(NSRange(location: 0, length: first.startUTF16))
            paginate(
                originalRange: prefixOriginal,
                chapterIndex: first.index,
                chapterTitle: "前言",
                skipWhitespaceOnly: true
            )
        }
        return result
    }

    private func pageIndex(forOriginalOffset offset: Int) -> Int {
        guard !pages.isEmpty else { return 0 }
        let originalLength = max(source.length, 1)
        let clamped = min(max(offset, 0), originalLength - 1)

        // Chapter headings and other content may be hidden by render rules. In that
        // case the previous page's reverse-mapped original range can also contain
        // the hidden heading, although the requested visible character starts on
        // the next page. Resolve in rendered coordinates before using original
        // ranges so chapter jumps and saved-position restores select visible text.
        if let sanitized {
            let localOffset = clamped - windowRange.location
            let renderedLength = (sanitized.renderedText as NSString).length
            if localOffset >= 0 && localOffset <= sanitized.originalLength {
                let renderedRange = sanitized.renderedRange(
                    forOriginal: NSRange(location: localOffset, length: 0)
                )
                let target = min(max(renderedRange.location, 0), renderedLength)
                if let index = pages.firstIndex(where: {
                    $0.renderedRange.location <= target && target < NSMaxRange($0.renderedRange)
                }) {
                    return index
                }
                if let index = pages.firstIndex(where: { $0.renderedRange.location >= target }) {
                    return index
                }
                return pages.count - 1
            }
        }

        if let index = pages.firstIndex(where: { $0.originalRange.location <= clamped && clamped < NSMaxRange($0.originalRange) }) {
            return index
        }
        if let index = pages.firstIndex(where: { $0.originalRange.location >= clamped }) {
            return index
        }
        return pages.count - 1
    }

    // MARK: - Rendering

    private func makeParagraphStyle(paragraphSpacing: CGFloat, firstLineIndent: CGFloat) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = CGFloat(preferences.lineSpacing)
        paragraph.paragraphSpacing = paragraphSpacing
        paragraph.paragraphSpacingBefore = 0
        paragraph.alignment = preferences.textAlignment.nsTextAlignment
        paragraph.firstLineHeadIndent = firstLineIndent
        paragraph.headIndent = 0
        paragraph.tailIndent = 0
        paragraph.lineBreakMode = .byWordWrapping
        return paragraph
    }

    private func paragraphStartIndex(for offset: Int) -> Int {
        var low = 0
        var high = renderedParagraphs.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(renderedParagraphs[mid].range) <= offset {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private func resolvedFont(size: CGFloat) -> UIFont {
        if let fontManager,
           let custom = fontManager.uiFont(forID: preferences.customFontID ?? "", size: size)
        {
            return custom
        }
        return preferences.fontFamily.uiFont(size: size)
    }

    private func makeAttributedString(
        renderedRange: NSRange,
        applyHighlights: Bool,
        sanitized: SanitizedTXT
    ) -> NSAttributedString {
        let renderedLength = nsRendered.length
        let safeLocation = min(max(renderedRange.location, 0), renderedLength)
        let safeLength = min(max(renderedRange.length, 0), renderedLength - safeLocation)
        let safeRange = NSRange(location: safeLocation, length: safeLength)
        let result = NSMutableAttributedString(string: nsRendered.substring(with: safeRange))
        let fullRange = NSRange(location: 0, length: result.length)
        let fontSize = CGFloat(preferences.fontSize)
        let font = resolvedFont(size: fontSize)
        let indentWidth = preferences.firstLineIndent ? fontSize * 2 : 0

        result.addAttributes(
            [
                .font: font,
                .foregroundColor: activeTextColor,
                .paragraphStyle: makeParagraphStyle(paragraphSpacing: 0, firstLineIndent: 0),
            ],
            range: fullRange
        )

        let normal = makeParagraphStyle(paragraphSpacing: CGFloat(preferences.paragraphSpacing), firstLineIndent: 0)
        let indented = makeParagraphStyle(paragraphSpacing: CGFloat(preferences.paragraphSpacing), firstLineIndent: indentWidth)
        let safeEnd = NSMaxRange(safeRange)
        var paragraphIndex = paragraphStartIndex(for: safeLocation)
        while paragraphIndex < renderedParagraphs.count {
            let paragraph = renderedParagraphs[paragraphIndex]
            if paragraph.range.location >= safeEnd { break }
            let intersection = NSIntersectionRange(paragraph.range, safeRange)
            paragraphIndex += 1
            guard intersection.length > 0 else { continue }

            let isContinuation = paragraph.range.location < safeLocation
            let suppressIndent = paragraph.isBlank
                || paragraph.isChapterHeading
                || isContinuation
                || !preferences.firstLineIndent
            if paragraph.isBlank { continue }
            let style = suppressIndent ? normal : indented
            let localRange = NSRange(
                location: intersection.location - safeLocation,
                length: intersection.length
            )
            result.addAttribute(.paragraphStyle, value: style, range: localRange)
        }

        guard applyHighlights else { return result }
        for highlight in highlights {
            guard
                let start = highlight.txtRangeStart,
                let end = highlight.txtRangeEnd,
                end > start
            else { continue }
            let originalRange = localRange(NSRange(location: start, length: end - start))
            guard originalRange.length > 0 else { continue }
            let renderedHighlight = sanitized.isIdentity
                ? originalRange
                : sanitized.renderedRange(forOriginal: originalRange)
            let intersection = NSIntersectionRange(renderedHighlight, safeRange)
            guard intersection.length > 0 else { continue }
            let localRange = NSRange(
                location: intersection.location - safeLocation,
                length: intersection.length
            )
            if highlight.style == .underline {
                result.addAttributes(
                    [
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .underlineColor: highlight.color.uiColor,
                    ],
                    range: localRange
                )
            } else {
                result.addAttribute(
                    .backgroundColor,
                    value: highlight.color.uiColor.withAlphaComponent(0.36),
                    range: localRange
                )
                if !highlight.note.isEmpty {
                    result.addAttributes(
                        [
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                            .underlineColor: highlight.color.uiColor,
                        ],
                        range: localRange
                    )
                }
            }
        }
        return result
    }

    private func renderCurrentPage(resetSelection: Bool) {
        guard isViewLoaded, pages.indices.contains(currentPageIndex), let sanitized else {
            updateCurrentPageStatusChrome()
            return
        }
        let page = pages[currentPageIndex]
        let attributed = pageCache[currentPageIndex] ?? makeAttributedString(
            renderedRange: page.renderedRange,
            applyHighlights: true,
            sanitized: sanitized
        )
        if pageCache.count >= 5 { pageCache = pageCache.filter { abs($0.key - currentPageIndex) <= 2 } }
        pageCache[currentPageIndex] = attributed
        textView.textContainer.size = CGSize(width: textView.bounds.width, height: CGFloat.greatestFiniteMagnitude)
        textView.attributedText = attributed
        if resetSelection {
            textView.selectedRange = NSRange(location: 0, length: 0)
        }
        updateCurrentPageStatusChrome()
    }

    private func reportCurrentPage() {
        guard pages.indices.contains(currentPageIndex) else { return }
        #if DEBUG
        if holdingExitLayout { debugExitProgressReports += 1 }
        #endif
        let page = pages[currentPageIndex]
        let originalLength = max(source.length, 1)
        let start = page.originalRange.location
        let progression: Double = currentPageIndex == pages.count - 1 && NSMaxRange(windowRange) == originalLength
            ? 1.0
            : Double(start) / Double(originalLength)
        let chapter = visibleChapters.first(where: { $0.index == page.chapterIndex })
            ?? resolvedChapters.last(where: { $0.startUTF16 <= start })
            ?? resolvedChapters.first
        let chapterStart = chapter?.startUTF16 ?? start
        let chapterIndex = chapter?.index ?? page.chapterIndex
        let offsetInChapter = max(0, start - chapterStart)
        let chapterEndOffset = max(
            offsetInChapter + 1,
            NSMaxRange(page.originalRange) - chapterStart
        )
        let locator = ReadingLocator.txt(
            TXTLocator(
                chapterIndex: chapterIndex,
                utf16Offset: offsetInChapter,
                progression: progression,
                absoluteUTF16: start
            )
        )
        let plain = nsRendered.substring(with: page.renderedRange)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = String(plain.prefix(90))
        center.currentLocator = locator
        center.progression = progression
        center.currentTitle = page.chapterTitle
        center.currentExcerpt = excerpt
        center.currentTXTChapterIndex = chapterIndex
        center.currentTXTChapterRangeUTF16 = offsetInChapter..<max(offsetInChapter + 1, chapterEndOffset)
        center.currentTXTAbsoluteRangeUTF16 = start..<NSMaxRange(page.originalRange)
        onProgress(locator, progression, page.chapterTitle, excerpt)
    }

    // MARK: - Vertical continuous scrolling

    private func buildVerticalText(anchorOriginal: Int?, resetSelection: Bool) {
        guard let sanitized, nsRendered.length >= 0 else { return }
        let fullRange = NSRange(location: 0, length: nsRendered.length)
        let attributed = makeAttributedString(
            renderedRange: fullRange,
            applyHighlights: true,
            sanitized: sanitized
        )
        UIView.performWithoutAnimation {
            verticalTextView.attributedText = attributed
            if resetSelection {
                verticalTextView.selectedRange = NSRange(location: 0, length: 0)
            }
            verticalTextView.layoutIfNeeded()
            var target = anchorOriginal
            if target == nil, let initialLocator, !hasPositioned {
                target = globalOriginalOffset(for: initialLocator)
            }
            if let target {
                scrollVertical(toOriginalOffset: target)
            } else {
                verticalTextView.setContentOffset(CGPoint(x: 0, y: -verticalTextView.adjustedContentInset.top), animated: false)
            }
            verticalTextView.layoutIfNeeded()
        }
        lastReportedVerticalOffset = -1
        reportVerticalProgress(force: true)
    }

    private func visibleRenderedRange() -> NSRange {
        guard nsRendered.length > 0, let sanitized = sanitized else {
            return NSRange(location: 0, length: 0)
        }
        _ = sanitized
        let inset = verticalTextView.textContainerInset
        let adjusted = verticalTextView.adjustedContentInset
        let topY = max(
            0,
            verticalTextView.contentOffset.y + adjusted.top - inset.top
        )
        let bottomY = max(topY, topY + verticalTextView.bounds.height)
        let container = verticalTextView.textContainer
        let layoutManager = verticalTextView.layoutManager
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else {
            return NSRange(location: 0, length: 0)
        }
        let topGlyph = min(
            max(layoutManager.glyphIndex(for: CGPoint(x: 1, y: topY), in: container), 0),
            glyphCount - 1
        )
        let bottomGlyph = min(
            max(layoutManager.glyphIndex(for: CGPoint(x: 1, y: bottomY), in: container), 0),
            glyphCount - 1
        )
        let topChar = layoutManager.characterIndexForGlyph(at: topGlyph)
        let bottomChar = layoutManager.characterIndexForGlyph(at: bottomGlyph)
        let location = min(max(topChar, 0), nsRendered.length)
        let end = min(max(bottomChar + 1, location), nsRendered.length)
        return NSRange(location: location, length: max(0, end - location))
    }

    private func scrollVertical(toOriginalOffset target: Int) {
        guard let sanitized = sanitized, nsRendered.length > 0 else { return }
        let originalLength = max(sanitized.originalLength, 1)
        let clampedTarget = min(max(target - windowRange.location, 0), originalLength - 1)
        let renderedOffset: Int
        if sanitized.isIdentity {
            renderedOffset = min(clampedTarget, nsRendered.length - 1)
        } else {
            let mapped = sanitized.renderedRange(forOriginal: NSRange(location: clampedTarget, length: 1))
            renderedOffset = min(max(mapped.location, 0), nsRendered.length - 1)
        }
        verticalTextView.layoutIfNeeded()
        let lm = verticalTextView.layoutManager
        lm.ensureLayout(for: verticalTextView.textContainer)
        guard lm.numberOfGlyphs > 0 else { return }
        let glyphRange = lm.glyphRange(
            forCharacterRange: NSRange(location: renderedOffset, length: 1),
            actualCharacterRange: nil
        )
        guard glyphRange.location < lm.numberOfGlyphs else { return }
        let rect = lm.boundingRect(
            forGlyphRange: glyphRange,
            in: verticalTextView.textContainer
        )
        let inset = verticalTextView.textContainerInset
        let adjusted = verticalTextView.adjustedContentInset
        let minY = -adjusted.top
        let maxY = max(minY, verticalTextView.contentSize.height - verticalTextView.bounds.height + adjusted.bottom)
        let line = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        let desired = anchorLineDelta.map { line.minY + $0 } ?? (rect.minY + inset.top - adjusted.top - 8)
        let targetY = min(max(desired, minY), maxY)
        verticalTextView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
    }

    private func scrollVerticalPage(by delta: Int) {
        let adjusted = verticalTextView.adjustedContentInset
        let step = verticalTextView.bounds.height * 0.82
        let minY = -adjusted.top
        let maxY = max(minY, verticalTextView.contentSize.height - verticalTextView.bounds.height + adjusted.bottom)
        let target = min(max(verticalTextView.contentOffset.y + CGFloat(delta) * step, minY), maxY)
        guard target != verticalTextView.contentOffset.y else { return }
        pagingVertically = true
        verticalTextView.setContentOffset(CGPoint(x: 0, y: target), animated: true)
    }

    private func reportVerticalProgress(force: Bool, visible: NSRange? = nil) {
        guard preferences.pageTurnMode == .verticalScroll, let sanitized, source.length > 0 else { return }
        let visibleRendered = visible ?? visibleRenderedRange()
        let originalStart = mappedOriginalOffset(renderedOffset: visibleRendered.location, sanitized: sanitized)
        let finalWindow = NSMaxRange(windowRange) == source.length
        let reachedEnd = finalWindow && !changingWindow && verticalTextView.bounds.height > 0
            && verticalTextView.contentSize.height > 0
            && verticalTextView.contentOffset.y + verticalTextView.bounds.height
                >= verticalTextView.contentSize.height + verticalTextView.adjustedContentInset.bottom - 0.5
            && NSMaxRange(visibleRendered) >= nsRendered.length - 1
        if reachedEnd == (center.progression == 1), abs(originalStart - lastReportedVerticalOffset) < (force ? 1 : 24) {
            return
        }
        lastReportedVerticalOffset = originalStart
        #if DEBUG
        if holdingExitLayout { debugExitProgressReports += 1 }
        #endif
        let originalLength = max(source.length, 1)
        let originalEnd = mappedOriginalOffset(
            renderedOffset: NSMaxRange(visibleRendered),
            sanitized: sanitized
        )
        let chapter = visibleChapters.last(where: { $0.startUTF16 <= originalStart })
            ?? resolvedChapters.first
        let chapterStart = chapter?.startUTF16 ?? 0
        let chapterIndex = chapter?.index ?? 0
        let offsetInChapter = max(0, originalStart - chapterStart)
        let chapterEnd = max(offsetInChapter + 1, max(originalEnd, originalStart + 1) - chapterStart)
        let progression = reachedEnd ? 1 : min(max(Double(originalStart) / Double(originalLength), 0), 1)
        let locator = ReadingLocator.txt(
            TXTLocator(
                chapterIndex: chapterIndex,
                utf16Offset: offsetInChapter,
                progression: progression,
                absoluteUTF16: originalStart
            )
        )
        let renderedLen = nsRendered.length
        let excerptRange = NSRange(
            location: min(visibleRendered.location, renderedLen),
            length: min(220, max(0, renderedLen - min(visibleRendered.location, renderedLen)))
        )
        let plain = (excerptRange.length > 0 ? nsRendered.substring(with: excerptRange) : "")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = String(plain.prefix(90))
        let title = chapter?.title ?? "正文"
        center.currentLocator = locator
        center.progression = progression
        center.currentTitle = title
        center.currentExcerpt = excerpt
        center.currentTXTChapterIndex = chapterIndex
        center.currentTXTChapterRangeUTF16 = offsetInChapter..<max(offsetInChapter + 1, chapterEnd)
        center.currentTXTAbsoluteRangeUTF16 = originalStart..<max(originalStart + 1, originalEnd)
        onProgress(locator, progression, title, excerpt)
    }

    private func finishScroll() {
        guard !changingWindow, !holdingExitLayout, preferences.pageTurnMode == .verticalScroll else { return }
        reportVerticalProgress(force: true)
        if windowed, let top = currentOriginalOffset() { shiftWindowIfNeeded(top: top) }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { pagingVertically = false }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { finishScroll() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishScroll() }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        pagingVertically = false
        finishScroll()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === verticalTextView, !holdingExitLayout, !changingWindow, preferences.pageTurnMode == .verticalScroll {
            let now = CACurrentMediaTime()
            let y = scrollView.contentOffset.y
            guard now - lastScrollSample >= 0.10 || abs(y - lastSampleY) > scrollView.bounds.height * 0.45 else { return }
            lastScrollSample = now
            lastSampleY = y
            let visible = visibleRenderedRange()
            reportVerticalProgress(force: false, visible: visible)
            guard windowed, pendingOffset == nil, !pagingVertically, let sanitized else { return }
            shiftWindowIfNeeded(top: mappedOriginalOffset(renderedOffset: visible.location, sanitized: sanitized))
        }
    }

    private func shiftWindowIfNeeded(top: Int) {
        guard windowed, preferences.pageTurnMode == .verticalScroll, !changingWindow,
              pendingOffset == nil, verticalTextView.selectedRange.length == 0, nsRendered.length > 0 else { return }
        let candidate = range(around: top)
        guard candidate != windowRange else { return }
        let y = verticalTextView.contentOffset.y
        let remaining = verticalTextView.contentSize.height - y - verticalTextView.bounds.height
        let margin = verticalTextView.bounds.height * 2
        if (verticalTextView.isDragging || verticalTextView.isDecelerating) && remaining > margin && y > margin { return }
        let forward = NSMaxRange(candidate) > NSMaxRange(windowRange)
            && (top > NSMaxRange(windowRange) - 2800 || remaining < margin)
        let backward = candidate.location < windowRange.location
            && (top < windowRange.location + 1800 || y < margin)
        if forward || backward {
            display(at: top, reset: true, direction: forward ? 1 : -1, followingScroll: true)
        }
    }

    // MARK: - Navigation

    private func globalOriginalOffset(for locator: ReadingLocator) -> Int? {
        guard case let .txt(target) = locator else { return nil }
        let originalLength = source.length
        guard originalLength > 0 else { return 0 }
        if let absolute = target.currentAbsoluteUTF16, absolute < originalLength { return absolute }
        // Old records retain their original chapter/proportion fallback.
        if chapterConfig.isDefault,
           let chapter = resolvedChapters.first(where: { $0.index == target.chapterIndex })
        {
            let (offset, overflow) = chapter.startUTF16.addingReportingOverflow(target.utf16Offset)
            guard !overflow else { return nil }
            return min(max(offset, 0), originalLength - 1)
        }
        guard target.progression.isFinite else { return nil }
        let progression = min(max(target.progression, 0), 1)
        let mapped = Int((progression * Double(originalLength)).rounded())
        return min(max(mapped, 0), originalLength - 1)
    }

    private func jump(to locator: ReadingLocator) {
        guard let offset = globalOriginalOffset(for: locator) else { return }
        if windowed && (!NSLocationInRange(offset, windowRange) || pendingOffset != nil
            || preferences.pageTurnMode == .verticalScroll) {
            display(at: offset, reset: true)
            return
        }
        if preferences.pageTurnMode == .verticalScroll {
            verticalTextView.selectedRange = NSRange(location: 0, length: 0)
            scrollVertical(toOriginalOffset: offset)
            lastReportedVerticalOffset = -1
            reportVerticalProgress(force: true)
            return
        }
        let targetIndex = pageIndex(forOriginalOffset: offset)
        if extendTailWindowIfNeeded(at: targetIndex, anchor: offset, resetSelection: true, transition: .jump) { return }
        guard targetIndex != currentPageIndex || textView.selectedRange.length > 0 else { return }
        currentPageIndex = targetIndex
        renderJump()
    }

    private func renderJump() {
        textView.selectedRange = NSRange(location: 0, length: 0)
        UIView.transition(with: pageContainer, duration: 0.16, options: [.transitionCrossDissolve, .allowAnimatedContent]) {
            self.renderCurrentPage(resetSelection: true)
        }
        reportCurrentPage()
    }

    private func stepPage(by delta: Int) -> Bool {
        guard delta != 0, source.length > 0, !hasTextSelection else { return false }
        if preferences.pageTurnMode == .verticalScroll {
            let adjusted = verticalTextView.adjustedContentInset
            let minY = -adjusted.top
            let maxY = max(minY, verticalTextView.contentSize.height - verticalTextView.bounds.height + adjusted.bottom)
            let currentY = verticalTextView.contentOffset.y
            let atEnd = delta > 0 && currentY >= maxY - 2 && (!windowed || NSMaxRange(windowRange) >= source.length)
            let atStart = delta < 0 && currentY <= minY + 2 && (!windowed || windowRange.location == 0)
            if atEnd || atStart { return false }
            scrollVerticalPage(by: delta)
            return true
        }
        guard !pages.isEmpty else { return false }
        let nextIndex = currentPageIndex + delta
        if !pages.indices.contains(nextIndex) {
            if windowed {
                if delta > 0 && NSMaxRange(windowRange) >= source.length { return false }
                if delta < 0 && windowRange.location <= 0 { return false }
                turnPage(by: delta)
                return true
            }
            return false
        }
        turnPage(by: delta)
        return true
    }

    private func turnPage(by delta: Int) {
        guard preferences.pageTurnMode != .verticalScroll else {
            scrollVerticalPage(by: delta)
            return
        }
        if windowed && !pages.indices.contains(currentPageIndex + delta) {
            let next = delta > 0 ? NSMaxRange(windowRange) : windowRange.location - 1
            guard next >= 0, next < source.length else {
                if delta > 0 { center.onReachBookEnd?() }
                return
            }
            guard pendingOffset == nil else { return }
            cancelCoverTransitionIfNeeded()
            display(at: next, reset: true, direction: delta, transition: .turn(delta))
            return
        }
        let target = min(max(currentPageIndex + delta, 0), pages.count - 1)
        if target == currentPageIndex {
            if delta > 0 && currentPageIndex >= pages.count - 1 && (!windowed || NSMaxRange(windowRange) >= source.length) {
                center.onReachBookEnd?()
            }
            return
        }
        // A single step from the penultimate page can reach a partial tail.
        if extendTailWindowIfNeeded(
            at: target,
            anchor: pages[target].originalRange.location,
            resetSelection: true,
            transition: .turn(delta)
        ) {
            return
        }
        animateTurn(to: target, delta: delta)
    }

    private func animateTurn(to target: Int, delta: Int) {
        switch preferences.pageTurnMode {
        case .instant:
            cancelCoverTransitionIfNeeded()
            currentPageIndex = target
            textView.selectedRange = NSRange(location: 0, length: 0)
            renderCurrentPage(resetSelection: true)
            reportCurrentPage()
        case .pageCurl:
            animatePageCurlTransition(to: target, delta: delta)
        case .coverSmooth:
            animateCoverTransition(to: target, delta: delta)
        case .slide:
            animateSlideTransition(to: target, delta: delta)
        case .verticalScroll:
            break
        }
    }

    private var coverDimMaxAlpha: CGFloat {
        preferences.theme == .dark ? 0.24 : 0.08
    }

    private func flushPendingPageReportIfNeeded() {
        guard hasPendingPageReport else { return }
        hasPendingPageReport = false
        reportCurrentPage()
    }

    private static func pageTurnTiming() -> UICubicTimingParameters {
        // 起步干脆、收尾利落，避免默认 easeOut 最后 10% 明显拖尾卡顿。
        UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.24, y: 0.55),
            controlPoint2: CGPoint(x: 0.65, y: 0.94)
        )
    }

    private func clearTransitionViews() {
        activePageAnimator?.stopAnimation(true)
        activePageAnimator = nil
        pageContainer.layer.removeAllAnimations()
        pageContainer.transform = .identity
        pageContainer.layer.shadowOpacity = 0
        pageContainer.layer.shadowPath = nil
        activeCoverSnapshot?.layer.removeAllAnimations()
        activeCoverSnapshot?.removeFromSuperview()
        activeCoverSnapshot = nil
        activeCoverDimView?.layer.removeAllAnimations()
        activeCoverDimView?.removeFromSuperview()
        activeCoverDimView = nil
        if let curlView = activeCurlView {
            curlView.cancel()
            curlView.removeFromSuperview()
            activeCurlView = nil
        }
    }

    private func cancelCoverTransitionIfNeeded() {
        coverAnimationToken += 1
        if isCurlProgrammatic || isCurlTransitioning {
            curlTransitionToken += 1
            curlWatchdogToken += 1
            curlPVC?.view.isHidden = true
            isCurlProgrammatic = false
            isCurlTransitioning = false
        }
        let restoreOrigin = isInteractiveDragging ? dragOriginPageIndex : nil
        isInteractiveDragging = false
        dragOriginPageIndex = nil
        dragTargetPageIndex = nil
        dragDelta = 0
        dragCrossWindow = false
        dragReachEnd = false
        clearTransitionViews()
        if let restoreOrigin, pages.indices.contains(restoreOrigin) {
            hasPendingPageReport = false
            currentPageIndex = restoreOrigin
            renderCurrentPage(resetSelection: false)
        } else {
            flushPendingPageReportIfNeeded()
        }
        updateNativeCurlGestureEnabled()
    }

    private func applyCoverShadow(to layer: CALayer, bounds: CGRect, opacity: Float? = nil) {
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = opacity ?? (preferences.theme == .dark ? 0.38 : 0.16)
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: -5, height: 0)
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath
    }

    private func makeOpaqueDimView(frame: CGRect) -> UIView {
        let dim = UIView(frame: frame)
        dim.backgroundColor = .black
        dim.alpha = 0
        dim.isUserInteractionEnabled = false
        return dim
    }

    /// Renders the current page strictly offscreen via CALayer so we never force
    /// a screen commit (which caused a 1-frame flash/jitter during page curl).
    private func renderPageImageOffscreen(scale overrideScale: CGFloat? = nil) -> UIImage? {
        let bounds = pageContainer.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = overrideScale ?? (view.window?.screen.scale ?? UIScreen.main.scale)
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            activeBackgroundColor.setFill()
            UIRectFill(bounds)
            if !backgroundImageView.isHidden, let bg = backgroundImageView.image {
                let bgSize = bg.size
                if bgSize.width > 0 && bgSize.height > 0 {
                    let ratio = max(bounds.width / bgSize.width, bounds.height / bgSize.height)
                    let drawW = bgSize.width * ratio
                    let drawH = bgSize.height * ratio
                    let drawRect = CGRect(
                        x: (bounds.width - drawW) * 0.5,
                        y: (bounds.height - drawH) * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    ctx.cgContext.saveGState()
                    ctx.cgContext.setAlpha(backgroundImageView.alpha)
                    bg.draw(in: drawRect)
                    ctx.cgContext.restoreGState()
                }
            }
            ctx.cgContext.saveGState()
            ctx.cgContext.translateBy(x: textView.frame.origin.x, y: textView.frame.origin.y)
            textView.layer.render(in: ctx.cgContext)
            ctx.cgContext.restoreGState()
        }
    }

    /// 渲染包含背景、正文与内嵌页眉页脚的整页图像，供原生 UIPageViewController 卷页使用。
    private func renderFullPageImage(at index: Int) -> UIImage? {
        if let cached = curlImageCache[index] { return cached }
        guard pages.indices.contains(index), let sanitized else { return nil }
        let bounds = pageContainer.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let page = pages[index]
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(view.window?.screen.scale ?? UIScreen.main.scale, 2.5)
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            let context = ctx.cgContext
            activeBackgroundColor.setFill()
            UIRectFill(bounds)
            if !backgroundImageView.isHidden, let bg = backgroundImageView.image {
                let bgSize = bg.size
                if bgSize.width > 0 && bgSize.height > 0 {
                    let ratio = max(bounds.width / bgSize.width, bounds.height / bgSize.height)
                    let drawWidth = bgSize.width * ratio
                    let drawHeight = bgSize.height * ratio
                    let drawRect = CGRect(
                        x: (bounds.width - drawWidth) * 0.5,
                        y: (bounds.height - drawHeight) * 0.5,
                        width: drawWidth,
                        height: drawHeight
                    )
                    context.saveGState()
                    context.setAlpha(backgroundImageView.alpha)
                    bg.draw(in: drawRect)
                    context.restoreGState()
                }
            }
            offscreenPageTextView.bounds = CGRect(origin: .zero, size: contentRect.size)
            offscreenPageTextView.textContainer.size = CGSize(
                width: contentRect.width,
                height: CGFloat.greatestFiniteMagnitude
            )
            offscreenPageTextView.attributedText = pageCache[index] ?? makeAttributedString(
                renderedRange: page.renderedRange,
                applyHighlights: true,
                sanitized: sanitized
            )
            offscreenPageTextView.layoutIfNeeded()
            context.saveGState()
            context.translateBy(x: contentRect.origin.x, y: contentRect.origin.y)
            offscreenPageTextView.layer.render(in: context)
            context.restoreGState()
            offscreenChromeView.bounds = bounds
            offscreenChromeView.apply(chromeInfo(forPageIndex: index), bounds: bounds)
            offscreenChromeView.layer.render(in: context)
        }
        curlImageCache[index] = image
        curlImageCache = curlImageCache.filter { abs($0.key - currentPageIndex) <= 2 }
        return image
    }

    private func pageSnapshot() -> UIView? {
        if let snapshot = pageContainer.snapshotView(afterScreenUpdates: false) { return snapshot }
        textView.layoutIfNeeded()
        guard let image = renderPageImageOffscreen(scale: 1.5) else { return nil }
        return UIImageView(image: image)
    }

    private func makeCurlTransitionView(for target: Int, delta: Int) -> TXTPageCurlTransitionView? {
        let bounds = pageContainer.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let isDark = customTheme?.isDarkBackground ?? (preferences.theme == .dark)
        if delta > 0 {
            let fromFront: UIView
            let fromBack: UIView
            if let front = pageContainer.snapshotView(afterScreenUpdates: false),
               let back = pageContainer.snapshotView(afterScreenUpdates: false) {
                fromFront = front
                fromBack = back
            } else {
                // A just-presented page may not have a committed render-server surface yet.
                textView.layoutIfNeeded()
                guard let page = renderPageImageOffscreen(scale: 1.5) else { return nil }
                fromFront = UIImageView(image: page)
                fromBack = UIImageView(image: page)
            }
            currentPageIndex = target
            renderCurrentPage(resetSelection: true)
            hasPendingPageReport = true
            return TXTPageCurlTransitionView(
                frame: bounds,
                underView: nil,
                frontView: fromFront,
                backView: fromBack,
                forward: true,
                paperBackColor: activeBackgroundColor,
                isDark: isDark
            )
        } else {
            guard let underSnap = pageSnapshot() else {
                return nil
            }
            currentPageIndex = target
            renderCurrentPage(resetSelection: true)
            textView.layoutIfNeeded()
            hasPendingPageReport = true
            // Single 1.5x offscreen render (4x fewer pixels than @3x) keeps backward curl crisp and fast.
            guard let toImage = renderPageImageOffscreen(scale: 1.5) else {
                hasPendingPageReport = false
                return nil
            }
            let toFront = UIImageView(image: toImage)
            toFront.contentMode = .scaleToFill
            let toBack = UIImageView(image: toImage)
            toBack.contentMode = .scaleToFill
            return TXTPageCurlTransitionView(
                frame: bounds,
                underView: underSnap,
                frontView: toFront,
                backView: toBack,
                forward: false,
                paperBackColor: activeBackgroundColor,
                isDark: isDark
            )
        }
    }

    private func makeCurlLeafVC(index: Int, isBack: Bool) -> TXTNativeCurlLeafViewController {
        let isDark = customTheme?.isDarkBackground ?? (preferences.theme == .dark)
        return TXTNativeCurlLeafViewController(
            pageIndex: index,
            isBack: isBack,
            image: renderFullPageImage(at: index),
            backgroundColor: activeBackgroundColor,
            isDark: isDark
        )
    }

    private func syncNativeCurlForCurrentPage() {
        syncNativeCurlController()
        if !isCurlTransitioning && !isCurlProgrammatic {
            syncCurlCurrentLeafIfNeeded(animated: false)
        }
    }

    private func syncNativeCurlController() {
        guard isViewLoaded else { return }
        guard preferences.pageTurnMode == .pageCurl,
              view.window != nil,
              !pages.isEmpty,
              pageContainer.bounds.width > 1 else {
            if preferences.pageTurnMode != .pageCurl {
                teardownNativeCurlController()
            }
            return
        }
        if curlPVC == nil {
            let pvc = UIPageViewController(
                transitionStyle: .pageCurl,
                navigationOrientation: .horizontal,
                options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue]
            )
            pvc.isDoubleSided = true
            pvc.view.backgroundColor = .clear
            pvc.dataSource = self
            pvc.delegate = self
            addChild(pvc)
            pvc.view.frame = view.bounds
            pvc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            pvc.view.isHidden = true
            view.insertSubview(pvc.view, aboveSubview: pageContainer)
            pvc.didMove(toParent: self)
            curlPVC = pvc
            syncCurlCurrentLeafIfNeeded(animated: false)
            harvestCurlGestures()
        }
        updateNativeCurlGestureEnabled()
    }

    private func syncCurlCurrentLeafIfNeeded(animated: Bool) {
        guard let pvc = curlPVC,
              pages.indices.contains(currentPageIndex),
              !isCurlTransitioning,
              !isCurlProgrammatic else { return }
        if let current = pvc.viewControllers?.first as? TXTNativeCurlLeafViewController {
            if current.pageIndex == currentPageIndex, !current.isBack {
                current.updateImage(renderFullPageImage(at: currentPageIndex))
                return
            }
            pvc.setViewControllers(
                [makeCurlLeafVC(index: currentPageIndex, isBack: false)],
                direction: .forward,
                animated: animated
            )
        } else {
            pvc.setViewControllers(
                [makeCurlLeafVC(index: currentPageIndex, isBack: false)],
                direction: .forward,
                animated: animated
            )
        }
    }

    private func harvestCurlGestures() {
        guard let pvc = curlPVC else { return }
        for gesture in pvc.gestureRecognizers {
            if gesture is UITapGestureRecognizer {
                gesture.isEnabled = false
                continue
            }
            gesture.name = Self.nativeCurlPanGestureName
            if gesture.view !== pageContainer {
                pageContainer.addGestureRecognizer(gesture)
            }
            if !curlHarvestedGestures.contains(where: { $0 === gesture }) {
                gesture.addTarget(self, action: #selector(handleNativeCurlPanObserved(_:)))
                curlHarvestedGestures.append(gesture)
            }
            pageTapGesture?.require(toFail: gesture)
        }
    }

    private func teardownNativeCurlController() {
        curlTransitionToken += 1
        curlWatchdogToken += 1
        isCurlTransitioning = false
        isCurlProgrammatic = false
        for gesture in curlHarvestedGestures {
            gesture.view?.removeGestureRecognizer(gesture)
        }
        curlHarvestedGestures.removeAll()
        if let pvc = curlPVC {
            pvc.willMove(toParent: nil)
            pvc.view.removeFromSuperview()
            pvc.removeFromParent()
            curlPVC = nil
        }
    }

    private func updateNativeCurlGestureEnabled() {
        let enabled = preferences.pageTurnMode == .pageCurl
            && !hasTextSelection
            && !holdingExitLayout
            && !chromeVisible
            && !pages.isEmpty
            && !isCurlProgrammatic
            && curlPVC != nil
        for gesture in curlHarvestedGestures {
            gesture.isEnabled = enabled
        }
    }

    @objc private func handleNativeCurlPanObserved(_ gesture: UIGestureRecognizer) {
        guard let pan = gesture as? UIPanGestureRecognizer else { return }
        switch pan.state {
        case .began:
            curlPanStartPageIndex = currentPageIndex
            if !isCurlTransitioning, !isCurlProgrammatic,
               let leaf = curlPVC?.viewControllers?.first as? TXTNativeCurlLeafViewController {
                leaf.updateImage(renderFullPageImage(at: leaf.pageIndex))
            }
        case .ended, .cancelled, .failed:
            let translationX = pan.translation(in: pageContainer).x
            let velocityX = pan.velocity(in: pageContainer).x
            if !isCurlTransitioning, !isCurlProgrammatic {
                if abs(translationX) >= 56 || abs(velocityX) >= 320 {
                    let dragLeft = translationX <= -56 || velocityX <= -320
                    let dragRight = translationX >= 56 || velocityX >= 320
                    if dragLeft, !dragRight, !pages.isEmpty, currentPageIndex >= pages.count - 1 {
                        if windowed && NSMaxRange(windowRange) < source.length {
                            turnPage(by: 1)
                        } else {
                            center.onReachBookEnd?()
                        }
                    } else if dragRight, !dragLeft, currentPageIndex <= 0 {
                        if windowed && windowRange.location > 0 {
                            turnPage(by: -1)
                        }
                    }
                }
            }
            if isCurlTransitioning, !isCurlProgrammatic {
                curlWatchdogToken += 1
                let token = curlWatchdogToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                    guard let self,
                          self.curlWatchdogToken == token,
                          self.isCurlTransitioning,
                          !self.isCurlProgrammatic else { return }
                    self.isCurlTransitioning = false
                    self.curlPVC?.view.isHidden = true
                    if self.pages.indices.contains(self.currentPageIndex) {
                        self.curlPVC?.setViewControllers(
                            [self.makeCurlLeafVC(index: self.currentPageIndex, isBack: false)],
                            direction: .forward,
                            animated: false
                        )
                    }
                    self.updateNativeCurlGestureEnabled()
                }
            }
        default:
            break
        }
    }

    private func animatePageCurlTransition(to target: Int, delta: Int) {
        clearTransitionViews()
        textView.selectedRange = NSRange(location: 0, length: 0)

        if UIAccessibility.isReduceMotionEnabled || view.window == nil {
            currentPageIndex = target
            renderCurrentPage(resetSelection: true)
            reportCurrentPage()
            return
        }

        syncNativeCurlController()
        guard let pvc = curlPVC else {
            currentPageIndex = target
            renderCurrentPage(resetSelection: true)
            reportCurrentPage()
            return
        }

        let origin = currentPageIndex
        currentPageIndex = target
        renderCurrentPage(resetSelection: true)
        hasPendingPageReport = true

        if isCurlProgrammatic || isCurlTransitioning {
            curlTransitionToken += 1
            curlWatchdogToken += 1
            isCurlProgrammatic = false
            isCurlTransitioning = false
            pvc.view.isHidden = true
            pvc.setViewControllers(
                [makeCurlLeafVC(index: target, isBack: false)],
                direction: .forward,
                animated: false
            )
            flushPendingPageReportIfNeeded()
            updateNativeCurlGestureEnabled()
            return
        }

        if let current = pvc.viewControllers?.first as? TXTNativeCurlLeafViewController {
            if current.pageIndex == origin, !current.isBack {
                current.updateImage(renderFullPageImage(at: origin))
            } else {
                pvc.setViewControllers(
                    [makeCurlLeafVC(index: origin, isBack: false)],
                    direction: .forward,
                    animated: false
                )
            }
        } else {
            pvc.setViewControllers(
                [makeCurlLeafVC(index: origin, isBack: false)],
                direction: .forward,
                animated: false
            )
        }

        curlTransitionToken += 1
        let token = curlTransitionToken
        isCurlProgrammatic = true
        isCurlTransitioning = true
        updateNativeCurlGestureEnabled()

        pvc.view.frame = view.bounds
        pvc.view.isHidden = false
        // spineLocation == .min 且 isDoubleSided == true 时，UIKit 要求 animated: true 传入 2 个 VC：
        // 前进为 [目标正面, 翻走页背面]，后退为 [目标正面, 目标背面]。
        let transitionControllers: [UIViewController]
        if pvc.isDoubleSided {
            let backIndex = delta > 0 ? origin : target
            transitionControllers = [
                makeCurlLeafVC(index: target, isBack: false),
                makeCurlLeafVC(index: backIndex, isBack: true),
            ]
        } else {
            transitionControllers = [makeCurlLeafVC(index: target, isBack: false)]
        }
        pvc.setViewControllers(
            transitionControllers,
            direction: delta > 0 ? .forward : .reverse,
            animated: true
        ) { [weak self] _ in
            guard let self, self.curlTransitionToken == token else { return }
            self.isCurlProgrammatic = false
            self.isCurlTransitioning = false
            self.curlPVC?.view.isHidden = true
            self.flushPendingPageReportIfNeeded()
            self.updateNativeCurlGestureEnabled()
        }
    }

    // MARK: - Native page curl data source & delegate

    @objc func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let leaf = viewController as? TXTNativeCurlLeafViewController else { return nil }
        if !leaf.isBack {
            guard leaf.pageIndex + 1 < pages.count else { return nil }
            return makeCurlLeafVC(index: leaf.pageIndex, isBack: true)
        }
        guard leaf.pageIndex + 1 < pages.count else { return nil }
        return makeCurlLeafVC(index: leaf.pageIndex + 1, isBack: false)
    }

    @objc func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let leaf = viewController as? TXTNativeCurlLeafViewController else { return nil }
        if !leaf.isBack {
            guard leaf.pageIndex - 1 >= 0 else { return nil }
            return makeCurlLeafVC(index: leaf.pageIndex - 1, isBack: true)
        }
        guard pages.indices.contains(leaf.pageIndex) else { return nil }
        return makeCurlLeafVC(index: leaf.pageIndex, isBack: false)
    }

    @objc func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        guard !isCurlProgrammatic else { return }
        let currentLeaves = (pageViewController.viewControllers ?? [])
            .compactMap { $0 as? TXTNativeCurlLeafViewController }
        let pendingLeaves = pendingViewControllers
            .compactMap { $0 as? TXTNativeCurlLeafViewController }
        for leaf in currentLeaves + pendingLeaves {
            leaf.updateImage(renderFullPageImage(at: leaf.pageIndex))
        }
        pageViewController.view.frame = view.bounds
        isCurlTransitioning = true
        pageViewController.view.isHidden = false
    }

    @objc func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isCurlTransitioning = false
        curlWatchdogToken += 1
        if isCurlProgrammatic { return }
        if completed {
            let landed = (pageViewController.viewControllers ?? [])
                .first(where: { ($0 as? TXTNativeCurlLeafViewController)?.isBack == false }) as? TXTNativeCurlLeafViewController
            if let landed, pages.indices.contains(landed.pageIndex) {
                let index = landed.pageIndex
                if !extendTailWindowIfNeeded(
                    at: index,
                    anchor: pages[index].originalRange.location,
                    resetSelection: true,
                    transition: nil
                ) {
                    currentPageIndex = index
                    renderCurrentPage(resetSelection: true)
                    reportCurrentPage()
                }
            }
            pageViewController.view.isHidden = true
        } else {
            pageViewController.view.isHidden = true
        }
    }

    private func animateCoverTransition(to target: Int, delta: Int) {
        cancelCoverTransitionIfNeeded()
        textView.selectedRange = NSRange(location: 0, length: 0)
        pageContainer.backgroundColor = activeBackgroundColor
        pageContainer.isOpaque = true

        guard let snapshot = pageSnapshot() else {
            currentPageIndex = target
            UIView.transition(with: pageContainer, duration: 0.18, options: [.transitionCrossDissolve, .allowAnimatedContent]) {
                self.renderCurrentPage(resetSelection: true)
            }
            reportCurrentPage()
            return
        }

        let width = pageContainer.bounds.width
        let parallax: CGFloat = 14
        let dimMax = coverDimMaxAlpha
        snapshot.backgroundColor = activeBackgroundColor
        snapshot.isOpaque = true
        // 过渡期间 pageContainer 可能带 transform，快照与遮罩统一以屏幕边界定位。
        snapshot.frame = view.bounds
        let dim = makeOpaqueDimView(frame: view.bounds)
        activeCoverSnapshot = snapshot
        activeCoverDimView = dim
        let token = coverAnimationToken

        let animator = UIViewPropertyAnimator(duration: 0.22, timingParameters: Self.pageTurnTiming())
        activePageAnimator = animator
        if delta > 0 {
            view.insertSubview(snapshot, belowSubview: pageContainer)
            view.insertSubview(dim, aboveSubview: snapshot)
            currentPageIndex = target
            renderCurrentPage(resetSelection: true)
            applyCoverShadow(to: pageContainer.layer, bounds: pageContainer.bounds)
            pageContainer.transform = CGAffineTransform(translationX: width, y: 0)
            animator.addAnimations {
                self.pageContainer.transform = .identity
                snapshot.transform = CGAffineTransform(translationX: -parallax, y: 0)
                dim.alpha = dimMax
            }
        } else {
            view.insertSubview(dim, aboveSubview: pageContainer)
            view.insertSubview(snapshot, aboveSubview: dim)
            currentPageIndex = target
            renderCurrentPage(resetSelection: true)
            pageContainer.transform = CGAffineTransform(translationX: -parallax, y: 0)
            dim.alpha = dimMax
            applyCoverShadow(to: snapshot.layer, bounds: snapshot.bounds)
            animator.addAnimations {
                snapshot.transform = CGAffineTransform(translationX: width, y: 0)
                self.pageContainer.transform = .identity
                dim.alpha = 0
            }
        }
        hasPendingPageReport = true
        animator.addCompletion { [weak self] _ in
            guard let self, self.coverAnimationToken == token else { return }
            self.clearTransitionViews()
            self.flushPendingPageReportIfNeeded()
        }
        animator.startAnimation()
    }

    private func animateSlideTransition(to target: Int, delta: Int) {
        cancelCoverTransitionIfNeeded()
        textView.selectedRange = NSRange(location: 0, length: 0)
        pageContainer.backgroundColor = activeBackgroundColor
        pageContainer.isOpaque = true

        guard let snapshot = pageSnapshot() else {
            currentPageIndex = target
            UIView.transition(with: pageContainer, duration: 0.18, options: [.transitionCrossDissolve, .allowAnimatedContent]) {
                self.renderCurrentPage(resetSelection: true)
            }
            reportCurrentPage()
            return
        }

        let width = pageContainer.bounds.width
        snapshot.backgroundColor = activeBackgroundColor
        snapshot.isOpaque = true
        snapshot.frame = view.bounds
        activeCoverSnapshot = snapshot
        let token = coverAnimationToken

        view.insertSubview(snapshot, belowSubview: pageContainer)
        currentPageIndex = target
        renderCurrentPage(resetSelection: true)
        let animator = UIViewPropertyAnimator(duration: 0.22, timingParameters: Self.pageTurnTiming())
        activePageAnimator = animator
        if delta > 0 {
            applyCoverShadow(to: pageContainer.layer, bounds: pageContainer.bounds, opacity: 0.08)
            pageContainer.transform = CGAffineTransform(translationX: width, y: 0)
            animator.addAnimations {
                snapshot.transform = CGAffineTransform(translationX: -width, y: 0)
                self.pageContainer.transform = .identity
            }
        } else {
            applyCoverShadow(to: snapshot.layer, bounds: snapshot.bounds, opacity: 0.08)
            pageContainer.transform = CGAffineTransform(translationX: -width, y: 0)
            animator.addAnimations {
                snapshot.transform = CGAffineTransform(translationX: width, y: 0)
                self.pageContainer.transform = .identity
            }
        }
        hasPendingPageReport = true
        animator.addCompletion { [weak self] _ in
            guard let self, self.coverAnimationToken == token else { return }
            self.clearTransitionViews()
            self.flushPendingPageReportIfNeeded()
        }
        animator.startAnimation()
    }

    private func applyInteractiveProgress(_ progress: CGFloat, delta: Int) {
        let clamped = min(1, max(0, progress))
        let width = max(pageContainer.bounds.width, 1)
        let parallax: CGFloat = 14
        let dimMax = coverDimMaxAlpha
        guard let snapshot = activeCoverSnapshot else { return }

        switch preferences.pageTurnMode {
        case .coverSmooth:
            if delta > 0 {
                pageContainer.transform = CGAffineTransform(translationX: width * (1 - clamped), y: 0)
                snapshot.transform = CGAffineTransform(translationX: -parallax * clamped, y: 0)
                activeCoverDimView?.alpha = dimMax * clamped
            } else {
                snapshot.transform = CGAffineTransform(translationX: width * clamped, y: 0)
                pageContainer.transform = CGAffineTransform(translationX: -parallax * (1 - clamped), y: 0)
                activeCoverDimView?.alpha = dimMax * (1 - clamped)
            }
        case .slide:
            if delta > 0 {
                snapshot.transform = CGAffineTransform(translationX: -width * clamped, y: 0)
                pageContainer.transform = CGAffineTransform(translationX: width * (1 - clamped), y: 0)
            } else {
                snapshot.transform = CGAffineTransform(translationX: width * clamped, y: 0)
                pageContainer.transform = CGAffineTransform(translationX: -width * (1 - clamped), y: 0)
            }
        default:
            break
        }
    }

    @objc private func handleInteractivePan(_ recognizer: UIPanGestureRecognizer) {
        handleInteractivePan(
            state: recognizer.state,
            translation: recognizer.translation(in: pageContainer),
            velocity: recognizer.velocity(in: pageContainer)
        )
    }

    /// 将手势状态与位移/速度解耦，便于单元测试直接驱动同一条交互翻页路径。
    private func handleInteractivePan(state: UIGestureRecognizer.State, translation: CGPoint, velocity: CGPoint) {
        let width = max(pageContainer.bounds.width, 1)

        switch state {
        case .began:
            cancelCoverTransitionIfNeeded()
            let delta = velocity.x < 0 ? 1 : (velocity.x > 0 ? -1 : (translation.x < 0 ? 1 : -1))
            if windowed && !pages.indices.contains(currentPageIndex + delta) {
                isInteractiveDragging = true
                dragDelta = delta
                dragCrossWindow = true
                return
            }
            let target = min(max(currentPageIndex + delta, 0), pages.count - 1)
            if target == currentPageIndex {
                if delta > 0 && currentPageIndex >= pages.count - 1 && (!windowed || NSMaxRange(windowRange) >= source.length) {
                    isInteractiveDragging = true
                    dragDelta = delta
                    dragReachEnd = true
                }
                return
            }
            pageContainer.backgroundColor = activeBackgroundColor
            pageContainer.isOpaque = true
            if preferences.pageTurnMode == .pageCurl {
                textView.selectedRange = NSRange(location: 0, length: 0)
                pageContainer.backgroundColor = activeBackgroundColor
                pageContainer.isOpaque = true
                let origin = currentPageIndex
                guard let curlView = makeCurlTransitionView(for: target, delta: delta) else {
                    currentPageIndex = origin
                    renderCurrentPage(resetSelection: false)
                    return
                }
                curlView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                pageContainer.addSubview(curlView)
                activeCurlView = curlView
                isInteractiveDragging = true
                dragOriginPageIndex = origin
                dragTargetPageIndex = target
                dragDelta = delta
                dragCrossWindow = false
                let progress = (-CGFloat(delta) * translation.x) / width
                curlView.applyProgress(min(1, max(0, progress)))
                return
            }
            guard let snapshot = pageSnapshot() else { return }
            snapshot.backgroundColor = activeBackgroundColor
            snapshot.isOpaque = true
            snapshot.frame = view.bounds

            isInteractiveDragging = true
            dragOriginPageIndex = currentPageIndex
            dragTargetPageIndex = target
            dragDelta = delta
            dragCrossWindow = false
            activeCoverSnapshot = snapshot

            if preferences.pageTurnMode == .coverSmooth {
                let dim = makeOpaqueDimView(frame: view.bounds)
                activeCoverDimView = dim
                if delta > 0 {
                    view.insertSubview(snapshot, belowSubview: pageContainer)
                    view.insertSubview(dim, aboveSubview: snapshot)
                    currentPageIndex = target
                    renderCurrentPage(resetSelection: true)
                    applyCoverShadow(to: pageContainer.layer, bounds: pageContainer.bounds)
                } else {
                    view.insertSubview(dim, aboveSubview: pageContainer)
                    view.insertSubview(snapshot, aboveSubview: dim)
                    currentPageIndex = target
                    renderCurrentPage(resetSelection: true)
                    applyCoverShadow(to: snapshot.layer, bounds: snapshot.bounds)
                }
            } else {
                view.insertSubview(snapshot, belowSubview: pageContainer)
                currentPageIndex = target
                renderCurrentPage(resetSelection: true)
                let shadowLayer = delta > 0 ? pageContainer.layer : snapshot.layer
                let shadowBounds = delta > 0 ? pageContainer.bounds : snapshot.bounds
                applyCoverShadow(to: shadowLayer, bounds: shadowBounds, opacity: 0.08)
            }
            let progress = (-CGFloat(delta) * translation.x) / width
            applyInteractiveProgress(progress, delta: delta)

        case .changed:
            guard isInteractiveDragging, !dragCrossWindow, !dragReachEnd else { return }
            let progress = (-CGFloat(dragDelta) * translation.x) / width
            if preferences.pageTurnMode == .pageCurl {
                activeCurlView?.applyProgress(min(1, max(0, progress)))
            } else {
                applyInteractiveProgress(progress, delta: dragDelta)
            }

        case .ended, .cancelled, .failed:
            guard isInteractiveDragging else { return }
            let delta = dragDelta
            if dragReachEnd {
                isInteractiveDragging = false
                dragDelta = 0
                dragReachEnd = false
                let sameDirectionTx = -CGFloat(delta) * translation.x
                let sameDirectionVel = -CGFloat(delta) * velocity.x
                if state == .ended && (sameDirectionTx >= 56 || sameDirectionVel >= 320) {
                    center.onReachBookEnd?()
                }
                return
            }
            if dragCrossWindow {
                isInteractiveDragging = false
                dragDelta = 0
                dragCrossWindow = false
                let sameDirectionTx = -CGFloat(delta) * translation.x
                let sameDirectionVel = -CGFloat(delta) * velocity.x
                if state == .ended && (sameDirectionTx >= 60 || sameDirectionVel >= 320) {
                    turnPage(by: delta)
                }
                return
            }
            guard let origin = dragOriginPageIndex, let target = dragTargetPageIndex else {
                cancelCoverTransitionIfNeeded()
                return
            }
            let progress = min(1, max(0, (-CGFloat(delta) * translation.x) / width))
            let sameDirectionVel = -CGFloat(delta) * velocity.x
            let commit = state == .ended && (progress >= 0.22 || sameDirectionVel >= 320)
            let token = coverAnimationToken
            let duration = commit ? max(0.06, min(0.20, 0.20 * (1 - progress))) : max(0.06, min(0.18, 0.18 * progress))

            isInteractiveDragging = false
            dragOriginPageIndex = nil
            dragTargetPageIndex = nil
            dragDelta = 0

            if preferences.pageTurnMode == .pageCurl, let curlView = activeCurlView {
                curlView.animate(to: commit ? 1 : 0, duration: TimeInterval(duration)) { [weak self] in
                    guard let self, self.coverAnimationToken == token else { return }
                    self.clearTransitionViews()
                    if commit {
                        self.currentPageIndex = target
                        self.flushPendingPageReportIfNeeded()
                    } else {
                        self.hasPendingPageReport = false
                        self.currentPageIndex = origin
                        self.renderCurrentPage(resetSelection: false)
                    }
                }
                return
            }
            let animator = UIViewPropertyAnimator(duration: TimeInterval(duration), timingParameters: Self.pageTurnTiming())
            activePageAnimator = animator
            animator.addAnimations {
                self.applyInteractiveProgress(commit ? 1 : 0, delta: delta)
            }
            animator.addCompletion { [weak self] _ in
                guard let self, self.coverAnimationToken == token else { return }
                self.clearTransitionViews()
                if commit {
                    self.currentPageIndex = target
                    self.reportCurrentPage()
                } else {
                    self.currentPageIndex = origin
                    self.renderCurrentPage(resetSelection: false)
                }
            }
            animator.startAnimation()
        default:
            break
        }
    }

    private var hasTextSelection: Bool {
        (preferences.pageTurnMode == .verticalScroll ? verticalTextView : textView).selectedRange.length > 0
    }

    func textViewDidChangeSelection(_ view: UITextView) {
        if view.selectedRange.length > 0 { selectionDuringTouch = true }
        updateNativeCurlGestureEnabled()
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !selectionDuringTouch, !hasTextSelection else { return }
        let location = recognizer.location(in: pageContainer)
        let fraction = pageContainer.bounds.width > 0 ? location.x / pageContainer.bounds.width : 0.5
        let action = ReaderTapZoneResolver.action(xFraction: fraction, preset: preferences.pageTurnTapPreset)
        switch action {
        case .previousPage: turnPage(by: -1)
        case .nextPage: turnPage(by: 1)
        case .toggleChrome: onToggleChrome()
        }
    }

    @objc private func handleVerticalTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, preferences.pageTurnMode == .verticalScroll else { return }
        guard !selectionDuringTouch, !hasTextSelection else { return }
        let location = recognizer.location(in: verticalTextView)
        let fraction = verticalTextView.bounds.width > 0 ? location.x / verticalTextView.bounds.width : 0.5
        let action = ReaderTapZoneResolver.action(xFraction: fraction, preset: preferences.pageTurnTapPreset)
        switch action {
        case .previousPage: scrollVerticalPage(by: -1)
        case .nextPage: scrollVerticalPage(by: 1)
        case .toggleChrome: onToggleChrome()
        }
    }

    @objc private func handleSwipeLeft() {
        guard !selectionDuringTouch, !hasTextSelection else { return }
        turnPage(by: 1)
    }

    @objc private func handleSwipeRight() {
        guard !selectionDuringTouch, !hasTextSelection else { return }
        turnPage(by: -1)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        touchBeganAt = touch.timestamp
        selectionDuringTouch = hasTextSelection
        return !selectionDuringTouch
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !selectionDuringTouch, !hasTextSelection else { return false }
        if gestureRecognizer === interactivePan || gestureRecognizer is UISwipeGestureRecognizer {
            guard CACurrentMediaTime() - touchBeganAt < 0.3 else { return false }
        }
        if gestureRecognizer === interactivePan, let pan = interactivePan {
            guard (preferences.pageTurnMode == .coverSmooth || preferences.pageTurnMode == .slide),
                  !holdingExitLayout,
                  textView.selectedRange.length == 0 else { return false }
            let location = pan.location(in: pageContainer)
            guard location.x > ReaderBrightnessPolicy.edgeWidth else { return false }
            let velocity = pan.velocity(in: pageContainer)
            return abs(velocity.x) > abs(velocity.y) * 1.35
        }
        if gestureRecognizer is UISwipeGestureRecognizer {
            return preferences.pageTurnMode == .instant
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === interactivePan || otherGestureRecognizer === interactivePan {
            return false
        }
        return true
    }

    // MARK: - Selection

    private func makeSelection(
        renderedGlobalRange: NSRange,
        quote: String,
        sanitized: SanitizedTXT
    ) -> ReaderTextSelection {
        let originalRange: NSRange
        if sanitized.isIdentity {
            originalRange = renderedGlobalRange
        } else {
            let mapped = sanitized.originalRange(forRendered: renderedGlobalRange)
            originalRange = NSRange(
                location: mapped.location,
                length: max(mapped.length, 1)
            )
        }
        return makeSelection(originalRange: NSRange(location: windowRange.location + originalRange.location, length: originalRange.length), quote: quote)
    }

    private func makeSelection(originalRange: NSRange, quote: String) -> ReaderTextSelection {
        let originalLength = max(source.length, 1)
        let globalStart = min(max(originalRange.location, 0), originalLength - 1)
        let globalEnd = min(max(NSMaxRange(originalRange), globalStart + 1), originalLength)
        let chapter = resolvedChapters.last(where: { $0.startUTF16 <= globalStart })
            ?? resolvedChapters.first
        let chapterStart = chapter?.startUTF16 ?? globalStart
        let chapterIndex = chapter?.index ?? 0
        let offsetInChapter = max(0, globalStart - chapterStart)
        let progression = Double(globalStart) / Double(originalLength)
        let locator = ReadingLocator.txt(
            TXTLocator(
                chapterIndex: chapterIndex,
                utf16Offset: offsetInChapter,
                progression: progression,
                absoluteUTF16: globalStart
            )
        )
        return ReaderTextSelection(
            locator: locator,
            quote: quote,
            txtRangeStart: globalStart,
            txtRangeEnd: globalEnd,
            pdfRects: nil
        )
    }

    private func beginCrossPageSelection(originalRange: NSRange) {
        let originalLength = max(source.length, 1)
        let start = min(max(originalRange.location, 0), originalLength - 1)
        let end = min(max(NSMaxRange(originalRange), start + 1), originalLength)
        crossPageAnchor = NSRange(location: start, length: end - start)
        crossPageHintLabel.text = "  跨页划线：翻页并选择终点文字，再点“完成跨页划线”  "
        crossPageHintLabel.isHidden = false
        textView.selectedRange = NSRange(location: 0, length: 0)
        verticalTextView.selectedRange = NSRange(location: 0, length: 0)
    }

    private func cancelCrossPageSelection() {
        crossPageAnchor = nil
        crossPageHintLabel.isHidden = true
        textView.selectedRange = NSRange(location: 0, length: 0)
        verticalTextView.selectedRange = NSRange(location: 0, length: 0)
    }

    private func completeCrossPageSelection(originalRange: NSRange) -> ReaderTextSelection? {
        guard let anchor = crossPageAnchor else { return nil }
        let originalLength = max(source.length, 1)
        let start = min(max(min(anchor.location, originalRange.location), 0), originalLength - 1)
        let end = min(max(max(NSMaxRange(anchor), NSMaxRange(originalRange)), start + 1), originalLength)
        let combinedRange = NSRange(location: start, length: end - start)
        let quote = source.substring(with: combinedRange)
        let selection = makeSelection(originalRange: combinedRange, quote: quote)
        cancelCrossPageSelection()
        return selection
    }

    private func presentDictionary(for term: String) {
        guard presentedViewController == nil, !term.isEmpty else { return }
        let controller = UIReferenceLibraryViewController(term: term)
        present(controller, animated: true)
    }

    func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard range.length > 0, let sanitized else {
            return UIMenu(children: suggestedActions)
        }
        let renderedGlobalRange: NSRange
        let quote: String
        if textView === verticalTextView {
            renderedGlobalRange = range
            quote = (textView.text as NSString).substring(with: range)
        } else {
            guard pages.indices.contains(currentPageIndex) else {
                return UIMenu(children: suggestedActions)
            }
            let page = pages[currentPageIndex]
            renderedGlobalRange = NSRange(
                location: page.renderedRange.location + range.location,
                length: range.length
            )
            quote = (textView.text as NSString).substring(with: range)
        }
        let selection = makeSelection(
            renderedGlobalRange: renderedGlobalRange,
            quote: quote,
            sanitized: sanitized
        )
        let selectionStart = selection.txtRangeStart ?? 0
        let selectionEnd = max(selection.txtRangeEnd ?? selectionStart, selectionStart + 1)
        let originalRange = NSRange(location: selectionStart, length: selectionEnd - selectionStart)

        var actions: [UIMenuElement] = []
        if crossPageAnchor != nil {
            let finish = UIAction(
                title: "完成跨页划线",
                image: UIImage(systemName: "checkmark.circle")
            ) { [weak self] _ in
                guard let self, let combined = self.completeCrossPageSelection(originalRange: originalRange) else { return }
                self.onSelection(combined)
            }
            let cancel = UIAction(
                title: "取消跨页划线",
                image: UIImage(systemName: "xmark.circle")
            ) { [weak self] _ in
                self?.cancelCrossPageSelection()
            }
            actions.append(contentsOf: [finish, cancel])
        } else {
            let highlighter = UIAction(
                title: "划线 / 笔记",
                image: UIImage(systemName: "highlighter")
            ) { [weak self] _ in
                guard let self else { return }
                self.onSelection(selection)
                self.textView.selectedRange = NSRange(location: 0, length: 0)
                self.verticalTextView.selectedRange = NSRange(location: 0, length: 0)
            }
            let crossPage = UIAction(
                title: "跨页划线",
                image: UIImage(systemName: "text.append")
            ) { [weak self] _ in
                self?.beginCrossPageSelection(originalRange: originalRange)
            }
            actions.append(contentsOf: [highlighter, crossPage])
        }

        let dictionaryTerm = ReaderDictionarySupport.normalizedTerm(from: quote)
        if !dictionaryTerm.isEmpty,
           UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: dictionaryTerm)
        {
            let dictionary = UIAction(
                title: "词典",
                image: UIImage(systemName: "book")
            ) { [weak self] _ in
                guard let self else { return }
                self.textView.selectedRange = NSRange(location: 0, length: 0)
                self.verticalTextView.selectedRange = NSRange(location: 0, length: 0)
                self.presentDictionary(for: dictionaryTerm)
            }
            actions.append(dictionary)
        }
        return UIMenu(children: actions + suggestedActions)
    }

    #if DEBUG
    private(set) var debugExitLayoutPasses = 0
    private(set) var debugExitProgressReports = 0
    private(set) var debugDeferredExitLayouts = 0
    var debugPageCount: Int { pages.count }
    var debugCurrentPageIndex: Int { currentPageIndex }
    var preferencesForTesting: ReaderPreferences { preferences }
    var debugCurrentPageRange: NSRange? {
        pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].originalRange : nil
    }
    var debugRenderedText: String { sanitized?.renderedText ?? "" }
    var debugCurrentLocator: ReadingLocator? { center.currentLocator }
    var debugIsVerticalScrollMode: Bool { preferences.pageTurnMode == .verticalScroll }
    var debugVerticalText: String { verticalTextView.text ?? "" }
    var debugVisibleOriginalOffset: Int? { currentOriginalOffset() }
    var debugCrossPageAnchor: NSRange? { crossPageAnchor }
    var debugPageContainerView: UIView { pageContainer }
    var debugNativeCurlController: UIPageViewController? { curlPVC }
    var debugPageStatusChromeView: UIView { pageStatusChrome }
    var debugTextViewFrameInContainer: CGRect { textView.frame }
    var debugHasActivePageAnimation: Bool { activePageAnimator != nil }
    var debugIsInteractiveDragging: Bool { isInteractiveDragging }

    /// 测试专用：以与真实手势相同的入口驱动交互翻页状态机。
    func debugDriveInteractivePan(
        state: UIGestureRecognizer.State,
        translation: CGPoint,
        velocity: CGPoint = .zero
    ) {
        handleInteractivePan(state: state, translation: translation, velocity: velocity)
    }

    func debugTurnPage(by delta: Int) {
        turnPage(by: delta)
        flushPendingPageReportIfNeeded()
    }

    func debugJump(to locator: ReadingLocator) {
        jump(to: locator)
    }

    func debugBeginCrossPageSelection(fromOriginalRange range: NSRange) {
        beginCrossPageSelection(originalRange: range)
    }

    func debugCompleteCrossPageSelection(toOriginalRange range: NSRange) -> ReaderTextSelection? {
        completeCrossPageSelection(originalRange: range)
    }

    func debugSetHighlights(_ highlights: [Highlight]) {
        pageCache.removeAll()
        self.highlights = highlights
        if preferences.pageTurnMode == .verticalScroll {
            let anchor = hasPositioned ? currentOriginalOffset() : nil
            buildVerticalText(anchorOriginal: anchor, resetSelection: false)
        } else {
            renderCurrentPage(resetSelection: false)
        }
    }

    func debugCurrentPageHighlightSpans() -> [NSRange] {
        guard pages.indices.contains(currentPageIndex), let sanitized else { return [] }
        let page = pages[currentPageIndex]
        let attributed = pageCache[currentPageIndex] ?? makeAttributedString(
            renderedRange: page.renderedRange,
            applyHighlights: true,
            sanitized: sanitized
        )
        var spans: [NSRange] = []
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, range, _ in
            if attributes[.backgroundColor] != nil || attributes[.underlineStyle] != nil {
                spans.append(range)
            }
        }
        return spans
    }

    var debugWindow: NSRange { windowRange }
    var debugPending: Bool { pendingOffset != nil }
    var debugLineY: CGFloat {
        let layout = verticalTextView.layoutManager
        let glyph = layout.glyphIndexForCharacter(at: visibleRenderedRange().location)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - verticalTextView.contentOffset.y
    }

    func debugScrollVerticalBy(_ deltaPoints: CGFloat) {
        guard preferences.pageTurnMode == .verticalScroll else { return }
        let adjusted = verticalTextView.adjustedContentInset
        let minY = -adjusted.top
        let maxY = max(minY, verticalTextView.contentSize.height - verticalTextView.bounds.height + adjusted.bottom)
        let target = min(max(verticalTextView.contentOffset.y + deltaPoints, minY), maxY)
        verticalTextView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        reportVerticalProgress(force: true)
        if let top = currentOriginalOffset() { shiftWindowIfNeeded(top: top) }
    }
    #endif
}
