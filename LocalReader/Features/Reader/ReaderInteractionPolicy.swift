import CoreGraphics
import Foundation

enum ReaderTapAction: Equatable {
    case previousPage
    case toggleChrome
    case nextPage
}

enum ReaderTapZoneResolver {
    static func action(xFraction: CGFloat, preset: PageTurnTapPreset) -> ReaderTapAction {
        let x = min(max(xFraction, 0), 0.999_999)
        switch preset {
        case .classic:
            if x < 0.28 { return .previousPage }
            if x > 0.72 { return .nextPage }
            return .toggleChrome
        case .rightHand:
            if x < 0.18 { return .previousPage }
            if x < 0.32 { return .toggleChrome }
            return .nextPage
        case .leftHand:
            if x < 0.68 { return .previousPage }
            if x < 0.82 { return .toggleChrome }
            return .nextPage
        }
    }
}

enum ReaderBrightnessPolicy {
    static let edgeWidth: CGFloat = 24

    static func shouldAdjust(translation: CGSize) -> Bool {
        abs(translation.height) >= 8
            && abs(translation.height) > abs(translation.width) * 1.2
    }

    static func adjustedBrightness(
        start: CGFloat,
        translationHeight: CGFloat,
        screenHeight: CGFloat
    ) -> CGFloat {
        let span = max(screenHeight * 0.55, 200)
        let delta = -translationHeight / span
        return min(max(start + delta, 0), 1)
    }
}
