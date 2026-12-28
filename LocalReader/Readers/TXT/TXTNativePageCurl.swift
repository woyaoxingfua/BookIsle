import UIKit

/// TXT 分页阅读时页眉页脚的完整快照，供实时视图与离屏整页渲染共用。
struct TXTPageChromeSnapshot: Equatable {
    let title: String
    let progressionText: String
    let timeText: String
    let batteryPercent: Int?
    let batterySymbolName: String?
    let showHeader: Bool
    let showFooter: Bool
    let horizontalPadding: CGFloat
    let safeAreaInsets: UIEdgeInsets
    let secondaryColor: UIColor

    /// 页眉在整页容器中的精确位置，实时视图与离屏绘制都使用这一份几何。
    func headerRect(in bounds: CGRect) -> CGRect {
        let x = max(16, horizontalPadding)
        return CGRect(
            x: x,
            y: safeAreaInsets.top + 2,
            width: max(bounds.width - 2 * x, 1),
            height: 22
        )
    }

    /// 页脚在整页容器中的精确位置，实时视图与离屏绘制都使用这一份几何。
    func footerRect(in bounds: CGRect) -> CGRect {
        let x = max(16, horizontalPadding)
        return CGRect(
            x: x,
            y: bounds.height - safeAreaInsets.bottom - 22,
            width: max(bounds.width - 2 * x, 1),
            height: 20
        )
    }

    static func batterySymbolName(for level: Float) -> String {
        if level >= 0.85 { return "battery.100percent" }
        if level >= 0.6 { return "battery.75percent" }
        if level >= 0.35 { return "battery.50percent" }
        if level >= 0.15 { return "battery.25percent" }
        return "battery.0percent"
    }

    static func batteryPercent(for level: Float) -> Int? {
        guard level >= 0 else { return nil }
        let clamped = min(max(level, 0), 1)
        return Int((clamped * 100).rounded())
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func formattedTime(date: Date = Date()) -> String {
        timeFormatter.string(from: date)
    }

    static func headerFont() -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: .caption2)
        return UIFont.systemFont(ofSize: base.pointSize, weight: .medium)
    }

    static func footerFont() -> UIFont {
        UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
            weight: .regular
        )
    }
}

/// 嵌在 TXT 整页容器内部的页眉页脚视图；自身不承载任何可交互或可选择文本。
final class TXTPageStatusChromeView: UIView {
    let headerLabel = UILabel()
    let footerTimeLabel = UILabel()
    let footerBatteryIcon = UIImageView()
    let footerBatteryLabel = UILabel()
    let footerProgressLabel = UILabel()

    private var cachedInfo: TXTPageChromeSnapshot?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true

        headerLabel.textAlignment = .left
        headerLabel.numberOfLines = 1
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.font = TXTPageChromeSnapshot.headerFont()

        footerTimeLabel.font = TXTPageChromeSnapshot.footerFont()
        footerTimeLabel.numberOfLines = 1

        footerBatteryIcon.contentMode = .scaleAspectFit
        footerBatteryIcon.isUserInteractionEnabled = false

        footerBatteryLabel.font = TXTPageChromeSnapshot.footerFont()
        footerBatteryLabel.numberOfLines = 1

        footerProgressLabel.font = TXTPageChromeSnapshot.footerFont()
        footerProgressLabel.textAlignment = .right
        footerProgressLabel.numberOfLines = 1

        addSubview(headerLabel)
        addSubview(footerTimeLabel)
        addSubview(footerBatteryIcon)
        addSubview(footerBatteryLabel)
        addSubview(footerProgressLabel)
    }

    func apply(_ info: TXTPageChromeSnapshot, bounds: CGRect) {
        cachedInfo = info
        headerLabel.isHidden = !info.showHeader
        headerLabel.text = info.title
        headerLabel.textColor = info.secondaryColor

        footerTimeLabel.isHidden = !info.showFooter
        footerTimeLabel.text = info.timeText
        footerTimeLabel.textColor = info.secondaryColor
        footerProgressLabel.isHidden = !info.showFooter
        footerProgressLabel.text = info.progressionText
        footerProgressLabel.textColor = info.secondaryColor

        let showBattery = info.showFooter && info.batteryPercent != nil && info.batterySymbolName != nil
        footerBatteryIcon.isHidden = !showBattery
        footerBatteryLabel.isHidden = !showBattery
        footerBatteryLabel.textColor = info.secondaryColor
        if showBattery, let percent = info.batteryPercent, let symbol = info.batterySymbolName {
            footerBatteryLabel.text = "\(percent)%"
            let configuration = UIImage.SymbolConfiguration(font: TXTPageChromeSnapshot.footerFont())
            footerBatteryIcon.image = UIImage(systemName: symbol, withConfiguration: configuration)
            footerBatteryIcon.tintColor = info.secondaryColor
        } else {
            footerBatteryIcon.image = nil
            footerBatteryLabel.text = nil
        }
        layoutChrome(in: bounds)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutChrome(in: bounds)
    }

    private func layoutChrome(in bounds: CGRect) {
        guard let info = cachedInfo else { return }
        guard bounds.width > 1, bounds.height > 1 else { return }

        if info.showHeader {
            headerLabel.frame = info.headerRect(in: bounds)
        } else {
            headerLabel.frame = .zero
        }

        guard info.showFooter else {
            footerTimeLabel.frame = .zero
            footerBatteryIcon.frame = .zero
            footerBatteryLabel.frame = .zero
            footerProgressLabel.frame = .zero
            return
        }

        let rect = info.footerRect(in: bounds)
        let maxHeight = rect.height

        let timeSize = footerTimeLabel.sizeThatFits(CGSize(width: rect.width, height: maxHeight))
        footerTimeLabel.frame = CGRect(
            x: rect.minX,
            y: rect.midY - timeSize.height / 2,
            width: min(timeSize.width, rect.width),
            height: timeSize.height
        )
        var cursorX = footerTimeLabel.frame.maxX

        if info.batteryPercent != nil, info.batterySymbolName != nil {
            cursorX += 8
            let iconSize = footerBatteryIcon.image?.size ?? CGSize(width: 16, height: 12)
            let iconWidth = min(max(iconSize.width, 12), 24)
            let iconHeight = min(max(iconSize.height, 10), maxHeight)
            footerBatteryIcon.frame = CGRect(
                x: cursorX,
                y: rect.midY - iconHeight / 2,
                width: iconWidth,
                height: iconHeight
            )
            cursorX = footerBatteryIcon.frame.maxX + 4
            let batterySize = footerBatteryLabel.sizeThatFits(CGSize(width: rect.width, height: maxHeight))
            let batteryWidth = min(batterySize.width, max(rect.maxX - cursorX, 1))
            footerBatteryLabel.frame = CGRect(
                x: cursorX,
                y: rect.midY - batterySize.height / 2,
                width: batteryWidth,
                height: batterySize.height
            )
            cursorX = footerBatteryLabel.frame.maxX
        } else {
            footerBatteryIcon.frame = .zero
            footerBatteryLabel.frame = .zero
        }

        let progressSize = footerProgressLabel.sizeThatFits(CGSize(width: rect.width, height: maxHeight))
        let availableWidth = max(rect.maxX - cursorX, 1)
        let progressWidth = min(progressSize.width, availableWidth)
        footerProgressLabel.frame = CGRect(
            x: rect.maxX - progressWidth,
            y: rect.midY - progressSize.height / 2,
            width: progressWidth,
            height: progressSize.height
        )
    }
}

/// 原生 UIPageViewController 仿真翻页的单个正面/背面叶子控制器。
final class TXTNativeCurlLeafViewController: UIViewController {
    let pageIndex: Int
    let isBack: Bool
    private let imageView = UIImageView()
    private let veilView = UIView()
    private var pageImage: UIImage?
    private var leafBackgroundColor: UIColor
    private var isDark: Bool

    init(pageIndex: Int, isBack: Bool, image: UIImage?, backgroundColor: UIColor, isDark: Bool) {
        self.pageIndex = pageIndex
        self.isBack = isBack
        self.pageImage = image
        self.leafBackgroundColor = backgroundColor
        self.isDark = isDark
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = leafBackgroundColor
        view.isOpaque = true
        imageView.contentMode = .scaleToFill
        imageView.image = pageImage
        imageView.clipsToBounds = true
        imageView.isUserInteractionEnabled = false
        veilView.isUserInteractionEnabled = false
        view.addSubview(imageView)
        view.addSubview(veilView)
        applyAppearance()
    }

    func updateImage(_ image: UIImage?) {
        pageImage = image
        if isViewLoaded {
            imageView.image = image
        }
    }

    private func applyAppearance() {
        if isBack {
            imageView.transform = CGAffineTransform(scaleX: -1, y: 1)
            imageView.alpha = isDark ? 0.24 : 0.30
            veilView.isHidden = false
            veilView.backgroundColor = isDark
                ? UIColor.black.withAlphaComponent(0.10)
                : UIColor.white.withAlphaComponent(0.08)
        } else {
            imageView.transform = .identity
            imageView.alpha = 1
            veilView.isHidden = true
            veilView.backgroundColor = .clear
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // imageView 在背面带有水平镜像 transform，必须使用 bounds + center 定位。
        imageView.bounds = CGRect(origin: .zero, size: view.bounds.size)
        imageView.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        veilView.frame = view.bounds
    }
}
