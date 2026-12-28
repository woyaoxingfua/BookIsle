import UIKit

final class FootnotePreviewView: UIView {
    var onClose: (() -> Void)?

    private let cardView = UIView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let textView = UITextView()
    private var textHeightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        alpha = 0

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.layer.cornerRadius = 16
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 0.5
        cardView.layer.shadowColor = UIColor.black.cgColor
        cardView.layer.shadowOpacity = 0.22
        cardView.layer.shadowRadius = 16
        cardView.layer.shadowOffset = CGSize(width: 0, height: 6)
        addSubview(cardView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.numberOfLines = 1

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.accessibilityLabel = "关闭脚注预览"
        closeButton.accessibilityIdentifier = "epub-footnote-close"
        closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.font = .systemFont(ofSize: 15)
        textView.adjustsFontForContentSizeCategory = false
        textView.dataDetectorTypes = []
        textView.accessibilityIdentifier = "epub-footnote-text"

        cardView.addSubview(titleLabel)
        cardView.addSubview(closeButton)
        cardView.addSubview(textView)

        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor),
            cardView.topAnchor.constraint(equalTo: topAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            titleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),

            closeButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 30),
            closeButton.heightAnchor.constraint(equalToConstant: 30),

            textView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            textView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            textView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -14),
        ])
        accessibilityIdentifier = "epub-footnote-preview"
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: ReaderTheme) {
        titleLabel.textColor = theme.secondaryTextColor
        closeButton.tintColor = theme.secondaryTextColor
        cardView.backgroundColor = theme.backgroundColor
        cardView.layer.borderColor = theme.textColor.withAlphaComponent(0.12).cgColor
        textView.textColor = theme.textColor
    }

    func configure(title: String, text: String, theme: ReaderTheme, maxWidth: CGFloat,
                   runs: [[String: Any]]? = nil, conversion: ChineseConversionMode = .none) {
        titleLabel.text = title
        applyTheme(theme)
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let rich = NSMutableAttributedString(string: "")
        let base = UIFont.systemFont(ofSize: 15)
        if let runs, runs.count <= 2048 {
            for run in runs {
                guard let value = run["text"] as? String else { continue }
                var traits: UIFontDescriptor.SymbolicTraits = []
                if run["bold"] as? Bool == true { traits.insert(.traitBold) }
                if run["italic"] as? Bool == true { traits.insert(.traitItalic) }
                let descriptor = base.fontDescriptor.withSymbolicTraits(traits) ?? base.fontDescriptor
                rich.append(NSAttributedString(string: ChineseVariantConverter.convert(value, mode: conversion),
                    attributes: [.font: UIFont(descriptor: descriptor, size: 15), .foregroundColor: theme.textColor]))
            }
        }
        if rich.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textView.font = base
            textView.text = cleaned.isEmpty ? "未能加载该注释的内容。" : cleaned
        } else {
            textView.attributedText = rich
        }
        let contentWidth = max(maxWidth - 32, 120)
        let measured = textView.attributedText.boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height.rounded(.up)
        let clampedHeight = min(max(measured + 4, 38), 250)
        textHeightConstraint?.isActive = false
        let constraint = textView.heightAnchor.constraint(equalToConstant: clampedHeight)
        constraint.isActive = true
        textHeightConstraint = constraint
        textView.isScrollEnabled = measured + 4 > 250
    }

    func present(animated: Bool = true) {
        isHidden = false
        let animations = {
            self.alpha = 1
            self.transform = .identity
        }
        if animated {
            alpha = 0
            transform = CGAffineTransform(translationX: 0, y: 14)
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut], animations: animations)
        } else {
            animations()
        }
    }

    func dismiss(animated: Bool = true) {
        guard !isHidden else { return }
        let finish = {
            self.isHidden = true
            self.alpha = 0
        }
        if animated {
            UIView.animate(withDuration: 0.16, animations: {
                self.alpha = 0
                self.transform = CGAffineTransform(translationX: 0, y: 10)
            }, completion: { _ in finish() })
        } else {
            finish()
        }
    }

    @objc private func handleClose() {
        dismiss()
        onClose?()
    }
}

/// 图片画廊条目：可携带已解码图片，或仅提供资源路径由原生侧按需读取。
struct EPUBImageGalleryItem {
    let image: UIImage?
    let src: String?
    let caption: String?
}

/// Native full-screen image gallery: pure black background, pinch zoom,
/// double-tap to reset/zoom, horizontal paging, share/save, swipe-down dismiss.
@MainActor
final class ImageZoomViewController: UIViewController,
    UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate
{
    private let galleryItems: [EPUBImageGalleryItem]
    private let imageLoader: ((String) async -> UIImage?)?
    private var imageCache: [String: UIImage] = [:]
    private(set) var currentIndex: Int

    var itemCount: Int { galleryItems.count }

    private let pageViewController = UIPageViewController(
        transitionStyle: .scroll,
        navigationOrientation: .horizontal,
        options: nil
    )
    private let topBar = UIView()
    private let closeButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let counterLabel = UILabel()
    private let captionLabel = UILabel()
    private var dismissPan: UIPanGestureRecognizer?
    private var currentPage: ImageZoomPageViewController?
    private var overlaysVisible = true
    private var captionZoomScale: CGFloat = 1

    convenience init(image: UIImage, caption: String? = nil) {
        self.init(
            items: [EPUBImageGalleryItem(image: image, src: nil, caption: caption)],
            initialIndex: 0,
            imageLoader: nil
        )
    }

    init(items: [EPUBImageGalleryItem], initialIndex: Int = 0, imageLoader: ((String) async -> UIImage?)? = nil) {
        // 空列表退化为一个占位项，避免数据源越界崩溃。
        let resolved = items.isEmpty
            ? [EPUBImageGalleryItem(image: nil, src: nil, caption: nil)]
            : items
        self.galleryItems = resolved
        self.currentIndex = min(max(initialIndex, 0), resolved.count - 1)
        self.imageLoader = imageLoader
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "image-zoom-viewer"

        pageViewController.dataSource = self
        pageViewController.delegate = self
        pageViewController.view.backgroundColor = .clear
        pageViewController.view.frame = view.bounds
        pageViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(pageViewController)
        view.addSubview(pageViewController.view)
        pageViewController.didMove(toParent: self)
        for case let scroll as UIScrollView in pageViewController.view.subviews {
            scroll.backgroundColor = .clear
            scroll.showsHorizontalScrollIndicator = false
        }
        let initialPage = makePage(at: currentIndex)
        pageViewController.setViewControllers([initialPage], direction: .forward, animated: false)
        currentPage = initialPage

        setupTopBar()
        setupCaptionLabel()
        setupDismissPan()

        captionZoomScale = initialPage.currentZoomScale
        updateChrome()
    }

    // MARK: - Setup

    private func setupTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = .clear
        view.addSubview(topBar)

        var closeConfig = UIButton.Configuration.filled()
        closeConfig.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        closeConfig.baseBackgroundColor = UIColor.white.withAlphaComponent(0.16)
        closeConfig.baseForegroundColor = .white
        closeConfig.cornerStyle = .capsule
        closeButton.configuration = closeConfig
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.accessibilityLabel = "关闭图片预览"
        closeButton.accessibilityIdentifier = "image-zoom-close"
        closeButton.addTarget(self, action: #selector(closePreview), for: .touchUpInside)
        topBar.addSubview(closeButton)

        var shareConfig = UIButton.Configuration.filled()
        shareConfig.image = UIImage(
            systemName: "square.and.arrow.up",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        shareConfig.baseBackgroundColor = UIColor.white.withAlphaComponent(0.16)
        shareConfig.baseForegroundColor = .white
        shareConfig.cornerStyle = .capsule
        shareButton.configuration = shareConfig
        shareButton.translatesAutoresizingMaskIntoConstraints = false
        shareButton.accessibilityLabel = "分享或保存图片"
        shareButton.accessibilityIdentifier = "image-zoom-share"
        shareButton.addTarget(self, action: #selector(shareCurrentImage), for: .touchUpInside)
        topBar.addSubview(shareButton)

        counterLabel.translatesAutoresizingMaskIntoConstraints = false
        counterLabel.textColor = .white
        counterLabel.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        counterLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        counterLabel.textAlignment = .center
        counterLabel.layer.cornerRadius = 15
        counterLabel.layer.masksToBounds = true
        counterLabel.accessibilityIdentifier = "image-zoom-counter"
        counterLabel.isHidden = galleryItems.count <= 1
        topBar.addSubview(counterLabel)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 44),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -16),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),

            shareButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -10),
            shareButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            shareButton.widthAnchor.constraint(equalToConstant: 44),
            shareButton.heightAnchor.constraint(equalToConstant: 44),

            counterLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            counterLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            counterLabel.heightAnchor.constraint(equalToConstant: 30),
            counterLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])
    }

    private func setupCaptionLabel() {
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.textColor = .white
        captionLabel.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        captionLabel.font = .preferredFont(forTextStyle: .subheadline)
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 4
        captionLabel.layer.cornerRadius = 8
        captionLabel.layer.masksToBounds = true
        view.addSubview(captionLabel)
        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            captionLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            captionLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    private func setupDismissPan() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        dismissPan = pan
    }

    // MARK: - Pages

    private func makePage(at index: Int) -> ImageZoomPageViewController {
        let original = galleryItems[index]
        var item = original
        if item.image == nil, let src = item.src, let cached = imageCache[src] {
            item = EPUBImageGalleryItem(image: cached, src: src, caption: item.caption)
        }
        let page = ImageZoomPageViewController(index: index, item: item, loader: { [weak self] src in
            guard let self else { return nil }
            return await self.cachedOrLoadedImage(for: src)
        })
        page.onZoomChanged = { [weak self, weak page] _ in
            guard let self, let page, self.currentPage === page else { return }
            self.captionZoomScale = page.currentZoomScale
            self.updateCaptionVisibility()
        }
        page.onSingleTap = { [weak self] in
            self?.toggleOverlays()
        }
        page.onImageAvailabilityChanged = { [weak self, weak page] in
            guard let self, let page, self.currentPage === page else { return }
            self.updateShareButton()
        }
        return page
    }

    private func cachedOrLoadedImage(for src: String) async -> UIImage? {
        if let cached = imageCache[src] { return cached }
        guard let imageLoader else { return nil }
        let image = await imageLoader(src)
        if let image {
            imageCache[src] = image
        }
        return image
    }

    // MARK: - Page data source & delegate

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let page = viewController as? ImageZoomPageViewController, page.pageIndex > 0 else {
            return nil
        }
        return makePage(at: page.pageIndex - 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let page = viewController as? ImageZoomPageViewController,
              page.pageIndex + 1 < galleryItems.count else { return nil }
        return makePage(at: page.pageIndex + 1)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed,
              let page = pageViewController.viewControllers?.first as? ImageZoomPageViewController else {
            return
        }
        currentPage = page
        currentIndex = min(max(page.pageIndex, 0), galleryItems.count - 1)
        captionZoomScale = page.currentZoomScale
        updateChrome()
    }

    // MARK: - Chrome

    private func updateChrome() {
        topBar.isHidden = !overlaysVisible
        counterLabel.text = "\(currentIndex + 1) / \(galleryItems.count)"
        counterLabel.isHidden = galleryItems.count <= 1
        updateShareButton()
        updateCaptionVisibility()
    }

    private func updateShareButton() {
        shareButton.isEnabled = currentPage?.displayedImage != nil
    }

    private func updateCaptionVisibility() {
        let rawCaption = currentPage?.captionText ?? galleryItems[currentIndex].caption
        let caption = rawCaption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let zoomed = max(captionZoomScale, currentPage?.currentZoomScale ?? 1) > 1.01
        if overlaysVisible && !caption.isEmpty && !zoomed {
            captionLabel.text = caption
            captionLabel.isHidden = false
        } else {
            captionLabel.isHidden = true
        }
    }

    private func toggleOverlays() {
        overlaysVisible.toggle()
        topBar.isHidden = !overlaysVisible
        updateCaptionVisibility()
    }

    // MARK: - Actions

    @objc private func closePreview() {
        dismiss(animated: true)
    }

    @objc private func shareCurrentImage() {
        guard let image = currentPage?.displayedImage else { return }
        let activity = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = shareButton
        activity.popoverPresentationController?.sourceRect = shareButton.bounds
        present(activity, animated: true)
    }

    // MARK: - Swipe down to dismiss

    @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .changed:
            let translation = gesture.translation(in: view)
            let offset = max(0, translation.y)
            let progress = min(1, offset / max(view.bounds.height, 1))
            let scale = max(0.85, 1 - progress * 0.15)
            pageViewController.view.transform = CGAffineTransform(translationX: 0, y: offset)
                .scaledBy(x: scale, y: scale)
            view.backgroundColor = UIColor.black.withAlphaComponent(max(0.15, 1 - progress * 0.85))
        case .ended, .cancelled:
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)
            if translation.y > 110 || velocity.y > 700 {
                dismiss(animated: true)
            } else {
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.82,
                    initialSpringVelocity: 0.4,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: {
                        self.pageViewController.view.transform = .identity
                        self.view.backgroundColor = .black
                    }
                )
            }
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan else { return true }
        guard (currentPage?.currentZoomScale ?? 1) <= 1.01 else { return false }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: view)
        return abs(velocity.y) > abs(velocity.x) && velocity.y > 0
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === dismissPan || otherGestureRecognizer === dismissPan
    }
}

/// 画廊中的单页：独立滚动视图负责 1x–6x 缩放与双击缩放。
private final class ImageZoomPageViewController: UIViewController, UIScrollViewDelegate {
    let pageIndex: Int
    private let item: EPUBImageGalleryItem
    private let loader: ((String) async -> UIImage?)?
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var loadTask: Task<Void, Never>?
    private var loadedSrc: String?
    private(set) var image: UIImage?

    var onZoomChanged: ((CGFloat) -> Void)?
    var onSingleTap: (() -> Void)?
    var onImageAvailabilityChanged: (() -> Void)?

    var displayedImage: UIImage? { image ?? item.image }
    var captionText: String? { item.caption }
    var currentZoomScale: CGFloat { scrollView.zoomScale }

    init(index: Int, item: EPUBImageGalleryItem, loader: ((String) async -> UIImage?)?) {
        self.pageIndex = index
        self.item = item
        self.loader = loader
        self.image = item.image
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.backgroundColor = .clear
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        scrollView.bouncesZoom = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)

        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .clear
        imageView.frame = scrollView.bounds
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
        scrollView.contentSize = scrollView.bounds.size

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        startLoadingIfNeeded()
    }

    private func startLoadingIfNeeded() {
        guard image == nil else {
            spinner.stopAnimating()
            return
        }
        guard let src = item.src, !src.isEmpty, let loader else {
            spinner.stopAnimating()
            return
        }
        loadedSrc = src
        spinner.startAnimating()
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let loaded = await loader(src)
            guard !Task.isCancelled, let self, self.loadedSrc == src, self.item.src == src else {
                return
            }
            if let loaded {
                self.apply(image: loaded)
            } else {
                self.spinner.stopAnimating()
                self.onImageAvailabilityChanged?()
            }
        }
    }

    private func apply(image: UIImage) {
        self.image = image
        imageView.image = image
        spinner.stopAnimating()
        imageView.frame = scrollView.bounds
        scrollView.contentSize = scrollView.bounds.size
        scrollView.setZoomScale(1, animated: false)
        view.setNeedsLayout()
        onImageAvailabilityChanged?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if scrollView.zoomScale <= 1.01 {
            imageView.frame = scrollView.bounds
            scrollView.contentSize = scrollView.bounds.size
            imageView.center = CGPoint(x: scrollView.bounds.width / 2, y: scrollView.bounds.height / 2)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let offsetX = max((scrollView.bounds.width - scrollView.contentSize.width) / 2, 0)
        let offsetY = max((scrollView.bounds.height - scrollView.contentSize.height) / 2, 0)
        imageView.center = CGPoint(
            x: scrollView.contentSize.width / 2 + offsetX,
            y: scrollView.contentSize.height / 2 + offsetY
        )
        onZoomChanged?(scrollView.zoomScale)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
            return
        }
        guard imageView.image != nil else { return }
        let targetScale: CGFloat = 2.4
        let location = recognizer.location(in: imageView)
        let width = scrollView.bounds.width / targetScale
        let height = scrollView.bounds.height / targetScale
        let rect = CGRect(
            x: location.x - width / 2,
            y: location.y - height / 2,
            width: width,
            height: height
        )
        scrollView.zoom(to: rect, animated: true)
    }

    @objc private func handleSingleTap() {
        onSingleTap?()
    }
}
