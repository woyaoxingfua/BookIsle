import Combine
import PDFKit
import SwiftUI
import UIKit

struct PDFReaderView: UIViewControllerRepresentable {
    let fileURL: URL
    let initialLocator: ReadingLocator?
    let preferences: ReaderPreferences
    let center: ReaderCommandCenter
    var fontManager: CustomFontManager? = nil
    var customTheme: CustomReaderTheme? = nil
    let onProgress: (ReadingLocator, Double, String, String) -> Void
    let onSelection: (ReaderTextSelection) -> Void
    let onToggleChrome: () -> Void

    func makeUIViewController(context: Context) -> PDFReaderViewController {
        PDFReaderViewController(
            fileURL: fileURL,
            initialLocator: initialLocator,
            preferences: preferences,
            center: center,
            fontManager: fontManager,
            customTheme: customTheme,
            onProgress: onProgress,
            onSelection: onSelection,
            onToggleChrome: onToggleChrome
        )
    }

    func updateUIViewController(_ controller: PDFReaderViewController, context: Context) {
        controller.update(preferences: preferences, customTheme: customTheme)
        controller.updateCallbacks(
            onProgress: onProgress,
            onSelection: onSelection,
            onToggleChrome: onToggleChrome
        )
    }
}

final class PDFReaderViewController: UIViewController, UIGestureRecognizerDelegate, UITextViewDelegate {
    private let fileURL: URL
    private let initialLocator: ReadingLocator?
    private let center: ReaderCommandCenter
    private var fontManager: CustomFontManager?
    private var customTheme: CustomReaderTheme?
    private var preferences: ReaderPreferences
    private var onProgress: (ReadingLocator, Double, String, String) -> Void
    private var onSelection: (ReaderTextSelection) -> Void
    private var onToggleChrome: () -> Void

    private var activeBackgroundColor: UIColor {
        customTheme?.backgroundUIColor ?? preferences.theme.backgroundColor
    }

    private var activeTextColor: UIColor {
        customTheme?.textUIColor ?? preferences.theme.textColor
    }

    private var activeSecondaryTextColor: UIColor {
        customTheme?.secondaryTextUIColor ?? preferences.theme.secondaryTextColor
    }

    private let pdfView = PDFView()
    private let reflowTextView = UITextView()
    private let selectionButton = UIButton(type: .system)
    private let unlockButton = UIButton(type: .system)
    private let messageLabel = UILabel()
    private let warmPaperOverlay = UIView()
    private let nightInvertOverlay = UIView()
    private var document: PDFDocument?
    private var lockedDocument: PDFDocument?
    private var originalCropBoxes: [ObjectIdentifier: CGRect] = [:]
    private var appliedAutoCrop = false
    private var cropTask: Task<Void, Never>?
    private var documentWorker: PDFDocumentWorker? {
        didSet { center.searchPDF = documentWorker }
    }
    private var reflowMapping: SanitizedTXT?
    private var didPromptForPassword = false
    private var highlights: [Highlight] = []
    private var cancellables = Set<AnyCancellable>()
    private var didRestoreInitial = false
    private var isApplyingHighlights = false
    private var lastReportedPage = -1
    private var currentReflowPageIndex = 0
    private var lastLayoutSize: CGSize = .zero
    private var isZoomedToWidthInDoubleTap = false
    private var currentColumnQuadrant = 0

    init(
        fileURL: URL,
        initialLocator: ReadingLocator?,
        preferences: ReaderPreferences,
        center: ReaderCommandCenter,
        fontManager: CustomFontManager? = nil,
        customTheme: CustomReaderTheme? = nil,
        onProgress: @escaping (ReadingLocator, Double, String, String) -> Void,
        onSelection: @escaping (ReaderTextSelection) -> Void,
        onToggleChrome: @escaping () -> Void
    ) {
        self.fileURL = fileURL
        self.initialLocator = initialLocator
        self.preferences = preferences
        self.center = center
        self.fontManager = fontManager
        self.customTheme = customTheme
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

        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.backgroundColor = preferences.theme.backgroundColor
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        pdfView.minScaleFactor = 0.5
        pdfView.maxScaleFactor = 5
        pdfView.displaysPageBreaks = true
        pdfView.pageBreakMargins = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        view.addSubview(pdfView)
        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: view.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        warmPaperOverlay.translatesAutoresizingMaskIntoConstraints = false
        warmPaperOverlay.isUserInteractionEnabled = false
        warmPaperOverlay.layer.compositingFilter = "multiplyBlendMode"
        warmPaperOverlay.isHidden = true
        view.insertSubview(warmPaperOverlay, aboveSubview: pdfView)
        NSLayoutConstraint.activate([
            warmPaperOverlay.leadingAnchor.constraint(equalTo: pdfView.leadingAnchor),
            warmPaperOverlay.trailingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            warmPaperOverlay.topAnchor.constraint(equalTo: pdfView.topAnchor),
            warmPaperOverlay.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
        ])

        nightInvertOverlay.translatesAutoresizingMaskIntoConstraints = false
        nightInvertOverlay.backgroundColor = .white
        nightInvertOverlay.accessibilityIdentifier = "pdf-night-invert-overlay"
        nightInvertOverlay.isUserInteractionEnabled = false
        nightInvertOverlay.layer.compositingFilter = PDFAppearancePolicy.nightInvertFilterName
        nightInvertOverlay.isHidden = true
        view.insertSubview(nightInvertOverlay, aboveSubview: warmPaperOverlay)
        NSLayoutConstraint.activate([
            nightInvertOverlay.leadingAnchor.constraint(equalTo: pdfView.leadingAnchor),
            nightInvertOverlay.trailingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            nightInvertOverlay.topAnchor.constraint(equalTo: pdfView.topAnchor),
            nightInvertOverlay.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
        ])

        reflowTextView.translatesAutoresizingMaskIntoConstraints = false
        reflowTextView.delegate = self
        reflowTextView.isEditable = false
        reflowTextView.isSelectable = true
        reflowTextView.alwaysBounceVertical = true
        reflowTextView.contentInsetAdjustmentBehavior = .never
        reflowTextView.clipsToBounds = true
        reflowTextView.isHidden = true
        reflowTextView.accessibilityIdentifier = "pdf-reflow-text-view"
        view.addSubview(reflowTextView)
        NSLayoutConstraint.activate([
            reflowTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            reflowTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            reflowTextView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            reflowTextView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
        ])
        let reflowTap = UITapGestureRecognizer(target: self, action: #selector(handleReflowTap(_:)))
        reflowTap.cancelsTouchesInView = false
        reflowTextView.addGestureRecognizer(reflowTap)
        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleReflowSwipeLeft))
        swipeLeft.direction = .left
        reflowTextView.addGestureRecognizer(swipeLeft)
        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleReflowSwipeRight))
        swipeRight.direction = .right
        reflowTextView.addGestureRecognizer(swipeRight)

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center
        messageLabel.textColor = preferences.theme.secondaryTextColor
        messageLabel.font = .systemFont(ofSize: 16)
        messageLabel.isHidden = true
        view.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
        ])

        var unlockConfig = UIButton.Configuration.borderedProminent()
        unlockConfig.title = "输入密码解锁"
        unlockConfig.image = UIImage(systemName: "lock.open")
        unlockConfig.imagePadding = 6
        unlockConfig.cornerStyle = .capsule
        unlockButton.configuration = unlockConfig
        unlockButton.isHidden = true
        unlockButton.accessibilityIdentifier = "pdf-unlock-button"
        unlockButton.addTarget(self, action: #selector(unlockButtonTapped), for: .touchUpInside)
        unlockButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(unlockButton)
        NSLayoutConstraint.activate([
            unlockButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            unlockButton.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 16),
        ])

        var config = UIButton.Configuration.filled()
        config.title = "划线 / 笔记"
        config.image = UIImage(systemName: "highlighter")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor.label
        config.baseForegroundColor = UIColor.systemBackground
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        selectionButton.configuration = config
        selectionButton.isHidden = true
        selectionButton.accessibilityIdentifier = "pdf-highlight-selection"
        selectionButton.addTarget(self, action: #selector(createSelectionHighlight), for: .touchUpInside)
        view.addSubview(selectionButton)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delegate = self
        pdfView.addGestureRecognizer(doubleTap)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        tap.require(toFail: doubleTap)
        pdfView.addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pageChanged),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(selectionChanged),
            name: .PDFViewSelectionChanged,
            object: pdfView
        )

        highlights = center.highlights
        center.$highlights
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                guard let self else { return }
                self.highlights = value
                self.applyHighlights()
            }
            .store(in: &cancellables)

        center.jumpHandler = { [weak self] locator in
            self?.jump(to: locator)
        }
        center.jumpToProgressionHandler = { [weak self] fraction in
            guard let self, let document = self.document, document.pageCount > 0 else { return }
            let clamped = min(max(fraction, 0), 1)
            let count = document.pageCount
            let pageIndex = min(max(Int((clamped * Double(max(count - 1, 0))).rounded()), 0), count - 1)
            self.jump(to: .pdf(PDFLocator(pageIndex: pageIndex, progression: clamped)))
        }
        center.stepPageHandler = { [weak self] delta in
            guard let self else { return false }
            return self.stepPage(by: delta)
        }
        center.smoothScrollHandler = { [weak self] points in
            guard let self, points > 0,
                  (self.preferences.pdfDisplayLayoutMode == .fitWidthScroll || self.preferences.pdfDisplayLayoutMode == .continuousVertical),
                  let scrollView = self.findPDFScrollView() else { return false }
            let adjusted = scrollView.adjustedContentInset
            let minY = -adjusted.top
            let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + adjusted.bottom)
            let currentY = scrollView.contentOffset.y
            guard currentY < maxY - 2 else {
                self.center.onReachBookEnd?()
                return false
            }
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: min(maxY, currentY + points)), animated: false)
            return true
        }

        openDocument()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if lockedDocument != nil, !didPromptForPassword {
            didPromptForPassword = true
            promptForPasswordIfNeeded(retryMessage: nil)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width: CGFloat = 168
        selectionButton.frame = CGRect(
            x: (view.bounds.width - width) / 2,
            y: view.bounds.height - view.safeAreaInsets.bottom - 104,
            width: width,
            height: 44
        )
        if !didRestoreInitial, document != nil {
            didRestoreInitial = true
            restoreInitialPosition()
            lastLayoutSize = view.bounds.size
        } else if document != nil, view.bounds.size != lastLayoutSize, view.bounds.width > 1 {
            lastLayoutSize = view.bounds.size
            if preferences.pdfDisplayLayoutMode == .fitWidthScroll {
                applyFitWidthScale()
            } else if preferences.pdfDisplayLayoutMode == .twoColumnSplit {
                applyColumnRect()
            } else if preferences.pdfDisplayLayoutMode == .textReflow {
                renderReflowPage()
            }
        }
    }

    deinit {
        cropTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    func update(preferences newPreferences: ReaderPreferences, customTheme newCustomTheme: CustomReaderTheme? = nil) {
        let clamped = newPreferences.clamped()
        guard clamped != preferences || newCustomTheme != customTheme else { return }
        preferences = clamped
        customTheme = newCustomTheme
        guard isViewLoaded else { return }
        view.backgroundColor = activeBackgroundColor
        messageLabel.textColor = activeSecondaryTextColor
        applyDisplayOptions()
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

    private func openDocument() {
        guard let opened = PDFDocument(url: fileURL) else {
            showMessage("无法打开 PDF 文件。")
            return
        }
        if opened.isLocked {
            lockedDocument = opened
            showMessage("此 PDF 已加密，需要输入密码后才能阅读。", showUnlockButton: true)
            return
        }
        install(document: opened)
    }

    private func install(document opened: PDFDocument) {
        document = opened
        lockedDocument = nil
        didPromptForPassword = false
        appliedAutoCrop = false
        originalCropBoxes = [:]
        pdfView.document = opened
        pdfView.isHidden = false
        pdfView.autoScales = true
        messageLabel.isHidden = true
        unlockButton.isHidden = true
        buildTOC(from: opened)
        applyHighlights()
        applyDisplayOptions()
        didRestoreInitial = false
        view.setNeedsLayout()
        view.layoutIfNeeded()
        restoreInitialPosition()
        didRestoreInitial = true
    }

    private func showMessage(_ message: String, showUnlockButton: Bool = false) {
        messageLabel.text = message
        messageLabel.isHidden = false
        unlockButton.isHidden = !showUnlockButton
        pdfView.isHidden = true
        reflowTextView.isHidden = true
        warmPaperOverlay.isHidden = true
        nightInvertOverlay.isHidden = true
    }

    // MARK: - Password unlock

    @objc private func unlockButtonTapped() {
        didPromptForPassword = true
        promptForPasswordIfNeeded(retryMessage: nil)
    }

    private func promptForPasswordIfNeeded(retryMessage: String?) {
        guard let lockedDocument, presentedViewController == nil else { return }
        let isRetry = retryMessage != nil
        let alert = UIAlertController(
            title: isRetry ? "密码错误" : "此 PDF 已加密",
            message: isRetry ? "密码不正确，请重新输入。" : "请输入密码解锁 PDF。错误密码不会修改书库。",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = "PDF 密码"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.accessibilityIdentifier = "pdf-password-field"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.showMessage("需要密码才能打开这本加密 PDF。", showUnlockButton: true)
        })
        alert.addAction(UIAlertAction(title: "解锁", style: .default) { [weak self, weak alert] _ in
            guard let self, let locked = self.lockedDocument else { return }
            let password = alert?.textFields?.first?.text ?? ""
            switch PDFUnlockService.unlock(locked, password: password) {
            case .unlocked, .alreadyUnlocked:
                self.documentWorker = PDFDocumentWorker(url: self.fileURL, password: password)
                self.install(document: locked)
            case .wrongPassword:
                DispatchQueue.main.async {
                    self.promptForPasswordIfNeeded(retryMessage: "密码错误")
                }
            }
        })
        present(alert, animated: true)
    }

    // MARK: - Display options

    private func applyDisplayOptions() {
        guard document != nil else {
            warmPaperOverlay.isHidden = true
            nightInvertOverlay.isHidden = true
            reflowTextView.isHidden = true
            return
        }
        applyAutoCropIfNeeded()

        let mode = preferences.pdfDisplayLayoutMode
        if mode == .textReflow {
            if let page = pdfView.currentPage, let document {
                let idx = document.index(for: page)
                if idx != NSNotFound { currentReflowPageIndex = idx }
            }
            pdfView.isHidden = true
            warmPaperOverlay.isHidden = true
            nightInvertOverlay.isHidden = true
            reflowTextView.isHidden = false
            renderReflowPage()
            reportCurrentPage(force: true)
            return
        }

        reflowTextView.isHidden = true
        pdfView.isHidden = false
        switch mode {
        case .fitWidthScroll:
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.autoScales = false
            applyFitWidthScale()
        case .singlePageHorizontal:
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.autoScales = true
        case .continuousVertical:
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.autoScales = true
        case .twoColumnSplit:
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .vertical
            pdfView.autoScales = false
            applyColumnRect()
        case .textReflow:
            break
        }

        if let document, let page = document.page(at: min(max(currentReflowPageIndex, 0), max(document.pageCount - 1, 0))) {
            let currentIdx = pdfView.currentPage.map { document.index(for: $0) } ?? NSNotFound
            if currentIdx != currentReflowPageIndex {
                pdfView.go(to: page)
            }
        }

        let shouldInvert = PDFAppearancePolicy.shouldApplyNightInvert(preferences: preferences)
        // White under the difference overlay becomes pure black, so the page
        // margins stay dark while white paper turns dark and ink turns light.
        pdfView.backgroundColor = shouldInvert ? .white : activeBackgroundColor
        nightInvertOverlay.isHidden = !shouldInvert || pdfView.isHidden

        let showWarm = !shouldInvert
            && preferences.pdfWarmPaperFilter
            && (preferences.theme == .paper || preferences.theme == .sepia)
            && !pdfView.isHidden
        warmPaperOverlay.backgroundColor = preferences.theme.backgroundColor
        warmPaperOverlay.isHidden = !showWarm
    }

    private func findPDFScrollView() -> UIScrollView? {
        func search(_ view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView { return sv }
            for sub in view.subviews {
                if let found = search(sub) { return found }
            }
            return nil
        }
        return search(pdfView)
    }

    private func applyColumnRect() {
        guard let page = pdfView.currentPage ?? document?.page(at: 0) else { return }
        let crop = page.bounds(for: .cropBox)
        let target = PDFColumnStepper.rect(in: crop, quadrant: currentColumnQuadrant)
        pdfView.go(to: target, on: page)
    }

    private func applyFitWidthScale() {
        guard let page = pdfView.currentPage ?? document?.page(at: 0) else { return }
        let viewWidth = pdfView.bounds.width
        guard viewWidth > 20 else { return }
        let cropBounds = page.bounds(for: .cropBox)
        let pageWidth = cropBounds.width > 1 ? cropBounds.width : page.bounds(for: .mediaBox).width
        guard pageWidth > 1 else { return }
        let targetScale = (viewWidth - 4) / pageWidth
        let minAllowed = max(0.35, min(pdfView.scaleFactorForSizeToFit, targetScale * 0.7))
        pdfView.minScaleFactor = minAllowed
        pdfView.maxScaleFactor = max(5.0, targetScale * 3.0)
        pdfView.scaleFactor = min(max(targetScale, minAllowed), pdfView.maxScaleFactor)
        isZoomedToWidthInDoubleTap = true
    }

    private func renderReflowPage() {
        guard let document, document.pageCount > 0 else { return }
        currentReflowPageIndex = min(max(currentReflowPageIndex, 0), document.pageCount - 1)
        guard let page = document.page(at: currentReflowPageIndex) else { return }
        reflowMapping = PDFReflowExtractor.mapped(page.string ?? "", mode: preferences.chineseConversion)
        let converted = reflowMapping?.renderedText ?? PDFReflowExtractor.extractCleanText(from: page)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = CGFloat(preferences.lineSpacing)
        paragraph.paragraphSpacing = CGFloat(preferences.paragraphSpacing)
        paragraph.alignment = preferences.textAlignment.nsTextAlignment
        let font = fontManager?.resolvedFont(
            customFontID: preferences.customFontID,
            fallback: preferences.fontFamily,
            size: CGFloat(preferences.fontSize)
        ) ?? preferences.fontFamily.uiFont(size: CGFloat(preferences.fontSize))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: activeTextColor,
            .paragraphStyle: paragraph,
        ]
        reflowTextView.contentInsetAdjustmentBehavior = .never
        reflowTextView.backgroundColor = activeBackgroundColor
        reflowTextView.textContainerInset = UIEdgeInsets(
            top: 10,
            left: CGFloat(preferences.horizontalPadding),
            bottom: 16,
            right: CGFloat(preferences.horizontalPadding)
        )
        let attributed = NSMutableAttributedString(string: converted, attributes: attrs)
        if let map = reflowMapping {
            for mark in highlights {
                guard case .pdf(let location) = mark.locator else { continue }
                let first = mark.pdfStartPage ?? location.pageIndex
                let last = mark.pdfEndPage ?? first
                guard first <= currentReflowPageIndex, currentReflowPageIndex <= last else { continue }
                let range: NSRange
                if let a = mark.pdfStartCharOffset, let b = mark.pdfEndCharOffset {
                    let start = currentReflowPageIndex == first ? a : 0
                    let end = currentReflowPageIndex == last ? b : map.originalLength
                    guard start >= 0, end > start, end <= map.originalLength else { continue }
                    range = map.renderedRange(forOriginal: NSRange(location: start, length: end - start))
                } else {
                    guard !mark.quote.isEmpty else { continue }
                    let raw = map.originalText as NSString
                    let match = raw.range(of: mark.quote)
                    guard match.location != NSNotFound,
                          raw.range(of: mark.quote, options: .backwards) == match else { continue }
                    range = map.renderedRange(forOriginal: match)
                }
                guard range.length > 0, NSMaxRange(range) <= attributed.length else { continue }
                if mark.style == .underline {
                    attributed.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                              .underlineColor: mark.color.uiColor], range: range)
                } else {
                    attributed.addAttribute(.backgroundColor, value: mark.color.uiColor.withAlphaComponent(0.38), range: range)
                }
            }
        }
        reflowTextView.attributedText = attributed
        reflowTextView.setContentOffset(.zero, animated: false)
    }

    @discardableResult
    private func stepPage(by delta: Int) -> Bool {
        guard let document, delta != 0 else { return false }
        if preferences.pdfDisplayLayoutMode == .textReflow {
            let next = currentReflowPageIndex + delta
            if next >= document.pageCount {
                center.onReachBookEnd?()
                return false
            }
            guard next >= 0 else { return false }
            currentReflowPageIndex = next
            if let page = document.page(at: next) {
                pdfView.go(to: page)
            }
            renderReflowPage()
            reportCurrentPage(force: true)
            return true
        }
        if preferences.pdfDisplayLayoutMode == .twoColumnSplit {
            let next = PDFColumnStepper.step(currentQuadrant: currentColumnQuadrant, delta: delta)
            if next.pageDelta == 0 {
                currentColumnQuadrant = next.quadrant
                applyColumnRect()
                return true
            } else if next.pageDelta > 0 {
                guard pdfView.canGoToNextPage else {
                    center.onReachBookEnd?()
                    return false
                }
                currentColumnQuadrant = 0
                pdfView.goToNextPage(nil)
                applyColumnRect()
                return true
            } else {
                guard pdfView.canGoToPreviousPage else { return false }
                currentColumnQuadrant = 3
                pdfView.goToPreviousPage(nil)
                applyColumnRect()
                return true
            }
        }
        if preferences.pdfDisplayLayoutMode == .fitWidthScroll,
           let scrollView = findPDFScrollView() {
            let contentH = scrollView.contentSize.height + scrollView.adjustedContentInset.top + scrollView.adjustedContentInset.bottom
            let currentY = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            if let nextY = PDFViewportStepper.nextScrollOffsetY(
                currentY: currentY,
                contentHeight: contentH,
                viewportHeight: scrollView.bounds.height,
                delta: delta
            ) {
                scrollView.setContentOffset(
                    CGPoint(x: scrollView.contentOffset.x, y: nextY - scrollView.adjustedContentInset.top),
                    animated: true
                )
                return true
            }
        }
        if delta > 0 {
            guard pdfView.canGoToNextPage else {
                center.onReachBookEnd?()
                return false
            }
            pdfView.goToNextPage(nil)
            return true
        } else {
            guard pdfView.canGoToPreviousPage else { return false }
            pdfView.goToPreviousPage(nil)
            return true
        }
    }

    private func applyAutoCropIfNeeded() {
        guard let document else { return }
        if preferences.pdfAutoCropWhitespace {
            guard !appliedAutoCrop else { return }
            appliedAutoCrop = true
            let url = fileURL, count = document.pageCount
            let current = pdfView.currentPage.map { document.index(for: $0) } ?? currentReflowPageIndex
            let start = min(max(0, current), max(0, count - 1))
            let existing = documentWorker
            cropTask = Task { [weak self, weak document] in
                let created = await Task.detached(priority: .utility) {
                    existing ?? PDFDocumentWorker(url: url, password: nil)
                }.value
                guard let worker = created, !Task.isCancelled else { return }
                self?.documentWorker = worker
                for distance in 0..<count {
                    for index in distance == 0 ? [start] : [start + distance, start - distance] {
                        guard !Task.isCancelled else { return }
                        guard (0..<count).contains(index), let normalized = await worker.crop(index),
                              !Task.isCancelled, let self, let document, self.document === document,
                              let page = document.page(at: index) else { continue }
                        self.originalCropBoxes[ObjectIdentifier(page)] = page.bounds(for: .cropBox)
                        page.setBounds(PDFCropCalculator.cropBox(from: normalized, in: page.bounds(for: .mediaBox)), for: .cropBox)
                        if distance < 2 || distance % 12 == 0 { self.pdfView.layoutDocumentView() }
                    }
                }
                if !Task.isCancelled { self?.pdfView.layoutDocumentView() }
            }
        } else if appliedAutoCrop {
            cropTask?.cancel()
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index), let box = originalCropBoxes[ObjectIdentifier(page)] else { continue }
                page.setBounds(box, for: .cropBox)
            }
            originalCropBoxes.removeAll()
            appliedAutoCrop = false
            pdfView.layoutDocumentView()
        }
    }

    private func restoreInitialPosition() {
        guard let document else { return }
        if let initialLocator, case let .pdf(locator) = initialLocator {
            let index = min(max(locator.pageIndex, 0), document.pageCount - 1)
            currentReflowPageIndex = index
            if let page = document.page(at: index) {
                pdfView.go(to: page)
            }
        }
        if preferences.pdfDisplayLayoutMode == .fitWidthScroll {
            applyFitWidthScale()
        } else if preferences.pdfDisplayLayoutMode == .twoColumnSplit {
            applyColumnRect()
        } else if preferences.pdfDisplayLayoutMode == .textReflow {
            renderReflowPage()
        }
        reportCurrentPage(force: true)
    }

    private func buildTOC(from document: PDFDocument) {
        guard let root = document.outlineRoot else {
            center.toc = []
            return
        }
        var entries: [TOCEntry] = []
        var serial = 0
        let pageCount = max(document.pageCount, 1)

        func visit(_ outline: PDFOutline, depth: Int) {
            for index in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: index) else { continue }
                let title = (child.label ?? "未命名").trimmingCharacters(in: .whitespacesAndNewlines)
                var destinationPage: PDFPage?
                if let destination = child.destination {
                    destinationPage = destination.page
                } else if let action = child.action as? PDFActionGoTo {
                    destinationPage = action.destination.page
                }
                if let page = destinationPage {
                    let pageIndex = document.index(for: page)
                    if pageIndex != NSNotFound, pageIndex >= 0, pageIndex < document.pageCount {
                        serial += 1
                        let progression = pageCount <= 1 ? 1.0 : Double(pageIndex) / Double(pageCount - 1)
                        entries.append(
                            TOCEntry(
                                id: "pdf-\(serial)",
                                title: title.isEmpty ? "未命名" : title,
                                depth: depth,
                                locator: .pdf(PDFLocator(pageIndex: pageIndex, progression: progression))
                            )
                        )
                    }
                }
                if child.numberOfChildren > 0 {
                    visit(child, depth: depth + 1)
                }
            }
        }

        visit(root, depth: 0)
        center.toc = entries
    }

    private func jump(to locator: ReadingLocator) {
        guard case let .pdf(target) = locator, let document else { return }
        let index = min(max(target.pageIndex, 0), document.pageCount - 1)
        currentReflowPageIndex = index
        currentColumnQuadrant = 0
        guard let page = document.page(at: index) else { return }
        pdfView.go(to: page)
        if preferences.pdfDisplayLayoutMode == .textReflow {
            renderReflowPage()
        } else if preferences.pdfDisplayLayoutMode == .twoColumnSplit {
            applyColumnRect()
        }
        pdfView.clearSelection()
        selectionButton.isHidden = true
        reportCurrentPage(force: true)
    }

    @objc private func pageChanged() {
        reportCurrentPage(force: false)
    }

    private func reportCurrentPage(force: Bool) {
        guard let document else { return }
        let count = max(document.pageCount, 1)
        let index: Int
        let page: PDFPage
        if preferences.pdfDisplayLayoutMode == .textReflow {
            index = min(max(currentReflowPageIndex, 0), count - 1)
            guard let p = document.page(at: index) else { return }
            page = p
        } else {
            guard let p = pdfView.currentPage else { return }
            let found = document.index(for: p)
            guard found != NSNotFound, found >= 0, found < document.pageCount else { return }
            index = found
            page = p
            currentReflowPageIndex = index
        }
        if !force, index == lastReportedPage { return }
        lastReportedPage = index
        let progression = count <= 1 ? 1.0 : Double(index) / Double(count - 1)
        let title = "第 \(index + 1) 页 / 共 \(count) 页"
        let locator = ReadingLocator.pdf(PDFLocator(pageIndex: index, progression: progression))
        let excerpt = String(
            (page.string ?? "")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(90)
        )
        center.currentLocator = locator
        center.progression = progression
        center.currentTitle = title
        center.currentExcerpt = excerpt
        onProgress(locator, progression, title, excerpt)
    }

    // MARK: - Selection

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView === reflowTextView, !textView.isHidden else { return }
        selectionButton.isHidden = textView.selectedRange.length == 0 || reflowMapping == nil
        selectionButton.isEnabled = true
        selectionButton.configuration?.title = "划线 / 笔记"
    }

    private func activeSelection() -> PDFSelection? {
        guard preferences.pdfDisplayLayoutMode == .textReflow else { return pdfView.currentSelection }
        guard let page = document?.page(at: currentReflowPageIndex), let mapping = reflowMapping,
              reflowTextView.selectedRange.length > 0 else { return nil }
        let range = mapping.originalRange(forRendered: reflowTextView.selectedRange)
        guard range.length > 0, NSMaxRange(range) <= page.numberOfCharacters else { return nil }
        return page.selection(for: range)
    }

    @objc private func selectionChanged() {
        let selection = activeSelection()
        let text = selection?.string?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty, let selection else {
            selectionButton.isHidden = true
            return
        }
        let isSinglePage = Set(selection.pages.map { ObjectIdentifier($0) }).count == 1
        var config = selectionButton.configuration ?? .filled()
        config.title = isSinglePage ? "划线 / 笔记" : "跨页划线 / 笔记"
        selectionButton.configuration = config
        selectionButton.isEnabled = true
        selectionButton.isHidden = false
    }

    @objc private func createSelectionHighlight() {
        guard
            let document,
            let selection = activeSelection(),
            let rawText = selection.string,
            !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !selection.pages.isEmpty
        else { return }
        let orderedPages: [(page: PDFPage, index: Int)] = selection.pages.compactMap { page in
            let index = document.index(for: page)
            guard index != NSNotFound, index >= 0, index < document.pageCount else { return nil }
            return (page, index)
        }.sorted { $0.index < $1.index }
        guard let firstPage = orderedPages.first, let lastPage = orderedPages.last else { return }
        let count = max(document.pageCount, 1)

        var pageRects: [PDFPageRect] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let pageIndex = document.index(for: page)
                guard pageIndex != NSNotFound, pageIndex >= 0, pageIndex < document.pageCount else { continue }
                let pageBounds = page.bounds(for: .mediaBox)
                guard pageBounds.width > 0, pageBounds.height > 0 else { continue }
                let rect = line.bounds(for: page)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                let normX = (rect.minX - pageBounds.minX) / pageBounds.width
                let normY = (pageBounds.maxY - rect.maxY) / pageBounds.height
                let normW = rect.width / pageBounds.width
                let normH = rect.height / pageBounds.height
                pageRects.append(
                    PDFPageRect(
                        pageIndex: pageIndex,
                        rect: PDFRect(
                            x: Double(min(max(normX, 0), 1)),
                            y: Double(min(max(normY, 0), 1)),
                            width: Double(min(max(normW, 0), 1)),
                            height: Double(min(max(normH, 0), 1))
                        )
                    )
                )
            }
        }
        guard !pageRects.isEmpty else { return }

        let firstRangeCount = selection.numberOfTextRanges(on: firstPage.page)
        let lastRangeCount = selection.numberOfTextRanges(on: lastPage.page)
        let firstCharRange = firstRangeCount > 0
            ? selection.range(at: 0, on: firstPage.page)
            : NSRange(location: NSNotFound, length: 0)
        let lastCharRange = lastRangeCount > 0
            ? selection.range(at: lastRangeCount - 1, on: lastPage.page)
            : NSRange(location: NSNotFound, length: 0)
        let startCharOffset = firstCharRange.location == NSNotFound ? 0 : max(0, firstCharRange.location)
        let endCharOffset: Int
        if lastCharRange.location == NSNotFound {
            endCharOffset = lastPage.page.numberOfCharacters
        } else {
            endCharOffset = max(0, lastCharRange.location + lastCharRange.length)
        }
        let progression = count <= 1 ? 1.0 : Double(firstPage.index) / Double(count - 1)
        let locator = ReadingLocator.pdf(PDFLocator(pageIndex: firstPage.index, progression: progression))
        let quote = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let legacyRects = pageRects.filter { $0.pageIndex == firstPage.index }.map(\.rect)
        pdfView.clearSelection()
        reflowTextView.selectedRange = NSRange(location: 0, length: 0)
        selectionButton.isHidden = true
        onSelection(
            ReaderTextSelection(
                locator: locator,
                quote: quote,
                txtRangeStart: nil,
                txtRangeEnd: nil,
                pdfRects: legacyRects.isEmpty ? nil : legacyRects,
                pdfStartPage: firstPage.index,
                pdfStartCharOffset: startCharOffset,
                pdfEndPage: lastPage.index,
                pdfEndCharOffset: endCharOffset,
                pdfPageRects: pageRects
            )
        )
    }

    // MARK: - Highlights

    private func applyHighlights() {
        guard !isApplyingHighlights, let document else { return }
        isApplyingHighlights = true
        defer { isApplyingHighlights = false }
        if preferences.pdfDisplayLayoutMode == .textReflow {
            let offset = reflowTextView.contentOffset
            renderReflowPage()
            reflowTextView.setContentOffset(offset, animated: false)
        }
        let marker = "LocalReader:"

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            for annotation in page.annotations where annotation.userName?.hasPrefix(marker) == true {
                page.removeAnnotation(annotation)
            }
        }

        for highlight in highlights {
            let pageRects: [PDFPageRect]
            if let stored = highlight.pdfPageRects, !stored.isEmpty {
                pageRects = stored
            } else if case let .pdf(locator) = highlight.locator,
                      let legacyRects = highlight.pdfRects,
                      !legacyRects.isEmpty
            {
                pageRects = legacyRects.map { PDFPageRect(pageIndex: locator.pageIndex, rect: $0) }
            } else {
                continue
            }
            let isUnderline = highlight.style == .underline
            let color = highlight.color.uiColor.withAlphaComponent(isUnderline ? 0.95 : 0.38)
            for item in pageRects {
                guard
                    item.pageIndex >= 0,
                    item.pageIndex < document.pageCount,
                    let page = document.page(at: item.pageIndex)
                else { continue }
                let bounds = page.bounds(for: .mediaBox)
                guard bounds.width > 0, bounds.height > 0 else { continue }
                let rect = item.rect
                let x = bounds.minX + CGFloat(rect.x) * bounds.width
                let w = CGFloat(rect.width) * bounds.width
                let h = CGFloat(rect.height) * bounds.height
                let y = bounds.maxY - CGFloat(rect.y) * bounds.height - h
                let annotationRect = CGRect(x: x, y: y, width: w, height: h)
                let annotation = PDFAnnotation(
                    bounds: annotationRect,
                    forType: isUnderline ? .underline : .highlight,
                    withProperties: nil
                )
                annotation.color = color
                annotation.userName = "\(marker)\(highlight.id)"
                annotation.contents = highlight.note
                annotation.shouldPrint = false
                page.addAnnotation(annotation)
            }
        }
        pdfView.layoutDocumentView()
    }

    // MARK: - Chrome tap

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        if let selection = pdfView.currentSelection, !(selection.string ?? "").isEmpty { return }
        if isZoomedToWidthInDoubleTap {
            pdfView.scaleFactor = pdfView.scaleFactorForSizeToFit
            isZoomedToWidthInDoubleTap = false
        } else {
            applyFitWidthScale()
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        if let selection = pdfView.currentSelection, !(selection.string ?? "").isEmpty {
            return
        }
        let location = recognizer.location(in: pdfView)
        let fraction = pdfView.bounds.width > 0 ? location.x / pdfView.bounds.width : 0.5
        switch ReaderTapZoneResolver.action(xFraction: fraction, preset: preferences.pageTurnTapPreset) {
        case .previousPage: stepPage(by: -1)
        case .nextPage: stepPage(by: 1)
        case .toggleChrome: onToggleChrome()
        }
    }

    @objc private func handleReflowTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, reflowTextView.selectedRange.length == 0 else { return }
        let location = recognizer.location(in: reflowTextView)
        let fraction = reflowTextView.bounds.width > 0 ? location.x / reflowTextView.bounds.width : 0.5
        switch ReaderTapZoneResolver.action(xFraction: fraction, preset: preferences.pageTurnTapPreset) {
        case .previousPage: stepPage(by: -1)
        case .nextPage: stepPage(by: 1)
        case .toggleChrome: onToggleChrome()
        }
    }

    @objc private func handleReflowSwipeLeft() {
        stepPage(by: 1)
    }

    @objc private func handleReflowSwipeRight() {
        stepPage(by: -1)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    #if DEBUG
    var debugReflowTextViewForTesting: UITextView { reflowTextView }
    var debugCurrentColumnQuadrantForTesting: Int { currentColumnQuadrant }
    func debugSetColumnQuadrantForTesting(_ quadrant: Int) { currentColumnQuadrant = quadrant }
    var debugHighlightAnnotationCountsByPage: [Int: Int] {
        guard let document else { return [:] }
        var counts: [Int: Int] = [:]
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let count = page.annotations.filter { $0.userName?.hasPrefix("LocalReader:") == true }.count
            if count > 0 { counts[pageIndex] = count }
        }
        return counts
    }
    #endif
}
