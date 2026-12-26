import SwiftUI
import UniformTypeIdentifiers

struct PureLibroSingleProgressButton: View {
    @EnvironmentObject private var env: AppEnvironment
    let book: Book
    let onStatus: (String) -> Void

    @State private var showPicker = false
    @State private var isReading = false
    @State private var pendingPreview: PureLibroSingleProgressPreview?
    @State private var showConfirm = false

    var body: some View {
        Button {
            showPicker = true
        } label: {
            if isReading {
                Label("正在解析进度…", systemImage: "hourglass")
            } else {
                Label("导入外部阅读进度…", systemImage: "arrow.down.doc")
            }
        }
        .accessibilityIdentifier("book-detail-purelibro-progress")
        .disabled(env.isLibraryBusy || isReading)
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                parseFile(url)
            }
        }
        .confirmationDialog(
            "应用外部阅读进度",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            if let preview = pendingPreview {
                Button("应用进度 \(preview.percentText)") {
                    if env.commitPureLibroProgress(preview) {
                        onStatus("已导入外部阅读进度：\(preview.percentText)（\(preview.accuracy.rawValue)）。")
                    }
                    pendingPreview = nil
                }
            }
            Button("取消", role: .cancel) {
                pendingPreview = nil
            }
        } message: {
            if let preview = pendingPreview {
                Text("识别到进度 \(preview.percentText)，定位方式：\(preview.accuracy.rawValue)。确认后将更新本书当前阅读进度。")
            }
        }
    }

    private func parseFile(_ url: URL) {
        guard !env.isLibraryBusy, !isReading else { return }
        isReading = true
        Task {
            defer { isReading = false }
            do {
                let preview = try await env.previewPureLibroProgress(from: url, for: book)
                pendingPreview = preview
                showConfirm = true
            } catch {
                onStatus(error.localizedDescription)
            }
        }
    }
}

struct PureLibroImportView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let session: PureLibroScanSession
    let onFinished: (String) -> Void

    @State private var items: [PureLibroCandidate]
    @State private var isImporting = false
    @State private var didComplete = false

    init(session: PureLibroScanSession, onFinished: @escaping (String) -> Void) {
        self.session = session
        self.onFinished = onFinished
        _items = State(initialValue: session.candidates)
    }

    private var selectedCount: Int {
        items.filter(\.selected).count
    }

    private var newCount: Int {
        items.filter { $0.existingBookId == nil }.count
    }

    private var existingCount: Int {
        items.filter { $0.existingBookId != nil }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("识别书籍", value: "\(items.count) 本")
                    LabeledContent("新书 / 已存在", value: "\(newCount) / \(existingCount)")
                    if session.skippedEntries > 0 {
                        LabeledContent("已跳过条目", value: "\(session.skippedEntries)")
                    }
                } header: {
                    Text("预览摘要")
                } footer: {
                    Text("仅导入勾选的书籍与进度。TXT 优先按章节+偏移校验匹配，不一致时自动回退到全书比例估算；EPUB 当前仅导入原书。")
                }

                if !session.warnings.isEmpty {
                    Section("提示") {
                        ForEach(session.warnings, id: \.self) { warning in
                            Text(warning)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    ForEach($items) { $item in
                        candidateRow($item)
                    }
                } header: {
                    HStack {
                        Text("书籍列表")
                        Spacer()
                        Button(selectedCount == items.count ? "全不选" : "全选") {
                            let target = selectedCount != items.count
                            for idx in items.indices {
                                items[idx].selected = target
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            .navigationTitle("导入外部书库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        cancelAndDismiss()
                    }
                    .disabled(isImporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入（\(selectedCount)）") {
                        startImport()
                    }
                    .disabled(isImporting || selectedCount == 0 || env.isLibraryBusy)
                    .accessibilityIdentifier("purelibro-confirm-import")
                }
            }
            .overlay {
                if isImporting {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在导入外部书籍…")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(22)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .onDisappear {
                if !didComplete && !isImporting {
                    env.cancelPureLibroImport(session: session)
                }
            }
        }
    }

    private func candidateRow(_ item: Binding<PureLibroCandidate>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: item.selected) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.wrappedValue.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(item.wrappedValue.format.rawValue.uppercased())
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 4))
                        if item.wrappedValue.existingBookId != nil {
                            Text("已存在")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        if let pct = item.wrappedValue.progressionPercentText {
                            Text("进度 \(pct)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(item.wrappedValue.accuracy.rawValue)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if item.wrappedValue.selected && item.wrappedValue.hasUsableProgress {
                Toggle("同时写入阅读进度", isOn: item.applyProgress)
                    .font(.caption)
                    .tint(.accentColor)
                    .padding(.leading, 4)
            }
        }
        .padding(.vertical, 2)
    }

    private func cancelAndDismiss() {
        env.cancelPureLibroImport(session: session)
        didComplete = true
        dismiss()
    }

    private func startImport() {
        guard !isImporting, selectedCount > 0 else { return }
        isImporting = true
        Task {
            let summary = await env.executePureLibroImport(session: session, candidates: items)
            didComplete = true
            isImporting = false
            var parts = ["新导入 \(summary.importedBooks) 本"]
            if summary.updatedProgressOnly > 0 {
                parts.append("更新进度 \(summary.updatedProgressOnly) 本")
            }
            if summary.skipped > 0 {
                parts.append("跳过 \(summary.skipped) 本")
            }
            if summary.failed > 0 {
                parts.append("失败 \(summary.failed) 本")
            }
            onFinished("外部阅读数据导入完成：" + parts.joined(separator: "，") + "。")
            dismiss()
        }
    }
}

/// Sheet opened when the user shares a PureLibro `readProgress` file directly into LocalReader.
struct PureLibroPickBookProgressSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let progressURL: URL

    @State private var query = ""
    @State private var isReading = false
    @State private var pendingPreview: PureLibroSingleProgressPreview?
    @State private var selectedBookTitle = ""
    @State private var showConfirm = false
    @State private var localMessage: String?

    private var eligibleBooks: [Book] {
        let base = env.books.filter { $0.format == .txt || $0.format == .pdf }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.author.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if eligibleBooks.isEmpty {
                    ContentUnavailableView(
                        "没有可匹配的书籍",
                        systemImage: "doc.text",
                        description: Text("请先导入对应的 TXT 或 PDF 原书，再选择要应用此 readProgress 进度的书籍。")
                    )
                } else {
                    List(eligibleBooks) { book in
                        Button {
                            preview(for: book)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: book.format.systemImage)
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(book.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text("\(book.format.displayName) · 当前 \(book.progression <= 0.001 ? "未读" : "\(Int((min(max(book.progression, 0), 1) * 100).rounded()))%")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .disabled(isReading || env.isLibraryBusy)
                    }
                    .listStyle(.plain)
                    .searchable(text: $query, prompt: "搜索书名或作者")
                }
            }
            .navigationTitle("导入外部阅读进度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .confirmationDialog(
                "应用进度到《\(selectedBookTitle)》",
                isPresented: $showConfirm,
                titleVisibility: .visible
            ) {
                if let preview = pendingPreview {
                    Button("应用进度 \(preview.percentText)") {
                        if env.commitPureLibroProgress(preview) {
                            dismiss()
                        } else {
                            localMessage = env.alertMessage ?? "未能写入阅读进度。"
                            env.alertMessage = nil
                        }
                        pendingPreview = nil
                    }
                }
                Button("取消", role: .cancel) {
                    pendingPreview = nil
                }
            } message: {
                if let preview = pendingPreview {
                    Text("识别到进度 \(preview.percentText)，定位方式：\(preview.accuracy.rawValue)。确认后将更新本书当前阅读进度。")
                }
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { localMessage != nil },
                    set: { if !$0 { localMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) { localMessage = nil }
            } message: {
                Text(localMessage ?? "")
            }
            .onDisappear {
                try? FileManager.default.removeItem(at: progressURL)
            }
        }
    }

    private func preview(for book: Book) {
        guard !isReading, !env.isLibraryBusy else { return }
        isReading = true
        selectedBookTitle = book.title
        Task {
            defer { isReading = false }
            do {
                let result = try await env.previewPureLibroProgress(from: progressURL, for: book)
                pendingPreview = result
                showConfirm = true
            } catch {
                localMessage = error.localizedDescription
            }
        }
    }
}
