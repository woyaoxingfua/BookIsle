import CryptoKit
import Foundation
import ReadiumZIPFoundation

struct PrivateVaultBackupManifest: Codable {
    let formatVersion: Int
    let bookCount: Int
    let databaseFileName: String
    let filesDirectoryName: String
    let coversDirectoryName: String
}

struct PrivateVaultBackupContents {
    let manifest: PrivateVaultBackupManifest
    let directory: URL
    let databaseURL: URL
    let filesDirectory: URL
    let coversDirectory: URL
}

enum PrivateVaultBackup {
    static let currentFormatVersion = 1
    static let encryptedPayloadName = "private-vault.lrvenc"
    static let manifestName = "private-vault-manifest.json"
    static let databaseName = "vault.sqlite"
    static let filesDirectoryName = "Files"
    static let coversDirectoryName = "Covers"
    static let encryptionMagic = Data("LRPV1".utf8)
    static let defaultPBKDF2Iterations = 600_000

    static func acceptsNewPassphrase(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10
    }

    struct EncryptedPayload {
        let data: Data
        let bookCount: Int
    }

    static func makeEncryptedPayload(
        privateVault: PrivateVaultStore,
        passphrase: String,
        iterations: Int = defaultPBKDF2Iterations
    ) async throws -> EncryptedPayload {
        guard acceptsNewPassphrase(passphrase) else {
            throw LibraryError.invalidBackup("独立备份口令至少需要 10 个字符，首尾空白不计入长度。")
        }
        guard (defaultPBKDF2Iterations...1_000_000).contains(iterations) else { throw VaultCryptoError.invalidKey }
        let fm = FileManager.default
        // Include interrupted cleartext exports in the startup session cleanup.
        let tempRoot = privateVault.paths.stagingDir.appendingPathComponent(
            "private-session-export-\(UUID().uuidString)",
            isDirectory: true
        )
        try? fm.removeItem(at: tempRoot)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let source = tempRoot.appendingPathComponent("source", isDirectory: true)
        let filesDir = source.appendingPathComponent(filesDirectoryName, isDirectory: true)
        let coversDir = source.appendingPathComponent(coversDirectoryName, isDirectory: true)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: coversDir, withIntermediateDirectories: true)

        let session = try privateVault.openSession()
        defer { session.closeAndCleanup() }
        let books = try session.database.fetchBooks()
        let snapshotURL = source.appendingPathComponent(databaseName)
        try session.database.snapshot(to: snapshotURL)

        for book in books {
            guard LibraryPaths.isSafeFileName(book.fileName) else {
                throw LibraryError.invalidBackup("私密库书籍文件名非法")
            }
            let plaintext = try privateVault.decryptFile(named: book.fileName, in: privateVault.filesDir)
            let exportFileURL = filesDir.appendingPathComponent(book.fileName)
            try plaintext.write(to: exportFileURL, options: .atomic)
            guard Int64(plaintext.count) == book.fileSize,
                  try BookImporter.sha256Hex(of: exportFileURL) == book.fileHash
            else {
                throw LibraryError.invalidBackup("私密库书籍校验失败")
            }
            if let coverPath = book.coverPath {
                guard LibraryPaths.isSafeFileName(coverPath) else {
                    throw LibraryError.invalidBackup("私密库封面文件名非法")
                }
                let coverData = try privateVault.decryptFile(named: coverPath, in: privateVault.coversDir)
                try coverData.write(to: coversDir.appendingPathComponent(coverPath), options: .atomic)
            }
        }

        let manifest = PrivateVaultBackupManifest(
            formatVersion: currentFormatVersion,
            bookCount: books.count,
            databaseFileName: databaseName,
            filesDirectoryName: filesDirectoryName,
            coversDirectoryName: coversDirectoryName
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(
            to: source.appendingPathComponent(manifestName),
            options: .atomic
        )

        let innerZipURL = tempRoot.appendingPathComponent("private-vault-inner.zip")
        let archive = try await Archive(url: innerZipURL, accessMode: .create)
        let root = source.standardizedFileURL
        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        var relativePaths: [String] = []
        while let item = enumerator?.nextObject() as? URL {
            let standardized = item.standardizedFileURL
            guard standardized.path.hasPrefix(root.path + "/") else { continue }
            relativePaths.append(String(standardized.path.dropFirst(root.path.count + 1)))
        }
        relativePaths.sort()
        for relative in relativePaths {
            let itemURL = root.appendingPathComponent(relative)
            let isDirectory = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let archivePath = isDirectory ? (relative.hasSuffix("/") ? relative : relative + "/") : relative
            try await archive.addEntry(with: archivePath, fileURL: itemURL, compressionMethod: .deflate)
        }

        let innerData = try Data(contentsOf: innerZipURL, options: .mappedIfSafe)
        let salt = VaultCrypto.randomBytes(16)
        guard salt.count == 16 else {
            throw LibraryError.invalidBackup("无法生成私密库备份盐")
        }
        let derived = try VaultCrypto.pbkdf2SHA256(password: passphrase, salt: salt, iterations: iterations)
        let sealed = try VaultCrypto.seal(innerData, using: SymmetricKey(data: derived))
        var payload = encryptionMagic
        payload.append(salt)
        var iterationValue = UInt32(iterations).bigEndian
        withUnsafeBytes(of: &iterationValue) { payload.append(contentsOf: $0) }
        payload.append(sealed)
        return EncryptedPayload(data: payload, bookCount: books.count)
    }

    static func decryptPayload(
        _ data: Data,
        passphrase: String,
        into destinationDirectory: URL
    ) async throws -> PrivateVaultBackupContents {
        let headerSize = encryptionMagic.count + 16 + 4
        guard data.count > headerSize + 12 + 16 else {
            throw LibraryError.invalidBackup("私密库加密数据不完整")
        }
        guard data.starts(with: encryptionMagic) else {
            throw LibraryError.invalidBackup("私密库加密数据格式不支持")
        }
        let saltStart = encryptionMagic.count
        let saltEnd = saltStart + 16
        let iterationsStart = saltEnd
        let iterationsEnd = iterationsStart + 4
        let salt = data.subdata(in: saltStart..<saltEnd)
        let iterationBytes = [UInt8](data.subdata(in: iterationsStart..<iterationsEnd))
        let iterations = (UInt32(iterationBytes[0]) << 24)
            | (UInt32(iterationBytes[1]) << 16)
            | (UInt32(iterationBytes[2]) << 8)
            | UInt32(iterationBytes[3])
        guard iterations > 0, iterations <= 1_000_000 else {
            throw LibraryError.invalidBackup("私密库备份参数异常")
        }
        let sealed = data.subdata(in: iterationsEnd..<data.count)
        guard !passphrase.isEmpty else {
            throw LibraryError.invalidBackup("此备份包含私密库，需要输入独立口令")
        }
        let keyData: Data
        do {
            keyData = try VaultCrypto.pbkdf2SHA256(
                password: passphrase,
                salt: salt,
                iterations: Int(iterations)
            )
        } catch {
            throw LibraryError.invalidBackup("私密库口令处理失败")
        }
        let innerData: Data
        do {
            innerData = try VaultCrypto.open(sealed, using: SymmetricKey(data: keyData))
        } catch {
            throw LibraryError.invalidBackup("私密库备份口令错误或数据已损坏")
        }

        let fm = FileManager.default
        let root = destinationDirectory.standardizedFileURL
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let innerZipURL = root.appendingPathComponent("private-vault-inner.zip")
        try innerData.write(to: innerZipURL, options: .atomic)

        let archive = try await Archive(url: innerZipURL, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 20_000 else {
            throw LibraryError.invalidBackup("私密归档条目数量异常")
        }
        var totalUncompressed: UInt64 = 0
        var extractedPaths = Set<String>()
        for entry in entries {
            try Task.checkCancellation()
            if entry.type != .directory {
                guard entry.uncompressedSize <= (entry.path == manifestName ? 1_048_576 : 1_500_000_000) else {
                    throw LibraryError.invalidBackup("私密归档单文件体积异常")
                }
                let (nextTotal, overflow) = totalUncompressed.addingReportingOverflow(entry.uncompressedSize)
                guard !overflow, nextTotal <= 6_000_000_000 else {
                    throw LibraryError.invalidBackup("私密归档总体积异常")
                }
                totalUncompressed = nextTotal
            }
            let rawPath = entry.path.replacingOccurrences(of: "\\", with: "/")
            let trimmedPath = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
            let components = trimmedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard
                !trimmedPath.isEmpty,
                components.allSatisfy(LibraryPaths.isSafeFileName),
                extractedPaths.insert(trimmedPath.lowercased()).inserted
            else {
                throw LibraryError.invalidBackup("私密归档包含非法或重复路径")
            }
            let inLibrary = components.first == filesDirectoryName || components.first == coversDirectoryName
            let allowedDirectory = entry.type == .directory && inLibrary && components.count == 1
            let allowedFile = entry.type == .file && !rawPath.hasSuffix("/") &&
                (trimmedPath == manifestName || trimmedPath == databaseName || (inLibrary && components.count == 2))
            guard allowedDirectory || allowedFile else {
                throw LibraryError.invalidBackup("私密归档包含非法条目")
            }
            let destination = root.appendingPathComponent(trimmedPath)
            guard destination.standardizedFileURL.path.hasPrefix(root.path + "/") else {
                throw LibraryError.invalidBackup("私密归档包含越界路径")
            }
            if entry.type == .directory {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await BookTransferArchive.extractBackupFile(archive, entry, to: destination)
            }
        }

        let manifestURL = root.appendingPathComponent(manifestName)
        guard let manifestData = try? Data(contentsOf: manifestURL) else {
            throw LibraryError.invalidBackup("私密库备份缺少清单")
        }
        guard let manifest = try? JSONDecoder().decode(PrivateVaultBackupManifest.self, from: manifestData) else {
            throw LibraryError.invalidBackup("私密库备份清单无法解析")
        }
        guard
            manifest.formatVersion == currentFormatVersion,
            manifest.databaseFileName == databaseName,
            manifest.filesDirectoryName == filesDirectoryName,
            manifest.coversDirectoryName == coversDirectoryName
        else {
            throw LibraryError.invalidBackup("私密库备份清单无效")
        }
        let databaseURL = root.appendingPathComponent(databaseName)
        let filesURL = root.appendingPathComponent(filesDirectoryName, isDirectory: true)
        let coversURL = root.appendingPathComponent(coversDirectoryName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard
            fm.fileExists(atPath: databaseURL.path, isDirectory: &isDirectory),
            !isDirectory.boolValue,
            fm.fileExists(atPath: filesURL.path, isDirectory: &isDirectory),
            isDirectory.boolValue,
            fm.fileExists(atPath: coversURL.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw LibraryError.invalidBackup("私密库备份内容不完整")
        }
        return PrivateVaultBackupContents(
            manifest: manifest,
            directory: root,
            databaseURL: databaseURL,
            filesDirectory: filesURL,
            coversDirectory: coversURL
        )
    }

    static func makeStagedVaultDirectory(
        contents: PrivateVaultBackupContents,
        books: [Book],
        privateVault: PrivateVaultStore,
        stagingParent: URL
    ) throws -> URL {
        let fm = FileManager.default
        let newDirectory = stagingParent.appendingPathComponent(
            "new-private-vault-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        let filesDir = newDirectory.appendingPathComponent(filesDirectoryName, isDirectory: true)
        let coversDir = newDirectory.appendingPathComponent(coversDirectoryName, isDirectory: true)
        try? fm.removeItem(at: newDirectory)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        let targetDatabase = newDirectory.appendingPathComponent("vault.sqlite.enc")
        try privateVault.encryptPlaintextFile(at: contents.databaseURL, to: targetDatabase)
        for book in books {
            guard LibraryPaths.isSafeFileName(book.fileName) else {
                throw LibraryError.invalidBackup("私密库书籍文件名非法")
            }
            let sourceFile = contents.filesDirectory.appendingPathComponent(book.fileName)
            let destinationFile = filesDir.appendingPathComponent(book.fileName)
            try privateVault.encryptPlaintextFile(at: sourceFile, to: destinationFile)
            if let coverPath = book.coverPath {
                guard LibraryPaths.isSafeFileName(coverPath) else {
                    throw LibraryError.invalidBackup("私密库封面文件名非法")
                }
                let sourceCover = contents.coversDirectory.appendingPathComponent(coverPath)
                let destinationCover = coversDir.appendingPathComponent(coverPath)
                guard fm.fileExists(atPath: sourceCover.path) else {
                    throw LibraryError.invalidBackup("缺少私密库封面文件")
                }
                try privateVault.encryptPlaintextFile(at: sourceCover, to: destinationCover)
            }
        }
        return newDirectory
    }
}
