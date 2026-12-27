import Darwin
import Foundation
import PDFKit
import ReadiumZIPFoundation

struct PureLibroReadProgress: Decodable, Sendable, Equatable {
    let overallProgression: Double?
    let chapterIndex: Int?
    let chapterLocation: Int?
    let chapterProgression: Double?

    enum CodingKeys: String, CodingKey {
        case overallProgression = "P"
        case chapterIndex = "CI"
        case chapterLocation = "CL"
        case chapterProgression = "CP"
        case progress
        case progression
        case chapterIndexAlt = "chapterIndex"
        case charOffset
        case utf16Offset
        case chapterProgress
    }

    init(
        overallProgression: Double?,
        chapterIndex: Int?,
        chapterLocation: Int?,
        chapterProgression: Double?
    ) {
        self.overallProgression = overallProgression
        self.chapterIndex = chapterIndex
        self.chapterLocation = chapterLocation
        self.chapterProgression = chapterProgression
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        overallProgression = try container.decodeIfPresent(Double.self, forKey: .overallProgression)
            ?? container.decodeIfPresent(Double.self, forKey: .progress)
            ?? container.decodeIfPresent(Double.self, forKey: .progression)
        chapterIndex = try container.decodeIfPresent(Int.self, forKey: .chapterIndex)
            ?? container.decodeIfPresent(Int.self, forKey: .chapterIndexAlt)
        chapterLocation = try container.decodeIfPresent(Int.self, forKey: .chapterLocation)
            ?? container.decodeIfPresent(Int.self, forKey: .charOffset)
            ?? container.decodeIfPresent(Int.self, forKey: .utf16Offset)
        chapterProgression = try container.decodeIfPresent(Double.self, forKey: .chapterProgression)
            ?? container.decodeIfPresent(Double.self, forKey: .chapterProgress)
    }
}

struct PureLibroCloudRecord: Decodable, Sendable, Equatable {
    let bookId: Int64?
    let readProgressChangeDate: Double?
}

enum PureLibroAccuracy: String, Sendable, Equatable {
    case chapterAndOffset = "章节+偏移匹配"
    case overallRatioEstimate = "全书比例估算"
    case pdfPageRatioEstimate = "按页码比例估算"
    case bookOnly = "仅导入原书"
}

struct PureLibroCandidate: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let format: BookFormat
    let stagedFileURL: URL
    let fileHash: String
    let fileSize: Int64
    let existingBookId: String?
    let existingProgression: Double?
    let progress: PureLibroReadProgress?
    let readProgressDate: Date?
    let customCoverURL: URL?
    let accuracy: PureLibroAccuracy
    var selected: Bool
    var applyProgress: Bool

    var hasUsableProgress: Bool {
        guard let p = progress?.overallProgression else { return false }
        return p.isFinite && p > 0 && p <= 1 && accuracy != .bookOnly
    }

    var progressionPercentText: String? {
        guard let p = progress?.overallProgression, p.isFinite, p >= 0, p <= 1 else { return nil }
        return String(format: "%.1f%%", p * 100)
    }
}

struct PureLibroSingleProgressPreview: Sendable, Equatable {
    let bookId: String
    let progression: Double
    let locator: ReadingLocator
    let accuracy: PureLibroAccuracy

    var percentText: String {
        String(format: "%.1f%%", min(max(progression, 0), 1) * 100)
    }
}

struct PureLibroScanSession: Identifiable, Sendable {
    let id: UUID
    let workspaceURL: URL
    let candidates: [PureLibroCandidate]
    let skippedEntries: Int
    let warnings: [String]
}

struct PureLibroImportSummary: Sendable, Equatable {
    let importedBooks: Int
    let updatedProgressOnly: Int
    let skipped: Int
    let failed: Int
    let warnings: [String]
}

struct PureLibroResolvedTXT: Sendable, Equatable {
    let locator: TXTLocator
    let accuracy: PureLibroAccuracy
}

enum PureLibroImportError: LocalizedError {
    case invalidSource
    case invalidProgressFile
    case unsupportedFormat
    case noSupportedBooks
    case unsafeArchivePath(String)
    case archiveTooLarge
    case libraryBusy
    case sessionExpired

    var errorDescription: String? {
        switch self {
        case .invalidSource: return "无法读取所选的外部书库文件夹或压缩包。"
        case .invalidProgressFile: return "无法解析所选的外部阅读进度文件，或进度为空。"
        case .unsupportedFormat: return "当前格式暂不支持单独导入外部阅读进度（支持 TXT / PDF）。"
        case .noSupportedBooks: return "未找到可导入的书籍文件（支持 TXT / EPUB / PDF）。"
        case let .unsafeArchivePath(path): return "压缩包包含不安全的路径：\(path)"
        case .archiveTooLarge: return "压缩包解压体积超过安全上限。"
        case .libraryBusy: return "正在处理书库，请稍候。"
        case .sessionExpired: return "书库已切换，请重新选择导入。"
        }
    }
}

/// Offline, read-only-preview-first importer for user-exported PureLibro
/// (single `readProgress` file, `.PureBooks` / `parserBooks` folder, or `.zip`).
/// Never probes other apps' private sandboxes.
enum PureLibroImportService {
    static let maxArchiveEntries = 20_000
    static let maxMetadataBytes = 256 * 1024
    static let maxSingleBookBytes: UInt64 = 512 * 1024 * 1024
    static let maxTotalBytes: UInt64 = 4 * 1024 * 1024 * 1024
    static let supportedExtensions: Set<String> = ["txt", "epub", "pdf"]

    /// Fast, read-only check used when a user shares a file directly to LocalReader
    /// via the system share sheet ("用书屿打开").
    static func looksLikeReadProgressFile(url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        guard name == "readprogress" || name == "progress.json" || ext.isEmpty || ext == "json" else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= 64 * 1024 else {
            return false
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let progress = try? JSONDecoder().decode(PureLibroReadProgress.self, from: data) else {
            return false
        }
        return progress.overallProgression != nil || progress.chapterIndex != nil
    }

    /// Pure function that resolves a PureLibro `readProgress` payload against a
    /// normalized TXT string length and LocalReader's chapter table.
    static func resolveTXTLocator(
        normalizedLength: Int,
        chapters: [TXTChapter],
        progress: PureLibroReadProgress
    ) -> PureLibroResolvedTXT? {
        guard normalizedLength > 0,
              let rawP = progress.overallProgression,
              rawP.isFinite, rawP > 0 else {
            return nil
        }
        let clampedP = min(max(rawP, 0), 1)
        let ratioOffset = min(max(Int((Double(normalizedLength) * clampedP).rounded()), 0), normalizedLength - 1)

        var resolvedOffset = ratioOffset
        var accuracy: PureLibroAccuracy = .overallRatioEstimate

        if let ci = progress.chapterIndex,
           let cl = progress.chapterLocation,
           chapters.indices.contains(ci),
           cl >= 0 {
            let candidateOffset = chapters[ci].startUTF16 + cl
            let tolerance = max(2048, normalizedLength / 40)
            if candidateOffset >= 0,
               candidateOffset < normalizedLength,
               abs(candidateOffset - ratioOffset) <= tolerance {
                resolvedOffset = candidateOffset
                accuracy = .chapterAndOffset
            }
        }

        let (chapterIdx, localOffset) = mapOffset(resolvedOffset, in: chapters)
        let locator = TXTLocator(
            chapterIndex: chapterIdx,
            utf16Offset: localOffset,
            progression: clampedP,
            absoluteUTF16: resolvedOffset
        )
        return PureLibroResolvedTXT(locator: locator, accuracy: accuracy)
    }

    static func previewSingleProgress(
        fileURL: URL,
        for book: Book,
        bookFileURL: URL,
        database: AppDatabase
    ) throws -> PureLibroSingleProgressPreview {
        guard isRegularFileNoFollow(fileURL) else {
            throw PureLibroImportError.invalidProgressFile
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size <= maxMetadataBytes else {
            throw PureLibroImportError.invalidProgressFile
        }
        let data = try Data(contentsOf: fileURL)
        let progress: PureLibroReadProgress
        do {
            progress = try JSONDecoder().decode(PureLibroReadProgress.self, from: data)
        } catch {
            throw PureLibroImportError.invalidProgressFile
        }
        guard let rawP = progress.overallProgression, rawP.isFinite, rawP > 0, rawP <= 1 else {
            throw PureLibroImportError.invalidProgressFile
        }

        switch book.format {
        case .txt:
            let normalized = try TXTParser.normalizedText(contentsOf: bookFileURL)
            let chapters = try database.chapters(bookId: book.id)
            guard let resolved = resolveTXTLocator(
                normalizedLength: (normalized as NSString).length,
                chapters: chapters,
                progress: progress
            ) else {
                throw PureLibroImportError.invalidProgressFile
            }
            return PureLibroSingleProgressPreview(
                bookId: book.id,
                progression: resolved.locator.progression,
                locator: .txt(resolved.locator),
                accuracy: resolved.accuracy
            )
        case .pdf:
            guard let pdf = PDFDocument(url: bookFileURL), pdf.pageCount > 0 else {
                throw PureLibroImportError.invalidSource
            }
            let pageIndex = min(max(Int((Double(pdf.pageCount - 1) * rawP).rounded()), 0), pdf.pageCount - 1)
            return PureLibroSingleProgressPreview(
                bookId: book.id,
                progression: rawP,
                locator: .pdf(PDFLocator(pageIndex: pageIndex, progression: rawP)),
                accuracy: .pdfPageRatioEstimate
            )
        case .epub:
            throw PureLibroImportError.unsupportedFormat
        }
    }

    private static func mapOffset(_ absolute: Int, in chapters: [TXTChapter]) -> (Int, Int) {
        guard !chapters.isEmpty else { return (0, max(0, absolute)) }
        var low = 0
        var high = chapters.count - 1
        var matched = 0
        while low <= high {
            let mid = (low + high) / 2
            if chapters[mid].startUTF16 <= absolute {
                matched = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        let local = max(0, absolute - chapters[matched].startUTF16)
        return (matched, local)
    }

    static func scan(
        sourceURL: URL,
        paths: LibraryPaths,
        database: AppDatabase,
        isPrivate: Bool
    ) async throws -> PureLibroScanSession {
        try Task.checkCancellation()
        let fm = FileManager.default
        let prefix = isPrivate ? "private-session-import-" : "purelibro-import-"
        let workspace = paths.stagingDir
            .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
            .standardizedFileURL
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)

        var keepWorkspace = false
        defer { if !keepWorkspace { try? fm.removeItem(at: workspace) } }

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw PureLibroImportError.invalidSource
        }

        var warnings: [String] = []
        var skipped = 0
        let extractedRoot: URL

        if isDir.boolValue {
            extractedRoot = workspace.appendingPathComponent("source", isDirectory: true)
            let copyResult = try copyFolderSafely(from: sourceURL, to: extractedRoot)
            skipped += copyResult.skipped
            warnings.append(contentsOf: copyResult.warnings)
        } else if sourceURL.pathExtension.lowercased() == "zip" {
            extractedRoot = workspace.appendingPathComponent("archive", isDirectory: true)
            let zipResult = try await extractZipSafely(from: sourceURL, to: extractedRoot)
            skipped += zipResult.skipped
            warnings.append(contentsOf: zipResult.warnings)
        } else {
            throw PureLibroImportError.invalidSource
        }

        let candidates = try collectCandidates(
            under: extractedRoot,
            database: database,
            warnings: &warnings,
            skipped: &skipped
        )
        guard !candidates.isEmpty else {
            throw PureLibroImportError.noSupportedBooks
        }

        keepWorkspace = true
        return PureLibroScanSession(
            id: UUID(),
            workspaceURL: workspace,
            candidates: candidates,
            skippedEntries: skipped,
            warnings: warnings
        )
    }

    private static func isRegularFileNoFollow(_ url: URL) -> Bool {
        var st = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &st) } ?? -1 }) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func isDirectoryNoFollow(_ url: URL) -> Bool {
        var st = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &st) } ?? -1 }) == 0 else {
            return false
        }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func shouldKeepPath(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        let fileName = (relativePath as NSString).lastPathComponent
        let fileLower = fileName.lowercased()
        if fileName.hasPrefix(".") && fileLower != ".purebooks" {
            return false
        }
        if fileLower == "readprogress" || fileLower == "clouddriverecord" {
            return true
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        if supportedExtensions.contains(ext) {
            return !lower.contains("/__macosx/") && !lower.hasPrefix("__macosx/")
        }
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp"]
        if imageExtensions.contains(ext),
           lower.hasPrefix("customcovers/") || lower.contains("/customcovers/") {
            return !lower.contains("/__macosx/") && !lower.hasPrefix("__macosx/")
        }
        return false
    }

    private static func copyFolderSafely(
        from source: URL,
        to destination: URL
    ) throws -> (skipped: Int, warnings: [String]) {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let parserSubdir = source.appendingPathComponent("parserBooks", isDirectory: true)
        let customCoversSubdir = source.appendingPathComponent("customCovers", isDirectory: true)
        let hasSeparateParserBooks = isDirectoryNoFollow(parserSubdir)
        let scanRoot = hasSeparateParserBooks ? parserSubdir : source

        var totalBytes: UInt64 = 0
        var skipped = 0
        var warnings: [String] = []

        let rootPath = scanRoot.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        func walk(_ dir: URL, depth: Int) throws {
            guard depth <= 6 else {
                skipped += 1
                return
            }
            guard isDirectoryNoFollow(dir) else {
                skipped += 1
                return
            }
            let children = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            for child in children {
                let childName = child.lastPathComponent
                if childName == ".download" || childName == ".DS_Store" || childName == "__MACOSX" {
                    continue
                }
                if isDirectoryNoFollow(child) {
                    try walk(child, depth: depth + 1)
                    continue
                }
                guard isRegularFileNoFollow(child) else {
                    skipped += 1
                    continue
                }
                let standardized = child.standardizedFileURL
                guard standardized.path.hasPrefix(rootPrefix) else {
                    skipped += 1
                    continue
                }
                let rel = String(standardized.path.dropFirst(rootPrefix.count))
                guard shouldKeepPath(rel) else { continue }
                let attrs = try? fm.attributesOfItem(atPath: standardized.path)
                let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
                let isMeta = childName.lowercased() == "readprogress" || childName.lowercased() == "clouddriverecord"
                if isMeta && size > UInt64(maxMetadataBytes) {
                    warnings.append("忽略异常大小的元数据文件：\(childName)")
                    skipped += 1
                    continue
                }
                if !isMeta && size > maxSingleBookBytes {
                    warnings.append("跳过超过大小限制的书籍：\(childName)")
                    skipped += 1
                    continue
                }
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(size)
                guard !overflow, nextTotal <= maxTotalBytes else {
                    throw PureLibroImportError.archiveTooLarge
                }
                totalBytes = nextTotal
                let target = destination.appendingPathComponent(rel)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.copyItem(at: standardized, to: target)
            }
        }

        try walk(scanRoot, depth: 0)
        if hasSeparateParserBooks && isDirectoryNoFollow(customCoversSubdir) {
            let coversDest = destination.appendingPathComponent("customCovers", isDirectory: true)
            try? fm.createDirectory(at: coversDest, withIntermediateDirectories: true)
            let coverItems = (try? fm.contentsOfDirectory(at: customCoversSubdir, includingPropertiesForKeys: nil, options: [])) ?? []
            let allowedImageExts: Set<String> = ["jpg", "jpeg", "png", "webp"]
            for cover in coverItems {
                guard isRegularFileNoFollow(cover) else { continue }
                let ext = cover.pathExtension.lowercased()
                guard allowedImageExts.contains(ext) else { continue }
                let attrs = try? fm.attributesOfItem(atPath: cover.path)
                let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
                guard size > 0, size <= 20 * 1024 * 1024 else { continue }
                let target = coversDest.appendingPathComponent(cover.lastPathComponent)
                try? fm.removeItem(at: target)
                try? fm.copyItem(at: cover, to: target)
            }
        }
        return (skipped, warnings)
    }

    private static func extractZipSafely(
        from archiveURL: URL,
        to destination: URL
    ) async throws -> (skipped: Int, warnings: [String]) {
        let fm = FileManager.default
        let archive: Archive
        do {
            archive = try await Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw PureLibroImportError.invalidSource
        }
        let entries: [Entry]
        do {
            entries = try await archive.entries()
        } catch {
            throw PureLibroImportError.invalidSource
        }
        guard entries.count <= maxArchiveEntries else {
            throw PureLibroImportError.archiveTooLarge
        }

        let root = destination.standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"

        var totalBytes: UInt64 = 0
        var skipped = 0
        var warnings: [String] = []

        for entry in entries {
            try Task.checkCancellation()
            let path = entry.path.replacingOccurrences(of: "\\", with: "/")
            guard !path.isEmpty else { continue }
            if BatchImportService.isMacOSMetadataPath(path) {
                continue
            }
            if entry.type == .directory {
                let trimmedDir = path.hasSuffix("/") ? String(path.dropLast()) : path
                guard !trimmedDir.isEmpty else { continue }
                guard BatchImportService.isSafeArchivePath(trimmedDir) else {
                    throw PureLibroImportError.unsafeArchivePath(entry.path)
                }
                continue
            }
            guard entry.type == .file else {
                throw PureLibroImportError.unsafeArchivePath(entry.path)
            }
            guard BatchImportService.isSafeArchivePath(path) else {
                throw PureLibroImportError.unsafeArchivePath(entry.path)
            }
            guard shouldKeepPath(path) else { continue }

            let fileName = (path as NSString).lastPathComponent.lowercased()
            let isMeta = fileName == "readprogress" || fileName == "clouddriverecord"
            if isMeta && entry.uncompressedSize > UInt64(maxMetadataBytes) {
                warnings.append("忽略异常大小的元数据：\(fileName)")
                skipped += 1
                continue
            }
            if !isMeta && (entry.uncompressedSize == 0 || entry.uncompressedSize > maxSingleBookBytes) {
                warnings.append("跳过异常大小的书籍：\(fileName)")
                skipped += 1
                continue
            }
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, nextTotal <= maxTotalBytes else {
                throw PureLibroImportError.archiveTooLarge
            }
            totalBytes = nextTotal

            let target = root.appendingPathComponent(path).standardizedFileURL
            guard target.path.hasPrefix(rootPrefix) else {
                throw PureLibroImportError.unsafeArchivePath(entry.path)
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            do {
                try await BookTransferArchive.extractChecked(archive, entry, to: target)
            } catch BookTransferArchive.Failure.checksum {
                try? fm.removeItem(at: target)
                warnings.append("校验失败已跳过：\((path as NSString).lastPathComponent)")
                skipped += 1
                continue
            }
        }
        return (skipped, warnings)
    }

    private static func collectCandidates(
        under root: URL,
        database: AppDatabase,
        warnings: inout [String],
        skipped: inout Int
    ) throws -> [PureLibroCandidate] {
        let fm = FileManager.default
        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        )
        var bookURLs: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            let name = url.lastPathComponent
            if name.hasPrefix(".") && name.lowercased() != ".purebooks" {
                enumerator?.skipDescendants()
                continue
            }
            let ext = url.pathExtension.lowercased()
            guard supportedExtensions.contains(ext), isRegularFileNoFollow(url) else { continue }
            bookURLs.append(url)
        }
        bookURLs.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var candidates: [PureLibroCandidate] = []
        var seenHashes = Set<String>()
        let decoder = JSONDecoder()

        for fileURL in bookURLs {
            guard let format = BookFormat(rawValue: fileURL.pathExtension.lowercased()) else { continue }
            let hash: String
            let fileSize: Int64
            do {
                hash = try BookImporter.sha256Hex(of: fileURL)
                let attrs = try fm.attributesOfItem(atPath: fileURL.path)
                fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            } catch {
                warnings.append("无法读取：\(fileURL.lastPathComponent)")
                skipped += 1
                continue
            }
            guard fileSize > 0, seenHashes.insert(hash).inserted else {
                skipped += 1
                continue
            }

            let folder = fileURL.deletingLastPathComponent()
            let progressURL = folder.appendingPathComponent("readProgress")
            let cloudURL = folder.appendingPathComponent("cloudDriveRecord")

            var progress: PureLibroReadProgress?
            if isRegularFileNoFollow(progressURL),
               let data = try? Data(contentsOf: progressURL),
               data.count <= maxMetadataBytes {
                progress = try? decoder.decode(PureLibroReadProgress.self, from: data)
            }

            var updatedDate: Date?
            if isRegularFileNoFollow(cloudURL),
               let data = try? Data(contentsOf: cloudURL),
               data.count <= maxMetadataBytes,
               let record = try? decoder.decode(PureLibroCloudRecord.self, from: data),
               let timestamp = record.readProgressChangeDate,
               timestamp.isFinite {
                updatedDate = Date(timeIntervalSinceReferenceDate: timestamp)
            }

            let existing = try? database.book(hash: hash)
            let existingProgress = existing.flatMap { try? database.loadProgress(bookId: $0.id)?.progression }

            let accuracy: PureLibroAccuracy
            if let p = progress?.overallProgression, p.isFinite, p > 0, p <= 1 {
                switch format {
                case .txt:
                    accuracy = (progress?.chapterIndex != nil && progress?.chapterLocation != nil)
                        ? .chapterAndOffset
                        : .overallRatioEstimate
                case .pdf:
                    accuracy = .pdfPageRatioEstimate
                case .epub:
                    accuracy = .bookOnly
                }
            } else {
                accuracy = .bookOnly
            }

            let title = fileURL.deletingPathExtension().lastPathComponent
            let isNew = existing == nil
            let usable = accuracy != .bookOnly
            candidates.append(
                PureLibroCandidate(
                    id: hash,
                    title: title.isEmpty ? fileURL.lastPathComponent : title,
                    format: format,
                    stagedFileURL: fileURL,
                    fileHash: hash,
                    fileSize: fileSize,
                    existingBookId: existing?.id,
                    existingProgression: existingProgress,
                    progress: progress,
                    readProgressDate: updatedDate,
                    customCoverURL: findCustomCover(for: fileURL),
                    accuracy: accuracy,
                    selected: isNew,
                    applyProgress: usable
                )
            )
        }
        return candidates
    }

    private static func findCustomCover(for bookURL: URL) -> URL? {
        let fm = FileManager.default
        let bookFolder = bookURL.deletingLastPathComponent()
        let bookIdName = bookFolder.lastPathComponent
        let parserBooks = bookFolder.deletingLastPathComponent()
        let candidateDirs = [
            parserBooks.deletingLastPathComponent().appendingPathComponent("customCovers", isDirectory: true),
            parserBooks.appendingPathComponent("customCovers", isDirectory: true),
        ]
        guard let customCovers = candidateDirs.first(where: { fm.fileExists(atPath: $0.path) }) else { return nil }
        let titleBase = bookURL.deletingPathExtension().lastPathComponent
        let exts = ["jpg", "jpeg", "png", "webp"]
        for stem in [bookIdName, titleBase] where !stem.isEmpty {
            for ext in exts {
                let candidate = customCovers.appendingPathComponent("\(stem).\(ext)")
                if isRegularFileNoFollow(candidate) { return candidate }
            }
        }
        return nil
    }

    static func importCandidates(
        session: PureLibroScanSession,
        selected: [PureLibroCandidate],
        importer: BookImporter,
        database: AppDatabase
    ) async -> PureLibroImportSummary {
        defer { try? FileManager.default.removeItem(at: session.workspaceURL) }

        var importedBooks = 0
        var updatedProgressOnly = 0
        var skipped = 0
        var failed = 0
        var warnings: [String] = []

        for item in selected where item.selected {
            do {
                let targetBook: Book
                let isExisting: Bool
                if let existingId = item.existingBookId,
                   let found = try database.book(id: existingId) {
                    targetBook = found
                    isExisting = true
                } else {
                    targetBook = try await importer.importFile(at: item.stagedFileURL, buildSearchIndex: BookImporter.indexNewBooks)
                    isExisting = false
                    importedBooks += 1
                    if let coverURL = item.customCoverURL {
                        await importer.applyCustomCover(from: coverURL, to: targetBook)
                    }
                }

                if item.applyProgress, let progress = item.progress, item.hasUsableProgress {
                    let applied = try applyProgress(
                        progress,
                        to: targetBook,
                        sourceFileURL: item.stagedFileURL,
                        database: database
                    )
                    if applied {
                        if let date = item.readProgressDate {
                            try? database.markOpened(bookId: targetBook.id, at: date)
                        }
                        if isExisting { updatedProgressOnly += 1 }
                    } else if isExisting {
                        skipped += 1
                    }
                } else if isExisting {
                    skipped += 1
                }
            } catch {
                failed += 1
                warnings.append("导入失败：\(item.title)")
            }
        }
        return PureLibroImportSummary(
            importedBooks: importedBooks,
            updatedProgressOnly: updatedProgressOnly,
            skipped: skipped,
            failed: failed,
            warnings: warnings
        )
    }

    private static func applyProgress(
        _ progress: PureLibroReadProgress,
        to book: Book,
        sourceFileURL: URL,
        database: AppDatabase
    ) throws -> Bool {
        switch book.format {
        case .txt:
            let normalized = try TXTParser.normalizedText(contentsOf: sourceFileURL)
            let chapters = try database.chapters(bookId: book.id)
            guard let resolved = resolveTXTLocator(
                normalizedLength: (normalized as NSString).length,
                chapters: chapters,
                progress: progress
            ) else {
                return false
            }
            try database.saveProgress(
                bookId: book.id,
                locator: .txt(resolved.locator),
                progression: resolved.locator.progression,
                markOpened: true
            )
            return true
        case .pdf:
            guard let rawP = progress.overallProgression, rawP.isFinite, rawP > 0 else {
                return false
            }
            let clampedP = min(max(rawP, 0), 1)
            guard let pdf = PDFDocument(url: sourceFileURL), pdf.pageCount > 0 else {
                return false
            }
            let pageIndex = min(max(Int((Double(pdf.pageCount - 1) * clampedP).rounded()), 0), pdf.pageCount - 1)
            try database.saveProgress(
                bookId: book.id,
                locator: .pdf(PDFLocator(pageIndex: pageIndex, progression: clampedP)),
                progression: clampedP,
                markOpened: true
            )
            return true
        case .epub:
            return false
        }
    }
}
