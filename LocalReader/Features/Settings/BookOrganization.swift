import SwiftUI
import GRDB

struct TitleSuggestion: Identifiable {
    let book: Book
    let title: String
    let suffixes: [String]
    var id: String { book.id }

    static func parse(_ book: Book) -> Self? {
        var name = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var suffixes: [String] = []
        let brackets: [Character: Character] = ["】":"【", "]":"[", "）":"（", ")":"("]
        while let end = name.last, let start = brackets[end], let cut = name.lastIndex(of: start),
              cut > name.startIndex {
            let value = name[name.index(after: cut)..<name.index(before: name.endIndex)]
            guard !value.contains(end), !value.isEmpty else { break }
            suffixes.insert(String(value), at: 0)
            name = String(name[..<cut]).trimmingCharacters(in: .whitespaces)
        }
        if name.first == "《", let cut = name.firstIndex(of: "》") {
            let tail = String(name[name.index(after: cut)...])
            if !tail.isEmpty { suffixes.insert(tail, at: 0) }
            name = String(name[name.index(after: name.startIndex)..<cut])
        } else if let range = name.range(of: #"\s+[-—|]\s+|__+|_|\s+#"#, options: .regularExpression) {
            suffixes.insert(String(name[range.upperBound...]), at: 0)
            name = String(name[..<range.lowerBound])
        }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-—_|#"))
        name = name.trimmingCharacters(in: trim)
        let tags = suffixes.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "，,、|#／/；;_")) }
            .map { $0.trimmingCharacters(in: trim) }.filter { !$0.isEmpty }
        guard !name.isEmpty, !tags.isEmpty, tags.allSatisfy({ $0.count <= 24 }) else { return nil }
        return Self(book: book, title: name, suffixes: tags)
    }
}

extension AppDatabase {
    func saveImportNotes(_ values: [String: String]) throws {
        try dbQueue.write { db in
            for (id, value) in values {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                try db.execute(sql: "UPDATE books SET import_note = ? WHERE id = ?",
                               arguments: [trimmed.isEmpty ? nil : trimmed, id])
                guard db.changesCount == 1 else { throw TXTRevisionError.expired }
            }
        }
    }

    func applyTitles(_ proposals: [TitleSuggestion], addTags: Bool) throws {
        try dbQueue.write { db in
            for item in proposals {
                try db.execute(sql: "UPDATE books SET title = ? WHERE id = ? AND title = ? AND file_hash = ?",
                               arguments: [item.title, item.id, item.book.title, item.book.fileHash])
                guard db.changesCount == 1 else { throw TXTRevisionError.expired }
                guard addTags else { continue }
                for (index, tag) in item.suffixes.enumerated() {
                    try db.execute(sql: "INSERT OR IGNORE INTO book_tags(book_id, tag, created_at) VALUES (?, ?, ?)",
                                   arguments: [item.id, tag, Date().timeIntervalSince1970 + Double(index) / 1000])
                }
                if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM book_tags WHERE book_id = ?", arguments: [item.id]) ?? 0 > 12 {
                    throw LibraryError.importFailed("《\(item.book.title)》合计超过 12 个标签。请取消勾选后重试，本次未更改。")
                }
            }
        }
    }
}

struct ImportNoteEditor: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let ids: [String]
    @State private var notes: [String: String] = [:]
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(env.books.filter { ids.contains($0.id) }) { book in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(book.title).font(.headline)
                            TextField("谁推荐的？哪句话让你想读？", text: Binding(
                                get: { notes[book.id] ?? book.importNote ?? "" },
                                set: { notes[book.id] = $0 }
                            ), axis: .vertical).lineLimit(3...10)
                            .accessibilityIdentifier("import-note-field")
                        }
                    }
                } footer: { Text("只保存在本机。以后可在书籍信息里查看和修改。") }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .navigationTitle("推荐语与感想")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("跳过") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            try env.editLibrary { try $0.saveImportNotes(notes) }
                            dismiss()
                        } catch { message = error.localizedDescription }
                    }.disabled(env.isLibraryBusy)
                }
            }
        }
    }
}

struct TitleCleanupView: View {
    @EnvironmentObject private var env: AppEnvironment
    @AppStorage("suffixAsTags") private var addTags = true
    @State private var proposals: [TitleSuggestion] = []
    @State private var selected = Set<String>()
    @State private var confirm = false
    @State private var message: String?
    @State private var scanning = false

    var body: some View {
        List {
            Section {
                Toggle("将后缀加入标签", isOn: $addTags)
                Button(scanning ? "扫描中…" : "扫描当前书架") {
                    scanning = true
                    selected.removeAll()
                    let books = env.books
                    Task {
                        proposals = await Task.detached {
                            books.compactMap(TitleSuggestion.parse)
                        }.value
                        message = proposals.isEmpty ? "未发现可提取的后缀。" : nil
                        scanning = false
                    }
                }.disabled(scanning || env.isLibraryBusy)
            } footer: {
                Text("识别书名号后的文字、末尾括号、下划线和带空格的分隔符。例如《长夜》【悬疑】【完结】。只修改勾选的书，不改原文件。")
            }
            if let message { Text(message) }
            if !proposals.isEmpty {
                Section {
                    Button(selected.count == proposals.count ? "取消全选" : "全选") {
                        selected = selected.count == proposals.count ? [] : Set(proposals.map(\.id))
                    }
                    ForEach(proposals) { item in
                        Button {
                            if !selected.insert(item.id).inserted { selected.remove(item.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.book.title).font(.caption).foregroundStyle(.secondary)
                                    Text(item.title).foregroundStyle(.primary)
                                    if addTags { Text(item.suffixes.map { "#" + $0 }.joined(separator: " ")).font(.footnote) }
                                }
                            }
                        }
                    }
                } header: { Text("修改预览 · \(proposals.count) 本") }
            }
        }
        .navigationTitle("整理书名与标签")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("应用 (\(selected.count))") { confirm = true }
                .disabled(scanning || env.isLibraryBusy || selected.isEmpty)
        }
        .confirmationDialog("确定修改选中的 \(selected.count) 本书？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认修改") {
                do {
                    let changes = proposals.filter { selected.contains($0.id) }
                    try env.editLibrary { try $0.applyTitles(changes, addTags: addTags) }
                    message = "已整理 \(changes.count) 本。"
                    proposals.removeAll { selected.contains($0.id) }
                    selected.removeAll()
                } catch { message = error.localizedDescription }
            }
        }
    }
}
