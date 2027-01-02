import SwiftUI

struct MergeLibraryView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var result: MergeScan?
    @State private var scan: Task<Void, Never>?
    @State private var choice: MergePair?
    @State private var feedback: String?
    @State private var working = false

    var body: some View {
        List {
            Section {
                Button {
                    if let scan { scan.cancel(); return }
                    result = nil
                    feedback = nil
                    scan = Task {
                        defer { self.scan = nil }
                        do { result = try await env.scanForMerges() }
                        catch is CancellationError { feedback = "已取消扫描。" }
                        catch { feedback = error.localizedDescription }
                    }
                } label: {
                    HStack {
                        if scan != nil { ProgressView() }
                        Text(scan == nil ? "扫描当前书架（\(env.books.count) 本）" : "取消扫描")
                    }
                }
                .accessibilityIdentifier("merge-scan")
                .disabled(scan == nil && env.isLibraryBusy)
                NavigationLink {
                    JoinVolumesView()
                } label: {
                    Label("拼接分卷或章节", systemImage: "text.append")
                }.disabled(env.isLibraryBusy)
                if !env.mergedOriginals.isEmpty {
                    NavigationLink {
                        List(env.mergedOriginals) { book in
                            VStack(alignment: .leading, spacing: 6) {
                                MergeBookLine(book: book)
                                Button("重新放回书架") {
                                    do { try env.editLibrary { try $0.unarchive(book.id) } }
                                    catch { env.alertMessage = error.localizedDescription }
                                }
                            }
                        }.navigationTitle("已合并原件")
                    } label: { LabeledContent("已合并原件", value: "\(env.mergedOriginals.count) 本") }
                }
            } footer: {
                Text("仅比较当前书架内的版本。TXT 会核对正文，也会按书名和章节片段提示疑似版本。其他格式按书名或大小提示。原件仍占用空间，可随时放回书架。移动书籍到其他书库时，原件留在当前库。")
            }
            if working { ProgressView("正在核对并合并…") }
            if let feedback { Text(feedback) }
            if let result {
                if result.skipped > 0 { Text("有 \(result.skipped) 本 TXT 无法核对正文。") }
                if result.pairs.isEmpty { Text("未发现待合并的书。") }
                ForEach([MergePair.Kind.update, .duplicate, .possible], id: \.self) { kind in
                    let pairs = result.pairs.filter { $0.kind == kind }
                    if !pairs.isEmpty {
                        Section(kind.rawValue) {
                            ForEach(pairs) { pair in
                                Button { choice = pair } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        MergeBookLine(book: pair.source)
                                        Image(systemName: "arrow.down").font(.caption)
                                        MergeBookLine(book: pair.target)
                                        if let addition = pair.addition {
                                            Text("新版较旧版新增 \(addition.addedUTF16Count) 个 UTF-16 码元，点击查看内容")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }.disabled(env.isLibraryBusy)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("扫描与合并")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { scan?.cancel() }
        .sheet(item: $choice) { initial in
            MergeConfirmation(pair: initial) { pair in
                choice = nil
                working = true
                Task {
                    defer { working = false }
                    do {
                        try await env.performMerge(.pair(pair))
                        feedback = "已合并到《\(pair.target.title)》。原件可在上方找回。"
                        let changed = Set([pair.source.id, pair.target.id])
                        result?.pairs.removeAll { changed.contains($0.source.id) || changed.contains($0.target.id) }
                        if result?.pairs.isEmpty == true { result = nil }
                    } catch { feedback = error.localizedDescription }
                }
            }
        }
    }
}

private struct MergeBookLine: View {
    let book: Book
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(book.title).foregroundStyle(.primary)
            Text("\(book.format.displayName) · \(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file)) · \(Int(book.progression * 100))% · \(book.addedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MergeConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    let pair: MergePair
    let confirm: (MergePair) -> Void
    @State private var reverse = false
    @State private var useOlder = true
    var body: some View {
        let current = reverse ? pair.reversed : pair
        NavigationStack {
            Form {
                Section("保留在书架") { MergeBookLine(book: current.target) }
                Section("收入已合并原件") { MergeBookLine(book: current.source) }
                if pair.kind == .update, let addition = pair.addition {
                    Section {
                        LabeledContent("新增长度", value: "\(addition.addedUTF16Count) 个 UTF-16 码元")
                        if !addition.affectedChapterTitles.isEmpty {
                            LabeledContent("涉及章节", value: "\(addition.affectedChapterCount) 章")
                            ForEach(Array(addition.affectedChapterTitles.enumerated()), id: \.offset) { _, title in
                                Text(verbatim: title)
                            }
                            if addition.affectedChapterCount > addition.affectedChapterTitles.count {
                                Text("其余章节将在合并后显示在目标书目录中。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(verbatim: addition.excerpt)
                            .font(.callout)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("merge-addition-preview")
                        if addition.isExcerptTruncated {
                            Text("预览仅显示新增正文开头，实际合并包含全部新增内容。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("新版新增内容")
                    } footer: {
                        Text("预览来自刚刚通过哈希与前缀校验的正文；确认合并时还会再次校验文件。")
                    }
                }
                if pair.kind != .update { Button("交换保留版本") { reverse.toggle() } }
                Section {
                    switch pair.kind {
                    case .update:
                        Text(pair.headerChanged ? "书头章节数字有变化，其后旧正文逐字一致。将按新版位置复制书签、划线和笔记。" : "新版完整包含旧正文。将复制旧书的书签、划线和笔记。")
                        if current.target.progression > 0 && current.source.progression > 0 {
                            Toggle("用旧书进度替换新版进度", isOn: $useOlder)
                        } else if current.target.progression == 0 {
                            Text("沿用旧书的阅读位置。")
                        }
                    case .duplicate:
                        Text("TXT 正文一致。合并书签、划线与笔记。优先使用保留版本的进度。")
                    case .possible:
                        Text("正文未经证实相同。仅归并标签、合集和推荐语，各自的进度和批注仍随原件保存。请先核对版本。")
                    }
                    Text("不删除文件。放回原件不会撤销已复制的记录。").foregroundStyle(.secondary)
                }
            }
            .navigationTitle(pair.kind.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("确认合并") {
                    var action = current
                    action.takeOriginalProgress = current.kind == .update && useOlder
                    confirm(action)
                } }
            }
        }
    }
}

private struct JoinVolumesView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var parts: [Book] = []
    @State private var name = ""
    @State private var query = ""
    @State private var confirm = false
    @State private var message: String?
    @State private var working = false

    var body: some View {
        List {
            Section {
                TextField("合订本书名", text: $name)
                ForEach(parts) { book in
                    HStack {
                        Text(book.title)
                        Spacer()
                        Button { parts.removeAll { $0.id == book.id } } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.red)
                        }.buttonStyle(.borderless)
                    }
                }.onMove { parts.move(fromOffsets: $0, toOffset: $1) }
                if working { ProgressView("拼接中…") }
                if let message { Text(message) }
            } header: { Text("拼接顺序 · \(parts.count) 卷") }
              footer: { Text("长按拖动调整顺序。卷间空一行，生成新的 UTF-8 TXT。原书与阅读记录保留在原处。") }
            Section("选择 TXT") {
                TextField("按书名筛选", text: $query)
                ForEach(env.books.filter { book in
                    book.format == .txt && (query.isEmpty || book.title.localizedCaseInsensitiveContains(query))
                }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { book in
                    Button {
                        if let index = parts.firstIndex(of: book) { parts.remove(at: index) }
                        else { parts.append(book) }
                    } label: {
                        HStack {
                            if let i = parts.firstIndex(of: book) { Text("\(i + 1)").bold() }
                            else { Image(systemName: "plus.circle") }
                            MergeBookLine(book: book)
                        }
                    }
                }
            }
        }
        .disabled(working)
        .environment(\.editMode, .constant(.active))
        .navigationTitle("拼接分卷或章节")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("拼接") { confirm = true }
                .disabled(parts.count < 2 || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || env.isLibraryBusy)
        }
        .confirmationDialog("按当前顺序拼接 \(parts.count) 卷？", isPresented: $confirm, titleVisibility: .visible) {
            Button("生成《\(name)》") {
                working = true
                Task {
                    defer { working = false }
                    do {
                        try await env.performMerge(.join(parts, name.trimmingCharacters(in: .whitespacesAndNewlines)))
                        message = "已加入书架。"
                        parts = []
                        name = ""
                    } catch { message = error.localizedDescription }
                }
            }
        }
    }
}
