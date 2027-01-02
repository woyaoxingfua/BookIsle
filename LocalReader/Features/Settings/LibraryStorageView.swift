import SwiftUI

struct LibraryStorageView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let sessionID: UUID?
    @State private var report: LibraryStorage.Report?
    @State private var cleanupPreview: LibraryCleanup.Preview?
    @State private var refresh = 0
    @State private var failed = false
    @State private var showCleanupConfirm = false
    @State private var showCompactConfirm = false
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
                    Text("指向同一文件的多个硬链接只计算一次。")
                }
                if report.unreadable + report.excludedLinks + report.duplicates > 0 {
                    Section("未计入") {
                        if report.unreadable > 0 { Text("有 \(report.unreadable) 项未能读取，统计可能不完整。") }
                        if report.excludedLinks > 0 { Text("已跳过 \(report.excludedLinks) 个符号链接。") }
                        if report.duplicates > 0 { Text("已略去 \(report.duplicates) 个重复硬链接。") }
                    }
                }
                cleanupSection
                Section {
                    Button("压缩数据库") { showCompactConfirm = true }
                        .disabled(env.isLibraryBusy || isActing)
                } footer: {
                    Text("正文搜索直接读取原书。升级后可压缩数据库，回收旧索引留下的空间。")
                }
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
            "压缩数据库",
            isPresented: $showCompactConfirm,
            titleVisibility: .visible
        ) {
            Button("压缩并释放空间", role: .destructive) { performCompaction() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("回收旧版搜索索引等留下的空闲空间。请预留足够的临时空间，压缩期间暂时无法操作书库。")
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

    private func performCompaction() {
        guard sameScope, !env.isLibraryBusy, !isActing else { return }
        isActing = true
        statusMessage = nil
        Task {
            defer { isActing = false }
            if await env.compactDatabase(), sameScope {
                statusMessage = "已压缩数据库。"
                refresh += 1
            }
        }
    }

    private func amount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
