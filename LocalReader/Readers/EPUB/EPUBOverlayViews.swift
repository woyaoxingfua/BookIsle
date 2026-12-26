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

    func configure(title: String, text: String, theme: ReaderTheme, maxWidth: CGFloat) {
        titleLabel.text = title
        applyTheme(theme)
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        textView.text = cleaned.isEmpty ? "未能加载该注释的内容。" : cleaned
        let contentWidth = max(maxWidth - 32, 120)
        let measured = (textView.text as NSString).boundingRect(
            with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: UIFont.systemFont(ofSize: 15)],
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

/// Native full-screen image viewer: pure black background, pinch zoom and
/// double-tap to reset/zoom. Used for body illustrations tapped inside EPUB.
final class ImageZoomViewController: UIViewController, UIScrollViewDelegate {
    private let image: UIImage
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let closeButton = UIButton(type: .system)

    init(image: UIImage) {
        self.image = image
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

        scrollView.backgroundColor = .black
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

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        config.baseBackgroundColor = UIColor.white.withAlphaComponent(0.16)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        closeButton.configuration = config
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.accessibilityLabel = "关闭图片预览"
        closeButton.accessibilityIdentifier = "image-zoom-close"
        closeButton.addTarget(self, action: #selector(closePreview), for: .touchUpInside)
        view.addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            closeButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        view.accessibilityIdentifier = "image-zoom-viewer"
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
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
            return
        }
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

    @objc private func closePreview() {
        dismiss(animated: true)
    }
}
