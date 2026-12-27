import CryptoKit
import Foundation

struct VaultAuthConfig: Codable, Equatable {
    let passphraseSalt: Data
    let passphraseHash: Data
    let pinSalt: Data
    let pinHash: Data
    let iterations: Int
}

enum VaultAuthService {
    static let defaultIterations = 30_000
    static let minPassphraseLength = 4
    static let minPINLength = 4
    static let maxPINLength = 8

    static func isPINFormatValid(_ pin: String) -> Bool {
        guard pin.count >= minPINLength, pin.count <= maxPINLength else { return false }
        return pin.unicodeScalars.allSatisfy { (48...57).contains($0.value) }
    }

    static func makeConfig(
        passphrase: String,
        pin: String,
        iterations: Int = defaultIterations
    ) throws -> VaultAuthConfig {
        let trimmedPassphrase = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedPassphrase.count >= minPassphraseLength else {
            throw LibraryError.privateVault("暗号口令至少需要 \(minPassphraseLength) 个字符")
        }
        guard isPINFormatValid(pin) else {
            throw LibraryError.privateVault("独立 PIN 需要 \(minPINLength)–\(maxPINLength) 位数字")
        }
        guard iterations > 0 else {
            throw LibraryError.privateVault("无效的口令参数")
        }
        let passphraseSalt = VaultCrypto.randomBytes(16)
        let pinSalt = VaultCrypto.randomBytes(16)
        guard passphraseSalt.count == 16, pinSalt.count == 16 else {
            throw LibraryError.privateVault("无法生成随机盐")
        }
        let passphraseHash = try VaultCrypto.pbkdf2SHA256(
            password: trimmedPassphrase,
            salt: passphraseSalt,
            iterations: iterations
        )
        let pinHash = try VaultCrypto.pbkdf2SHA256(password: pin, salt: pinSalt, iterations: iterations)
        return VaultAuthConfig(
            passphraseSalt: passphraseSalt,
            passphraseHash: passphraseHash,
            pinSalt: pinSalt,
            pinHash: pinHash,
            iterations: iterations
        )
    }

    static func verifyPassphrase(_ input: String, config: VaultAuthConfig) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minPassphraseLength else { return false }
        guard let candidate = try? VaultCrypto.pbkdf2SHA256(
            password: trimmed,
            salt: config.passphraseSalt,
            iterations: config.iterations
        ) else { return false }
        return VaultCrypto.constantTimeEquals(candidate, config.passphraseHash)
    }

    static func verifyPIN(_ input: String, config: VaultAuthConfig) -> Bool {
        guard isPINFormatValid(input) else { return false }
        guard let candidate = try? VaultCrypto.pbkdf2SHA256(
            password: input,
            salt: config.pinSalt,
            iterations: config.iterations
        ) else { return false }
        return VaultCrypto.constantTimeEquals(candidate, config.pinHash)
    }

    static func loadConfig() -> VaultAuthConfig? {
        guard let data = try? VaultKeychain.loadData(account: VaultKeychain.authConfigAccount) else {
            return nil
        }
        return try? JSONDecoder().decode(VaultAuthConfig.self, from: data)
    }

    static func saveConfig(_ config: VaultAuthConfig) throws {
        let data = try JSONEncoder().encode(config)
        try VaultKeychain.saveData(data, account: VaultKeychain.authConfigAccount)
    }

    static func configure(passphrase: String, pin: String) throws -> VaultAuthConfig {
        let config = try makeConfig(passphrase: passphrase, pin: pin)
        try saveConfig(config)
        return config
    }

    static func deleteConfig() {
        VaultKeychain.deleteData(account: VaultKeychain.authConfigAccount)
    }

    static func isConfigured() -> Bool {
        loadConfig() != nil
    }

    static func verifyConfiguredPassphrase(_ input: String) -> Bool {
        guard let config = loadConfig() else { return false }
        return verifyPassphrase(input, config: config)
    }

    static func verifyConfiguredPIN(_ input: String) -> Bool {
        guard let config = loadConfig() else { return false }
        return verifyPIN(input, config: config)
    }
}

enum VaultAutoLockPolicy {
    static let choices = [0, 15, 30, 60, 180, 300, 600, 1800]
    static func title(_ seconds: Int) -> String {
        if seconds == 0 { return "立即" }
        return seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分钟"
    }
    static let defaultTimeout: TimeInterval = 60

    static func shouldLock(
        backgroundedAt: Date,
        now: Date,
        timeout: TimeInterval = defaultTimeout
    ) -> Bool {
        guard timeout > 0, now >= backgroundedAt else { return true }
        return now.timeIntervalSince(backgroundedAt) >= timeout
    }
}

struct VaultAttemptState: Codable {
    var failures = 0
    var retryAt = Date.distantPast

    mutating func recordFailure(now: Date) {
        failures = min(9, failures + 1)
        if failures >= 5 {
            retryAt = now.addingTimeInterval(min(300, 30 * pow(2, Double(failures - 5))))
        }
    }

    func remaining(now: Date) -> Int { Int(max(0, ceil(retryAt.timeIntervalSince(now)))) }
}

actor VaultGateVerifier {
    static let shared = VaultGateVerifier()
    private let account = "gate-attempts-v1"
    private var state: VaultAttemptState?
    private var testGate: Bool {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-uiTestReset") && args.contains("-uiTestVaultTimeout")
        #else
        return false
        #endif
    }
    private var lastSearch = Date.distantPast
    enum Result { case success, failed(Int), unavailable }

    func verify(_ pin: String, config: VaultAuthConfig) -> Result {
        do {
            if !testGate, state == nil, let stored = try VaultKeychain.loadData(account: account) {
                state = try JSONDecoder().decode(VaultAttemptState.self, from: stored)
            }
            var current = state ?? VaultAttemptState()
            let wait = current.remaining(now: Date())
            if wait > 0 { return .failed(wait) }
            let ok = VaultAuthService.verifyPIN(pin, config: config)
            if ok { current = VaultAttemptState() } else { current.recordFailure(now: Date()) }
            state = current
            if !testGate { try VaultKeychain.saveData(JSONEncoder().encode(current), account: account) }
            return ok ? .success : .failed(current.remaining(now: Date()))
        } catch { return .unavailable }
    }

    // Search text is also ordinary input. Rate limit checks without counting
    // every partial search as a failed PIN or locking out a legitimate reader.
    func matchesSearch(_ text: String) async -> Bool {
        guard text.count >= VaultAuthService.minPassphraseLength, text.utf8.count <= 4096 else { return false }
        let delay = lastSearch.addingTimeInterval(0.5).timeIntervalSinceNow
        if delay > 0 {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return false }
        }
        lastSearch = Date()
        return VaultAuthService.verifyConfiguredPassphrase(text)
    }
}
