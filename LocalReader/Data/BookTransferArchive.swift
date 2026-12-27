import Darwin
import Foundation
import ReadiumZIPFoundation

/// The caller owns both staging locations and validates the manifest. This
/// layer only handles regular files and never includes entry names in errors.
enum BookTransferArchive {
    enum Failure: LocalizedError {
        case invalid, limit, checksum, unavailable

        var errorDescription: String? {
            switch self {
            case .invalid: return "书籍存档的文件结构无效。"
            case .limit: return "书籍存档的文件数量或大小超出限制。"
            case .checksum: return "书籍存档的文件校验失败。"
            case .unavailable: return "无法读写书籍存档，请检查文件和可用空间。"
            }
        }
    }

    struct Budget {
        private var count = 0
        private var total: UInt64 = 0

        mutating func add(size: UInt64) throws {
            let (next, overflow) = total.addingReportingOverflow(size)
            guard count < BatchImportService.maxArchiveEntries,
                  size <= UInt64(BatchImportService.maxBookFileSize),
                  !overflow, next <= BatchImportService.maxArchiveUncompressedBytes
            else { throw Failure.limit }
            count += 1
            total = next
        }
    }

    private struct Inventory {
        private var budget = Budget()
        private var declared = Set<String>()
        private var nodes: [String: (spelling: String, directory: Bool)] = [:]

        mutating func add(_ path: String, directory: Bool, size: UInt64) throws {
            try budget.add(size: size)
            guard (directory ? size == 0 : size > 0), path.utf8.count < Int(PATH_MAX),
                  !path.contains("\\"), !path.contains(":"), !path.contains("\0"),
                  BatchImportService.isSafeArchivePath(path)
            else { throw Failure.invalid }
            // Reserve implicit parents as well. A later file cannot replace a
            // directory, and an alias must never overwrite a previous entry.
            let parts = path.split(separator: "/")
            var prefix = ""
            for (index, part) in parts.enumerated() {
                prefix += (prefix.isEmpty ? "" : "/") + String(part)
                let key = prefix.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                let last = index == parts.count - 1
                let folder = directory || !last
                if let prior = nodes[key] {
                    guard prior.directory == folder, prior.spelling.utf8.elementsEqual(prefix.utf8)
                    else { throw Failure.invalid }
                } else {
                    nodes[key] = (prefix, folder)
                }
                if last, !declared.insert(key).inserted { throw Failure.invalid }
            }
        }
    }

    private static let fm = FileManager.default

    private static func createRoot(_ url: URL) throws {
        // mkdir must fail even for an existing empty folder or a dangling link.
        guard url.isFileURL, url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return Darwin.mkdir(path, 0o700) == 0
        }) else { throw Failure.unavailable }
    }

    private static func sanitized(_ error: Error) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        return (error as? Failure) ?? .unavailable
    }

    private static func sourceFiles(_ directory: URL) throws -> [(String, URL)] {
        guard directory.isFileURL,
              try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw Failure.invalid }
        var inventory = Inventory()
        var folders = [("", directory)]
        var files: [(String, URL)] = []
        while let (prefix, folder) = folders.popLast() {
            for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                try Task.checkCancellation()
                let path = prefix + item.lastPathComponent
                let attributes = try fm.attributesOfItem(atPath: item.path)
                if attributes[.type] as? FileAttributeType == .typeDirectory {
                    try inventory.add(path, directory: true, size: 0)
                    folders.append((path + "/", item))
                } else {
                    guard attributes[.type] as? FileAttributeType == .typeRegular,
                          let size = attributes[.size] as? NSNumber else { throw Failure.invalid }
                    try inventory.add(path, directory: false, size: size.uint64Value)
                    files.append((path, item))
                }
            }
        }
        guard !files.isEmpty else { throw Failure.invalid }
        return files.sorted { $0.0 < $1.0 }
    }

    static func pack(directory: URL, to output: URL) async throws {
        do {
            try Task.checkCancellation()
            guard output.isFileURL, !fm.fileExists(atPath: output.path) else { throw Failure.unavailable }
            let files = try sourceFiles(directory)
            let work = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try createRoot(work)
            defer { try? fm.removeItem(at: work) }
            let temporary = work.appendingPathComponent("transfer.zip")
            let archive = try await Archive(url: temporary, accessMode: .create)
            for (path, file) in files {
                try Task.checkCancellation()
                guard try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular
                else { throw Failure.invalid }
                try await archive.addEntry(with: path, fileURL: file, compressionMethod: .deflate)
            }
            try Task.checkCancellation()
            // Publish only a complete archive, without replacing an existing file.
            try fm.linkItem(at: temporary, to: output)
        } catch {
            throw sanitized(error)
        }
    }

    actor Sink {
        private let handle: FileHandle
        private var remaining: UInt64

        init(url: URL, size: UInt64) throws {
            try Data().write(to: url, options: .withoutOverwriting)
            handle = try FileHandle(forWritingTo: url)
            remaining = size
        }

        func consume(_ bytes: Data) throws {
            try Task.checkCancellation()
            guard UInt64(bytes.count) <= remaining else { throw Failure.limit }
            try handle.write(contentsOf: bytes)
            remaining -= UInt64(bytes.count)
        }

        func finish() throws {
            try handle.close()
            guard remaining == 0 else { throw Failure.checksum }
        }

        func abort() { try? handle.close() }
    }

    // Each caller reserves the declared size against its archive budget.
    // Enforce that reservation on every output chunk before writing it.
    static func extractChecked(_ archive: Archive, _ entry: Entry, to url: URL) async throws {
        try Task.checkCancellation()
        guard entry.type == .file else { throw Failure.invalid }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sink = try Sink(url: url, size: entry.uncompressedSize)
        do {
            let checksum = try await archive.extract(entry) { bytes in
                try await sink.consume(bytes)
            }
            try Task.checkCancellation()
            try await sink.finish()
            guard checksum == entry.checksum else { throw Failure.checksum }
        } catch {
            await sink.abort()
            try? fm.removeItem(at: url)
            throw error
        }
    }

    static func extractBackupFile(_ archive: Archive, _ entry: Entry, to url: URL) async throws {
        do {
            try await extractChecked(archive, entry, to: url)
        } catch Failure.limit {
            throw LibraryError.invalidBackup("归档实际大小超出限制")
        } catch is Failure {
            throw LibraryError.invalidBackup("归档条目校验失败")
        }
    }

    static func unpack(_ archiveURL: URL, into destination: URL) async throws -> [String] {
        do {
            try Task.checkCancellation()
            guard archiveURL.isFileURL, destination.isFileURL,
                  try fm.attributesOfItem(atPath: archiveURL.path)[.type] as? FileAttributeType == .typeRegular
            else { throw Failure.invalid }
            let archive = try await Archive(url: archiveURL, accessMode: .read)
            let entries = try await archive.entries()
            guard entries.count <= BatchImportService.maxArchiveEntries else { throw Failure.limit }
            var inventory = Inventory()
            var files: [Entry] = []
            for entry in entries {
                try Task.checkCancellation()
                let folder = entry.type == .directory
                guard folder || entry.type == .file else { throw Failure.invalid }
                let path = folder && entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
                try inventory.add(path, directory: folder, size: entry.uncompressedSize)
                if !folder { files.append(entry) }
            }
            guard !files.isEmpty else { throw Failure.invalid }
            let root = destination.standardizedFileURL
            try createRoot(root)
            var complete = false
            defer { if !complete { try? fm.removeItem(at: root) } }
            for entry in files {
                try Task.checkCancellation()
                let url = root.appendingPathComponent(entry.path).standardizedFileURL
                guard url.path.hasPrefix(root.path + "/") else { throw Failure.invalid }
                try await extractChecked(archive, entry, to: url)
            }
            try Task.checkCancellation()
            complete = true
            return files.map(\.path).sorted()
        } catch {
            throw sanitized(error)
        }
    }
}
