import Foundation
import ReadiumZIPFoundation

enum BatchImportError: LocalizedError {
    case invalidArchive
    case unsafeArchivePath(String)
    case tooManyEntries
    case archiveTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "ZIP 压缩包损坏或无法读取。"
        case let .unsafeArchivePath(path):
            return "压缩包包含不安全的路径：\(path)"
        case .tooManyEntries:
            return "压缩包内文件数量过多。"
        case .archiveTooLarge:
            return "压缩包解压后体积超过限制。"
        }
    }
}

enum BatchImportService {
    static let supportedExtensions: Set<String> = ["txt", "epub", "pdf"]
    static let maxBookFileSize: Int64 = 512 * 1024 * 1024
    static let maxArchiveUncompressedBytes: UInt64 = 2 * 1024 * 1024 * 1024
    static let maxArchiveEntries = 5_000

    static func isMacOSMetadataPath(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        let trimmed = normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
        let parts = trimmed.split(separator: "/")
        guard let first = parts.first else { return false }
        if first == "__MACOSX" { return true }
        if let last = parts.last, last.hasPrefix("._") || last == ".DS_Store" { return true }
        return false
    }

    static func isSafeArchivePath(_ rawPath: String) -> Bool {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.isEmpty, !normalized.hasPrefix("/") else { return false }
        guard normalized.range(of: "^[A-Za-z]:", options: .regularExpression) == nil else {
            return false
        }
        let components = Array(normalized.split(separator: "/", omittingEmptySubsequences: false))
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        guard components.first != "__MACOSX" else { return false }
        return true
    }

    @discardableResult
    static func validateBookFileSize(
        at url: URL,
        maxFileSize: Int64 = maxBookFileSize
    ) -> String? {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            return "不支持的文件类型 .\(ext)"
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { return "文件为空" }
        guard size <= maxFileSize else {
            return "文件超过大小限制（\(ByteCountFormatter.string(fromByteCount: maxFileSize, countStyle: .file))）"
        }
        return nil
    }

    static func collectBookFiles(inFolder folderURL: URL) -> (urls: [URL], failures: [String]) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        ) else {
            return ([], ["无法读取所选文件夹"])
        }
        var urls: [URL] = []
        var failures: [String] = []
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true { continue }
            let ext = item.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { continue }
            if let error = validateBookFileSize(at: item) {
                failures.append("\(item.lastPathComponent)：\(error)")
                continue
            }
            urls.append(item)
        }
        urls.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return (urls, failures)
    }

    static func extractArchive(
        at archiveURL: URL,
        stagingDirectory: URL
    ) async throws -> (urls: [URL], failures: [String]) {
        let fm = FileManager.default
        let archive: Archive
        do {
            archive = try await Archive(url: archiveURL, accessMode: .read)
        } catch {
            throw BatchImportError.invalidArchive
        }
        let entries: [Entry]
        do {
            entries = try await archive.entries()
        } catch {
            throw BatchImportError.invalidArchive
        }
        guard entries.count <= maxArchiveEntries else {
            throw BatchImportError.tooManyEntries
        }
        let root = stagingDirectory.standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var urls: [URL] = []
        var failures: [String] = []
        var totalUncompressed: UInt64 = 0

        for entry in entries {
            let path = entry.path.replacingOccurrences(of: "\\", with: "/")
            guard !path.isEmpty else { continue }
            if isMacOSMetadataPath(path) {
                continue
            }
            if entry.type == .directory {
                let trimmedDir = path.hasSuffix("/") ? String(path.dropLast()) : path
                guard !trimmedDir.isEmpty else { continue }
                guard isSafeArchivePath(trimmedDir) else {
                    throw BatchImportError.unsafeArchivePath(entry.path)
                }
                continue
            }
            guard entry.type == .file else {
                throw BatchImportError.unsafeArchivePath(entry.path)
            }
            guard isSafeArchivePath(path) else {
                throw BatchImportError.unsafeArchivePath(entry.path)
            }
            let ext = (path as NSString).pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else {
                // Ignore unrelated archive payloads (macOS metadata, images, etc.)
                continue
            }
            guard entry.uncompressedSize > 0 else {
                failures.append("\(path)：文件为空")
                continue
            }
            guard entry.uncompressedSize <= UInt64(maxBookFileSize) else {
                failures.append("\(path)：文件超过大小限制")
                continue
            }
            let (nextTotal, overflow) = totalUncompressed.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, nextTotal <= maxArchiveUncompressedBytes else {
                throw BatchImportError.archiveTooLarge
            }
            totalUncompressed = nextTotal
            let destination = root.appendingPathComponent(path).standardizedFileURL
            guard destination.path.hasPrefix(rootPrefix) else {
                throw BatchImportError.unsafeArchivePath(entry.path)
            }
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                let checksum = try await archive.extract(entry, to: destination)
                guard checksum == entry.checksum else {
                    failures.append("\(path)：归档条目校验失败")
                    try? fm.removeItem(at: destination)
                    continue
                }
                urls.append(destination)
            } catch {
                failures.append("\(path)：解压失败")
            }
        }
        urls.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return (urls, failures)
    }
}
