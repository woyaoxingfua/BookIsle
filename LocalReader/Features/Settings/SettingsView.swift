import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum SettingsSheet: Identifiable {
    case share(URL)
    case authorizeRestore
    case pickBooks
    case pureLibro(PureLibroScanSession)
    case onboarding

    var id: String {
        switch self {
        case let .share(url): return "share-\(url.path)"
        case .authorizeRestore: return "vault-auth"
        case .pickBooks: return "pick-books"
        case let .pureLibro(session): return "purelibro-\(session.id.uuidString)"
        case .onboarding: return "onboarding"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    var incomingBackup: URL? = nil
    var isEmbeddedTab: Bool = false
    @AppStorage("allowTitleLongPress") private var allowLongPress = true
    @AppStorage("askImportNote") private var askImportNote = false
    @AppStorage("vaultTimeoutSeconds") private var vaultTimeout = 60
    @AppStorage("vaultPromptOnReturn") private var promptOnReturn = false
    @State private var includeNormal = false
    @State private var showRestorePicker = false
    @State private var showPureLibroFolderPicker = false
    @State private var showPureLibroZipPicker = false
    @State private var isScanningPureLibro = false
    @State private var restorePassphrase = ""
    @State private var showRestoreConfirm = false
    @State private var activeSheet: SettingsSheet?
    @State private var annotationCount = 0
    @State private var localMessage: String?
    @State private var backupPassphrase = ""
    @State private var backupPassphraseConfirm = ""

    var body: some View {
        NavigationStack {
            Form {
                if env.isPrivateMode, env.pendingVaultRestoreNeedsPassphrase, env.pendingVaultRestoreURL != nil {
                    Section {
                        SecureField("输入私密库备份独立口令", text: $restorePassphrase)
                            .accessibilityIdentifier("settings-restore-private-passphrase")
                        Button("继续恢复…") {
                            guard !restorePassphrase.isEmpty else {
                                localMessage = "请输入私密库备份独立口令。"
                                return
                            }
                            showRestoreConfirm = true
                        }
                        .disabled(env.isLibraryBusy || restorePassphrase.isEmpty)
                        Button("取消", role: .cancel) {
                            env.pendingVaultRestoreURL = nil
                            env.pendingVaultRestoreNeedsPassphrase = false
                            restorePassphrase = ""
                        }
                    } header: {
                        Text("加密私密库备份")
                    } footer: {
                        Text("该备份包含由独立口令加密的私密库，需要输入导出时设置的口令才能恢复。")
                    }
                }

                Section {
                    LabeledContent("已收藏书籍", value: "\(env.books.count) 本")
                    if env.isPrivateMode {
                        Toggle("同时备份普通书库", isOn: $includeNormal)
                            .accessibilityIdentifier("settings-backup-include-normal")
                        SecureField("独立备份口令（至少 10 个字符）", text: $backupPassphrase)
                            .textContentType(.newPassword)
                        SecureField("再次输入独立备份口令", text: $backupPassphraseConfirm)
                            .textContentType(.newPassword)
                    }
                    Button {
                        startExportBackup()
                    } label: {
                        Label(exportTitle, systemImage: "square.and.arrow.up.on.square")
                    }
                    .disabled(env.isLibraryBusy)

                    Button {
                        showRestorePicker = true
                    } label: {
                        Label(env.isPrivateMode ? "恢复加密备份…" : "恢复整库备份…", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(env.isLibraryBusy)
                } header: {
                    Text("书库备份")
                } footer: {
                    if env.isPrivateMode {
                        Text(includeNormal
                            ? "普通书库内容未加密。私密库使用独立口令加密。恢复此文件将替换两个书库。"
                            : "独立口令用于加密私密库。请妥善保管，恢复此文件只替换私密库。")
                    } else {
                        Text("备份包含书籍原件、封面、进度、书签和笔记。恢复会替换书库，请先保存现有内容。")
                    }
                }

                Section {
                    Toggle("导入后写推荐语与感想", isOn: $askImportNote)
                        .accessibilityIdentifier("import-note-toggle")
                    NavigationLink {
                        TitleCleanupView()
                    } label: {
                        Label("整理书名与标签", systemImage: "tag")
                    }.accessibilityIdentifier("organize-titles")
                    NavigationLink {
                        MergeLibraryView()
                    } label: {
                        Label("扫描与合并", systemImage: "books.vertical")
                    }.accessibilityIdentifier("organize-merge")
                } header: {
                    Text("导入与整理")
                } footer: {
                    Text("仅在此手动扫描当前书架。批量导入结束后可一次填写，也能在书籍信息中补写。")
                }

                Section {
                    Button {
                        showPureLibroFolderPicker = true
                    } label: {
                        Label("从外部书库文件夹导入…", systemImage: "folder.badge.plus")
                    }
                    .accessibilityIdentifier("settings-import-purelibro-folder")
                    .disabled(env.isLibraryBusy || isScanningPureLibro)

                    Button {
                        showPureLibroZipPicker = true
                    } label: {
                        Label("从外部书库压缩包导入…", systemImage: "doc.zipper")
                    }
                    .accessibilityIdentifier("settings-import-purelibro-zip")
                    .disabled(env.isLibraryBusy || isScanningPureLibro)
                } header: {
                    Text("外部阅读数据迁移")
                } footer: {
                    Text("兼容常见按书分目录存放原书与 JSON 阅读进度的文件夹或 ZIP 压缩包；单个进度 JSON 文件也可在「书籍信息 → 导入外部阅读进度…」或系统分享菜单中逐本同步。")
                }

                Section {
                    NavigationLink {
                        NotesHubView()
                            .environmentObject(env)
                    } label: {
                        Label("全部笔记与划线", systemImage: "highlighter")
                    }
                    .accessibilityIdentifier("settings-notes-hub")
                    LabeledContent("可导出笔记总数", value: "\(annotationCount) 条")
                        .accessibilityIdentifier("settings-notes-count")
                    Button {
                        exportAllNotes()
                    } label: {
                        Label("导出全部书签与笔记", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("settings-export-notes")
                    .disabled(annotationCount == 0 || env.isLibraryBusy)
                } header: {
                    Text("读书笔记")
                } footer: {
                    Text("将当前书架全部书籍的书签、划线与笔记合并导出，可分享或存入「文件」。")
                }

                Section {
                    NavigationLink {
                        ReadingStatsView()
                            .environmentObject(env)
                    } label: {
                        Label("阅读统计与月度热力图", systemImage: "chart.bar.xaxis")
                    }
                    .accessibilityIdentifier("settings-reading-stats")
                    NavigationLink {
                        LibraryStorageView(sessionID: env.vaultSessionID)
                            .environmentObject(env)
                    } label: {
                        Label("书库空间", systemImage: "internaldrive")
                    }
                    .accessibilityIdentifier("settings-storage")
                    .disabled(env.isLibraryBusy)
                    Button {
                        activeSheet = .onboarding
                    } label: {
                        Label("使用引导", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("settings-show-onboarding")
                } header: {
                    Text("统计与空间")
                } footer: {
                    Text("阅读时长、阅读速度估算与完读记录仅保存在本机。")
                }

                if env.isPrivateMode {
                    Section {
                        Button {
                            activeSheet = .pickBooks
                        } label: {
                            Label("从普通书架移入", systemImage: "tray.and.arrow.down")
                        }
                        .disabled(env.isLibraryBusy)
                        .accessibilityIdentifier("vault-select-import")
                        Toggle("允许长按书架标题进入", isOn: $allowLongPress)
                        Picker("离开多久后锁定", selection: $vaultTimeout) {
                            ForEach(VaultAutoLockPolicy.choices, id: \.self) { seconds in
                                Text(VaultAutoLockPolicy.title(seconds)).tag(seconds)
                            }
                        }
                        Picker("超时后", selection: $promptOnReturn) {
                            Text("回到普通书架").tag(false)
                            Text("重新验证身份").tag(true)
                        }
                        Button("立即锁定") { env.lockPrivateVault() }
                    } header: {
                        Text("隐私保险箱")
                    } footer: {
                        Text("连续轻点五次书架标题或在搜索框输入暗号可进入验证。切到后台立即遮挡。超时后先锁定，再按设置返回普通书架或提示 Face ID / Touch ID 验证，可使用独立 PIN。")
                    }
                }

                Section("备份说明") {
                    Label("不注册账号，不上传服务器", systemImage: "person.crop.circle.badge.xmark")
                    Label("备份文件可隔空投送或放入「文件」保存", systemImage: "folder")
                    Label("支持格式：TXT、EPUB、PDF", systemImage: "book")
                }
                .foregroundStyle(.primary)

                Section("关于") {
                    LabeledContent("应用", value: "书屿 BookIsle")
                    LabeledContent("版本", value: appVersion)
                    BookIsleUpdateRow()
                    Text("阅读可离线使用。仅在点按检查更新时连接 GitHub，不上传书籍、笔记或阅读记录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .task {
                if !isEmbeddedTab, let incomingBackup { await inspect(incomingBackup) }
            }
            .task(id: env.annotationRevision) {
                annotationCount = (try? env.database.totalAnnotationCount()) ?? 0
            }
            .navigationTitle("设置与备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isEmbeddedTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .disabled(env.isRestoring || env.isExporting)
            .interactiveDismissDisabled(env.isRestoring || env.isExporting)
            .overlay {
                if env.isExporting || env.isRestoring {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(env.isRestoring ? "正在校验并恢复书库…" : "正在打包书库备份…")
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
                }
            }
            .fileImporter(
                isPresented: $showPureLibroFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let url = urls.first {
                    scanPureLibro(url)
                }
            }
            .fileImporter(
                isPresented: $showPureLibroZipPicker,
                allowedContentTypes: [.zip],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let url = urls.first {
                    scanPureLibro(url)
                }
            }
            .fileImporter(
                isPresented: $showRestorePicker,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case let .success(urls):
                    guard let url = urls.first else { return }
                    Task { await inspect(url) }
                case let .failure(error):
                    if (error as NSError).code != NSUserCancelledError {
                        localMessage = "选择备份失败：\(error.localizedDescription)"
                    }
                }
            }
            .confirmationDialog(
                "确认替换书库",
                isPresented: $showRestoreConfirm,
                titleVisibility: .visible,
                presenting: env.pendingVaultRestoreURL
            ) { url in
                Button("替换并恢复", role: .destructive) {
                    let passphrase = env.pendingVaultRestoreNeedsPassphrase ? restorePassphrase : nil
                    env.pendingVaultRestoreURL = nil
                    env.pendingVaultRestoreNeedsPassphrase = false
                    restorePassphrase = ""
                    Task {
                        let restored = await env.restoreBackup(
                            from: url,
                            privatePassphrase: passphrase
                        )
                        if restored {
                            dismiss()
                        }
                    }
                }
                Button("取消", role: .cancel) {
                    env.pendingVaultRestoreURL = nil
                    env.pendingVaultRestoreNeedsPassphrase = false
                    restorePassphrase = ""
                }
            } message: { url in
                if url.pathExtension.lowercased() == "lrvault" {
                    Text("只替换私密库，普通书库保持不变。")
                } else if env.pendingVaultRestoreNeedsPassphrase {
                    Text("普通书库和私密库都会被替换，包括进度、书签和笔记。")
                } else {
                    Text("将替换当前书架、阅读进度、书签和笔记。")
                }
            }
            .sheet(item: $activeSheet, onDismiss: {
                if !env.isPrivateMode && env.pendingVaultRestoreNeedsPassphrase {
                    env.pendingVaultRestoreNeedsPassphrase = false
                    env.pendingVaultRestoreURL = nil
                }
            }) { sheet in
                switch sheet {
                case let .share(url):
                    ShareSheet(activityItems: [url], onComplete: {
                        if url.standardizedFileURL.pathComponents.contains("LocalReaderExports") {
                            try? FileManager.default.removeItem(at: url)
                        }
                    })
                    .presentationDetents([.medium, .large])
                case .authorizeRestore:
                    VaultGateSheet(title: "验证身份以恢复备份") {
                        do {
                            try env.enterPrivateVault()
                            annotationCount = (try? env.database.totalAnnotationCount()) ?? 0
                        } catch {
                            localMessage = error.localizedDescription
                        }
                    }
                case .pickBooks:
                    VaultBookPicker()
                case let .pureLibro(session):
                    PureLibroImportView(session: session) { message in
                        localMessage = message
                    }
                    .environmentObject(env)
                case .onboarding:
                    OnboardingView {
                        activeSheet = nil
                    }
                }
            }
            .alert(
                "提示",
                isPresented: Binding(
                    get: { localMessage != nil || env.alertMessage != nil },
                    set: {
                        if !$0 {
                            localMessage = nil
                            env.alertMessage = nil
                        }
                    }
                )
            ) {
                Button("好", role: .cancel) {
                    localMessage = nil
                    env.alertMessage = nil
                }
            } message: {
                Text(localMessage ?? env.alertMessage ?? "")
            }
        }
    }

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "35"
        return "\(short) (\(build))"
    }

    private var exportTitle: String {
        if !env.isPrivateMode { return "导出整库备份" }
        return includeNormal ? "导出两个书库" : "导出私密库备份"
    }

    private func inspect(_ url: URL) async {
        guard !env.isLibraryBusy else { return }
        let origin = env.vaultSessionID
        env.pendingVaultRestoreURL = nil
        env.pendingVaultRestoreNeedsPassphrase = false
        restorePassphrase = ""
        do {
            let protected: Bool
            switch url.pathExtension.lowercased() {
            case "lrvault":
                protected = true
            case "lrbackup":
                let manifest = try await BackupService.inspectManifest(from: url)
                protected = manifest.includesPrivateVault == true
            default:
                localMessage = "请选择本应用导出的备份文件。"
                return
            }
            guard origin == env.vaultSessionID else { return }
            if !protected && env.isPrivateMode {
                localMessage = "请回到普通书架恢复这个备份。"
                return
            }
            env.pendingVaultRestoreURL = url
            env.pendingVaultRestoreNeedsPassphrase = protected
            if protected {
                if !env.isPrivateMode { activeSheet = .authorizeRestore }
            } else {
                showRestoreConfirm = true
            }
        } catch {
            guard origin == env.vaultSessionID else { return }
            localMessage = "无法读取备份，请检查所选文件。"
        }
    }

    private func startExportBackup() {
        let origin = env.vaultSessionID
        if origin != nil {
            guard PrivateVaultBackup.acceptsNewPassphrase(backupPassphrase) else {
                localMessage = "独立备份口令至少需要 10 个字符，首尾空白不计入长度。"
                return
            }
            guard backupPassphrase == backupPassphraseConfirm else {
                localMessage = "两次输入的备份口令不一致。"
                return
            }
        }
        let passphrase = origin == nil ? nil : backupPassphrase
        let only = origin != nil && !includeNormal
        Task {
            if let url = await env.exportBackup(includePrivateVault: origin != nil, privateOnly: only,
                                                privatePassphrase: passphrase),
               origin == env.vaultSessionID {
                backupPassphrase = ""
                backupPassphraseConfirm = ""
                activeSheet = .share(url)
            }
        }
    }

    private func scanPureLibro(_ url: URL) {
        guard !env.isLibraryBusy, !isScanningPureLibro else { return }
        isScanningPureLibro = true
        Task {
            defer { isScanningPureLibro = false }
            do {
                let session = try await env.scanPureLibroImport(from: url)
                activeSheet = .pureLibro(session)
            } catch {
                localMessage = error.localizedDescription
            }
        }
    }

    private func exportAllNotes() {
        let owner = env.database
        let origin = env.vaultSessionID
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try NotesExportService.exportLibrary(database: owner)
                }.value
                guard owner === env.database, origin == env.vaultSessionID else {
                    if let url { try? FileManager.default.removeItem(at: url) }
                    return
                }
                if let url { activeSheet = .share(url) }
                else { localMessage = "还没有可导出的书签或笔记。" }
            } catch {
                if owner === env.database { localMessage = "导出读书笔记失败，请检查可用空间。" }
            }
        }
    }
}

private struct VaultBookPicker: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var books: [Book] = []
    @State private var selected: Set<String> = []
    @State private var confirm = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List(books) { book in
                Button {
                    if !selected.insert(book.id).inserted { selected.remove(book.id) }
                } label: {
                    HStack {
                        Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                        VStack(alignment: .leading) {
                            Text(book.title).foregroundStyle(.primary)
                            Text("\(book.author) · \(book.format.displayName)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("vault-candidate-\(book.format.rawValue)")
            }
            .overlay {
                if env.isVaultWorking {
                    let done = min(env.vaultMoveStep ?? 0, selected.count)
                    VStack(spacing: 12) {
                        Text(done < selected.count ? "正在加密第 \(done + 1) / \(selected.count) 本" : "正在保存私密书库")
                            .font(.headline.monospacedDigit())
                        ProgressView(value: Double(done), total: Double(selected.count + 1))
                        Text(done < selected.count ? "移入正文、封面和阅读记录" : "保存完成后清理普通书架中的原记录")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 260).padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
                else if books.isEmpty { ContentUnavailableView("普通书架暂无书籍", systemImage: "books.vertical") }
            }
            .navigationTitle("从普通书架移入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("移入 \(selected.count) 本") { confirm = true }.disabled(selected.isEmpty)
                }
            }
            .disabled(env.isLibraryBusy)
            .interactiveDismissDisabled(env.isLibraryBusy)
            .task { refresh() }
            .confirmationDialog("移入后将从普通书架和原合集移除，保留进度、书签和笔记。", isPresented: $confirm, titleVisibility: .visible) {
                Button("确认移入") {
                    let ids = Array(selected)
                    let origin = env.vaultSessionID
                    Task {
                        guard let origin, origin == env.vaultSessionID else { return }
                        if await env.batchMoveBooksToPrivate(ids: ids) { dismiss() }
                        else if origin == env.vaultSessionID {
                            errorMessage = env.alertMessage
                            env.alertMessage = nil
                            refresh()
                        }
                    }
                }
            }
            .alert("移入提示", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func refresh() {
        do {
            books = try env.normalBooksForVault()
            selected.formIntersection(books.map(\.id))
        } catch { errorMessage = "无法读取普通书架。" }
    }
}

struct SharePayload: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    /// 系统分享流程真正结束（含取消、AirDrop/存储到“文件”等异步拷贝完成）后回调。
    var onComplete: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        if let onComplete {
            controller.completionWithItemsHandler = { _, _, _, _ in onComplete() }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
