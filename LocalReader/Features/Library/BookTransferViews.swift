import SwiftUI

struct BookTransferExportView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [BookTransferSelection]
    @State private var output: BookTransferOutput?
    @State private var pending: BookTransferOutput?
    @State private var confirm = false
    @State private var busy = false
    @State private var issue: String?

    init(books: [Book]) {
        _choices = State(initialValue: books.map { BookTransferSelection(book: $0) })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("仅原书会分享原始文件，多本打包为 ZIP。包含阅读数据时生成 .lrbook 存档。")
                    Text("分享的内容未加密。书签、划线和笔记可能包含原文摘录。")
                        .foregroundStyle(.secondary)
                }.font(.footnote)
                ForEach($choices) { $item in
                    Section(item.book.title) {
                        Picker("导出范围", selection: $item.mode) {
                            Text("仅原书").tag(BookTransferMode.bookOnly)
                            Text("原书与数据").tag(BookTransferMode.withData)
                            Text("仅数据").tag(BookTransferMode.dataOnly)
                        }.accessibilityIdentifier("transfer-export-mode")
                        if item.mode != .bookOnly {
                            Toggle("阅读进度", isOn: $item.progress).accessibilityIdentifier("transfer-export-progress")
                            Toggle("书签", isOn: $item.bookmarks)
                            Toggle("划线和笔记", isOn: $item.highlights)
                            if item.mode == .withData {
                                Toggle("书架封面", isOn: $item.cover)
                            }
                        }
                        if choices.count > 1 && item.id == choices.first?.id {
                            Button("将以上选择应用到全部") { applyToAll(item) }
                        }
                    }
                }
                if let pending {
                    Text("加密 PDF 无法核对阅读记录，已跳过以下书籍的记录。选择仅数据的书籍不会包含在存档中。")
                    Text(pending.skippedPDFs.joined(separator: "、"))
                    Button("继续分享已准备的内容") { output = pending; self.pending = nil }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle("导出 \(choices.count) 本书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else {
                        Button("分享") { confirm = true }
                            .disabled(choices.isEmpty || env.isLibraryBusy || env.isPrivateMode)
                            .accessibilityIdentifier("transfer-export-prepare")
                    }
                }
            }
            .confirmationDialog("请确认接收方可以查看所选内容", isPresented: $confirm, titleVisibility: .visible) {
                Button("准备分享") { prepare() }
                Button("暂不分享", role: .cancel) {}
            }
            .sheet(item: $output) { file in
                ShareSheet(activityItems: [file.url], onComplete: { file.cleanup() })
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: ObjectIdentifier(env.database)) { _, _ in dismiss() }
        .onChange(of: choices.map { "\($0.id)-\($0.mode)-\($0.progress)-\($0.bookmarks)-\($0.highlights)-\($0.cover)" }) { _, _ in
            pending = nil
        }
    }

    private func applyToAll(_ first: BookTransferSelection) {
        choices = choices.map { old in
            var copy = old
            copy.mode = first.mode
            copy.progress = first.progress
            copy.bookmarks = first.bookmarks
            copy.highlights = first.highlights
            copy.cover = first.cover
            return copy
        }
    }

    private func prepare() {
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                pending = nil
                let file = try await env.exportSelection(choices)
                if file.skippedPDFs.isEmpty { output = file } else { pending = file }
            } catch {
                issue = (error as? BookTransferError)?.localizedDescription ?? "生成文件失败，请检查可用空间。"
            }
        }
    }
}

struct BookTransferImportView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var preview: BookTransferPreview?
    @State private var selected = Set<String>()
    @State private var replace = Set<String>()
    @State private var busy = false
    @State private var confirm = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    Section("处理结果") { Text(result) }
                } else if let preview {
                    Section {
                        Text("只处理相同文件版本。已有书籍保留本机封面，书签和笔记合并去重。默认保留本机进度。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(preview.items) { entry in
                        Section(entry.format.displayName) {
                            Toggle(entry.title, isOn: membership($selected, entry.id))
                                .disabled(entry.unavailableReason != nil)
                            if let reason = entry.unavailableReason {
                                Text(reason).foregroundStyle(.secondary)
                            } else {
                                Text("\(entry.isExisting ? "合并" : "新增") · \(entry.bookmarkCount) 个书签 · \(entry.highlightCount) 条划线")
                                    .font(.footnote)
                                if let incoming = entry.incomingProgress {
                                    progressRow("存档进度", value: incoming, date: entry.incomingUpdated)
                                    if let local = entry.localProgress {
                                        progressRow("本机进度", value: local, date: entry.localUpdated)
                                        Toggle("使用存档进度", isOn: membership($replace, entry.id))
                                            .disabled(!selected.contains(entry.id))
                                    }
                                }
                                if entry.hasCover && !entry.isExisting { Text("含书架封面").font(.footnote) }
                            }
                        }
                    }
                } else { ProgressView("正在核对存档…") }
            }
            .disabled(busy)
            .navigationTitle("导入阅读存档")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "取消" : "完成") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else if result == nil {
                        Button("导入 \(selected.count) 本") { confirm = true }
                            .disabled(selected.isEmpty || env.isPrivateMode)
                            .accessibilityIdentifier("transfer-import-apply")
                    }
                }
            }
            .confirmationDialog("确认导入所选书籍与数据？", isPresented: $confirm, titleVisibility: .visible) {
                Button("确认导入") {
                    guard let preview else { return }
                    busy = true
                    Task {
                        defer { busy = false; self.preview = nil }
                        do { result = try await env.applyTransfer(preview, selected: selected, replaceProgress: replace) }
                        catch let error as BookTransferError { result = error.localizedDescription }
                        catch let error as TransferRecordError { result = error.localizedDescription }
                        catch { result = "导入失败，请检查存档完整性和可用空间。" }
                    }
                }
            }
        }
        .task {
            guard preview == nil && result == nil else { return }
            do {
                let loaded = try await env.previewTransfer(url)
                selected = Set(loaded.items.filter { $0.unavailableReason == nil }.map(\.id))
                preview = loaded
            } catch {
                result = (error as? BookTransferError)?.localizedDescription ?? "无法读取或校验存档。"
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: ObjectIdentifier(env.database)) { _, _ in dismiss() }
    }

    private func progressRow(_ title: String, value: Double, date: Date?) -> some View {
        LabeledContent {
            Text(value.formatted(.percent.precision(.fractionLength(0...2))))
        } label: {
            Text(title)
            if let date { Text(date.formatted(date: .abbreviated, time: .shortened)) }
        }
    }

    private func membership(_ items: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
        Binding(get: { items.wrappedValue.contains(id) }, set: {
            if $0 { items.wrappedValue.insert(id) } else { items.wrappedValue.remove(id) }
        })
    }
}
