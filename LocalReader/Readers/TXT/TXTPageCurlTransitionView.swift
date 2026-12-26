import UIKit

/// 拖动和自动翻动共用相同的折线、纸背与阴影几何。
final class TXTPageCurlTransitionView: UIView {
    struct LayoutMetrics: Equatable {
        let foldX: CGFloat
        let backWidth: CGFloat
        let backMinX: CGFloat
    }

    /// 纯几何计算：前进翻页在 progress == 1.0 时 foldX == 0 且纸背完全移出左边界；
    /// 后退翻页在 progress == 1.0 时 foldX == width 且纸背宽度为 0。
    static func layoutMetrics(width: CGFloat, progress: CGFloat, forward: Bool) -> LayoutMetrics {
        let w = max(width, 1)
        let p = min(max(progress, 0), 1)
        let foldX = forward ? w * (1 - p) : w * p
        let backWidth = min(max(0, w - foldX), w * 0.26)
        let backMinX = foldX - backWidth
        return LayoutMetrics(foldX: foldX, backWidth: backWidth, backMinX: backMinX)
    }

    private let underView: UIView?
    private let frontView: UIView
    private let backView: UIView
    private let forward: Bool
    private let isDark: Bool

    private let frontClipView = UIView()
    private let castShadowView = UIView()
    private let castShadowLayer = CAGradientLayer()
    private let leftEdgeShadowView = UIView()
    private let leftEdgeShadowLayer = CAGradientLayer()
    private let backContainerView = UIView()
    private let backFillView = UIView()
    private let backShadingView = UIView()
    private let backShadingLayer = CAGradientLayer()

    private var modelProgress: CGFloat = 0
    var progress: CGFloat {
        guard let clip = frontClipView.layer.presentation(), bounds.width > 1 else { return modelProgress }
        let fraction = clip.bounds.width / bounds.width
        return forward ? 1 - fraction : fraction
    }
    private var animationID = 0
    private var isCancelled = false

    init(
        frame: CGRect,
        underView: UIView?,
        frontView: UIView,
        backView: UIView,
        forward: Bool,
        paperBackColor: UIColor,
        isDark: Bool
    ) {
        self.underView = underView
        self.frontView = frontView
        self.backView = backView
        self.forward = forward
        self.isDark = isDark
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = .clear
        setupHierarchy(paperBackColor: paperBackColor)
        applyProgress(0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupHierarchy(paperBackColor: UIColor) {
        if let underView {
            underView.frame = bounds
            underView.isUserInteractionEnabled = false
            addSubview(underView)
        }

        frontClipView.clipsToBounds = true
        frontClipView.isUserInteractionEnabled = false
        frontView.frame = bounds
        frontView.isUserInteractionEnabled = false
        frontClipView.addSubview(frontView)
        addSubview(frontClipView)

        castShadowLayer.startPoint = CGPoint(x: 0, y: 0.5)
        castShadowLayer.endPoint = CGPoint(x: 1, y: 0.5)
        castShadowLayer.colors = [
            UIColor.black.withAlphaComponent(isDark ? 0.42 : 0.24).cgColor,
            UIColor.black.withAlphaComponent(isDark ? 0.14 : 0.08).cgColor,
            UIColor.clear.cgColor,
        ]
        castShadowLayer.locations = [0, 0.38, 1]
        castShadowView.isUserInteractionEnabled = false
        castShadowView.layer.addSublayer(castShadowLayer)
        addSubview(castShadowView)

        leftEdgeShadowLayer.startPoint = CGPoint(x: 1, y: 0.5)
        leftEdgeShadowLayer.endPoint = CGPoint(x: 0, y: 0.5)
        leftEdgeShadowLayer.colors = [
            UIColor.black.withAlphaComponent(isDark ? 0.28 : 0.14).cgColor,
            UIColor.clear.cgColor,
        ]
        leftEdgeShadowView.isUserInteractionEnabled = false
        leftEdgeShadowView.layer.addSublayer(leftEdgeShadowLayer)
        addSubview(leftEdgeShadowView)

        backContainerView.clipsToBounds = true
        backContainerView.isUserInteractionEnabled = false

        backFillView.backgroundColor = isDark ? UIColor(white: 0.14, alpha: 1) : paperBackColor
        backFillView.isOpaque = true
        backContainerView.addSubview(backFillView)

        backView.isUserInteractionEnabled = false
        backView.alpha = isDark ? 0.16 : 0.24
        backView.transform = CGAffineTransform(scaleX: -1, y: 1)
        backContainerView.addSubview(backView)

        backShadingLayer.startPoint = CGPoint(x: 0, y: 0.5)
        backShadingLayer.endPoint = CGPoint(x: 1, y: 0.5)
        if isDark {
            backShadingLayer.colors = [
                UIColor.black.withAlphaComponent(0.32).cgColor,
                UIColor.white.withAlphaComponent(0.08).cgColor,
                UIColor.black.withAlphaComponent(0.40).cgColor,
            ]
        } else {
            backShadingLayer.colors = [
                UIColor.black.withAlphaComponent(0.14).cgColor,
                UIColor.white.withAlphaComponent(0.28).cgColor,
                UIColor.black.withAlphaComponent(0.20).cgColor,
            ]
        }
        backShadingLayer.locations = [0, 0.45, 1]
        backShadingView.isUserInteractionEnabled = false
        backShadingView.layer.addSublayer(backShadingLayer)
        backContainerView.addSubview(backShadingView)

        addSubview(backContainerView)
    }

    func applyProgress(_ progress: CGFloat) {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 1 else { return }

        modelProgress = min(1, max(0, progress))
        let metrics = Self.layoutMetrics(width: w, progress: progress, forward: forward)
        let foldX = metrics.foldX
        let backW = metrics.backWidth
        let backMinX = metrics.backMinX
        let edgeFade = min(1, min(foldX, w - foldX) / 40)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        underView?.frame = bounds
        frontClipView.frame = CGRect(x: 0, y: 0, width: foldX, height: h)
        frontView.frame = bounds

        let castWidth: CGFloat = 28
        castShadowView.frame = CGRect(x: foldX, y: 0, width: castWidth, height: h)
        castShadowLayer.frame = castShadowView.bounds
        castShadowView.alpha = edgeFade

        backContainerView.frame = CGRect(x: backMinX, y: 0, width: backW, height: h)
        backFillView.frame = backContainerView.bounds
        // Use bounds + center because backView carries a horizontal mirror transform.
        let backImgMinX = backW - (w - foldX)
        backView.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        backView.center = CGPoint(x: backImgMinX + w * 0.5, y: h * 0.5)
        backShadingView.frame = backContainerView.bounds
        backShadingLayer.frame = backShadingView.bounds
        backContainerView.alpha = backW > 0.5 ? 1 : 0

        let leftShadowWidth: CGFloat = 14
        leftEdgeShadowView.frame = CGRect(x: backMinX - leftShadowWidth, y: 0, width: leftShadowWidth, height: h)
        leftEdgeShadowLayer.frame = leftEdgeShadowView.bounds
        leftEdgeShadowView.alpha = backW > 0.5 ? edgeFade : 0

        CATransaction.commit()
    }

    func animate(
        to targetProgress: CGFloat,
        duration: TimeInterval = 0.24,
        completion: @escaping () -> Void
    ) {
        guard !isCancelled else { return }
        // Keep interactive dragging direct. Submit the release trajectory once.
        animationID += 1
        let id = animationID
        let start = modelProgress
        let duration = max(0.06, duration)
        let steps = max(8, Int(ceil(duration * 120)))
        let width = bounds.width
        let samples = (0...steps).map { index -> LayoutMetrics in
            let t = CGFloat(index) / CGFloat(steps)
            let p = start + (targetProgress - start) * t * (1.6 - 0.6 * t)
            return Self.layoutMetrics(width: width, progress: p, forward: forward)
        }
        func add(_ layer: CALayer, _ key: String, _ value: (LayoutMetrics) -> CGFloat) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = samples.map { NSNumber(value: Double(value($0))) }
            animation.duration = duration
            animation.calculationMode = .linear
            layer.add(animation, forKey: "curl." + key)
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isCancelled, self.animationID == id else { return }
            completion()
        }
        applyProgress(targetProgress)
        add(frontClipView.layer, "bounds.size.width") { $0.foldX }
        add(frontClipView.layer, "position.x") { $0.foldX / 2 }
        add(castShadowView.layer, "position.x") { $0.foldX + 14 }
        add(leftEdgeShadowView.layer, "position.x") { $0.backMinX - 7 }
        for layer in [castShadowView.layer, leftEdgeShadowView.layer] {
            add(layer, "opacity") { min(1, min($0.foldX, width - $0.foldX) / 40) }
        }
        add(backContainerView.layer, "position.x") { $0.backMinX + $0.backWidth / 2 }
        add(backContainerView.layer, "opacity") { $0.backWidth > 0.5 ? 1 : 0 }
        add(backView.layer, "position.x") { $0.backWidth + $0.foldX - width / 2 }
        for layer in [backContainerView.layer, backFillView.layer, backShadingView.layer, backShadingLayer] {
            add(layer, "bounds.size.width") { $0.backWidth }
            if layer !== backContainerView.layer {
                add(layer, "position.x") { $0.backWidth / 2 }
            }
        }
        CATransaction.commit()
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        removeFromSuperview()
    }
}
