import SwiftUI

struct TXTRulesPanel: View {
    @EnvironmentObject private var env: AppEnvironment
    let book: Book

    @State private var chapterConfig = TXTChapterRuleConfig()
    @State private var didLoadChapterConfig = false
    @State private var sourceText: String?
    @State private var loadError: String?
    @State private var previewResult: TXTChapterDetectionResult?
    @State private var previewTask: Task<Void, Never>?
    @State private var ruleScope: RuleScopeSelection = .global
    @State private var editingRule: TXTRenderRule?
    @State private var isNewRule = false
    @State private var appliedNotice = false
    @State private var quickFind = ""
    @State private var quickReplace = ""
    @State private var quickRegex = false
    @State private var quickDialect: TXTRegexDialect = .icu
    @State private var quickNotice: String?
    @State private var permanentPreview: AppEnvironment.PermanentTXTReplacePreview?
    @State private var showPermanentConfirm = false
    @State private var isRewriting = false

    private enum RuleScopeSelection: Hashable {
        case global
        case book

        var scope: TXTRuleScope {
            switch self {
            case .global: return .global
            case .book: return .book("")
            }
        }
    }

    private var currentScope: TXTRuleScope {
        switch ruleScope {
        case .global: return .global
        case .book: return .book(book.id)
        }
    }

    private var currentRules: [TXTRenderRule] {
        env.renderRules(for: currentScope)
    }

    var body: some View {
        Form {
            Section {
                TextField("查找文字（或正则表达式）", text: $quickFind)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("txt-quick-find")
                TextField("替换为（留空即删除）", text: $quickReplace)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("txt-quick-replace")
                Toggle("使用正则表达式", isOn: $quickRegex)
                if quickRegex {
                    Picker("正则语法", selection: $quickDialect) {
                        ForEach(TXTRegexDialect.allCases, id: \.self) { dialect in
                            Text(dialect.displayName).tag(dialect)
                        }
                    }
                    .accessibilityIdentifier("txt-quick-regex-dialect")
                }
                Picker("生效范围", selection: $ruleScope) {
                    Text("全部 TXT").tag(RuleScopeSelection.global)
                    Text("仅当前书").tag(RuleScopeSelection.book)
                }
                .pickerStyle(.segmented)
                Button {
                    applyQuickReplace()
                } label: {
                    Label("添加渲染层替换规则（无损）", systemImage: "wand.and.stars")
                }
                .disabled(quickFind.isEmpty || isRewriting)
                .accessibilityIdentifier("txt-quick-apply")

                Button(role: .destructive) {
                    runPermanentPreview()
                } label: {
                    if isRewriting {
                        ProgressView("正在更新原书文件…")
                    } else {
                        Label("预览并永久写入原文件", systemImage: "square.and.pencil")
                    }
                }
                .disabled(quickFind.isEmpty || isRewriting || env.isLibraryBusy)
                .accessibilityIdentifier("txt-permanent-replace-preview")
                if let quickNotice {
                    Text(quickNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("快捷批量替换")
            } footer: {
                Text("适合快速清除水印、错别字或重复广告。仅在阅读渲染时无损生效，不破坏书签、划线与原始文件。")
            }

            Section {
                Picker("分章方式", selection: $chapterConfig.mode) {
                    ForEach(TXTChapterMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("txt-chapter-mode")

                switch chapterConfig.mode {
                case .builtIn:
                    Picker("内置分章正则", selection: $chapterConfig.presetID) {
                        ForEach(TXTChapterPreset.all) { preset in
                            Text(preset.title).tag(preset.id)
                        }
                    }
                    .accessibilityIdentifier("txt-chapter-preset")
                    Text(TXTChapterPreset.preset(id: chapterConfig.presetID).detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .custom:
                    Picker("正则语法", selection: $chapterConfig.customDialect) {
                        ForEach(TXTRegexDialect.allCases, id: \.self) { dialect in
                            Text(dialect.displayName).tag(dialect)
                        }
                    }
                    .accessibilityIdentifier("txt-chapter-regex-dialect")
                    TextField("自定义正则表达式", text: $chapterConfig.customPattern)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("txt-chapter-custom-pattern")
                    Text("按行匹配（^ 与 $ 分别匹配行首、行尾），例如：^第[0-9一二三四五六七八九十]+章.*$")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .fixedLength:
                    EmptyView()
                }

                if chapterConfig.mode == .fixedLength {
                    Stepper(
                        "每片字数：\(chapterConfig.fixedLength)",
                        value: $chapterConfig.fixedLength,
                        in: 500...20_000,
                        step: 500
                    )
                    .accessibilityIdentifier("txt-chapter-fixed-length")
                } else {
                    Toggle("无匹配时按固定字数切片兜底", isOn: $chapterConfig.fixedLengthFallbackEnabled)
                        .accessibilityIdentifier("txt-chapter-fallback")
                    if chapterConfig.fixedLengthFallbackEnabled {
                        Stepper(
                            "每片字数：\(chapterConfig.fixedLength)",
                            value: $chapterConfig.fixedLength,
                            in: 500...20_000,
                            step: 500
                        )
                        .accessibilityIdentifier("txt-chapter-fixed-length")
                    }
                }

                if let previewResult {
                    chapterPreview(previewResult)
                } else if let loadError {
                    Text(loadError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在预览分章结果…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    let requested = chapterConfig
                    Task {
                        let success = await env.applyChapterRule(requested, to: book)
                        appliedNotice = success && requested == chapterConfig
                    }
                } label: {
                    Label("应用分章设置", systemImage: "checkmark.circle")
                }
                .disabled(env.isLibraryBusy || sourceText == nil || (chapterConfig.mode == .custom && TXTChapterDetector.validatePattern(chapterConfig.customPattern, dialect: chapterConfig.customDialect) != nil))
                .accessibilityIdentifier("txt-chapter-apply")

                if appliedNotice {
                    Text("已应用到当前书籍。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("TXT 分章")
            } footer: {
                Text("分章只影响目录与章节定位，不会修改原始 TXT 文件。修改规则后当前页面仍按原文偏移保持阅读位置。")
            }

            Section {
                Picker("规则范围", selection: $ruleScope) {
                    Text("全局规则").tag(RuleScopeSelection.global)
                    Text("本书规则").tag(RuleScopeSelection.book)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("txt-rule-scope")

                if currentRules.isEmpty {
                    Text(ruleScope == .global ? "还没有全局净化规则。" : "这本书还没有专属净化规则。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(currentRules) { rule in
                        ruleRow(rule)
                    }
                }

                Button {
                    isNewRule = true
                    editingRule = TXTRenderRule(pattern: "", replacement: "", isEnabled: true)
                } label: {
                    Label("添加渲染层规则", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("txt-rule-add")
            } header: {
                Text("渲染层文本净化规则")
            } footer: {
                Text("正则替换在分页测量与渲染前实时生效，支持增删改与启停；全局规则作用于所有 TXT，本书规则只作用于当前书籍。原始 TXT、全文搜索索引、书签、划线与进度偏移保持不变。")
            }
        }
        .confirmationDialog(
            "永久修改本地 TXT 文件",
            isPresented: $showPermanentConfirm,
            titleVisibility: .visible
        ) {
            if let preview = permanentPreview, preview.matchCount > 0 {
                Button("永久替换 \(preview.matchCount) 处", role: .destructive) {
                    runPermanentCommit()
                }
            }
            Button("取消", role: .cancel) { permanentPreview = nil }
        } message: {
            if let preview = permanentPreview {
                let sample = (preview.sampleBefore != nil && preview.sampleAfter != nil)
                    ? "\n示例：\(preview.sampleBefore!) → \(preview.sampleAfter!)"
                    : ""
                Text("共匹配 \(preview.matchCount) 处。此操作会永久更新本机保存的 TXT 副本并重新分章，阅读进度按比例保留。\(sample)")
            }
        }
        .sheet(item: $editingRule) { rule in
            TXTRenderRuleEditor(rule: rule, isNew: isNewRule) { saved in
                env.upsertRenderRule(saved, scope: currentScope)
            }
        }
        .task(id: book.fileName) {
            sourceText = nil
            previewResult = nil
            previewTask?.cancel()
            if !didLoadChapterConfig {
                didLoadChapterConfig = true
                chapterConfig = env.chapterConfig(for: book.id)
            }
            await loadSourceTextIfNeeded()
            schedulePreview()
        }
        .onChange(of: chapterConfig) { _, _ in
            appliedNotice = false
            schedulePreview()
        }
        .onDisappear {
            previewTask?.cancel()
        }
    }

    @ViewBuilder
    private func chapterPreview(_ result: TXTChapterDetectionResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = result.patternError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("txt-chapter-pattern-error")
            }
            Text(previewSummary(result))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(result.patternError == nil ? Color.accentColor : Color.orange)
                .accessibilityIdentifier("txt-chapter-preview-count")
            if result.chapters.count <= 1, result.chapters.first?.title == "全文" {
                Text("未命中章节标题，全书作为“全文”一章。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(result.chapters.prefix(5), id: \.index) { chapter in
                    HStack(spacing: 6) {
                        Text(chapter.title)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("@\(chapter.startUTF16)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                if result.chapters.count > 5 {
                    Text("…… 共 \(result.chapters.count) 章")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func runPermanentPreview() {
        guard !isRewriting else { return }
        isRewriting = true
        let find = quickFind, replace = quickReplace, regex = quickRegex
        let dialect = regex ? quickDialect : .icu
        Task {
            defer { isRewriting = false }
            do {
                let result = try await env.previewRewriteInBackground(
                    book: book, find: find, replace: replace, isRegex: regex, dialect: dialect
                )
                guard find == quickFind, replace == quickReplace,
                      regex == quickRegex, dialect == (quickRegex ? quickDialect : .icu) else {
                    quickNotice = "内容已改变，请重新预览。"
                    return
                }
                guard result.matchCount > 0 else {
                    quickNotice = "未在原书中找到匹配内容。"
                    return
                }
                permanentPreview = result
                showPermanentConfirm = true
            } catch {
                quickNotice = "预览失败：\(error.localizedDescription)"
            }
        }
    }

    private func runPermanentCommit() {
        guard !isRewriting else { return }
        isRewriting = true
        let find = quickFind
        let replace = quickReplace
        let isRegex = quickRegex
        let dialect = isRegex ? quickDialect : .icu
        Task {
            defer { isRewriting = false }
            if let count = await env.commitPermanentTXTReplace(
                book: book, find: find, replace: replace, isRegex: isRegex, dialect: dialect
            ) {
                quickNotice = "已永久替换 \(count) 处并更新本地文件。"
                quickFind = ""
                quickReplace = ""
            }
            permanentPreview = nil
        }
    }

    private func applyQuickReplace() {
        let pattern = quickRegex ? quickFind : NSRegularExpression.escapedPattern(for: quickFind)
        let replacement = quickRegex ? quickReplace : NSRegularExpression.escapedTemplate(for: quickReplace)
        let dialect = quickRegex ? quickDialect : .icu
        let rule = TXTRenderRule(pattern: pattern, replacement: replacement, isEnabled: true, dialect: dialect)
        if let error = TXTRenderSanitizer.validateRule(rule) {
            quickNotice = error
            return
        }
        env.upsertRenderRule(rule, scope: currentScope)
        quickNotice = "已添加替换规则并实时应用。"
        quickFind = ""
        quickReplace = ""
    }

    private func previewSummary(_ result: TXTChapterDetectionResult) -> String {
        if chapterConfig.mode == .fixedLength {
            return "固定字数切片：\(result.chapters.count) 章"
        }
        if result.usedFixedLengthFallback {
            return "正则命中 0 章，已按固定字数兜底为 \(result.chapters.count) 章"
        }
        if result.patternError != nil {
            return "已回退到内置标准分章：命中 \(result.matchedHeadingCount) 章"
        }
        return "实时预览：命中 \(result.matchedHeadingCount) 章"
    }

    @ViewBuilder
    private func ruleRow(_ rule: TXTRenderRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { env.setRenderRuleEnabled(id: rule.id, isEnabled: $0, scope: currentScope) }
            ))
            .labelsHidden()
            .accessibilityIdentifier("txt-rule-toggle-\(rule.id)")

            VStack(alignment: .leading, spacing: 3) {
                Text(rule.displayName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(rule.dialect.displayName) · \(rule.pattern) → \(rule.replacement)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button {
                isNewRule = false
                editingRule = rule
            } label: {
                Image(systemName: "pencil")
                    .font(.subheadline)
                    .padding(4)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("编辑规则")
        }
        .swipeActions(edge: .trailing) {
            Button("删除", role: .destructive) {
                env.deleteRenderRule(id: rule.id, scope: currentScope)
            }
        }
    }

    private func loadSourceTextIfNeeded() async {
        guard sourceText == nil else { return }
        do {
            let url = try env.readerFileURL(for: book)
            let loaded = try await Task.detached(priority: .userInitiated) {
                try TXTParser.normalizedText(contentsOf: url)
            }.value
            guard !Task.isCancelled else { return }
            sourceText = loaded
            loadError = nil
        } catch {
            loadError = "无法读取 TXT 原文：\(error.localizedDescription)"
        }
    }

    private func schedulePreview() {
        previewTask?.cancel()
        guard let sourceText else { return }
        let config = chapterConfig.clamped()
        previewTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                TXTChapterDetector.detect(in: sourceText, config: config)
            }
            let result = await withTaskCancellationHandler(operation: { await worker.value },
                                                           onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            previewResult = result
        }
    }
}

private struct TXTRenderRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    let isNew: Bool
    let onSave: (TXTRenderRule) -> Void

    @State private var rule: TXTRenderRule

    init(rule: TXTRenderRule, isNew: Bool, onSave: @escaping (TXTRenderRule) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        _rule = State(initialValue: rule)
    }

    private var patternError: String? {
        rule.pattern.isEmpty ? nil : TXTRenderSanitizer.validateRule(rule)
    }

    private var canSave: Bool {
        !rule.pattern.isEmpty && TXTRenderSanitizer.validateRule(rule) == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("规则名称（可选）") {
                    TextField("例如：去除广告行", text: $rule.name)
                        .accessibilityIdentifier("txt-rule-name")
                }
                Section("正则表达式") {
                    Picker("正则语法", selection: $rule.dialect) {
                        ForEach(TXTRegexDialect.allCases, id: \.self) { dialect in
                            Text(dialect.displayName).tag(dialect)
                        }
                    }
                    .accessibilityIdentifier("txt-rule-regex-dialect")
                    TextField("匹配模式", text: $rule.pattern)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("txt-rule-pattern")
                    if let patternError {
                        Text(patternError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Section("替换为") {
                    TextField("留空表示删除匹配内容", text: $rule.replacement)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("txt-rule-replacement")
                    Text(
                        rule.dialect == .python
                            ? #"Python re 常用模式：支持 (?P<名称>…)、(?P=名称)、\1、\g<名称>、\n 等；不执行 Python 代码。"#
                            : "ICU 模式支持 $1、$2 等捕获组引用；例如匹配 求收藏.* 后留空即可删除整行文字。"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Toggle("启用此规则", isOn: $rule.isEnabled)
                        .accessibilityIdentifier("txt-rule-enabled")
                } footer: {
                    Text("规则仅作用于阅读渲染层，不会写回原始文件，也不会改变搜索与书签使用的原文偏移。")
                }
            }
            .navigationTitle(isNew ? "新增净化规则" : "编辑净化规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var saved = rule
                        saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("txt-rule-save")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
