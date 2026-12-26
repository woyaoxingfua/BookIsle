import SwiftUI

struct LibraryStorageView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let sessionID: UUID?
    @State private var report: LibraryStorage.Report?
    @State private var cleanupPreview: LibraryCleanup.Preview?
    @State private var refresh = 0
    @State private var failed = false
    @AppStorage("autoIndexSearchOnImport") private var autoIndexSearchOnImport = true
    @State private var showCleanupConfirm = false
    @State private var showRebuildConfirm = false
    @State private var showClearIndexConfirm = false
    @State private var segmentCount = 0
    @State private var isActing = false
    @State private var statusMessage: String?
    @State private var selectedDuplicateBook: Book?

    private var scope: LibraryStorage.Scope { sessionID == nil ? .ordinary : .vault }
    private var sameScope: Bool {
        env.vaultSessionID == sessionID && env.isPrivateMode == (sessionID != nil)
    }

    var body: some View {
        Form {
            if !sameScope {
                EmptyView()
            } else if let report {
                Section {
                    LabeledContent("合计", value: amount(report.total))
                        .accessibilityIdentifier("storage-total")
                    LabeledContent("文件数", value: report.files.formatted())
                } header: {
                    Text(sessionID == nil ? "当前书库" : "加密文件")
                } footer: {
                    Text("按文件长度统计，和系统显示的磁盘占用可能不同。未计入共享临时目录。")
                }
                Section {
                    ForEach(LibraryStorage.Kind.allCases, id: \.rawValue) { kind in
                        if let size = report.bytes[kind] {
                            LabeledContent(kind.rawValue, value: amount(size))
                        }
                    }
                } header: {
                    Text("分类明细")
                } footer: {
                    Text("数据库已包含搜索索引。指向同一文件的多个硬链接只计算一次。")
                }
                if report.unreadable + report.excludedLinks + report.duplicates > 0 {
                    Section("未计入") {
                        if report.unreadable > 0 { Text("有 \(report.unreadable) 项未能读取，统计可能不完整。") }
                        if report.excludedLinks > 0 { Text("已跳过 \(report.excludedLinks) 个符号链接。") }
                        if report.duplicates > 0 { Text("已略去 \(report.duplicates) 个重复硬链接。") }
                    }
                }
                cleanupSection
                searchIndexSection
                duplicateBooksSection
                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if failed {
                Text("暂时无法统计，请在书库空闲时重试。")
            } else {
                ProgressView("正在统计…")
            }
        }
        .navigationTitle("书库空间")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("刷新") { refresh += 1 }
                .accessibilityIdentifier("storage-refresh")
                .disabled(env.isLibraryBusy || isActing || !sameScope || (report == nil && !failed))
        }
        .confirmationDialog(
            "清理过期临时文件",
            isPresented: $showCleanupConfirm,
            titleVisibility: .visible
        ) {
            if let preview = cleanupPreview, !preview.candidates.isEmpty {
                Button("清理 \(preview.candidates.count) 项（约 \(amount(preview.totalBytes))）", role: .destructive) {
                    performCleanup(names: preview.candidates.map(\.name))
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除已知、空闲且过期的临时目录，不会影响原书、封面、笔记、字体和数据库。")
        }
        .confirmationDialog(
            "重建搜索索引",
            isPresented: $showRebuildConfirm,
            titleVisibility: .visible
        ) {
            Button("立即重建") { performRebuildIndex() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("重建不会修改书籍内容、阅读进度或笔记；若此前已清空，会重新扫描原书生成索引。")
        }
        .confirmationDialog(
            "清除全文搜索索引",
            isPresented: $showClearIndexConfirm,
            titleVisibility: .visible
        ) {
            Button("清除并释放空间", role: .destructive) { performClearIndex() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后会删除正文全文索引并压缩数据库文件。书籍原件、书名/作者搜索、进度与笔记均不受影响；需要正文搜索时可随时点「重建搜索索引」恢复。")
        }
        .task(id: refresh) {
            report = nil
            cleanupPreview = nil
            failed = false
            guard sameScope, !env.isLibraryBusy else { failed = true; return }
            do {
                let next = try await LibraryStorage.scan(paths: env.paths, scope: scope)
                let preview = try? await env.previewStagingCleanup(scope: scope)
                guard !Task.isCancelled, sameScope else { return }
                report = next
                cleanupPreview = preview
                segmentCount = env.searchSegmentCount()
            } catch {
                if !Task.isCancelled && sameScope { failed = true }
            }
        }
        .sheet(item: $selectedDuplicateBook) { book in
            BookDetailView(bookId: book.id)
                .environmentObject(env)
        }
        .onChange(of: env.vaultSessionID) { _, _ in
            report = nil
            cleanupPreview = nil
            statusMessage = nil
            selectedDuplicateBook = nil
            dismiss()
        }
    }

    @ViewBuilder
    private var cleanupSection: some View {
        Section {
            if let preview = cleanupPreview {
                if preview.candidates.isEmpty {
                    Text("当前没有可清理的过期临时文件。")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("可清理项", value: "\(preview.candidates.count) 项")
                    LabeledContent("预计释放", value: amount(preview.totalBytes))
                }
                if preview.skippedActive > 0 {
                    Text("已保留 \(preview.skippedActive) 个活跃任务或分享文件。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if preview.skippedRecent > 0 {
                    Text("已保留 \(preview.skippedRecent) 个近期创建的临时目录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if preview.skippedUnknown + preview.skippedLinks > 0 {
                    Text("已忽略 \(preview.skippedUnknown + preview.skippedLinks) 个来源不明项或符号链接。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("清理过期临时文件", role: .destructive) {
                    showCleanupConfirm = true
                }
                .accessibilityIdentifier("storage-cleanup-button")
                .disabled(env.isLibraryBusy || isActing || preview.candidates.isEmpty)
            } else {
                Text("暂无法读取临时文件信息。")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("临时文件清理")
        } footer: {
            Text("不会自动删除原书、自定义封面、未提交的更新暂存、数据库或来源不明文件。")
        }
    }

    private var searchIndexSection: some View {
        Section {
            LabeledContent("正文索引", value: segmentCount == 0 ? "已清空" : "\(segmentCount) 条片段")
            Toggle("导入新书时自动建立全文索引", isOn: $autoIndexSearchOnImport)
                .accessibilityIdentifier("storage-auto-index-toggle")
            Button("重建搜索索引") {
                showRebuildConfirm = true
            }
            .accessibilityIdentifier("storage-rebuild-index")
            .disabled(env.isLibraryBusy || isActing)
            Button("清除全文搜索索引（释放空间）", role: .destructive) {
                showClearIndexConfirm = true
            }
            .accessibilityIdentifier("storage-clear-index")
            .disabled(env.isLibraryBusy || isActing || segmentCount == 0)
        } header: {
            Text("搜索索引")
        } footer: {
            Text("SQLite trigram 全文索引会保存正文副本，体积可能数倍于原书。清除后书名与作者搜索仍可用，随时可重建恢复。")
        }
    }

    @ViewBuilder
    private var duplicateBooksSection: some View {
        let groups = DuplicateBookDetector.detect(in: env.books)
        Section {
            if groups.isEmpty {
                LabeledContent("疑似重复", value: "未发现")
            } else {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(group.reason)（\(group.books.count) 本）")
                            .font(.subheadline.weight(.semibold))
                        ForEach(group.books) { book in
                            Button {
                                selectedDuplicateBook = book
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(book.title)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(book.format.displayName) · \(amount(book.fileSize)) · \(book.progression <= 0.001 ? "未读" : "\(Int((min(max(book.progression, 0), 1) * 100).rounded()))%")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("重复书籍排查（只读）")
        } footer: {
            Text("仅基于当前书库的规范化书名与文件大小给出提示，不会自动删除任何书籍。")
        }
    }

    private func performCleanup(names: [String]) {
        guard sameScope, !env.isLibraryBusy, !isActing else { return }
        isActing = true
        statusMessage = nil
        Task {
            defer { isActing = false }
            do {
                let outcome = try await env.runStagingCleanup(scope: scope, candidateNames: names)
                guard sameScope else { return }
                if outcome.failedItems > 0 {
                    statusMessage = "已清理 \(outcome.removedItems) 项，释放 \(amount(outcome.freedBytes))；有 \(outcome.failedItems) 项未能移除。"
                } else {
                    statusMessage = "已清理 \(outcome.removedItems) 项，释放 \(amount(outcome.freedBytes))。"
                }
                refresh += 1
            } catch {
                if sameScope {
                    statusMessage = "清理失败，请稍后重试。"
                }
            }
        }
    }

    private func performClearIndex() {
        guard sameScope, !env.isLibraryBusy, !isActing else { return }
        isActing = true
        statusMessage = nil
        Task {
            defer { isActing = false }
            if await env.clearSearchIndex(), sameScope {
                segmentCount = 0
                statusMessage = "已清除全文搜索索引并压缩数据库空间。"
                refresh += 1
            }
        }
    }

    private func performRebuildIndex() {
        guard sameScope, !env.isLibraryBusy, !isActing else { return }
        isActing = true
        statusMessage = nil
        Task {
            defer { isActing = false }
            if let count = await env.rebuildSearchIndex(), sameScope {
                statusMessage = "已重建搜索索引，共 \(count) 条片段。"
                refresh += 1
            }
        }
    }

    private func amount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
