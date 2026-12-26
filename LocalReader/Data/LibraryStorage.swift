import Darwin
import Foundation

/// Logical file lengths under a single persistent library. Never traverses the
/// shared staging area. No file contents, paths or book names leave the scan.
enum LibraryStorage {
    enum Scope: Sendable { case ordinary, vault }
    enum Failure: Error { case invalidRoot }
    enum Kind: String, CaseIterable, Sendable {
        case originals = "书籍原件"
        case covers = "书架封面"
        case database = "数据库与索引"
        case fonts = "字体"
        case rules = "排版规则"
        case pending = "更新暂存与恢复记录"
        case other = "其他书库文件"
    }

    struct Report: Sendable {
        var bytes: [Kind: Int64] = [:]
        var files = 0
        var duplicates = 0
        var excludedLinks = 0
        var unreadable = 0
        var total: Int64 { bytes.values.reduce(0, +) }
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private static func classify(_ name: String, scope: Scope) -> Kind {
        switch (scope, name) {
        case (_, "Files"): return .originals
        case (_, "Covers"): return .covers
        case (.ordinary, "Databases"), (.vault, "vault.sqlite.enc"): return .database
        case (.ordinary, "Fonts"): return .fonts
        case (.ordinary, "Rules"): return .rules
        case (.ordinary, "TXTRevisions"): return .pending
        default: return .other
        }
    }

    static func scan(paths: LibraryPaths, scope: Scope) async throws -> Report {
        try Task.checkCancellation()
        let url = scope == .vault ? paths.privateVaultDir : paths.libraryDir
        let fd = url.withUnsafeFileSystemRepresentation { ptr in
            ptr.map { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard fd >= 0 else {
            if errno == ENOENT && scope == .vault { return Report() }
            throw Failure.invalidRoot
        }
        var seen = Set<Identity>()
        var result = Report()
        // fdopendir takes ownership on success. Use descriptor-relative reads
        // so a directory replaced by a symlink during a scan cannot redirect it.
        func walk(_ descriptor: Int32, _ kind: Kind?, _ depth: Int) throws {
            guard let dir = fdopendir(descriptor) else {
                Darwin.close(descriptor)
                if depth == 0 { throw Failure.invalidRoot }
                result.unreadable += 1
                return
            }
            defer { closedir(dir) }
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { result.unreadable += 1 }
                    break
                }
                let capacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
                try withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                    try tuple.withMemoryRebound(to: CChar.self, capacity: capacity) { name in
                        if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { return }
                        var metadata = stat()
                        guard fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                            result.unreadable += 1
                            return
                        }
                        let group = kind ?? classify(String(cString: name), scope: scope)
                        switch metadata.st_mode & S_IFMT {
                        case S_IFDIR:
                            guard depth < 32 else { result.unreadable += 1; return }
                            let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                            guard child >= 0 else { result.unreadable += 1; return }
                            try walk(child, group, depth + 1)
                        case S_IFREG:
                            let identity = Identity(device: metadata.st_dev, inode: metadata.st_ino)
                            if seen.insert(identity).inserted {
                                result.bytes[group, default: 0] += metadata.st_size
                                result.files += 1
                            } else { result.duplicates += 1 }
                        case S_IFLNK:
                            result.excludedLinks += 1
                        default: break
                        }
                    }
                }
            }
        }
        try walk(fd, nil, 0)
        return result
    }
}


/// Whitelisted, idle-only cleanup of known expired staging directories.
/// Never touches originals, covers, databases, fonts, rules, TXTRevisions,
/// active sessions, exported share targets, symlinks, or unknown items.
enum LibraryCleanup {
    struct Candidate: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let bytes: Int64
        let fileCount: Int
    }

    struct Preview: Sendable, Equatable {
        var candidates: [Candidate] = []
        var totalBytes: Int64 { candidates.reduce(0) { $0 + $1.bytes } }
        var skippedActive = 0
        var skippedRecent = 0
        var skippedUnknown = 0
        var skippedLinks = 0
    }

    struct Outcome: Sendable, Equatable {
        let removedItems: Int
        let freedBytes: Int64
        let failedItems: Int
    }

    private static let ordinaryPrefixes = [
        "book-transfer-",
        "backup-export-",
        "backup-restore-",
        "old-private-",
        "old-covers-",
        "old-files-",
        "old-fonts-",
        "old-rules-",
        "old-themes-",
        "purelibro-import-",
        "import-",
        "batch-"
    ]

    // Longer prefixes must precede "private-session-" so the suffix is the pure UUID.
    private static let vaultPrefixes = [
        "private-session-restore-",
        "private-session-export-",
        "private-session-import-",
        "private-session-batch-",
        "private-session-"
    ]

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private static func isWhitelisted(_ name: String, scope: LibraryStorage.Scope) -> Bool {
        guard LibraryPaths.isSafeFileName(name) else { return false }
        let prefixes = scope == .vault ? vaultPrefixes : ordinaryPrefixes
        for prefix in prefixes where name.hasPrefix(prefix) {
            let suffix = String(name.dropFirst(prefix.count))
            return UUID(uuidString: suffix) != nil
        }
        return false
    }

    private static func isProtected(_ candidateURL: URL, protectedPaths: [String]) -> Bool {
        let candidatePath = candidateURL.standardizedFileURL.path
        let prefix = candidatePath.hasSuffix("/") ? candidatePath : candidatePath + "/"
        for protected in protectedPaths {
            if protected == candidatePath || protected.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func modificationDate(from statBuf: stat) -> Date {
        let seconds = TimeInterval(statBuf.st_mtimespec.tv_sec)
        let nanos = TimeInterval(statBuf.st_mtimespec.tv_nsec) / 1_000_000_000
        return Date(timeIntervalSince1970: seconds + nanos)
    }

    private static func measureDirectory(_ url: URL) -> (bytes: Int64, files: Int)? {
        let rootFD = url.withUnsafeFileSystemRepresentation { ptr in
            ptr.map { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard rootFD >= 0 else { return nil }
        var seen = Set<Identity>()
        var bytes: Int64 = 0
        var files = 0

        func walk(_ descriptor: Int32, _ depth: Int) {
            guard let dir = fdopendir(descriptor) else {
                Darwin.close(descriptor)
                return
            }
            defer { closedir(dir) }
            while let entry = readdir(dir) {
                let capacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
                withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                    tuple.withMemoryRebound(to: CChar.self, capacity: capacity) { name in
                        if strcmp(name, ".") == 0 || strcmp(name, "..") == 0 { return }
                        var metadata = stat()
                        guard fstatat(descriptor, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else { return }
                        switch metadata.st_mode & S_IFMT {
                        case S_IFDIR:
                            guard depth < 32 else { return }
                            let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                            guard child >= 0 else { return }
                            walk(child, depth + 1)
                        case S_IFREG:
                            let id = Identity(device: metadata.st_dev, inode: metadata.st_ino)
                            if seen.insert(id).inserted {
                                bytes += metadata.st_size
                                files += 1
                            }
                        default:
                            break
                        }
                    }
                }
            }
        }
        walk(rootFD, 0)
        return (bytes, files)
    }

    static func preview(
        paths: LibraryPaths,
        scope: LibraryStorage.Scope,
        protectedURLs: Set<URL>,
        minimumAge: TimeInterval = 60,
        now: Date = Date()
    ) async throws -> Preview {
        try Task.checkCancellation()
        let stagingURL = paths.stagingDir.standardizedFileURL
        let rootFD = stagingURL.withUnsafeFileSystemRepresentation { ptr in
            ptr.map { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        guard rootFD >= 0 else {
            if errno == ENOENT { return Preview() }
            throw LibraryStorage.Failure.invalidRoot
        }
        guard let dir = fdopendir(rootFD) else {
            Darwin.close(rootFD)
            throw LibraryStorage.Failure.invalidRoot
        }
        defer { closedir(dir) }

        let protectedPaths = protectedURLs.map { $0.standardizedFileURL.path }
        var result = Preview()

        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(dir) else { break }
            let capacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
            withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: capacity) { rawName in
                    let name = String(cString: rawName)
                    if name == "." || name == ".." { return }
                    var metadata = stat()
                    guard fstatat(dirfd(dir), rawName, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                        if scope == .ordinary { result.skippedUnknown += 1 }
                        return
                    }
                    // Never expose or count private session directories in ordinary mode.
                    if scope == .ordinary && name.hasPrefix("private-session-") {
                        return
                    }
                    let type = metadata.st_mode & S_IFMT
                    if type == S_IFLNK {
                        if scope == .ordinary || name.hasPrefix("private-session-") {
                            result.skippedLinks += 1
                        }
                        return
                    }
                    guard type == S_IFDIR else {
                        if scope == .ordinary { result.skippedUnknown += 1 }
                        return
                    }
                    guard isWhitelisted(name, scope: scope) else {
                        if scope == .ordinary { result.skippedUnknown += 1 }
                        return
                    }
                    let candidateURL = stagingURL.appendingPathComponent(name, isDirectory: true)
                    if isProtected(candidateURL, protectedPaths: protectedPaths) {
                        result.skippedActive += 1
                        return
                    }
                    if minimumAge > 0 && now.timeIntervalSince(modificationDate(from: metadata)) < minimumAge {
                        result.skippedRecent += 1
                        return
                    }
                    guard let measured = measureDirectory(candidateURL) else {
                        if scope == .ordinary { result.skippedUnknown += 1 }
                        return
                    }
                    result.candidates.append(
                        Candidate(id: name, name: name, bytes: measured.bytes, fileCount: measured.files)
                    )
                }
            }
        }
        result.candidates.sort { $0.name < $1.name }
        return result
    }

    static func execute(
        paths: LibraryPaths,
        scope: LibraryStorage.Scope,
        candidateNames: [String],
        protectedURLs: Set<URL>,
        minimumAge: TimeInterval = 60,
        now: Date = Date()
    ) async throws -> Outcome {
        try Task.checkCancellation()
        let stagingURL = paths.stagingDir.standardizedFileURL
        var rootStat = stat()
        guard stagingURL.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &rootStat) } ?? -1 }) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return Outcome(removedItems: 0, freedBytes: 0, failedItems: 0)
        }
        let protectedPaths = protectedURLs.map { $0.standardizedFileURL.path }
        let fm = FileManager.default
        var removed = 0
        var freed: Int64 = 0
        var failed = 0
        var seen = Set<String>()

        for name in candidateNames {
            try Task.checkCancellation()
            guard seen.insert(name).inserted else { continue }
            guard isWhitelisted(name, scope: scope) else {
                failed += 1
                continue
            }
            let url = stagingURL.appendingPathComponent(name, isDirectory: true)
            guard !isProtected(url, protectedPaths: protectedPaths) else { continue }
            var metadata = stat()
            guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &metadata) } ?? -1 }) == 0,
                  (metadata.st_mode & S_IFMT) == S_IFDIR else {
                continue
            }
            if minimumAge > 0 && now.timeIntervalSince(modificationDate(from: metadata)) < minimumAge {
                continue
            }
            guard let measured = measureDirectory(url) else {
                failed += 1
                continue
            }
            do {
                try fm.removeItem(at: url)
                removed += 1
                freed += measured.bytes
            } catch {
                failed += 1
            }
        }
        return Outcome(removedItems: removed, freedBytes: freed, failedItems: failed)
    }
}

/// Strictly read-only duplicate book detector operating only on caller-supplied books.
enum DuplicateBookDetector {
    struct Group: Identifiable, Equatable {
        let id: String
        let reason: String
        let books: [Book]
    }

    // Display and candidate discovery only. Never rename a book or authorize a merge here.
    static func displayTitle(_ raw: String) -> String {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.hasPrefix("《"), let end = title.firstIndex(of: "》") {
            let core = title[title.index(after: title.startIndex)..<end].trimmingCharacters(in: .whitespaces)
            let suffix = title[title.index(after: end)...]
            if !core.isEmpty, suffix.isEmpty || suffix.range(of: #"整理|排版|连载|作品作者|更新|完结|[0-9]+[_-][0-9]+"#, options: .regularExpression) != nil {
                return core
            }
        }
        return title
    }

    static func workTitle(_ raw: String) -> String {
        let title = displayTitle(raw).replacingOccurrences(
            of: #"\s*(?:整理|排版|更新至|连载)?\s*[0-9]{1,7}[_～~—至\-][0-9]{1,7}(?:章|连载|完结|_作品作者).*$"#,
            with: "", options: .regularExpression)
        return normalizeTitle(title)
    }

    static func normalizeTitle(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for ext in [".txt", ".epub", ".pdf"] {
            if text.lowercased().hasSuffix(ext) {
                text = String(text.dropLast(ext.count))
                break
            }
        }
        let punctuation = CharacterSet(charactersIn: "《》「」『』【】[]()（）·_-—")
        text = text.components(separatedBy: punctuation).joined(separator: " ")
        let collapsed = text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed
    }

    static func detect(in books: [Book]) -> [Group] {
        var groups: [Group] = []
        var groupedBookIDs = Set<String>()

        var byTitle: [String: [Book]] = [:]
        for book in books {
            let key = normalizeTitle(book.title)
            guard !key.isEmpty else { continue }
            byTitle[key, default: []].append(book)
        }
        for (key, members) in byTitle.sorted(by: { $0.key < $1.key }) where members.count >= 2 {
            let sorted = members.sorted { $0.addedAt < $1.addedAt }
            groups.append(Group(id: "title-\(key)", reason: "同名书籍", books: sorted))
            groupedBookIDs.formUnion(sorted.map(\.id))
        }

        struct SizeKey: Hashable, Comparable {
            let format: String
            let size: Int64
            static func < (lhs: SizeKey, rhs: SizeKey) -> Bool {
                if lhs.format != rhs.format { return lhs.format < rhs.format }
                return lhs.size < rhs.size
            }
        }

        var bySize: [SizeKey: [Book]] = [:]
        for book in books where !groupedBookIDs.contains(book.id) && book.fileSize > 0 {
            let key = SizeKey(format: book.format.rawValue, size: book.fileSize)
            bySize[key, default: []].append(book)
        }
        for (key, members) in bySize.sorted(by: { $0.key < $1.key }) where members.count >= 2 {
            let sorted = members.sorted { $0.addedAt < $1.addedAt }
            groups.append(Group(id: "size-\(key.format)-\(key.size)", reason: "相同格式与大小", books: sorted))
        }

        return groups
    }
}
