import UIKit

@MainActor
final class ReaderOrientationManager {
    static let shared = ReaderOrientationManager()

    /// 由 AppDelegate 在主线程读取，避免 Swift 并发隔离冲突。
    nonisolated(unsafe) static var supportedOrientations: UIInterfaceOrientationMask = .allButUpsideDown

    private(set) var activeMask: UIInterfaceOrientationMask = .allButUpsideDown {
        didSet {
            Self.supportedOrientations = activeMask
        }
    }

    private init() {}

    func apply(readerPreference: ReaderOrientationPreference) {
        let mask: UIInterfaceOrientationMask
        switch readerPreference {
        case .system:
            mask = .allButUpsideDown
        case .portrait:
            mask = .portrait
        case .landscape:
            mask = .landscape
        }
        activeMask = mask

        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if readerPreference != .system {
                windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in
                    // 模拟器或分屏场景可能忽略程序化旋转请求。
                }
            }
        }
    }

    func restoreDefault() {
        activeMask = .allButUpsideDown
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
    }
}

final class LocalReaderAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        ReaderOrientationManager.supportedOrientations
    }
}
