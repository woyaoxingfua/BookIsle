import Foundation

struct LibraryPaths {
    let root: URL

    init(root: URL? = nil) {
        if let root {
            self.root = root.standardizedFileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.root = support.appendingPathComponent("LocalReader", isDirectory: true).standardizedFileURL
        }
    }

    var libraryDir: URL { root.appendingPathComponent("Library", isDirectory: true) }
    var filesDir: URL { libraryDir.appendingPathComponent("Files", isDirectory: true) }
    var coversDir: URL { libraryDir.appendingPathComponent("Covers", isDirectory: true) }
    var databasesDir: URL { libraryDir.appendingPathComponent("Databases", isDirectory: true) }
    var fontsDir: URL { libraryDir.appendingPathComponent("Fonts", isDirectory: true) }
    var rulesDir: URL { libraryDir.appendingPathComponent("Rules", isDirectory: true) }
    var rulesURL: URL { rulesDir.appendingPathComponent("txt-rules.json") }
    var themesDir: URL { libraryDir.appendingPathComponent("Themes", isDirectory: true) }
    var customThemesURL: URL { themesDir.appendingPathComponent("custom-themes.json") }
    var stagingDir: URL { root.appendingPathComponent("Staging", isDirectory: true) }
    var pointerURL: URL { libraryDir.appendingPathComponent("active.json") }
    var privateVaultDir: URL { root.appendingPathComponent("PrivateVault", isDirectory: true) }
    var privateFilesDir: URL { privateVaultDir.appendingPathComponent("Files", isDirectory: true) }
    var privateCoversDir: URL { privateVaultDir.appendingPathComponent("Covers", isDirectory: true) }
    var privateDatabaseURL: URL { privateVaultDir.appendingPathComponent("vault.sqlite.enc") }

    func prepare() throws {
        let fm = FileManager.default
        for directory in [root, libraryDir, filesDir, coversDir, databasesDir, fontsDir, rulesDir, themesDir, stagingDir] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var excludedRoot = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedRoot.setResourceValues(values)
    }

    func databaseURL(named name: String) -> URL {
        databasesDir.appendingPathComponent(name)
    }

    func fileURL(named name: String) -> URL {
        filesDir.appendingPathComponent(name)
    }

    func safeFileURL(named name: String) -> URL? {
        guard Self.isSafeFileName(name) else { return nil }
        return fileURL(named: name)
    }

    func coverURL(named name: String?) -> URL? {
        guard let name, Self.isSafeFileName(name) else { return nil }
        return coversDir.appendingPathComponent(name)
    }

    func activeDatabaseName() -> String {
        guard
            let data = try? Data(contentsOf: pointerURL),
            let pointer = try? JSONDecoder().decode(ActiveDatabasePointer.self, from: data),
            Self.isSafeFileName(pointer.database),
            pointer.database.hasSuffix(".sqlite")
        else {
            return "library.sqlite"
        }
        return pointer.database
    }

    func setActiveDatabaseName(_ name: String) throws {
        guard Self.isSafeFileName(name), name.hasSuffix(".sqlite") else {
            throw LibraryError.invalidBackup("活动数据库名称非法")
        }
        let pointer = ActiveDatabasePointer(database: name)
        let data = try JSONEncoder().encode(pointer)
        try data.write(to: pointerURL, options: .atomic)
    }

    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return true
    }

    func cleanStaging() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: stagingDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items {
            try? fm.removeItem(at: item)
        }
        // 清理可能残留的临时导出明文笔记目录。
        let exportsDir = fm.temporaryDirectory.appendingPathComponent("LocalReaderExports", isDirectory: true)
        if fm.fileExists(atPath: exportsDir.path) {
            try? fm.removeItem(at: exportsDir)
        }
    }

    func importWorkspace(privateMode: Bool, batch: Bool) -> URL {
        let prefix = privateMode ? "private-session-" : ""
        return stagingDir.appendingPathComponent(prefix + (batch ? "batch-" : "import-") + UUID().uuidString,
                                                  isDirectory: true)
    }

    func cleanupStalePrivateSessions() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: stagingDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        let prefixes = ["private-session-", "private-session-restore-", "private-session-export-",
                        "private-session-import-", "private-session-batch-", "book-transfer-"]
        guard let attrs = try? fm.attributesOfItem(atPath: stagingDir.path),
              attrs[.type] as? FileAttributeType == .typeDirectory else { return }
        for item in items {
            let name = item.lastPathComponent
            guard prefixes.contains(where: { prefix in
                guard name.hasPrefix(prefix) else { return false }
                let suffix = String(name.dropFirst(prefix.count))
                return suffix.utf8.count == 36 && UUID(uuidString: suffix)?.uuidString.lowercased() == suffix.lowercased()
            }), let values = try? fm.attributesOfItem(atPath: item.path),
               values[.type] as? FileAttributeType == .typeDirectory else { continue }
            try? fm.removeItem(at: item)
        }
        // 清理可能残留的临时导出明文笔记目录。
        let exportsDir = fm.temporaryDirectory.appendingPathComponent("LocalReaderExports", isDirectory: true)
        if fm.fileExists(atPath: exportsDir.path) {
            try? fm.removeItem(at: exportsDir)
        }
    }

    #if DEBUG
    func resetForTesting() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.path) {
            try fm.removeItem(at: root)
        }
        try prepare()
    }
    #endif
}

private struct ActiveDatabasePointer: Codable {
    let database: String
}
