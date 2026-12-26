import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReaderRoute: Identifiable {
    let id = UUID()
    let bookId: String
    let locator: ReadingLocator?
}

private enum RootSheet: String, Identifiable {
    case importNotes
    case settings
    case transfer
    case vaultGate
    case pureLibroProgress

    var id: String { rawValue }
}

struct RootView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase
    @State private var readerRoute: ReaderRoute?
    #if DEBUG
    @State private var transferFixture: BookTransferOutput?
    #endif
    @State private var incomingTransfer: URL?
    @State private var incomingBackup: URL?
    @State private var incomingProgressURL: URL?
    @State private var noteIDs: [String] = []
    @State private var activeSheet: RootSheet?
    @State private var showImportPicker = false
    @State private var privateBackgroundedAt: Date?
    @AppStorage("vaultTimeoutSeconds") private var vaultTimeout = 60
    @AppStorage("vaultPromptOnReturn") private var promptOnReturn = false
    @State private var returningFromTimeout = false
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false
    enum MainTab: Hashable {
        case library
        case stats
        case notes
        case settings
    }

    @State private var showOnboarding = false
    @State private var selectedTab: MainTab = .library

    private var supportedBookTypes: [UTType] {
        var types: [UTType] = [.plainText, .pdf]
        if !env.isPrivateMode { types.append(UTType(exportedAs: "com.localreader.transfer")) }
        if let epub = UTType(filenameExtension: "epub") {
            types.append(epub)
        }
        if let txt = UTType(filenameExtension: "txt"), !types.contains(txt) {
            types.append(txt)
        }
        return types
    }

    @ViewBuilder
    private var mainContent: some View {
        TabView(selection: $selectedTab) {
            LibraryView(
                onOpen: { book, locator in
                    readerRoute = ReaderRoute(bookId: book.id, locator: locator)
                },
                onImport: { showImportPicker = true },
                onSettings: { selectedTab = .settings },
                onVaultEntry: { activeSheet = .vaultGate },
                hideSettingsButton: true
            )
            .tabItem {
                Label(
                    env.isPrivateMode ? "私密书架" : "书架",
                    systemImage: env.isPrivateMode ? "lock.shield" : "books.vertical"
                )
            }
            .tag(MainTab.library)

            NavigationStack {
                ReadingStatsView()
                    .environmentObject(env)
            }
            .tabItem {
                Label("统计", systemImage: "chart.bar.xaxis")
            }
            .tag(MainTab.stats)

            NavigationStack {
                NotesHubView()
                    .environmentObject(env)
            }
            .tabItem {
                Label("笔记", systemImage: "highlighter")
            }
            .tag(MainTab.notes)

            SettingsView(incomingBackup: incomingBackup, isEmbeddedTab: true)
                .environmentObject(env)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(MainTab.settings)
        }
        .id(env.isPrivateMode)
    }

    var body: some View {
        mainContent
        .disabled(env.isRestoring)
        .overlay {
            if env.isRestoring {
                ProgressView("正在校验并恢复书库…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            noteIDs = []
            incomingBackup = nil
            incomingTransfer = nil
            if let url = incomingProgressURL {
                try? FileManager.default.removeItem(at: url)
                incomingProgressURL = nil
            }
            #if DEBUG
            transferFixture = nil
            #endif
        }) { sheet in
            switch sheet {
            case .importNotes:
                ImportNoteEditor(ids: noteIDs)
                    .environmentObject(env)
            case .transfer:
                if let incomingTransfer, !env.isPrivateMode { BookTransferImportView(url: incomingTransfer) }
            case .settings:
                SettingsView(incomingBackup: incomingBackup)
                    .environmentObject(env)
            case .vaultGate:
                VaultGateSheet(title: "进入私密书架") {
                    do {
                        try env.enterPrivateVault()
                    } catch {
                        env.alertMessage = "无法进入私密库：\(error.localizedDescription)"
                    }
                }
                .environmentObject(env)
            case .pureLibroProgress:
                if let url = incomingProgressURL {
                    PureLibroPickBookProgressSheet(progressURL: url)
                        .environmentObject(env)
                }
            }
        }

        .overlay {
            if showOnboarding {
                OnboardingView {
                    hasSeenOnboarding = true
                    withAnimation(.easeOut(duration: 0.22)) {
                        showOnboarding = false
                    }
                }
                .transition(.opacity)
                .zIndex(100)
            }
        }
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-uiTestOnboarding") {
                showOnboarding = true
            } else if args.contains("-uiTestReset") || args.contains("-uiTestSeed") {
                hasSeenOnboarding = true
            } else if !hasSeenOnboarding {
                showOnboarding = true
            }
        }
        .fullScreenCover(item: $readerRoute) { route in
            ReaderContainerView(
                bookId: route.bookId,
                initialLocator: route.locator,
                onDismiss: {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { readerRoute = nil }
                }
            )
            .environmentObject(env)
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: supportedBookTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                if urls.contains(where: { $0.pathExtension.lowercased() == "lrbook" }) {
                    if urls.count == 1, let url = urls.first { openTransfer(url) }
                    else { env.alertMessage = "请每次单独选择一个阅读存档。" }
                } else { env.importFiles(urls) }
            case let .failure(error):
                if (error as NSError).code != NSUserCancelledError {
                    env.alertMessage = "选择文件失败：\(error.localizedDescription)"
                }
            }
        }
        #if DEBUG
        .onChange(of: env.books.count, initial: true) { _, count in
            let args = ProcessInfo.processInfo.arguments
            guard count == 3, args.contains("-uiTestTransfer"), args.contains("-uiTestReset"),
                  args.contains("-uiTestSeed"), let book = env.books.first(where: { $0.format == .txt })
            else { return }
            Task {
                do {
                    let anchor = ReadingLocator.txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0))
                    try env.database.saveProgress(bookId: book.id, locator: anchor, progression: 0)
                    let sample = try await env.exportSelection([.init(book: book, mode: .dataOnly, progress: true)])
                    transferFixture = sample
                    openTransfer(sample.url)
                } catch { env.alertMessage = error.localizedDescription }
            }
        }
        #endif
        .onOpenURL { url in
            let ext = url.pathExtension.lowercased()
            if ext == "lrbook" {
                openTransfer(url)
            } else if ["lrbackup", "lrvault"].contains(ext) {
                guard activeSheet == nil, readerRoute == nil, !showImportPicker, !env.isLibraryBusy else {
                    env.alertMessage = "请在书架空闲时重新打开备份。"
                    return
                }
                incomingBackup = url
                activeSheet = .settings
            } else if let copied = copyIfReadProgress(url) {
                guard activeSheet == nil, !showImportPicker, !env.isLibraryBusy else {
                    try? FileManager.default.removeItem(at: copied)
                    env.alertMessage = "请在书架空闲时重新导入进度文件。"
                    return
                }
                readerRoute = nil
                incomingProgressURL = copied
                activeSheet = .pureLibroProgress
            } else {
                env.handleIncomingURL(url)
            }
        }
        .task(id: canPresentNotes) {
            guard canPresentNotes else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if canPresentNotes {
                noteIDs = env.noteQueue
                env.noteQueue.removeAll()
                activeSheet = .importNotes
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .inactive:
                handlePrivateVaultWillResignActive()
            case .background:
                handlePrivateVaultWillResignActive()
                if env.isPrivateMode && privateBackgroundedAt == nil { privateBackgroundedAt = Date() }
            case .active:
                handlePrivateVaultDidBecomeActive()
            @unknown default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            handlePrivateVaultWillResignActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            handlePrivateVaultDidBecomeActive()
        }
        .onChange(of: env.isPrivateMode) { _, isPrivate in
            if isPrivate && env.pendingVaultRestoreURL != nil {
                selectedTab = .settings
                return
            }
            selectedTab = .library
            if !isPrivate {
                readerRoute = nil
                activeSheet = nil
                noteIDs = []
                privateBackgroundedAt = nil
                if !returningFromTimeout { PrivacyShieldWindowManager.shared.hide() }
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { env.alertMessage != nil && readerRoute == nil && activeSheet == nil && !showImportPicker },
                set: { if !$0 { env.alertMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                env.alertMessage = nil
            }
        } message: {
            Text(env.alertMessage ?? "")
        }
    }

    private var canPresentNotes: Bool {
        !env.noteQueue.isEmpty && activeSheet == nil && readerRoute == nil && !showImportPicker &&
        !showOnboarding && !env.isLibraryBusy && env.alertMessage == nil && scenePhase == .active && !returningFromTimeout
    }

    private func copyIfReadProgress(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard PureLibroImportService.looksLikeReadProgressFile(url: url) else { return nil }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("incoming-readProgress-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: url, to: tempURL)
            return tempURL
        } catch {
            return nil
        }
    }

    private func openTransfer(_ url: URL) {
        guard activeSheet == nil, readerRoute == nil, !env.isPrivateMode, !env.isLibraryBusy else {
            env.alertMessage = "请在普通书架空闲时单独打开阅读存档。"
            return
        }
        incomingTransfer = url
        activeSheet = .transfer
    }

    private func handlePrivateVaultWillResignActive() {
        guard env.isPrivateMode else { return }
        PrivacyShieldWindowManager.shared.show()
        env.privateVaultWillResignActive()
    }

    private func handlePrivateVaultDidBecomeActive() {
        guard !returningFromTimeout else { return }
        if let backgroundedAt = privateBackgroundedAt {
            privateBackgroundedAt = nil
            if env.isPrivateMode,
               VaultAutoLockPolicy.shouldLock(backgroundedAt: backgroundedAt, now: Date(),
                   timeout: TimeInterval(VaultAutoLockPolicy.choices.contains(vaultTimeout) ? vaultTimeout : 60))
            {
                returningFromTimeout = true
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    readerRoute = nil
                    activeSheet = nil
                    showImportPicker = false
                    env.lockPrivateVault()
                }
                Task { @MainActor in
                    // Keep the window opaque during full-screen dismissal, including nested sheets.
                    try? await Task.sleep(for: .milliseconds(450))
                    returningFromTimeout = false
                    PrivacyShieldWindowManager.shared.hide()
                    if promptOnReturn && UIApplication.shared.applicationState == .active && !env.isPrivateMode {
                        activeSheet = .vaultGate
                    }
                }
                return
            }
        }
        PrivacyShieldWindowManager.shared.hide()
    }
}
