import CryptoKit
import Foundation
import Security

enum VaultCryptoError: LocalizedError {
    case invalidKey
    case invalidCiphertext
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidKey:
            return "私密库密钥无效。"
        case .invalidCiphertext:
            return "私密数据损坏或密钥不匹配。"
        case let .keychain(status):
            return "钥匙串访问失败（\(status)）。"
        }
    }
}

enum VaultCrypto {
    static let defaultPBKDF2Iterations = 60_000

    static func seal(_ data: Data, using key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(data, using: key)
        guard let combined = box.combined else { throw VaultCryptoError.invalidCiphertext }
        return combined
    }

    static func open(_ sealed: Data, using key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw VaultCryptoError.invalidCiphertext
        }
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(count, 0))
        guard count > 0, SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            return Data()
        }
        return Data(bytes)
    }

    static func pbkdf2SHA256(
        password: String,
        salt: Data,
        iterations: Int,
        keyByteCount: Int = 32
    ) throws -> Data {
        guard iterations > 0, keyByteCount > 0 else { throw VaultCryptoError.invalidKey }
        let passwordKey = SymmetricKey(data: Data(password.utf8))
        let blockCount = (keyByteCount + 31) / 32
        var derived = Data()
        for blockIndex in 1...blockCount {
            var blockSalt = salt
            var index = UInt32(blockIndex).bigEndian
            withUnsafeBytes(of: &index) { blockSalt.append(contentsOf: $0) }
            var u = Data(HMAC<SHA256>.authenticationCode(for: blockSalt, using: passwordKey))
            var t = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = Data(HMAC<SHA256>.authenticationCode(for: u, using: passwordKey))
                    for position in t.indices {
                        t[position] ^= u[position]
                    }
                }
            }
            derived.append(t)
        }
        return Data(derived.prefix(keyByteCount))
    }

    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices {
            difference |= lhs[index] ^ rhs[index]
        }
        return difference == 0
    }
}

enum VaultKeychain {
    static let service = "com.localreader.privatevault"
    static let vaultKeyAccount = "vault-key"
    static let authConfigAccount = "vault-auth-config"

    static func loadOrCreateVaultKey() throws -> SymmetricKey {
        if let data = try loadData(account: vaultKeyAccount) {
            guard data.count == 32 else { throw VaultCryptoError.invalidKey }
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        var bytes = Data()
        key.withUnsafeBytes { bytes.append(contentsOf: $0) }
        try saveData(bytes, account: vaultKeyAccount)
        return key
    }

    static func loadData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw VaultCryptoError.keychain(status) }
        return item as? Data
    }

    static func saveData(_ data: Data, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw VaultCryptoError.keychain(addStatus) }
        } else if updateStatus != errSecSuccess {
            throw VaultCryptoError.keychain(updateStatus)
        }
    }

    static func deleteData(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
