import LocalAuthentication
import SwiftUI
import UIKit

enum VaultBiometric {
    static func canUseBiometrics() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    static func authenticate(reason: String) async -> Bool {
        await withCheckedContinuation { continuation in
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
                continuation.resume(returning: false)
                return
            }
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

struct VaultGateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let requireAuthAfterSetup: Bool
    let onAuthorized: () -> Void

    @State private var config: VaultAuthConfig? = {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiTestReset") && args.contains("-uiTestVaultTimeout") {
            return try? VaultAuthService.makeConfig(passphrase: "uitest", pin: "7316")
        }
        #endif
        return VaultAuthService.loadConfig()
    }()
    @State private var passphrase = ""
    @State private var pin = ""
    @State private var confirmPin = ""
    @State private var errorMessage: String?
    @State private var biometricAvailable = VaultBiometric.canUseBiometrics()
    @State private var didAttemptBiometric = false
    @State private var isWorking = false
    @State private var cooldown = 0
    @State private var visible = false

    init(
        title: String,
        requireAuthAfterSetup: Bool = true,
        onAuthorized: @escaping () -> Void
    ) {
        self.title = title
        self.requireAuthAfterSetup = requireAuthAfterSetup
        self.onAuthorized = onAuthorized
    }

    var body: some View {
        NavigationStack {
            Form {
                if let config {
                    authenticatedSection(config: config)
                } else {
                    setupSection
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                visible = true
                attemptBiometricIfPossible()
            }
            .onDisappear { visible = false }
            .task(id: cooldown) {
                guard cooldown > 0 else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                cooldown -= 1
                errorMessage = cooldown > 0 ? "请在 \\(cooldown) 秒后重试。" : nil
            }
        }
    }

    private var setupSection: some View {
        Section {
            SecureField("设置暗号口令（至少 4 个字符）", text: $passphrase)
                .textContentType(.password)
                .accessibilityIdentifier("vault-setup-passphrase")
            SecureField("设置独立 PIN（4–8 位数字）", text: $pin)
                .keyboardType(.numberPad)
                .accessibilityIdentifier("vault-setup-pin")
            SecureField("再次输入独立 PIN", text: $confirmPin)
                .keyboardType(.numberPad)
                .accessibilityIdentifier("vault-setup-pin-confirm")
            Button("保存并启用") {
                saveSetup()
            }
            .disabled(isWorking)
            .accessibilityIdentifier("vault-setup-save")
        } header: {
            Text("首次启用隐私保险箱")
        } footer: {
            Text("暗号口令用于在书架搜索框输入后进入私密书架；也可连续轻点五次书架标题。生物识别不可用时会要求输入这里的独立 PIN。")
        }
    }

    @ViewBuilder
    private func authenticatedSection(config: VaultAuthConfig) -> some View {
        Section {
            if biometricAvailable {
                Button {
                    Task { await authenticateWithBiometrics() }
                } label: {
                    Label("使用 Face ID / Touch ID", systemImage: "faceid")
                }
                .disabled(isWorking)
                .accessibilityIdentifier("vault-biometric-button")
            }
            SecureField("输入独立 PIN", text: $pin)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier("vault-pin-field")
            Button("验证并继续") {
                verifyPIN(config: config)
            }
            .disabled(pin.isEmpty || isWorking || cooldown > 0)
            .accessibilityIdentifier("vault-pin-submit")
        } header: {
            Text("验证身份")
        } footer: {
            Text(biometricAvailable ? "可使用 Face ID / Touch ID；验证失败或不可用时输入独立 PIN。" : "当前设备未启用生物识别，请输入独立 PIN。")
        }
    }

    private func attemptBiometricIfPossible() {
        guard config != nil, !didAttemptBiometric else { return }
        didAttemptBiometric = true
        guard biometricAvailable else { return }
        Task { await authenticateWithBiometrics() }
    }

    @MainActor
    private func authenticateWithBiometrics() async {
        guard !isWorking else { return }
        isWorking = true
        let success = await VaultBiometric.authenticate(reason: "验证身份以进入隐私保险箱")
        isWorking = false
        guard visible else { return }
        if success {
            complete()
        } else {
            errorMessage = "生物识别未通过，请输入独立 PIN。"
        }
    }

    private func verifyPIN(config: VaultAuthConfig) {
        guard !isWorking, cooldown == 0 else { return }
        isWorking = true
        let input = pin
        pin = ""
        Task {
            let result = await VaultGateVerifier.shared.verify(input, config: config)
            isWorking = false
            guard visible else { return }
            switch result {
            case .success: complete()
            case .failed(let seconds):
                cooldown = seconds
                errorMessage = seconds > 0 ? "请在 \(seconds) 秒后重试。" : "PIN 不正确。"
            case .unavailable: errorMessage = "暂时无法验证，请解锁设备后重试。"
            }
        }
    }

    private func saveSetup() {
        guard passphrase.trimmingCharacters(in: .whitespacesAndNewlines).count >= VaultAuthService.minPassphraseLength else {
            errorMessage = "暗号口令至少需要 4 个字符。"
            return
        }
        guard VaultAuthService.isPINFormatValid(pin) else {
            errorMessage = "独立 PIN 需要 4–8 位数字。"
            return
        }
        guard pin == confirmPin else {
            errorMessage = "两次输入的 PIN 不一致。"
            return
        }
        do {
            let saved = try VaultAuthService.configure(passphrase: passphrase, pin: pin)
            config = saved
            passphrase = ""
            pin = ""
            confirmPin = ""
            errorMessage = nil
            if requireAuthAfterSetup {
                if biometricAvailable {
                    Task { await authenticateWithBiometrics() }
                }
            } else {
                complete()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func complete() {
        onAuthorized()
        dismiss()
    }
}

struct VaultPrivacyShieldView: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 34, weight: .semibold))
                Text("书屿")
                    .font(.headline)
            }
            .foregroundStyle(.white.opacity(0.55))
        }
    }
}

@MainActor
final class PrivacyShieldWindowManager {
    static let shared = PrivacyShieldWindowManager()
    private var window: UIWindow?

    func show() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: {
            $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
        }) ?? scenes.first else { return }
        let shield = UIWindow(windowScene: scene)
        shield.windowLevel = UIWindow.Level.alert + 1
        let controller = UIHostingController(rootView: VaultPrivacyShieldView())
        controller.view.backgroundColor = .black
        shield.rootViewController = controller
        shield.isHidden = false
        window = shield
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

/// Keep the native large title. Both gestures only request authentication.
struct NavigationBarEntryInstaller: UIViewControllerRepresentable {
    let onEntry: () -> Void

    func makeUIViewController(context: Context) -> InstallerController {
        let controller = InstallerController()
        controller.onEntry = onEntry
        return controller
    }

    func updateUIViewController(_ uiViewController: InstallerController, context: Context) {
        uiViewController.onEntry = onEntry
    }

    final class InstallerController: UIViewController, UIGestureRecognizerDelegate {
        var onEntry: (() -> Void)?
        private weak var installedBar: UINavigationBar?
        private var gestures: [UIGestureRecognizer] = []

        func detach() {
            for gesture in gestures { gesture.view?.removeGestureRecognizer(gesture) }
            installedBar = nil
            gestures = []
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            detach()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installRecognizer()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            DispatchQueue.main.async { [weak self] in
                self?.installRecognizer()
            }
        }

        private func installRecognizer(attempt: Int = 0) {
            guard viewIfLoaded?.window != nil else { return }
            guard let bar = findNavigationBar() else {
                if attempt < 6 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(attempt + 1)) { [weak self] in
                        self?.installRecognizer(attempt: attempt + 1)
                    }
                }
                return
            }
            guard installedBar !== bar else { return }
            detach()
            installedBar = bar
            let taps = UITapGestureRecognizer(target: self, action: #selector(handleTaps))
            taps.numberOfTapsRequired = 5
            taps.cancelsTouchesInView = false
            taps.delegate = self
            bar.addGestureRecognizer(taps)
            let recognizer = UILongPressGestureRecognizer(
                target: self,
                action: #selector(handleLongPress(_:))
            )
            recognizer.minimumPressDuration = 0.8
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            bar.addGestureRecognizer(recognizer)
            gestures = [taps, recognizer]
        }

        @objc private func handleTaps() {
            onEntry?()
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            if recognizer.state == .began,
               UserDefaults.standard.object(forKey: "allowTitleLongPress") as? Bool ?? true {
                onEntry?()
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard let bar = gestureRecognizer.view as? UINavigationBar else { return false }
            let location = touch.location(in: bar)
            var node = touch.view
            while let current = node, current !== bar {
                if current is UIControl || current is UISearchBar { return false }
                node = current.superview
            }
            guard let title = bar.topItem?.title, !title.isEmpty else { return false }
            return hitsTitle(in: bar, title: title, point: location)
        }

        private func hitsTitle(in view: UIView, title: String, point: CGPoint) -> Bool {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if let label = view as? UILabel, label.text == title {
                return label.bounds.insetBy(dx: -12, dy: -8).contains(point)
            }
            return view.subviews.contains { child in
                hitsTitle(in: child, title: title, point: child.convert(point, from: view))
            }
        }

        private func findNavigationBar() -> UINavigationBar? {
            var ancestor: UIViewController? = parent
            while let controller = ancestor {
                if let bar = controller.navigationController?.navigationBar { return bar }
                ancestor = controller.parent
            }
            if let nav = navigationController { return nav.navigationBar }
            var view: UIView? = self.view
            while let current = view {
                if let bar = current as? UINavigationBar { return bar }
                if let nav = current.next as? UINavigationController { return nav.navigationBar }
                view = current.superview
            }
            return findBar(in: self.view.window)
        }

        private func findBar(in root: UIView?) -> UINavigationBar? {
            guard let root else { return nil }
            if let bar = root as? UINavigationBar { return bar }
            for subview in root.subviews {
                if let found = findBar(in: subview) { return found }
            }
            return nil
        }
    }
}
