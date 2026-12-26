import Foundation

struct BookNotes {
    let book: Book
    let bookmarks: [Bookmark]
    let highlights: [Highlight]
}

enum NotesExportService {
    static func markdown(books: [BookNotes], exportedAt: Date = Date()) -> String {
        let dateFormatter = makeDateFormatter("yyyy-MM-dd HH:mm")
        var lines: [String] = [
            "# 阅读笔记",
            "",
            "- 导出时间：\(dateFormatter.string(from: exportedAt))",
            "- 书籍数量：\(books.count)",
        ]

        for entry in books {
            lines.append("")
            lines.append("## 《\(singleLine(entry.book.title, fallback: "未命名书籍"))》")
            lines.append("")
            lines.append("- 作者：\(singleLine(entry.book.author, fallback: "未知作者"))")
            lines.append("- 格式：\(entry.book.format.displayName)")
            lines.append("- 进度：\(progressText(entry.book.progression))")

            if !entry.bookmarks.isEmpty {
                lines.append("")
                lines.append("### 书签")
                for bookmark in entry.bookmarks {
                    lines.append("")
                    lines.append("#### \(singleLine(bookmark.title, fallback: "未命名书签"))")
                    lines.append("")
                    lines.append("- 时间：\(dateFormatter.string(from: bookmark.createdAt))")
                    let excerpt = bookmark.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !excerpt.isEmpty {
                        lines.append("")
                        lines.append("**摘录：**")
                        lines.append("")
                        appendBlockquote(excerpt, to: &lines)
                    }
                }
            }

            if !entry.highlights.isEmpty {
                lines.append("")
                lines.append("### 划线")
                for (index, highlight) in entry.highlights.enumerated() {
                    lines.append("")
                    lines.append("#### 划线 \(index + 1)")
                    lines.append("")
                    lines.append("- 颜色：\(highlight.color.displayName)色")
                    lines.append("- 样式：\(highlight.style.displayName)")
                    lines.append("")
                    lines.append("**引用：**")
                    lines.append("")
                    appendBlockquote(highlight.quote, to: &lines)
                    let note = highlight.note.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !note.isEmpty {
                        lines.append("")
                        lines.append("**笔记：**")
                        lines.append("")
                        appendPlainText(note, to: &lines)
                    }
                }
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    static func export(
        book: Book,
        bookmarks: [Bookmark],
        highlights: [Highlight],
        exportedAt: Date = Date()
    ) throws -> URL {
        let notes = BookNotes(book: book, bookmarks: bookmarks, highlights: highlights)
        let content = markdown(books: [notes], exportedAt: exportedAt)
        let baseName = safeBaseName(book.title, fallback: "阅读笔记")
        return try writeExport(
            content: content,
            fileName: "\(baseName)-阅读笔记.md"
        )
    }

    static func exportLibrary(database: AppDatabase, exportedAt: Date = Date()) throws -> URL? {
        let archived = (try? database.archivedIDs()) ?? []
        let books = try database.fetchBooks().filter { !archived.contains($0.id) }
        var notes: [BookNotes] = []
        for book in books {
            let bookmarks = try database.bookmarks(bookId: book.id)
            let highlights = try database.highlights(bookId: book.id)
            guard !bookmarks.isEmpty || !highlights.isEmpty else { continue }
            notes.append(BookNotes(book: book, bookmarks: bookmarks, highlights: highlights))
        }
        guard !notes.isEmpty else { return nil }

        let dateFormatter = makeDateFormatter("yyyyMMdd-HHmmss")
        let content = markdown(books: notes, exportedAt: exportedAt)
        return try writeExport(
            content: content,
            fileName: "读书笔记-\(dateFormatter.string(from: exportedAt)).md"
        )
    }

    // MARK: - Helpers

    private static func writeExport(content: String, fileName: String) throws -> URL {
        let fm = FileManager.default
        let exportDirectory = fm.temporaryDirectory
            .appendingPathComponent("LocalReaderExports", isDirectory: true)
        try fm.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let fileURL = exportDirectory.appendingPathComponent(fileName, isDirectory: false)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    private static func makeDateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    private static func progressText(_ progression: Double) -> String {
        let clamped = min(max(progression.isFinite ? progression : 0, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    private static func singleLine(_ text: String, fallback: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? fallback : normalized
    }

    private static func appendBlockquote(_ text: String, to lines: inout [String]) {
        let normalized = normalizeNewlines(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let source = normalized.isEmpty ? "（无内容）" : normalized
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let stringLine = String(line)
            lines.append(stringLine.isEmpty ? ">" : "> \(stringLine)")
        }
    }

    private static func appendPlainText(_ text: String, to lines: inout [String]) {
        let normalized = normalizeNewlines(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            lines.append(String(line))
        }
    }

    private static func normalizeNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func safeBaseName(_ raw: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.unicodeScalars.map { scalar -> String in
            if forbidden.contains(scalar) || scalar == "." {
                return "_"
            }
            return String(scalar)
        }.joined()
        var sanitized = filtered.trimmingCharacters(in: CharacterSet(charactersIn: "_ "))
        if sanitized.count > 60 {
            sanitized = String(sanitized.prefix(60))
                .trimmingCharacters(in: CharacterSet(charactersIn: "_ "))
        }
        return sanitized.isEmpty ? fallback : sanitized
    }
}
