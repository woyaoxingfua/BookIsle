import Darwin
import Foundation
import ReadiumZIPFoundation

enum BackupService {
    static let currentFormatVersion = 1
    static let databaseName = "library.sqlite"
    static let filesDirectoryName = "Files"
    static let coversDirectoryName = "Covers"
    static let fontsDirectoryName = "Fonts"
    static let rulesDirectoryName = "Rules"
    static let rulesFileName = "txt-rules.json"
    static let themesDirectoryName = "Themes"
    static let themesFileName = "custom-themes.json"
    static let manifestName = "manifest.json"

    static func export(
        database: AppDatabase,
        paths: LibraryPaths,
        includePrivateVault: Bool = false,
        privateVault: PrivateVaultStore? = nil,
        privatePassphrase: String? = nil,
        privateBackupIterations: Int = PrivateVaultBackup.defaultPBKDF2Iterations
    ) async throws -> URL {
        try paths.prepare()
        let fm = FileManager.default
        let identifier = UUID().uuidString
        let staging = paths.stagingDir.appendingPathComponent("backup-export-\(identifier)", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let snapshotURL = staging.appendingPathComponent(databaseName)
        try database.snapshot(to: snapshotURL)

        let filesDestination = staging.appendingPathComponent(filesDirectoryName, isDirectory: true)
        let coversDestination = staging.appendingPathComponent(coversDirectoryName, isDirectory: true)
        let fontsDestination = staging.appendingPathComponent(fontsDirectoryName, isDirectory: true)
        let rulesDestination = staging.appendingPathComponent(rulesDirectoryName, isDirectory: true)
        let themesDestination = staging.appendingPathComponent(themesDirectoryName, isDirectory: true)
        try fm.createDirectory(at: filesDestination, withIntermediateDirectories: true)
        try fm.createDirectory(at: coversDestination, withIntermediateDirectories: true)
        try fm.createDirectory(at: fontsDestination, withIntermediateDirectories: true)
        try fm.createDirectory(at: rulesDestination, withIntermediateDirectories: true)
        try fm.createDirectory(at: themesDestination, withIntermediateDirectories: true)
        // A previous move may have been interrupted after removing its normal
        // row. Only include files still referenced by the snapshot.
        let books = try copySnapshotBooks(snapshotURL, paths: paths, files: filesDestination, covers: coversDestination)
        try copyValidatedFonts(from: paths.fontsDir, to: fontsDestination)
        let rulesData: Data
        if let existing = try? Data(contentsOf: paths.rulesURL),
           (try? JSONDecoder().decode(TXTRuleConfiguration.self, from: existing)) != nil
        {
            rulesData = existing
        } else {
            rulesData = try JSONEncoder().encode(TXTRuleConfiguration())
        }
        try rulesData.write(
            to: rulesDestination.appendingPathComponent(rulesFileName),
            options: .atomic
        )
        try copyValidatedThemes(from: paths.themesDir, to: themesDestination)

        var privateBookCount: Int?
        var privateVaultFileName: String?
        if includePrivateVault {
            guard let privateVault else {
                throw LibraryError.invalidBackup("无法访问私密库")
            }
            guard let privatePassphrase, !privatePassphrase.isEmpty else {
                throw LibraryError.invalidBackup("包含私密库的备份需要设置独立口令")
            }
            let payload = try await PrivateVaultBackup.makeEncryptedPayload(
                privateVault: privateVault,
                passphrase: privatePassphrase,
                iterations: privateBackupIterations
            )
            try payload.data.write(
                to: staging.appendingPathComponent(PrivateVaultBackup.encryptedPayloadName),
                options: .atomic
            )
            privateBookCount = payload.bookCount
            privateVaultFileName = PrivateVaultBackup.encryptedPayloadName
        }

        let manifest = BackupManifest(
            formatVersion: currentFormatVersion,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0",
            exportedAt: Date(),
            bookCount: books.count,
            databaseFileName: databaseName,
            filesDirectoryName: filesDirectoryName,
            coversDirectoryName: coversDirectoryName,
            includesPrivateVault: includePrivateVault ? true : nil,
            privateVaultFileName: privateVaultFileName,
            privateVaultBookCount: privateBookCount,
            fontsDirectoryName: fontsDirectoryName,
            rulesDirectoryName: rulesDirectoryName,
            themesDirectoryName: themesDirectoryName
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: staging.appendingPathComponent(manifestName), options: .atomic)

        let exportDirectory = fm.temporaryDirectory.appendingPathComponent("LocalReaderBackups", isDirectory: true)
        try fm.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let archiveURL = exportDirectory.appendingPathComponent("读书备份-\(formatter.string(from: Date())).lrbackup")
        try? fm.removeItem(at: archiveURL)

        let archive = try await Archive(url: archiveURL, accessMode: .create)
        let root = staging.standardizedFileURL
        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        var relativePaths: [String] = []
        while let item = enumerator?.nextObject() as? URL {
            let standardized = item.standardizedFileURL
            guard standardized.path.hasPrefix(root.path + "/") else { continue }
            let relative = String(standardized.path.dropFirst(root.path.count + 1))
            relativePaths.append(relative)
        }
        relativePaths.sort()
        for relative in relativePaths {
            let source = root.appendingPathComponent(relative)
            let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let archivePath = isDirectory ? (relative.hasSuffix("/") ? relative : relative + "/") : relative
            try await archive.addEntry(with: archivePath, fileURL: source, compressionMethod: .deflate)
        }
        return archiveURL
    }

    /// A standalone .lrvault is the same encrypted payload used by a combined
    /// backup. The normal database, books and covers never enter this pipeline.
    static func exportPrivateOnly(
        privateVault: PrivateVaultStore,
        privatePassphrase: String
    ) async throws -> URL {
        let payload = try await PrivateVaultBackup.makeEncryptedPayload(
            privateVault: privateVault,
            passphrase: privatePassphrase
        )
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalReaderBackups", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("读书备份-\(UUID().uuidString).lrvault")
        try payload.data.write(to: url, options: .atomic)
        return url
    }

    /// Call after closing the active private session. Keep the incoming files,
    /// validation database and newly encrypted replacement on the same volume.
    static func restorePrivateOnly(
        from archiveURL: URL,
        privateVault: PrivateVaultStore,
        privatePassphrase: String
    ) async throws {
        let fm = FileManager.default
        let paths = privateVault.paths
        // Startup already removes abandoned private sessions after an interruption.
        let staging = paths.stagingDir.appendingPathComponent("private-session-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let accessing = archiveURL.startAccessingSecurityScopedResource()
        defer { if accessing { archiveURL.stopAccessingSecurityScopedResource() } }
        let payload = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
        let staged = try await validatedPrivateDirectory(
            payload: payload,
            passphrase: privatePassphrase,
            expectedBookCount: nil,
            privateVault: privateVault,
            staging: staging
        )
        try Task.checkCancellation()
        let live = paths.privateVaultDir
        if fm.fileExists(atPath: live.path) {
            // On success the old, encrypted directory is now at 'staged'.
            // Failure, including an unsupported filesystem, leaves it live.
            guard renamex_np(staged.path, live.path, UInt32(RENAME_SWAP)) == 0 else {
                throw LibraryError.invalidBackup("私密库替换失败，原有内容已保留")
            }
        } else {
            try fm.moveItem(at: staged, to: live)
        }
    }

    private static func validatedPrivateDirectory(
        payload: Data,
        passphrase: String,
        expectedBookCount: Int?,
        privateVault: PrivateVaultStore,
        staging: URL
    ) async throws -> URL {
        let contents = try await PrivateVaultBackup.decryptPayload(
            payload,
            passphrase: passphrase,
            into: staging.appendingPathComponent("private-extracted-\(UUID().uuidString)", isDirectory: true)
        )
        let count = contents.manifest.bookCount
        if let expectedBookCount, count != expectedBookCount {
            throw LibraryError.invalidBackup("私密库书籍数量与清单不一致")
        }
        let books: [Book]
        do {
            let probe = try AppDatabase(url: contents.databaseURL)
            defer { try? probe.close() }
            books = try probe.fetchBooks()
            guard books.count == count, try probe.bookCount() == count else {
                throw LibraryError.invalidBackup("私密库书籍数量与清单不一致")
            }
        } catch {
            if let libraryError = error as? LibraryError { throw libraryError }
            throw LibraryError.invalidBackup("私密库数据库无法读取")
        }
        try validateRestoredBooks(books, in: contents.filesDirectory)
        return try PrivateVaultBackup.makeStagedVaultDirectory(
            contents: contents, books: books, privateVault: privateVault, stagingParent: staging
        )
    }

    /// Extracts and validates a backup, atomically swaps book files, and returns
    /// the name of the new active database file.
    static func restore(
        from archiveURL: URL,
        paths: LibraryPaths,
        privateVault: PrivateVaultStore? = nil,
        privatePassphrase: String? = nil
    ) async throws -> String {
        try paths.prepare()
        let fm = FileManager.default
        let accessing = archiveURL.startAccessingSecurityScopedResource()
        defer { if accessing { archiveURL.stopAccessingSecurityScopedResource() } }

        let identifier = UUID().uuidString
        let extractRoot = paths.stagingDir.appendingPathComponent("backup-restore-\(identifier)", isDirectory: true)
        try? fm.removeItem(at: extractRoot)
        try fm.createDirectory(at: extractRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractRoot) }

        let archive = try await Archive(url: archiveURL, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 20_000 else {
            throw LibraryError.invalidBackup("备份条目数量异常")
        }
        var totalSize: UInt64 = 0
        for entry in entries where entry.type != .directory {
            guard entry.type == .file else {
                throw LibraryError.invalidBackup("备份中包含不支持的链接文件")
            }
            guard entry.uncompressedSize <= 1_500_000_000 else {
                throw LibraryError.invalidBackup("备份体积异常")
            }
            let (nextTotal, overflow) = totalSize.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, nextTotal <= 6_000_000_000 else {
                throw LibraryError.invalidBackup("备份体积异常")
            }
            totalSize = nextTotal
        }

        var containsPrivatePayload = false
        for entry in entries {
            let path = entry.path.replacingOccurrences(of: "\\", with: "/")
            guard !path.isEmpty else { continue }
            let normalizedPath = path.hasSuffix("/") ? String(path.dropLast()) : path
            if normalizedPath == PrivateVaultBackup.encryptedPayloadName {
                containsPrivatePayload = true
            }
            let components = path.split(separator: "/", omittingEmptySubsequences: true)
            guard
                !path.hasPrefix("/"),
                !components.contains(".."),
                !components.contains("."),
                components.first != "__MACOSX"
            else {
                throw LibraryError.invalidBackup("包含非法路径")
            }
            try validateArchiveWhitelist(
                components: components,
                path: normalizedPath,
                isDirectory: entry.type == .directory
            )
            let destination = extractRoot.appendingPathComponent(path)
            let destinationPath = destination.standardizedFileURL.path
            guard destinationPath.hasPrefix(extractRoot.standardizedFileURL.path + "/") else {
                throw LibraryError.invalidBackup("包含越界路径")
            }
            if entry.type == .directory {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try? fm.removeItem(at: destination)
                let checksum = try await archive.extract(entry, to: destination)
                guard checksum == entry.checksum else {
                    throw LibraryError.invalidBackup("归档条目校验失败：\(path)")
                }
            }
        }

        let manifestURL = extractRoot.appendingPathComponent(manifestName)
        guard let manifestData = try? Data(contentsOf: manifestURL) else {
            throw LibraryError.invalidBackup("缺少 manifest.json")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(BackupManifest.self, from: manifestData) else {
            throw LibraryError.invalidBackup("清单无法解析")
        }
        guard manifest.formatVersion == currentFormatVersion else {
            throw LibraryError.invalidBackup("备份版本不受支持")
        }
        let includesPrivateVault = manifest.includesPrivateVault == true
        guard includesPrivateVault == (privatePassphrase != nil) else {
            throw LibraryError.invalidBackup("备份范围与已确认的内容不符")
        }
        if includesPrivateVault {
            guard
                manifest.privateVaultFileName == PrivateVaultBackup.encryptedPayloadName,
                let privateCount = manifest.privateVaultBookCount,
                privateCount >= 0
            else {
                throw LibraryError.invalidBackup("清单包含非法私密库字段")
            }
        } else {
            guard
                manifest.privateVaultFileName == nil,
                manifest.privateVaultBookCount == nil,
                !containsPrivatePayload
            else {
                throw LibraryError.invalidBackup("清单包含非法私密库字段")
            }
        }
        guard manifest.databaseFileName == databaseName,
              manifest.filesDirectoryName == filesDirectoryName,
              manifest.coversDirectoryName == coversDirectoryName
        else {
            throw LibraryError.invalidBackup("清单包含非法路径")
        }
        if let fontsName = manifest.fontsDirectoryName, fontsName != fontsDirectoryName {
            throw LibraryError.invalidBackup("清单包含非法字体路径")
        }
        if let rulesName = manifest.rulesDirectoryName, rulesName != rulesDirectoryName {
            throw LibraryError.invalidBackup("清单包含非法规则路径")
        }
        if (manifest.fontsDirectoryName == nil) != (manifest.rulesDirectoryName == nil) {
            throw LibraryError.invalidBackup("清单包含非法扩展字段")
        }
        let extractedDatabase = extractRoot.appendingPathComponent(manifest.databaseFileName)
        let extractedFiles = extractRoot.appendingPathComponent(manifest.filesDirectoryName, isDirectory: true)
        let extractedCovers = extractRoot.appendingPathComponent(manifest.coversDirectoryName, isDirectory: true)
        var databaseIsDirectory: ObjCBool = false
        var filesIsDirectory: ObjCBool = false
        var coversIsDirectory: ObjCBool = false
        guard
            fm.fileExists(atPath: extractedDatabase.path, isDirectory: &databaseIsDirectory),
            !databaseIsDirectory.boolValue,
            fm.fileExists(atPath: extractedFiles.path, isDirectory: &filesIsDirectory),
            filesIsDirectory.boolValue,
            fm.fileExists(atPath: extractedCovers.path, isDirectory: &coversIsDirectory),
            coversIsDirectory.boolValue
        else {
            throw LibraryError.invalidBackup("备份内容不完整")
        }

        var extractedFonts: URL?
        var extractedRules: URL?
        if manifest.fontsDirectoryName != nil, manifest.rulesDirectoryName != nil {
            let fontsURL = extractRoot.appendingPathComponent(fontsDirectoryName, isDirectory: true)
            let rulesURL = extractRoot.appendingPathComponent(rulesDirectoryName, isDirectory: true)
            var fontsIsDirectory: ObjCBool = false
            var rulesIsDirectory: ObjCBool = false
            guard
                fm.fileExists(atPath: fontsURL.path, isDirectory: &fontsIsDirectory),
                fontsIsDirectory.boolValue,
                fm.fileExists(atPath: rulesURL.path, isDirectory: &rulesIsDirectory),
                rulesIsDirectory.boolValue
            else {
                throw LibraryError.invalidBackup("备份扩展内容不完整")
            }
            try validateRestoredFonts(in: fontsURL)
            try validateRestoredRules(in: rulesURL)
            extractedFonts = fontsURL
            extractedRules = rulesURL
        }

        var extractedThemes: URL?
        if manifest.themesDirectoryName != nil {
            let themesURL = extractRoot.appendingPathComponent(themesDirectoryName, isDirectory: true)
            var themesIsDirectory: ObjCBool = false
            if fm.fileExists(atPath: themesURL.path, isDirectory: &themesIsDirectory),
               themesIsDirectory.boolValue {
                try validateRestoredThemes(in: themesURL)
                extractedThemes = themesURL
            }
        }

        var stagedPrivateVaultDirectory: URL?
        if includesPrivateVault {
            guard let privateVault else {
                throw LibraryError.invalidBackup("无法访问私密库")
            }
            guard let privatePassphrase, !privatePassphrase.isEmpty else {
                throw LibraryError.invalidBackup("此备份包含私密库，需要输入独立口令")
            }
            guard let expectedPrivateCount = manifest.privateVaultBookCount else {
                throw LibraryError.invalidBackup("清单缺少私密库书籍数量")
            }
            let payloadURL = extractRoot.appendingPathComponent(PrivateVaultBackup.encryptedPayloadName)
            guard let payloadData = try? Data(contentsOf: payloadURL, options: .mappedIfSafe) else {
                throw LibraryError.invalidBackup("缺少私密库加密备份内容")
            }
            stagedPrivateVaultDirectory = try await validatedPrivateDirectory(
                payload: payloadData,
                passphrase: privatePassphrase,
                expectedBookCount: expectedPrivateCount,
                privateVault: privateVault,
                staging: extractRoot
            )
        }

        let newDatabaseName = "library-\(UUID().uuidString.lowercased()).sqlite"
        let newDatabaseURL = paths.databaseURL(named: newDatabaseName)
        try fm.copyItem(at: extractedDatabase, to: newDatabaseURL)

        do {
            let probe = try AppDatabase(url: newDatabaseURL)
            let count = try probe.bookCount()
            guard count == manifest.bookCount else {
                throw LibraryError.invalidBackup("书籍数量与清单不一致")
            }
            let candidateBooks = try probe.fetchBooks()
            try validateRestoredBooks(candidateBooks, in: extractedFiles)
        } catch {
            try? fm.removeItem(at: newDatabaseURL)
            if let libraryError = error as? LibraryError { throw libraryError }
            throw LibraryError.invalidBackup("数据库无法读取")
        }

        let oldFiles = paths.stagingDir.appendingPathComponent("old-files-\(identifier)", isDirectory: true)
        let oldCovers = paths.stagingDir.appendingPathComponent("old-covers-\(identifier)", isDirectory: true)
        let oldPrivateVault = paths.stagingDir.appendingPathComponent(
            "old-private-\(identifier)",
            isDirectory: true
        )
        let oldFonts = paths.stagingDir.appendingPathComponent("old-fonts-\(identifier)", isDirectory: true)
        let oldRules = paths.stagingDir.appendingPathComponent("old-rules-\(identifier)", isDirectory: true)
        let oldThemes = paths.stagingDir.appendingPathComponent("old-themes-\(identifier)", isDirectory: true)
        let oldDatabaseName = paths.activeDatabaseName()
        var movedOldFiles = false
        var movedOldCovers = false
        var installedFiles = false
        var installedCovers = false
        var movedOldPrivateVault = false
        var installedPrivateVault = false
        var movedOldFonts = false
        var installedFonts = false
        var movedOldRules = false
        var installedRules = false
        var movedOldThemes = false
        var installedThemes = false

        do {
            if fm.fileExists(atPath: paths.filesDir.path) {
                try fm.moveItem(at: paths.filesDir, to: oldFiles)
                movedOldFiles = true
            }
            try fm.moveItem(at: extractedFiles, to: paths.filesDir)
            installedFiles = true

            if fm.fileExists(atPath: paths.coversDir.path) {
                try fm.moveItem(at: paths.coversDir, to: oldCovers)
                movedOldCovers = true
            }
            try fm.moveItem(at: extractedCovers, to: paths.coversDir)
            installedCovers = true

            if let stagedPrivateVaultDirectory {
                if fm.fileExists(atPath: paths.privateVaultDir.path) {
                    try fm.moveItem(at: paths.privateVaultDir, to: oldPrivateVault)
                    movedOldPrivateVault = true
                }
                try fm.moveItem(at: stagedPrivateVaultDirectory, to: paths.privateVaultDir)
                installedPrivateVault = true
            }

            if let extractedFonts, let extractedRules {
                if fm.fileExists(atPath: paths.fontsDir.path) {
                    try fm.moveItem(at: paths.fontsDir, to: oldFonts)
                    movedOldFonts = true
                }
                try fm.moveItem(at: extractedFonts, to: paths.fontsDir)
                installedFonts = true

                if fm.fileExists(atPath: paths.rulesDir.path) {
                    try fm.moveItem(at: paths.rulesDir, to: oldRules)
                    movedOldRules = true
                }
                try fm.moveItem(at: extractedRules, to: paths.rulesDir)
                installedRules = true
            }

            if let extractedThemes {
                if fm.fileExists(atPath: paths.themesDir.path) {
                    try fm.moveItem(at: paths.themesDir, to: oldThemes)
                    movedOldThemes = true
                }
                try fm.moveItem(at: extractedThemes, to: paths.themesDir)
                installedThemes = true
            }

            try paths.setActiveDatabaseName(newDatabaseName)
        } catch {
            if installedThemes, fm.fileExists(atPath: paths.themesDir.path) {
                try? fm.removeItem(at: paths.themesDir)
            }
            if movedOldThemes,
               fm.fileExists(atPath: oldThemes.path),
               !fm.fileExists(atPath: paths.themesDir.path)
            {
                try? fm.moveItem(at: oldThemes, to: paths.themesDir)
            }
            if installedRules, fm.fileExists(atPath: paths.rulesDir.path) {
                try? fm.removeItem(at: paths.rulesDir)
            }
            if movedOldRules,
               fm.fileExists(atPath: oldRules.path),
               !fm.fileExists(atPath: paths.rulesDir.path)
            {
                try? fm.moveItem(at: oldRules, to: paths.rulesDir)
            }
            if installedFonts, fm.fileExists(atPath: paths.fontsDir.path) {
                try? fm.removeItem(at: paths.fontsDir)
            }
            if movedOldFonts,
               fm.fileExists(atPath: oldFonts.path),
               !fm.fileExists(atPath: paths.fontsDir.path)
            {
                try? fm.moveItem(at: oldFonts, to: paths.fontsDir)
            }
            if installedPrivateVault, fm.fileExists(atPath: paths.privateVaultDir.path) {
                try? fm.removeItem(at: paths.privateVaultDir)
            }
            if movedOldPrivateVault,
               fm.fileExists(atPath: oldPrivateVault.path),
               !fm.fileExists(atPath: paths.privateVaultDir.path)
            {
                try? fm.moveItem(at: oldPrivateVault, to: paths.privateVaultDir)
            }
            if installedCovers, fm.fileExists(atPath: paths.coversDir.path) {
                try? fm.removeItem(at: paths.coversDir)
            }
            if movedOldCovers,
               fm.fileExists(atPath: oldCovers.path),
               !fm.fileExists(atPath: paths.coversDir.path)
            {
                try? fm.moveItem(at: oldCovers, to: paths.coversDir)
            }
            if installedFiles, fm.fileExists(atPath: paths.filesDir.path) {
                try? fm.removeItem(at: paths.filesDir)
            }
            if movedOldFiles,
               fm.fileExists(atPath: oldFiles.path),
               !fm.fileExists(atPath: paths.filesDir.path)
            {
                try? fm.moveItem(at: oldFiles, to: paths.filesDir)
            }
            try? fm.removeItem(at: newDatabaseURL)
            throw LibraryError.invalidBackup("恢复时无法替换书库")
        }

        try? fm.removeItem(at: oldFiles)
        try? fm.removeItem(at: oldCovers)
        try? fm.removeItem(at: oldPrivateVault)
        try? fm.removeItem(at: oldFonts)
        try? fm.removeItem(at: oldRules)
        try? fm.removeItem(at: oldThemes)
        if oldDatabaseName != newDatabaseName {
            let oldDB = paths.databaseURL(named: oldDatabaseName)
            try? fm.removeItem(at: oldDB)
            try? fm.removeItem(at: URL(fileURLWithPath: oldDB.path + "-wal"))
            try? fm.removeItem(at: URL(fileURLWithPath: oldDB.path + "-shm"))
        }
        return newDatabaseName
    }

    static func inspectManifest(from archiveURL: URL) async throws -> BackupManifest {
        let fm = FileManager.default
        let accessing = archiveURL.startAccessingSecurityScopedResource()
        defer { if accessing { archiveURL.stopAccessingSecurityScopedResource() } }
        let archive = try await Archive(url: archiveURL, accessMode: .read)
        let entries = try await archive.entries()
        let manifests = entries.filter { $0.path == manifestName && $0.type == .file }
        guard manifests.count == 1, let entry = manifests.first, entry.uncompressedSize <= 1_048_576 else {
            throw LibraryError.invalidBackup("缺少 manifest.json")
        }
        let directory = fm.temporaryDirectory.appendingPathComponent(
            "LocalReaderInspect-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let destination = directory.appendingPathComponent(manifestName)
        let checksum = try await archive.extract(entry, to: destination)
        guard checksum == entry.checksum else {
            throw LibraryError.invalidBackup("归档条目校验失败：\(manifestName)")
        }
        let data = try Data(contentsOf: destination)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(BackupManifest.self, from: data) else {
            throw LibraryError.invalidBackup("清单无法解析")
        }
        return manifest
    }

    static func validateRestoredBooks(_ books: [Book], in filesDirectory: URL) throws {
        let fm = FileManager.default
        for book in books {
            guard LibraryPaths.isSafeFileName(book.fileName) else {
                throw LibraryError.invalidBackup("书籍文件名非法")
            }
            if let coverPath = book.coverPath, !LibraryPaths.isSafeFileName(coverPath) {
                throw LibraryError.invalidBackup("封面路径非法")
            }
            let fileURL = filesDirectory.appendingPathComponent(book.fileName)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw LibraryError.invalidBackup("缺少书籍文件")
            }
            let attributes = try fm.attributesOfItem(atPath: fileURL.path)
            let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            guard fileSize == book.fileSize else {
                throw LibraryError.invalidBackup("书籍文件大小不一致")
            }
            guard try BookImporter.sha256Hex(of: fileURL) == book.fileHash else {
                throw LibraryError.invalidBackup("书籍文件内容校验失败")
            }
        }
    }

    private static func copySnapshotBooks(
        _ snapshot: URL, paths: LibraryPaths, files: URL, covers: URL
    ) throws -> [Book] {
        let db = try AppDatabase(url: snapshot)
        defer { try? db.close() }
        let books = try db.fetchBooks()
        let fm = FileManager.default
        for book in books {
            guard let source = paths.safeFileURL(named: book.fileName) else {
                throw LibraryError.invalidBackup("书籍文件名无效")
            }
            try fm.copyItem(at: source, to: files.appendingPathComponent(book.fileName))
            if let name = book.coverPath, let cover = paths.coverURL(named: name),
               fm.fileExists(atPath: cover.path) {
                let target = covers.appendingPathComponent(name)
                if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: cover, to: target) }
            }
        }
        return books
    }

    private static func copyValidatedFonts(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return }
        let items = (try? fm.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for item in items {
            guard CustomFontManager.isAllowedStoredFileName(item.lastPathComponent) else { continue }
            guard CustomFontManager.isValidFontFile(at: item) else { continue }
            let target = destination.appendingPathComponent(item.lastPathComponent)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: item, to: target)
        }
    }

    private static func validateArchiveWhitelist(
        components: [Substring],
        path: String,
        isDirectory: Bool
    ) throws {
        guard let first = components.first, !first.isEmpty else {
            throw LibraryError.invalidBackup("包含非法路径")
        }
        let root = String(first)
        let allowedRoots: Set<String> = [
            manifestName,
            databaseName,
            filesDirectoryName,
            coversDirectoryName,
            fontsDirectoryName,
            rulesDirectoryName,
            themesDirectoryName,
            PrivateVaultBackup.encryptedPayloadName,
        ]
        guard allowedRoots.contains(root) else {
            throw LibraryError.invalidBackup("包含未知路径：\(path)")
        }
        if root == manifestName || root == databaseName || root == PrivateVaultBackup.encryptedPayloadName {
            guard components.count == 1, !isDirectory else {
                throw LibraryError.invalidBackup("包含非法路径")
            }
            return
        }
        if root == rulesDirectoryName {
            if components.count == 1 {
                guard isDirectory else { throw LibraryError.invalidBackup("包含非法规则路径") }
                return
            }
            guard components.count == 2,
                  components[1] == rulesFileName,
                  !isDirectory
            else {
                throw LibraryError.invalidBackup("包含非法规则路径")
            }
            return
        }
        if root == fontsDirectoryName {
            if components.count == 1 {
                guard isDirectory else { throw LibraryError.invalidBackup("包含非法字体路径") }
                return
            }
            guard components.count == 2,
                  !isDirectory,
                  CustomFontManager.isAllowedStoredFileName(String(components[1]))
            else {
                throw LibraryError.invalidBackup("包含非法字体路径")
            }
            return
        }
        if root == themesDirectoryName {
            if components.count == 1 {
                guard isDirectory else { throw LibraryError.invalidBackup("包含非法主题路径") }
                return
            }
            guard components.count == 2,
                  !isDirectory,
                  LibraryPaths.isSafeFileName(String(components[1]))
            else {
                throw LibraryError.invalidBackup("包含非法主题路径")
            }
        }
    }

    private static func copyValidatedThemes(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return }
        let items = (try? fm.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let allowedExts: Set<String> = ["json", "jpg", "jpeg", "png", "webp"]
        for item in items {
            let name = item.lastPathComponent
            guard LibraryPaths.isSafeFileName(name),
                  allowedExts.contains(item.pathExtension.lowercased()) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: item.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0, size <= 50_000_000 else { continue }
            let target = destination.appendingPathComponent(name)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: item, to: target)
        }
    }

    private static func validateRestoredThemes(in themesDirectory: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: themesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        guard items.count <= 256 else {
            throw LibraryError.invalidBackup("主题文件数量异常")
        }
        let allowedExts: Set<String> = ["json", "jpg", "jpeg", "png", "webp"]
        for item in items {
            guard LibraryPaths.isSafeFileName(item.lastPathComponent),
                  allowedExts.contains(item.pathExtension.lowercased()) else {
                throw LibraryError.invalidBackup("主题文件校验失败")
            }
            let attrs = try fm.attributesOfItem(atPath: item.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            guard size >= 0, size <= 50_000_000 else {
                throw LibraryError.invalidBackup("主题文件体积异常")
            }
        }
    }

    private static func validateRestoredFonts(in fontsDirectory: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: fontsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        guard items.count <= 512 else {
            throw LibraryError.invalidBackup("字体数量异常")
        }
        for item in items {
            guard CustomFontManager.isAllowedStoredFileName(item.lastPathComponent),
                  CustomFontManager.isValidFontFile(at: item)
            else {
                throw LibraryError.invalidBackup("字体文件校验失败")
            }
        }
    }

    private static func validateRestoredRules(in rulesDirectory: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: rulesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        guard items.count == 1,
              items[0].lastPathComponent == rulesFileName
        else {
            throw LibraryError.invalidBackup("规则文件不完整")
        }
        let url = items[0]
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw LibraryError.invalidBackup("规则文件不完整")
        }
        let attributes = try fm.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size > 0, size <= 5_000_000 else {
            throw LibraryError.invalidBackup("规则文件体积异常")
        }
        let data = try Data(contentsOf: url)
        guard (try? JSONDecoder().decode(TXTRuleConfiguration.self, from: data)) != nil else {
            throw LibraryError.invalidBackup("规则文件无法解析")
        }
    }
}
