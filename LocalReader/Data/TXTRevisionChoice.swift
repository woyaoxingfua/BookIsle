import Foundation

enum TXTRevisionError: LocalizedError {
    case expired, busy, invalidFile, originalMissing

    var errorDescription: String? {
        switch self {
        case .expired: return "书库或预览已变化，请重新选择。"
        case .busy: return "正在处理书库，请稍候。"
        case .invalidFile: return "请从文件中选择可读取的 TXT。"
        case .originalMissing: return "无法核对原书文件，已停止更新。"
        }
    }
}

struct TXTRevisionChoice: Identifiable {
    let id = UUID()
    let book: Book
    let owner: AppDatabase
    let sessionID: UUID?
    let comparison: TXTAppendReview.Comparison
    let preview: TXTAppendPreview?
    let incoming: Data?
    let explanation: String
    let allowCopy: Bool
    let sourceURL: URL
    private let created = ContinuousClock.now

    var expired: Bool { created.duration(to: .now) >= .seconds(600) }

    static func original(_ book: Book, paths: LibraryPaths, session: PrivateVaultSession?) throws -> Data {
        if let session { return try session.store.decryptFile(named: book.fileName, in: session.store.filesDir) }
        guard let url = paths.safeFileURL(named: book.fileName) else { throw TXTRevisionError.originalMissing }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    static func read(book: Book, url: URL, owner: AppDatabase, paths: LibraryPaths,
                     session: PrivateVaultSession?) throws -> Self {
        guard book.format == .txt, url.isFileURL, url.pathExtension.lowercased() == "txt",
              let current = try owner.book(id: book.id), current.fileHash == book.fileHash,
              current.fileName == book.fileName, current.coverPath == book.coverPath else {
            throw TXTRevisionError.expired
        }
        let original = try original(book, paths: paths, session: session)
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw TXTRevisionError.invalidFile
        }
        // Keep an immutable copy of what was previewed. The external provider
        // can revoke access or replace its file while the user is deciding.
        let incoming = try Data(contentsOf: url)
        let comparison = try TXTAppendReview(original: original, expectedOriginalHash: book.fileHash,
                                              chapters: []).compare(incoming: incoming)
        func choice(_ message: String, allowCopy: Bool = false, preview: TXTAppendPreview? = nil) -> Self {
            Self(book: book, owner: owner, sessionID: session?.id, comparison: comparison, preview: preview,
                 incoming: preview == nil ? nil : incoming, explanation: message, allowCopy: allowCopy, sourceURL: url)
        }
        if let match = try owner.book(hash: comparison.incomingHash), match.id != book.id {
            return choice("书库中已有这份文件《\(match.title)》，请在“扫描与合并”中核对这两个版本。")
        }
        switch comparison.outcome {
        case .identicalFile: return choice("文件与原书相同，无需更新。")
        case .identicalText: return choice("正文相同，没有新增内容。")
        case .whitespaceOnly: return choice("只增加了空白，没有新正文。")
        case .shorter: return choice("所选正文比原书短，不能更新。", allowCopy: true)
        case .changedPrefix:
            return choice("旧正文未能完整匹配。可先另存新书，再扫描两个版本。", allowCopy: true)
        case .appendCandidate:
            do {
                let preview = try owner.validateTXTAppend(book: book, original: original, incoming: incoming)
                let warning = comparison.originalUTF16 < 200 ? "原文较短，请再次核对书名和所选文件。" : ""
                let summary = comparison.header == nil ? "旧正文全部一致。" : "书头的章节数字有变化，其后旧正文逐字一致。"
                return choice(summary + warning + "更新会保留封面、合集和已核对的阅读记录。",
                              allowCopy: true, preview: preview)
            } catch let error as TXTAppendDatabaseError {
                return choice(error.localizedDescription, allowCopy: error != .duplicate)
            }
        }
    }
}
