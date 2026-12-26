import ReadiumZIPFoundation
import SwiftUI
import UniformTypeIdentifiers

enum TXTRevisionZipExtractor {
    static let maxTXTBytes: UInt64 = 256 * 1024 * 1024

    static func extractSingleTXT(from zipURL: URL) async throws -> URL {
        let scoped = zipURL.startAccessingSecurityScopedResource()
        defer { if scoped { zipURL.stopAccessingSecurityScopedResource() } }
        let archive = try await Archive(url: zipURL, accessMode: .read)
        let entries = try await archive.entries()
        var best: Entry?
        for entry in entries where entry.type == .file {
            let path = entry.path
            guard !path.isEmpty,
                  !path.hasPrefix("/"),
                  !path.contains("\\"),
                  !path.split(separator: "/").contains("..") else {
                throw LibraryError.invalidBackup("压缩包包含不安全路径")
            }
            guard path.lowercased().hasSuffix(".txt"),
                  entry.uncompressedSize > 0,
                  entry.uncompressedSize <= maxTXTBytes else { continue }
            if best == nil || entry.uncompressedSize > best!.uncompressedSize {
                best = entry
            }
        }
        guard let target = best else {
            throw LibraryError.importFailed("压缩包中未找到可用的 TXT 文件。")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lr-txt-rev-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let outURL = tempDir.appendingPathComponent("revision.txt")
        let checksum = try await archive.extract(target, to: outURL)
        guard checksum == target.checksum else {
            try? FileManager.default.removeItem(at: tempDir)
            throw LibraryError.invalidBackup("压缩包校验失败")
        }
        return outURL
    }
}

/// Keep file presentation and async review alive independently of Form's recycled rows.
struct TXTRevisionHost<Content: View>: View {
    @EnvironmentObject private var env: AppEnvironment
    let book: Book
    let openAppend: ((Book, ReadingLocator) -> Void)?
    let content: (TXTRevisionActions) -> Content
    @State private var choosing = false
    @State private var pickingOwner: ObjectIdentifier?
    @State private var choice: TXTRevisionChoice?
    @State private var pendingRevisionTempDir: URL?
    @State private var displaySourceName: String?
    @State private var checking = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        content(TXTRevisionActions(book: book, openAppend: openAppend, checking: checking,
                                   message: $message, choose: choose))
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "txt") ?? .plainText, .zip]) { result in
            guard pickingOwner == ObjectIdentifier(env.database) else { return }
            switch result {
            case .success(let url): check(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { message = "未能打开所选文件。" }
            }
        }
        .sheet(item: $choice, onDismiss: {
            if !env.isImporting {
                cleanupPendingTempDir()
            }
            displaySourceName = nil
        }) { revision in
            TXTRevisionConfirmation(choice: revision, displaySourceName: displaySourceName) { result in
                choice = nil
                message = result
            }
        }
        .onChange(of: env.isImporting) { _, importing in
            if !importing && choice == nil {
                cleanupPendingTempDir()
            }
        }
        .onDisappear {
            if choice == nil && !choosing {
                operation?.cancel()
                cleanupPendingTempDir()
            }
        }
        .onChange(of: env.isPrivateMode) { _, _ in
            operation?.cancel()
            choice = nil
            cleanupPendingTempDir()
            displaySourceName = nil
            pickingOwner = nil
            message = nil
        }
    }

    private func cleanupPendingTempDir() {
        if let dir = pendingRevisionTempDir {
            pendingRevisionTempDir = nil
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func choose() {
        pickingOwner = ObjectIdentifier(env.database)
        message = nil
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiTestRevision"), args.contains("-uiTestSeed"), args.contains("-uiTestReset"),
           !env.isPrivateMode, let sample = try? DemoFixtureBuilder.appendedTXT() {
            check(sample)
            return
        }
        #endif
        choosing = true
    }

    private func check(_ url: URL) {
        operation?.cancel()
        checking = true
        operation = Task {
            defer { checking = false }
            var tempToClean: URL?
            do {
                let resolvedURL: URL
                if url.pathExtension.lowercased() == "zip" {
                    let extracted = try await TXTRevisionZipExtractor.extractSingleTXT(from: url)
                    resolvedURL = extracted
                    tempToClean = extracted.deletingLastPathComponent()
                } else {
                    resolvedURL = url
                    tempToClean = nil
                }
                let result = try await env.reviewTXT(book, incomingURL: resolvedURL)
                try Task.checkCancellation()
                cleanupPendingTempDir()
                pendingRevisionTempDir = tempToClean
                tempToClean = nil
                displaySourceName = url.lastPathComponent
                choice = result
            } catch {
                if let tempToClean { try? FileManager.default.removeItem(at: tempToClean) }
                guard !Task.isCancelled, pickingOwner == ObjectIdentifier(env.database) else { return }
                message = "无法验证所选 TXT 或原书，原书未更改。"
            }
        }
    }
}

struct TXTRevisionActions: View {
    @EnvironmentObject private var env: AppEnvironment
    let book: Book
    let openAppend: ((Book, ReadingLocator) -> Void)?
    let checking: Bool
    @Binding var message: String?
    let choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let offset = book.txtAppendStartUTF16, let openAppend {
                Button {
                    guard let chapters = try? env.database.chapters(bookId: book.id),
                          let last = chapters.last, last.endUTF16 > offset,
                          let chapter = chapters.last(where: { $0.startUTF16 <= offset }),
                          offset < chapter.endUTF16 else {
                        message = "无法定位新增内容，请从目录打开。"
                        return
                    }
                    let locator = TXTLocator(
                        chapterIndex: chapter.index, utf16Offset: offset - chapter.startUTF16,
                        progression: Double(offset) / Double(last.endUTF16), absoluteUTF16: offset
                    )
                    openAppend(book, .txt(locator))
                } label: { Label("从新增部分读", systemImage: "book.pages") }
                .accessibilityIdentifier("txt-open-append")
            }
            Button(action: choose) {
                if checking { ProgressView("正在核对原文…") }
                else { Label("用新版 TXT 更新", systemImage: "doc.badge.plus") }
            }
            .accessibilityIdentifier("txt-revision-pick")
            .disabled(checking || env.isLibraryBusy)
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            Text("请选择包含全书的新文件。核对旧正文和阅读记录后，由你确认是否更新。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }
}

private struct TXTRevisionConfirmation: View {
    @EnvironmentObject private var env: AppEnvironment
    let choice: TXTRevisionChoice
    var displaySourceName: String? = nil
    let finish: (String?) -> Void
    @State private var working = false
    @State private var issue: String?
    @State private var confirming = false
    @State private var commitTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section("核对版本") {
                    LabeledContent("原书", value: choice.book.title)
                    LabeledContent("所选文件", value: displaySourceName ?? choice.sourceURL.lastPathComponent)
                    Text(choice.explanation)
                    if let excerpt = choice.comparison.changedLine {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("首处差异附近").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: excerpt).font(.callout)
                        }
                    }
                    if let preview = choice.preview {
                        let delta = preview.comparison.incomingUTF16 - preview.comparison.appendStart
                        LabeledContent("新增长度", value: "\(delta.formatted()) 个 UTF-16 码元")
                        LabeledContent("章节数", value: "\(preview.previousChapterCount) → \(preview.incomingChapterCount)")
                        if let offset = preview.currentAbsoluteUTF16 {
                            let total = Double(preview.comparison.incomingUTF16)
                            LabeledContent("更新后进度", value: (Double(offset) / total).formatted(.percent.precision(.fractionLength(1))))
                            Text("阅读位置已按正文核对，百分比会按新版长度重新计算。")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            LabeledContent("阅读记录", value: "未读")
                        }
                    }
                }
                if let issue { Section { Text(issue).foregroundStyle(.secondary) } }
                Section {
                    if working { ProgressView("正在保存…") }
                    else {
                        if choice.preview != nil && issue == nil {
                            Button("更新原书") { confirming = true }
                                .accessibilityIdentifier("txt-revision-apply")
                        }
                        if choice.allowCopy {
                            Button("另存为新书") {
                                guard active else { finish(nil); return }
                                env.importFiles([choice.sourceURL])
                                finish(nil)
                            }
                        }
                    }
                } footer: {
                    if choice.allowCopy {
                        Text("另存会重新读取所选文件，原书不变，新书不继承阅读记录。")
                    }
                }
                .disabled(env.isLibraryBusy || !active)
            }
            .navigationTitle("核对 TXT 更新")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { finish(nil) }.disabled(working) }
            }
            .confirmationDialog("将《\(choice.book.title)》更新到新版本？", isPresented: $confirming,
                                titleVisibility: .visible) {
                Button("确认更新") { commit() }
                Button("取消", role: .cancel) {}
            } message: { Text("新版会替换书库内的原文件。需要保留两个版本时，请选另存为新书。") }
        }
        .interactiveDismissDisabled(working)
        .task {
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled && !working { finish("预览已过期，请重新选择。") }
        }
        .onChange(of: ObjectIdentifier(env.database)) { _, _ in
            if !working { finish(nil) }
        }
        .onDisappear { commitTask?.cancel() }
    }

    private var active: Bool {
        choice.owner === env.database && choice.sessionID == env.vaultSessionID && !choice.expired
    }

    private func commit() {
        guard active, !working else { return }
        working = true
        commitTask = Task {
            defer { working = false }
            do {
                _ = try await env.commitTXT(choice)
                if !Task.isCancelled { finish("更新已保存，可从新增部分开始阅读。") }
            } catch {
                guard !Task.isCancelled, active else { finish(nil); return }
                issue = (error as? TXTAppendDatabaseError)?.errorDescription ?? "未能保存更新，请检查可用空间并重新核对。"
            }
        }
    }
}
