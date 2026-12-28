import SwiftUI
import UIKit

@MainActor
private final class ReaderScrollClock: NSObject {
    private var link: CADisplayLink?
    private var previous: CFTimeInterval?
    private var advance: ((CGFloat) -> Void)?

    func start(_ advance: @escaping (CGFloat) -> Void) {
        stop()
        self.advance = advance
        let display = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link = display
        display.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ display: CADisplayLink) {
        let now = display.targetTimestamp
        let elapsed = now - (previous ?? display.timestamp)
        previous = now
        if elapsed > 0 { advance?(CGFloat(min(elapsed, 1.0 / 20))) }
    }

    func stop() {
        link?.invalidate()
        link = nil
        advance = nil
        previous = nil
    }
}

enum ReaderPanel: String, Identifiable {
    case toc
    case notes
    case search
    case appearance
    case txtRules

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toc: return "目录"
        case .notes: return "书签与笔记"
        case .search: return "搜索本书"
        case .appearance: return "阅读外观"
        case .txtRules: return "TXT 分章与净化"
        }
    }
}

struct SelectionDraft: Identifiable {
    let id = UUID()
    let selection: ReaderTextSelection
}

enum ReaderPullDownBookmarkPolicy {
    /// 触发书签切换所需的最小下拉距离（pt）。
    static let toggleThreshold: CGFloat = 56
    /// 允许的最大横向偏移（pt），超过后取消本次切换。
    static let toggleHorizontalTolerance: CGFloat = 72

    static func accepts(start: CGPoint, size: CGSize, velocity: CGPoint, scrolling: Bool) -> Bool {
        guard start.x > ReaderBrightnessPolicy.edgeWidth,
              start.x < size.width,
              start.y >= 0,
              start.y < size.height * 0.45 else { return false }
        if scrolling && start.y > 140 { return false }
        return velocity.y > 120 && velocity.y > abs(velocity.x) * 1.5
    }

    static func shouldToggle(translation: CGSize) -> Bool {
        translation.height >= toggleThreshold && abs(translation.width) <= toggleHorizontalTolerance
    }
}

enum ReaderSwipeDismissPolicy {
    static func accepts(start: CGPoint, size: CGSize, velocity: CGPoint, scrolling: Bool) -> Bool {
        start.x > ReaderBrightnessPolicy.edgeWidth && start.x < size.width
            && start.y >= size.height / 2 && start.y < size.height
            && (!scrolling || start.y >= size.height - 86)
            && -velocity.y > abs(velocity.x) * 1.5
    }

    static func shouldDismiss(translation: CGSize) -> Bool {
        translation.height <= -80
            && abs(translation.width) <= 90
            && abs(translation.height) > abs(translation.width) * 1.5
    }
}

struct ReaderContainerView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase
    let bookId: String
    let initialLocator: ReadingLocator?
    let onDismiss: () -> Void

    @StateObject private var center = ReaderCommandCenter()
    @State private var resolvedLocator: ReadingLocator?
    @State private var txtIndex: TXTBlockIndex?
    @State private var activeChapterConfig = TXTChapterRuleConfig.default
    @State private var txtChapters: [TXTChapter] = []
    @State private var preparedFileName: String?
    @State private var readerFileURL: URL?
    @State private var didPrepare = false
    @State private var didMarkOpened = false
    @State private var exitMotion = ReaderExitMotion()
    @State private var closeRequested = false
    @State private var chromeVisible = true
    @State private var panel: ReaderPanel?
    @State private var selectionDraft: SelectionDraft?
    @State private var previousIdleTimerDisabled: Bool?
    @State private var activeTimer = ActiveReadingTimer()
    @State private var readingSessionUnits: Double = 0
    @State private var lastSessionProgress: Double?
    @State private var startedFinished = false
    @State private var sessionWasPrivate = false
    @State private var didRecordReadingSession = false
    @State private var isAutoTurning = false
    @State private var scrollClock = ReaderScrollClock()
    @State private var autoTurnTask: Task<Void, Never>?
    @State private var bookmarkToast: String?
    @State private var bookmarkToastTask: Task<Void, Never>?
    @State private var cachedCustomThemeImage: UIImage?
    @State private var showCompletionOverlay = false
    @State private var hasReachedBookEnd = false
    @State private var sessionStartedAt: Date = Date()
    @State private var isScrubbingProgress = false
    @State private var scrubValue: Double = 0

    private var book: Book? {
        env.books.first(where: { $0.id == bookId })
    }

    private var immersiveArtwork: Bool {
        book?.format == .epub && center.epubShowsArtwork
    }

    var body: some View {
        ZStack {
            (env.activeCustomTheme?.swiftUIBackground ?? env.preferences.theme.swiftUIBackground)
                .ignoresSafeArea()
            if let custom = env.activeCustomTheme,
               let img = cachedCustomThemeImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .opacity(custom.backgroundImageOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if let book {
                if didPrepare, preparedFileName == book.fileName {
                    readerContent(for: book)
                        .id(book.fileName)
                        .ignoresSafeArea()
                    HStack(spacing: 0) {
                        ReaderBrightnessEdgeControl()
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("正在打开…")
                        .tint(env.preferences.theme.swiftUIText)
                        .foregroundStyle(env.preferences.theme.swiftUISecondary)
                }

                let usesEmbeddedStatusChrome = book.format == .txt && env.preferences.pageTurnMode != .verticalScroll
                if !chromeVisible && didPrepare && !immersiveArtwork && !usesEmbeddedStatusChrome {
                    ReaderStatusOverlay(
                        title: center.currentTitle.isEmpty ? book.title : center.currentTitle,
                        progression: center.progression,
                        textColor: env.activeCustomTheme?.swiftUISecondary ?? env.preferences.theme.swiftUISecondary,
                        horizontalPadding: CGFloat(env.preferences.horizontalPadding),
                        sectionPage: book.format == .epub && env.preferences.pageTurnMode != .verticalScroll ? center.epubSectionPage : nil,
                        showHeader: env.preferences.showReaderHeader,
                        showFooter: env.preferences.showReaderFooter
                    )
                }

                if isAutoTurning && !chromeVisible && didPrepare {
                    autoTurnFloatingBar(theme: env.preferences.theme)
                }

                if let toast = bookmarkToast {
                    VStack {
                        Label(toast, systemImage: toast.contains("移除") ? "bookmark.slash" : "bookmark.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(env.preferences.theme.swiftUIText)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(env.preferences.theme.swiftUIBackground.opacity(0.96), in: Capsule())
                            .overlay(Capsule().stroke(env.preferences.theme.swiftUIText.opacity(0.14), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                            .padding(.top, 16)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if chromeVisible && !showCompletionOverlay {
                    chrome(for: book)
                        .transition(.opacity)
                }

                if showCompletionOverlay {
                    completionOverlay(for: book)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            } else {
                missingBookView
            }

            if env.preferences.nightDimOpacity > 0.005 {
                let tint = env.preferences.nightWarmFilter
                    ? Color(red: 0.16, green: 0.09, blue: 0.03)
                    : Color.black
                tint
                    .opacity(min(max(env.preferences.nightDimOpacity, 0), 0.65))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .statusBarHidden(immersiveArtwork && !chromeVisible)
        .persistentSystemOverlays(immersiveArtwork && !chromeVisible ? .hidden : .automatic)
        .modifier(ReaderExitEffect(
            motion: exitMotion,
            enabled: didPrepare && panel == nil && selectionDraft == nil && book != nil,
            scrolling: book?.format == .pdf || env.preferences.pageTurnMode == .verticalScroll,
            closeRequested: closeRequested,
            onDismiss: onDismiss
        ))
        .modifier(ReaderPullDownBookmarkModifier(
            enabled: didPrepare && panel == nil && selectionDraft == nil && book != nil && !chromeVisible,
            scrolling: book?.format == .pdf || env.preferences.pageTurnMode == .verticalScroll,
            isBookmarked: currentBookmark != nil,
            onToggleBookmark: {
                let added = toggleBookmarkWithFeedback()
                if let added {
                    showBookmarkToast(added ? "已添加书签" : "已移除书签")
                }
            }
        ))
        .presentationBackground(.clear)
        .task(id: book?.fileName) {
            await prepare()
        }
        .task(id: env.activeCustomTheme?.backgroundImageName) {
            if let custom = env.activeCustomTheme,
               let url = env.themeBackgroundImageURL(for: custom) {
                cachedCustomThemeImage = UIImage(contentsOfFile: url.path)
            } else {
                cachedCustomThemeImage = nil
            }
        }
        .onChange(of: env.rulesRevision) { _, _ in
            guard book?.format == .txt else { return }
            activeChapterConfig = env.chapterConfig(for: bookId)
            txtChapters = (try? env.database.chapters(bookId: bookId)) ?? txtChapters
        }
        .onChange(of: env.annotationRevision) { _, _ in
            reloadAnnotations()
        }
        .onChange(of: env.preferences.readerOrientation) { _, pref in
            ReaderOrientationManager.shared.apply(readerPreference: pref)
        }
        .onChange(of: panel) { _, newValue in
            if newValue != nil {
                stopAutoTurn()
                env.flushTXTProgress()
            }
        }
        .onChange(of: selectionDraft?.id) { _, newValue in
            if newValue != nil { stopAutoTurn() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                stopAutoTurn()
                env.flushTXTProgress()
                activeTimer.pause()
            } else if didPrepare, !didRecordReadingSession {
                activeTimer.startOrResume()
            }
        }
        .onChange(of: closeRequested) { _, closing in
            if closing { stopAutoTurn() }
        }
        .sheet(item: $panel) { selectedPanel in
            if let book {
                ReaderPanelSheet(panel: selectedPanel, book: book, center: center)
                    .environmentObject(env)
            }
        }
        .sheet(item: $selectionDraft) { draft in
            HighlightEditorView(selection: draft.selection, existing: nil, bookId: bookId)
                .environmentObject(env)
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { env.alertMessage != nil && panel == nil && selectionDraft == nil },
                set: { if !$0 { env.alertMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) {
                env.alertMessage = nil
            }
        } message: {
            Text(env.alertMessage ?? "")
        }
        .preferredColorScheme((env.activeCustomTheme?.isDarkBackground ?? (env.preferences.theme == .dark)) ? .dark : nil)
        .onAppear {
            ReaderOrientationManager.shared.apply(readerPreference: env.preferences.readerOrientation)
        }
        .onDisappear {
            bookmarkToastTask?.cancel()
            bookmarkToastTask = nil
            stopAutoTurn()
            ReaderOrientationManager.shared.restoreDefault()
            finishReadingSession()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func readerContent(for book: Book) -> some View {
        if let fileURL = readerFileURL {
            switch book.format {
            case .txt:
                TXTReaderView(
                    exitMotion: exitMotion,
                    fileURL: fileURL,
                    chapters: txtChapters,
                    blockIndex: txtIndex,
                    initialLocator: resolvedLocator,
                    preferences: env.preferences,
                    center: center,
                    chapterConfig: activeChapterConfig,
                    renderRules: env.effectiveRenderRules(for: bookId),
                    fontManager: env.fontManager,
                    customTheme: env.activeCustomTheme,
                    customThemeImage: cachedCustomThemeImage,
                    onProgress: { locator, fraction, title, excerpt in
                        guard self.book?.fileName == book.fileName else { return }
                        handleProgress(locator, fraction, title, excerpt)
                    },
                    onSelection: { selection in
                        guard self.book?.fileName == book.fileName else { return }
                        selectionDraft = SelectionDraft(selection: selection)
                    },
                    onToggleChrome: toggleChrome,
                    bookTitle: book.title,
                    chromeVisible: chromeVisible
                )
            case .pdf:
                PDFReaderView(
                    fileURL: fileURL,
                    initialLocator: resolvedLocator,
                    preferences: env.preferences,
                    center: center,
                    fontManager: env.fontManager,
                    customTheme: env.activeCustomTheme,
                    onProgress: handleProgress,
                    onSelection: { selection in
                        selectionDraft = SelectionDraft(selection: selection)
                    },
                    onToggleChrome: toggleChrome
                )
                .safeAreaPadding(.top, env.preferences.showReaderHeader ? 28 : 0)
                .safeAreaPadding(.bottom, env.preferences.showReaderFooter ? 24 : 0)
            case .epub:
                EPUBReaderView(
                    fileURL: fileURL,
                    initialLocator: resolvedLocator,
                    preferences: env.preferences,
                    center: center,
                    fontManager: env.fontManager,
                    onProgress: handleProgress,
                    onSelection: { selection in
                        selectionDraft = SelectionDraft(selection: selection)
                    },
                    onToggleChrome: toggleChrome
                )
                // Readium reserves status rows per spread so artwork stays edge to edge.
            }
        } else {
            ProgressView("正在准备文件…")
                .tint(env.preferences.theme.swiftUIText)
                .foregroundStyle(env.preferences.theme.swiftUISecondary)
        }
    }

    private func prepare() async {
        guard let book, preparedFileName != book.fileName else { return }
        if didPrepare {
            stopAutoTurn()
            resolvedLocator = nil
            lastSessionProgress = nil
            hasReachedBookEnd = false
        }
        do {
            readerFileURL = try await env.prepareReaderFile(for: book)
        } catch is CancellationError { return }
        catch TXTRevisionError.expired { return }
        catch {
            env.alertMessage = "打开书籍失败：\(error.localizedDescription)"
            return
        }
        if !didPrepare, let initialLocator {
            resolvedLocator = initialLocator
        } else if let saved = try? env.database.loadProgress(bookId: bookId) {
            resolvedLocator = saved.locator
        }
        if book.format == .txt {
            let owner = env.database
            activeChapterConfig = env.chapterConfig(for: bookId)
            txtChapters = (try? owner.chapters(bookId: bookId)) ?? []
            guard let url = readerFileURL else { return }
            txtIndex = await env.prepareTXTIndex(for: book, url: url, chapters: txtChapters)
            guard !Task.isCancelled, owner === env.database, self.book?.fileHash == book.fileHash else { return }
        }
        reloadAnnotations()
        if !didMarkOpened {
            didMarkOpened = true
            env.markOpened(book)
        }
        center.onReachBookEnd = { [weak center] in
            guard !showCompletionOverlay else { return }
            hasReachedBookEnd = true
            stopAutoTurn()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                showCompletionOverlay = true
            }
            _ = center
        }
        preparedFileName = book.fileName
        if !didRecordReadingSession, !didPrepare {
            startedFinished = book.progression >= 1 || (book.txtAppendStartUTF16 == nil && book.progression >= 0.999)
            sessionWasPrivate = env.isPrivateMode
            sessionStartedAt = Date()
            if scenePhase == .active {
                activeTimer.startOrResume()
            }
        }
        didPrepare = true
    }

    private func reloadAnnotations() {
        center.bookmarks = env.bookmarks(for: bookId)
        center.highlights = env.highlights(for: bookId)
    }

    private func handleProgress(_ locator: ReadingLocator, _ progression: Double, _ title: String, _ excerpt: String) {
        guard sessionWasPrivate == env.isPrivateMode, book != nil else { return }
        if case .txt = locator, scenePhase == .active, !didRecordReadingSession {
            env.queueTXTProgress(bookId: bookId, locator: locator, value: progression)
        } else {
            env.flushTXTProgress()
            env.saveProgress(bookId: bookId, locator: locator, progression: progression)
        }
        if scenePhase == .active {
            activeTimer.recordInteraction()
        }
        if let last = lastSessionProgress, progression > last {
            readingSessionUnits += (progression - last) * 300.0
        }
        lastSessionProgress = progression
    }

    private func finishReadingSession() {
        env.flushTXTProgress()
        guard !didRecordReadingSession else { return }
        didRecordReadingSession = true
        guard didPrepare else { return }
        let duration = activeTimer.finish()
        let units = max(0, Int(readingSessionUnits.rounded()))
        let completed = hasReachedBookEnd || center.progression >= 1 || (book?.txtAppendStartUTF16 == nil && center.progression >= 0.999)
        guard duration > 0 || units > 0 || completed else { return }
        env.recordReadingSession(
            bookId: bookId,
            durationSeconds: duration,
            units: units,
            completed: completed && !(sessionWasPrivate && startedFinished),
            privateBook: sessionWasPrivate,
            active: activeTimer.activeIntervals
        )
    }

    private func toggleChrome() {
        if !chromeVisible && isAutoTurning {
            stopAutoTurn()
        }
        withAnimation(.easeInOut(duration: 0.18)) {
            chromeVisible.toggle()
        }
    }

    private func toggleAutoTurn() {
        if isAutoTurning {
            stopAutoTurn()
        } else {
            startAutoTurn()
        }
    }

    private var isContinuousScrollMode: Bool {
        guard let book else { return false }
        if book.format == .txt { return env.preferences.pageTurnMode == .verticalScroll }
        if book.format == .pdf {
            return env.preferences.pdfDisplayLayoutMode == .fitWidthScroll
                || env.preferences.pdfDisplayLayoutMode == .continuousVertical
        }
        return false
    }

    private func startAutoTurn() {
        scrollClock.stop()
        autoTurnTask?.cancel()
        if previousIdleTimerDisabled == nil {
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        UIApplication.shared.isIdleTimerDisabled = true
        isAutoTurning = true
        withAnimation(.easeInOut(duration: 0.18)) {
            chromeVisible = false
        }
        if isContinuousScrollMode {
            scrollClock.start { elapsed in
                let speed = min(max(env.preferences.autoScrollSpeed, 12), 140)
                if !center.smoothScroll(by: CGFloat(speed) * elapsed) { stopAutoTurn() }
            }
        } else {
            autoTurnTask = Task { @MainActor in
                while !Task.isCancelled {
                    let interval = min(max(env.preferences.autoTurnIntervalSeconds, 2), 60)
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled else { break }
                    let moved = center.stepPage(by: 1)
                    if !moved {
                        stopAutoTurn()
                        break
                    }
                }
                autoTurnTask = nil
            }
        }
    }

    private func stopAutoTurn() {
        scrollClock.stop()
        autoTurnTask?.cancel()
        autoTurnTask = nil
        isAutoTurning = false
        if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            self.previousIdleTimerDisabled = nil
        }
    }

    private func adjustAutoTurnInterval(by delta: Double) {
        var next = env.preferences
        if isContinuousScrollMode {
            next.autoScrollSpeed = min(max(next.autoScrollSpeed + delta * 6, 12), 140)
        } else {
            next.autoTurnIntervalSeconds = min(max(next.autoTurnIntervalSeconds + delta, 2), 60)
        }
        env.preferences = next.clamped()
    }

    private func autoTurnFloatingBar(theme: ReaderTheme) -> some View {
        VStack {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button {
                    adjustAutoTurnInterval(by: -1)
                } label: {
                    Image(systemName: "minus")
                        .font(.caption.weight(.bold))
                        .frame(width: 26, height: 26)
                }
                .accessibilityLabel(isContinuousScrollMode ? "减慢滚屏" : "加快翻页")

                Text(
                    isContinuousScrollMode
                        ? "\(Int(env.preferences.autoScrollSpeed.rounded())) pt/s"
                        : "\(Int(env.preferences.autoTurnIntervalSeconds.rounded()))秒/页"
                )
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()

                Button {
                    adjustAutoTurnInterval(by: 1)
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .frame(width: 26, height: 26)
                }
                .accessibilityLabel(isContinuousScrollMode ? "加快滚屏" : "放慢翻页")

                Divider().frame(height: 14)

                Button {
                    stopAutoTurn()
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.caption.weight(.bold))
                        .frame(width: 26, height: 26)
                }
                .accessibilityLabel("暂停自动翻页")
                .accessibilityIdentifier("reader-autoturn-pause")
            }
            .foregroundStyle(theme.swiftUIText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.swiftUIBackground.opacity(0.94), in: Capsule())
            .overlay(Capsule().stroke(theme.swiftUIText.opacity(0.12), lineWidth: 0.5))
            .padding(.bottom, 34)
        }
    }

    // MARK: - Chrome

    private func chrome(for book: Book) -> some View {
        let theme = env.preferences.theme
        let hasBookmark = currentBookmark != nil
        let clampedProgression = min(max(center.progression, 0), 1)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                chromeIconButton(
                    systemName: "xmark",
                    theme: theme,
                    accessibility: "关闭阅读",
                    identifier: "reader-close"
                ) {
                    closeRequested = true
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.headline)
                        .foregroundStyle(theme.swiftUIText)
                        .lineLimit(1)
                    Text(center.currentTitle.isEmpty ? book.author : center.currentTitle)
                        .font(.caption)
                        .foregroundStyle(theme.swiftUISecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(Int((clampedProgression * 100).rounded()))%")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(theme.swiftUIText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.swiftUIText.opacity(0.08), in: Capsule())
                    .fixedSize()
                    .accessibilityIdentifier("reader-progress-label")
                chromeIconButton(
                    systemName: hasBookmark ? "bookmark.fill" : "bookmark",
                    theme: theme,
                    accessibility: hasBookmark ? "移除书签" : "添加书签",
                    identifier: "reader-bookmark"
                ) {
                    toggleBookmark()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.swiftUIBackground)
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    ZStack(alignment: .bottomLeading) {
                        Rectangle()
                            .fill(theme.swiftUIText.opacity(0.08))
                            .frame(width: proxy.size.width, height: 0.5)
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: proxy.size.width * clampedProgression, height: 2)
                    }
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }

            Spacer(minLength: 0)

            if book.format == .epub, center.epubReturnLocation != nil, !isScrubbingProgress {
                Button {
                    center.returnFromEPUBJump?()
                } label: {
                    Label("返回跳转前", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .accessibilityIdentifier("reader-epub-return")
            }

            if immersiveArtwork {
                Picker("插图显示", selection: $center.epubArtworkFill) {
                    Text("铺满屏幕").tag(true)
                    Text("看全图").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 224)
                .padding(6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                .padding(.bottom, 12)
                .accessibilityIdentifier("reader-artwork-fit")
            }

            if isScrubbingProgress {
                let preview = ReaderChapterScrubber.previewTitle(in: center.toc, progression: scrubValue) ?? book.title
                Text("\(preview) · \(Int((scrubValue * 100).rounded()))%")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(theme.swiftUIText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(theme.swiftUIBackground.opacity(0.96), in: Capsule())
                    .overlay(Capsule().stroke(theme.swiftUIText.opacity(0.14), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }

            HStack(spacing: 10) {
                Button {
                    if let target = ReaderChapterScrubber.adjacentChapter(in: center.toc, progression: center.progression, delta: -1) {
                        center.jump(to: target.locator)
                    } else {
                        center.stepPage(by: -1)
                    }
                } label: {
                    Text("上一章")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.swiftUIText)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reader-prev-chapter")

                Slider(
                    value: Binding(
                        get: { isScrubbingProgress ? scrubValue : clampedProgression },
                        set: { scrubValue = $0 }
                    ),
                    in: 0...1
                ) { editing in
                    if editing {
                        scrubValue = clampedProgression
                        isScrubbingProgress = true
                    } else {
                        isScrubbingProgress = false
                        jumpToProgression(scrubValue, for: book)
                    }
                }
                .tint(Color.accentColor)
                .accessibilityIdentifier("reader-progress-slider")

                Button {
                    if let target = ReaderChapterScrubber.adjacentChapter(in: center.toc, progression: center.progression, delta: 1) {
                        center.jump(to: target.locator)
                    } else {
                        center.stepPage(by: 1)
                    }
                } label: {
                    Text("下一章")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.swiftUIText)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reader-next-chapter")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(theme.swiftUIBackground, in: Capsule())
            .overlay(Capsule().stroke(theme.swiftUIText.opacity(0.09), lineWidth: 0.5))
            .padding(.horizontal, book.format == .txt ? 16 : 22)
            .padding(.bottom, 8)

            HStack(spacing: 4) {
                ReaderToolButton(systemName: "list.bullet", title: "目录", theme: theme, identifier: "reader-tool-toc") {
                    panel = .toc
                }
                ReaderToolButton(systemName: "highlighter", title: "笔记", theme: theme, identifier: "reader-tool-notes") {
                    panel = .notes
                }
                ReaderToolButton(systemName: "magnifyingglass", title: "搜索", theme: theme, identifier: "reader-tool-search") {
                    panel = .search
                }
                ReaderToolButton(systemName: "textformat.size", title: "外观", theme: theme, identifier: "reader-tool-appearance") {
                    panel = .appearance
                }
                ReaderToolButton(
                    systemName: isAutoTurning ? "pause.circle.fill" : "play.circle",
                    title: "自动",
                    theme: theme,
                    identifier: "reader-tool-autoturn"
                ) {
                    toggleAutoTurn()
                }
                if book.format == .txt {
                    ReaderToolButton(systemName: "text.badge.checkmark", title: "规则", theme: theme, identifier: "reader-tool-txt-rules") {
                        panel = .txtRules
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
            .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(theme.swiftUIText.opacity(0.09), lineWidth: 0.5)
            )
            .padding(.horizontal, book.format == .txt ? 16 : 22)
            .padding(.bottom, 28)
        }
    }

    private func chromeIconButton(
        systemName: String,
        theme: ReaderTheme,
        accessibility: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.swiftUIText)
                .frame(width: 38, height: 38)
                .background(theme.swiftUIText.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
        .accessibilityIdentifier(identifier)
    }

    private func toggleBookmark() {
        _ = toggleBookmarkWithFeedback()
    }

    @discardableResult
    private func toggleBookmarkWithFeedback() -> Bool? {
        guard let locator = center.currentLocator else { return nil }
        if let existing = currentBookmark {
            env.deleteBookmark(id: existing.id)
            return false
        } else {
            env.addBookmark(
                bookId: bookId,
                locator: locator,
                title: center.currentTitle,
                excerpt: center.currentExcerpt
            )
            return true
        }
    }

    private func showBookmarkToast(_ text: String) {
        bookmarkToastTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            bookmarkToast = text
        }
        bookmarkToastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                bookmarkToast = nil
            }
        }
    }

    private var currentBookmark: Bookmark? {
        guard let locator = center.currentLocator else { return nil }
        return center.matchingBookmark(at: locator, in: center.bookmarks)
    }

    private func completionOverlay(for book: Book) -> some View {
        let bg = env.activeCustomTheme?.swiftUIBackground ?? env.preferences.theme.swiftUIBackground
        let fg = env.activeCustomTheme?.swiftUIText ?? env.preferences.theme.swiftUIText
        let secondary = env.activeCustomTheme?.swiftUISecondary ?? env.preferences.theme.swiftUISecondary
        let elapsedSeconds = max(0, activeTimer.accumulatedSeconds + (activeTimer.activeSegmentStart.map { Date().timeIntervalSince($0) } ?? 0))
        let durationLabel = ReadingStatsView.durationText(min(elapsedSeconds, max(Date().timeIntervalSince(sessionStartedAt), elapsedSeconds)))
        return ZStack {
            bg.opacity(0.96).ignoresSafeArea()
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(Color.accentColor)
                VStack(spacing: 6) {
                    Text("已读完全书")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(fg)
                    Text(book.title)
                        .font(.headline)
                        .foregroundStyle(fg.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if !book.author.isEmpty {
                        Text(book.author)
                            .font(.subheadline)
                            .foregroundStyle(secondary)
                    }
                }
                HStack(spacing: 20) {
                    completionMetric(title: "本次阅读", value: durationLabel, fg: fg, secondary: secondary)
                    completionMetric(title: "书签", value: "\(center.bookmarks.count)", fg: fg, secondary: secondary)
                    completionMetric(title: "划线", value: "\(center.highlights.count)", fg: fg, secondary: secondary)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 18)
                .background(fg.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                VStack(spacing: 10) {
                    Button {
                        showCompletionOverlay = false
                        finishReadingSession()
                        onDismiss()
                    } label: {
                        Text("返回书架")
                            .font(.headline)
                            .frame(maxWidth: 260)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("completion-back-shelf")

                    HStack(spacing: 12) {
                        Button {
                            showCompletionOverlay = false
                            panel = .notes
                        } label: {
                            Label("本书笔记", systemImage: "highlighter")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(fg)
                        .accessibilityIdentifier("completion-open-notes")

                        Button {
                            showCompletionOverlay = false
                            hasReachedBookEnd = false
                            restartBook(book)
                        } label: {
                            Label("从头再读", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(fg)
                        .accessibilityIdentifier("completion-restart")
                    }

                    Button("留在最后一页") {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showCompletionOverlay = false
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(secondary)
                    .padding(.top, 4)
                    .accessibilityIdentifier("completion-stay")
                }
                Spacer(minLength: 0)
            }
            .padding(28)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader-completion-overlay")
    }

    private func completionMetric(title: String, value: String, fg: Color, secondary: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(fg)
            Text(title)
                .font(.caption2)
                .foregroundStyle(secondary)
        }
    }

    private func jumpToProgression(_ fraction: Double, for book: Book) {
        let clamped = min(max(fraction, 0), 1)
        if center.jumpToProgressionHandler != nil {
            center.jump(toProgression: clamped)
            return
        }
        if let idx = ReaderChapterScrubber.currentChapterIndex(in: center.toc, progression: clamped),
           center.toc.indices.contains(idx) {
            center.jump(to: center.toc[idx].locator)
            return
        }
        switch book.format {
        case .txt:
            let approx = Int(Double(max(book.fileSize, 1)) * clamped / 3.0)
            center.jump(to: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: clamped, absoluteUTF16: approx)))
        case .pdf:
            break
        case .epub:
            break
        }
    }

    private func restartBook(_ book: Book) {
        switch book.format {
        case .txt:
            center.jump(to: .txt(TXTLocator(chapterIndex: 0, utf16Offset: 0, progression: 0, absoluteUTF16: 0)))
        case .pdf:
            center.jump(to: .pdf(PDFLocator(pageIndex: 0, progression: 0)))
        case .epub:
            if let first = center.toc.first {
                center.jump(to: first.locator)
            } else {
                env.resetProgress(bookId: book.id)
            }
        }
    }

    private var missingBookView: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("这本书已不在书库中")
                .font(.headline)
            Button("返回书架", action: onDismiss)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// 顶部下拉书签指示条：纯 UIKit 胶囊视图，只负责视觉反馈，不拦截触摸也不进入无障碍树。
@MainActor
private final class ReaderPullDownBookmarkIndicator: UIView {
    private static let idleBackgroundColor = UIColor.secondarySystemBackground
    private static let idleTextColor = UIColor.label
    private static let idleIconColor = UIColor.secondaryLabel
    private static let addHighlightColor = UIColor.systemOrange
    private static let removeHighlightColor = UIColor.systemRed

    private let capsuleView = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    private let capsuleHeight: CGFloat = 40
    private let horizontalPadding: CGFloat = 14
    private let iconSize: CGFloat = 18
    private let iconSpacing: CGFloat = 7
    private let minCapsuleWidth: CGFloat = 148

    private var isBookmarked = false
    private var isArmed = false
    private var capsuleSize = CGSize(width: 148, height: 40)
    /// 隐藏状态下的胶囊中心 y：胶囊底边紧贴宿主 safeAreaInsets.top 上方。
    private var dockedCenterY: CGFloat = 0
    /// 下拉到阈值时的最大下移距离。
    private var maxPullOffset: CGFloat = 52

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureSubviews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureSubviews() {
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]

        capsuleView.isUserInteractionEnabled = false
        capsuleView.isAccessibilityElement = false
        capsuleView.accessibilityElementsHidden = true
        capsuleView.backgroundColor = Self.idleBackgroundColor
        capsuleView.layer.cornerCurve = .continuous
        capsuleView.layer.cornerRadius = capsuleHeight / 2
        capsuleView.layer.shadowColor = UIColor.black.cgColor
        capsuleView.layer.shadowOpacity = 0.16
        capsuleView.layer.shadowRadius = 9
        capsuleView.layer.shadowOffset = CGSize(width: 0, height: 4)
        addSubview(capsuleView)

        iconView.isUserInteractionEnabled = false
        iconView.isAccessibilityElement = false
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Self.idleIconColor
        capsuleView.addSubview(iconView)

        titleLabel.isUserInteractionEnabled = false
        titleLabel.isAccessibilityElement = false
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textAlignment = .center
        titleLabel.textColor = Self.idleTextColor
        titleLabel.numberOfLines = 1
        capsuleView.addSubview(titleLabel)

        alpha = 0
        isHidden = true
    }

    /// 下拉开始：把指示条停靠在宿主安全区顶部上方并保持透明隐藏。
    func prepare(in host: UIView, isBookmarked: Bool) {
        self.isBookmarked = isBookmarked
        isArmed = false
        frame = host.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        capsuleView.transform = .identity
        iconView.transform = .identity
        refreshContent()
        dockedCenterY = host.safeAreaInsets.top - capsuleSize.height / 2
        maxPullOffset = capsuleSize.height + 12
        capsuleView.center = CGPoint(x: bounds.midX, y: dockedCenterY)
        alpha = 0
        isHidden = true
    }

    /// 切换阈值状态：越界时高亮变色、切换文案并弹性放大；退回时还原。
    func setArmed(_ armed: Bool, animated: Bool) {
        guard isArmed != armed else { return }
        isArmed = armed
        refreshContent()
        capsuleView.center.x = bounds.midX
        let targetTransform = armed ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
        if animated {
            UIView.animate(
                springDuration: 0.24,
                bounce: 0.28,
                initialSpringVelocity: 0.6,
                delay: 0,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                self.capsuleView.transform = targetTransform
            }
        } else {
            capsuleView.transform = targetTransform
        }
    }

    /// 拖拽过程中书签状态变化时同步文案与图标，不打断当前位移。
    func setBookmarked(_ bookmarked: Bool) {
        guard isBookmarked != bookmarked else { return }
        isBookmarked = bookmarked
        refreshContent()
        capsuleView.center.x = bounds.midX
    }

    /// 按宿主坐标下的下拉位移更新跟手位置、渐显与图标旋转缩放。
    func update(translation: CGSize, in host: UIView) {
        dockedCenterY = host.safeAreaInsets.top - capsuleSize.height / 2
        let threshold = ReaderPullDownBookmarkPolicy.toggleThreshold
        let pull = max(0, translation.height)
        let progress = min(max(pull / threshold, 0), 1)
        // smoothstep 缓动使起步柔和、接近阈值时自然收敛。
        let eased = progress * progress * (3 - 2 * progress)
        // 超过阈值后继续按阻尼系数小幅跟手，避免指示条被拉得过远。
        let overshoot = min(max(pull - threshold, 0) * 0.16, 8)
        let offset = maxPullOffset * eased + overshoot
        alpha = min(max(pull / (threshold * 0.6), 0), 1)
        capsuleView.center = CGPoint(x: bounds.midX, y: dockedCenterY + offset)
        let iconScale = 1 + 0.14 * progress
        iconView.transform = CGAffineTransform(rotationAngle: -0.3 * progress)
            .scaledBy(x: iconScale, y: iconScale)
        isHidden = alpha <= 0
    }

    /// 松手或取消后弹性收回安全区顶部并淡出。
    func retract(completion: @escaping () -> Void) {
        let targetCenter = CGPoint(x: bounds.midX, y: dockedCenterY)
        UIView.animate(
            springDuration: 0.3,
            bounce: 0.2,
            initialSpringVelocity: 0.4,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) { [weak self] in
            guard let self else { return }
            self.capsuleView.center = targetCenter
            self.capsuleView.transform = .identity
            self.iconView.transform = .identity
            self.alpha = 0
        } completion: { [weak self] _ in
            guard self != nil else { return }
            completion()
        }
    }

    /// 立即取消进行中的动画（移出层级前调用）。
    func cancelAnimations() {
        layer.removeAllAnimations()
        capsuleView.layer.removeAllAnimations()
        iconView.layer.removeAllAnimations()
        titleLabel.layer.removeAllAnimations()
    }

    /// 刷新文案、配色、图标与胶囊尺寸。
    private func refreshContent() {
        applyCopyAndColors()
        let textWidth = ceil(titleLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: capsuleHeight)).width)
        let contentWidth = iconSize + iconSpacing + textWidth
        let width = max(minCapsuleWidth, contentWidth + horizontalPadding * 2)
        capsuleSize = CGSize(width: width, height: capsuleHeight)
        capsuleView.bounds = CGRect(origin: .zero, size: capsuleSize)
        capsuleView.layer.cornerRadius = capsuleSize.height / 2
        let contentStartX = (capsuleSize.width - contentWidth) / 2
        iconView.frame = CGRect(x: contentStartX, y: (capsuleHeight - iconSize) / 2, width: iconSize, height: iconSize)
        titleLabel.frame = CGRect(x: contentStartX + iconSize + iconSpacing, y: 0, width: textWidth, height: capsuleHeight)
    }

    private func applyCopyAndColors() {
        if isArmed {
            titleLabel.text = isBookmarked ? "松手移除书签" : "松手添加书签"
            capsuleView.backgroundColor = isBookmarked ? Self.removeHighlightColor : Self.addHighlightColor
            titleLabel.textColor = .white
            iconView.tintColor = .white
        } else {
            titleLabel.text = isBookmarked ? "下拉移除书签" : "下拉添加书签"
            capsuleView.backgroundColor = Self.idleBackgroundColor
            titleLabel.textColor = Self.idleTextColor
            iconView.tintColor = Self.idleIconColor
        }
        let symbolName = (isArmed || isBookmarked) ? "bookmark.fill" : "bookmark"
        let configuration = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        iconView.image = UIImage(systemName: symbolName, withConfiguration: configuration)
    }
}

private struct ReaderPullDownBookmarkModifier: ViewModifier {
    let enabled: Bool
    let scrolling: Bool
    let isBookmarked: Bool
    let onToggleBookmark: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.background {
            ReaderPullDownPan(
                active: enabled && scenePhase == .active,
                scrolling: scrolling,
                isBookmarked: isBookmarked,
                onToggle: onToggleBookmark
            )
        }
    }
}

private struct ReaderPullDownPan: UIViewRepresentable {
    let active: Bool
    let scrolling: Bool
    let isBookmarked: Bool
    let onToggle: () -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.apply(active: active, scrolling: scrolling, isBookmarked: isBookmarked, onToggle: onToggle)
    }

    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.detach()
    }

    @MainActor
    final class Probe: UIView, UIGestureRecognizerDelegate {
        private var active = false
        private var scrolling = false
        private var isBookmarked = false
        private var onToggle: (() -> Void)?

        private let impact = UIImpactFeedbackGenerator(style: .medium)
        private let notification = UINotificationFeedbackGenerator()

        private var indicator: ReaderPullDownBookmarkIndicator?
        private weak var indicatorHost: UIView?
        private var isArmed = false
        private var isTrackingPull = false
        private var animationToken = 0

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            return recognizer
        }()

        func apply(active: Bool, scrolling: Bool, isBookmarked: Bool, onToggle: @escaping () -> Void) {
            self.active = active
            self.scrolling = scrolling
            let bookmarkChanged = self.isBookmarked != isBookmarked
            self.isBookmarked = isBookmarked
            self.onToggle = onToggle
            if bookmarkChanged, isTrackingPull {
                indicator?.setBookmarked(isBookmarked)
            }
            if active {
                if let window, pan.view !== window {
                    detach()
                    window.addGestureRecognizer(pan)
                }
            } else {
                detach()
            }
        }

        func detach() {
            pan.view?.removeGestureRecognizer(pan)
            teardownIndicator()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil {
                detach()
            } else if indicator != nil, pan.view !== newWindow {
                // 窗口切换时立即清理当前拖拽指示，避免残留到旧窗口。
                teardownIndicator()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if active, let window, pan.view !== window {
                detach()
                window.addGestureRecognizer(pan)
            }
        }

        private func hostingRootView() -> UIView? {
            var responder: UIResponder? = self
            while let current = responder {
                if let vc = current as? UIViewController, vc.presentingViewController != nil {
                    return vc.view
                }
                responder = current.next
            }
            return window?.rootViewController?.presentedViewController?.view ?? window?.rootViewController?.view
        }

        private func beginPull() {
            teardownIndicator()
            guard active, let hostView = hostingRootView(), hostView.window != nil else { return }
            isTrackingPull = true
            isArmed = false
            impact.prepare()
            notification.prepare()
            let indicator = ReaderPullDownBookmarkIndicator(frame: .zero)
            indicator.prepare(in: hostView, isBookmarked: isBookmarked)
            hostView.addSubview(indicator)
            hostView.bringSubviewToFront(indicator)
            self.indicator = indicator
            indicatorHost = hostView
        }

        private func updatePull(_ recognizer: UIPanGestureRecognizer) {
            guard active, isTrackingPull, let window,
                  let hostView = hostingRootView(), hostView.window != nil,
                  let indicator, indicatorHost === hostView, indicator.superview === hostView else {
                // 拖拽中宿主或窗口发生变化：安全清理指示条，不执行书签切换。
                teardownIndicator()
                return
            }
            let policyTranslation = recognizer.translation(in: window)
            let armed = ReaderPullDownBookmarkPolicy.shouldToggle(
                translation: CGSize(width: policyTranslation.x, height: policyTranslation.y)
            )
            if armed != isArmed {
                isArmed = armed
                indicator.setArmed(armed, animated: true)
                if armed {
                    // 首次越过阈值立即触发一次中等强度震动。
                    impact.impactOccurred()
                } else {
                    // 退回阈值内后重新准备触觉，允许再次越界时再次震动。
                    impact.prepare()
                }
            }
            // 指示条跟手使用宿主坐标；策略判断仍使用 window 坐标。
            let hostTranslation = recognizer.translation(in: hostView)
            indicator.update(
                translation: CGSize(width: hostTranslation.x, height: hostTranslation.y),
                in: hostView
            )
        }

        private func endPull(_ recognizer: UIPanGestureRecognizer, cancelled: Bool) {
            let wasTracking = isTrackingPull
            isTrackingPull = false
            isArmed = false
            if !cancelled, wasTracking, active, let window,
               let hostView = hostingRootView(), hostView.window != nil,
               indicator != nil, indicatorHost === hostView, indicator?.superview === hostView {
                let policyTranslation = recognizer.translation(in: window)
                let armed = ReaderPullDownBookmarkPolicy.shouldToggle(
                    translation: CGSize(width: policyTranslation.x, height: policyTranslation.y)
                )
                // 松手位移可能与最后一次 changed 回调略有差异，收尾前同步一次高亮与文案。
                indicator?.setArmed(armed, animated: false)
                if armed {
                    // 松手达标：成功通知 + 切换书签，不再重复中等强度震动。
                    notification.notificationOccurred(.success)
                    onToggle?()
                }
            }
            if cancelled {
                // 取消时未执行切换，收回前还原文案与高亮，避免短暂显示「松手添加/移除」。
                indicator?.setArmed(false, animated: false)
            }
            finishIndicator()
        }

        private func finishIndicator() {
            guard let indicator, let host = indicatorHost, indicator.superview === host else {
                teardownIndicator()
                return
            }
            // 指示条从未显现（例如轻点或仅极小位移）时直接清理，避免无意义的收尾动画。
            if indicator.isHidden || indicator.alpha <= 0.01 {
                teardownIndicator()
                return
            }
            animationToken += 1
            let token = animationToken
            indicator.retract { [weak self, weak indicator] in
                guard let self, let indicator, self.indicator === indicator, self.animationToken == token else { return }
                indicator.removeFromSuperview()
                self.indicator = nil
                self.indicatorHost = nil
            }
        }

        private func teardownIndicator() {
            animationToken += 1
            isTrackingPull = false
            isArmed = false
            if let indicator {
                indicator.cancelAnimations()
                indicator.removeFromSuperview()
            }
            indicator = nil
            indicatorHost = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard active, let hostView = hostingRootView() else { return false }
            if let hostVC = hostView.next as? UIViewController, hostVC.presentedViewController != nil {
                return false
            }
            guard let touchView = touch.view, touchView.isDescendant(of: hostView) else { return false }
            if scrolling {
                var node: UIView? = touchView
                while let view = node {
                    if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                        if scroll.contentOffset.y > -scroll.adjustedContentInset.top + 4 {
                            return false
                        }
                        break
                    }
                    node = view.superview
                }
            }
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard active, let window, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let location = pan.location(in: window)
            let delta = pan.translation(in: window)
            let start = CGPoint(x: location.x - delta.x, y: location.y - delta.y)
            let velocity = pan.velocity(in: window)
            return ReaderPullDownBookmarkPolicy.accepts(
                start: start,
                size: window.bounds.size,
                velocity: velocity,
                scrolling: scrolling
            )
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.name == TXTReaderViewController.nativeCurlPanGestureName
        }

        @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began:
                beginPull()
            case .changed:
                updatePull(recognizer)
            case .ended:
                endPull(recognizer, cancelled: false)
            case .cancelled, .failed:
                endPull(recognizer, cancelled: true)
            default:
                break
            }
        }
    }
}

private struct ReaderStatusOverlay: View {
    @Environment(\.scenePhase) private var scenePhase
    let title: String
    let progression: Double
    let textColor: Color
    let horizontalPadding: CGFloat
    let sectionPage: String?
    let showHeader: Bool
    let showFooter: Bool

    @State private var batteryLevel: Float = -1
    @State private var batteryMonitoringWasEnabled = false

    private var progressText: String {
        let clamped = min(max(progression, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    var body: some View {
        VStack(spacing: 0) {
            if showHeader {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 22)
                    .padding(.horizontal, max(16, horizontalPadding))
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            if showFooter {
                if scenePhase == .active {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        footerRow(date: context.date)
                    }
                } else {
                    footerRow(date: Date())
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            batteryMonitoringWasEnabled = UIDevice.current.isBatteryMonitoringEnabled
            if showFooter && scenePhase == .active {
                UIDevice.current.isBatteryMonitoringEnabled = true
                batteryLevel = UIDevice.current.batteryLevel
            }
        }
        .onDisappear {
            if !batteryMonitoringWasEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && showFooter {
                UIDevice.current.isBatteryMonitoringEnabled = true
                batteryLevel = UIDevice.current.batteryLevel
            } else if !batteryMonitoringWasEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            guard scenePhase == .active, showFooter else { return }
            batteryLevel = UIDevice.current.batteryLevel
        }
    }

    private func footerRow(date: Date) -> some View {
        HStack(spacing: 8) {
            Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                .font(.caption2)
                .monospacedDigit()
            if batteryLevel >= 0 {
                Label("\(Int((batteryLevel * 100).rounded()))%", systemImage: batterySymbol(for: batteryLevel))
                    .font(.caption2)
                    .monospacedDigit()
                    .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
            if let sectionPage {
                Text(sectionPage)
                    .font(.caption2)
                    .monospacedDigit()
                    .accessibilityLabel("本节页码 " + sectionPage)
                Text("·").accessibilityHidden(true)
            }
            Text(progressText)
                .font(.caption2)
                .monospacedDigit()
        }
        .foregroundStyle(textColor)
        .frame(height: 20)
        .padding(.horizontal, max(16, horizontalPadding))
        .padding(.bottom, 2)
    }

    private func batterySymbol(for level: Float) -> String {
        if level >= 0.85 { return "battery.100percent" }
        if level >= 0.6 { return "battery.75percent" }
        if level >= 0.35 { return "battery.50percent" }
        if level >= 0.15 { return "battery.25percent" }
        return "battery.0percent"
    }
}

private struct ReaderToolButton: View {
    let systemName: String
    let title: String
    let theme: ReaderTheme
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 18, weight: .medium))
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(theme.swiftUIText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

// Hold only a weak reference to the current TXT renderer. No snapshot or
// plaintext survives the reader being dismissed, including when a vault locks.
@MainActor
final class ReaderExitMotion {
    weak var txtReader: TXTReaderViewController?
    private var generation = 0

    func begin() {
        generation += 1
        txtReader?.holdLayoutForExit()
    }

    func resumeAfterRebound(reduceMotion: Bool, reset: () -> Void) {
        let token = generation
        withAnimation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18),
                      completionCriteria: .removed, reset) { [weak self] in
            guard let self, generation == token else { return }
            txtReader?.resumeLayoutAfterExit()
        }
    }

    func interrupt() {
        generation += 1
        txtReader?.resumeLayoutAfterExit()
    }
}

// Freeze any active UIScrollView inside the reader subtree for the duration of
// an interactive exit drag or rebound, restoring only the ones that were enabled.
@MainActor
final class ReaderExitScrollFreeze {
    private struct Entry {
        weak var scrollView: UIScrollView?
    }

    private var entries: [Entry] = []

    func freeze(in root: UIView) {
        var stack: [UIView] = [root]
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView {
                // Halt any active inertia immediately so content stays locked.
                scroll.setContentOffset(scroll.contentOffset, animated: false)
                if scroll.isScrollEnabled, !entries.contains(where: { $0.scrollView === scroll }) {
                    scroll.isScrollEnabled = false
                    entries.append(Entry(scrollView: scroll))
                }
            }
            stack.append(contentsOf: view.subviews)
        }
    }

    func restore() {
        for entry in entries {
            entry.scrollView?.isScrollEnabled = true
        }
        entries.removeAll()
    }

    var frozenCount: Int {
        entries.filter { $0.scrollView != nil }.count
    }
}

// Keep all per-frame drag state strictly in UIKit/CoreAnimation using a single
// in-memory snapshot captured at gesture start. No SwiftUI @State updates, no
// per-frame .mask offscreen compositing, and no safe-area jumps during drags.
// The snapshot is destroyed immediately on rebound, dismiss, backgrounding, or lock.
private struct ReaderExitEffect: ViewModifier {
    let motion: ReaderExitMotion
    let enabled: Bool
    let scrolling: Bool
    let closeRequested: Bool
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var closing = false

    func body(content: Content) -> some View {
        content
            .background {
                ReaderExitPan(
                    motion: motion,
                    active: enabled && scenePhase == .active,
                    scrolling: scrolling,
                    reduceMotion: reduceMotion,
                    closeRequested: closeRequested,
                    onClosingChange: { isClosing in
                        if closing != isClosing { closing = isClosing }
                    },
                    onDismiss: onDismiss
                )
            }
            .allowsHitTesting(!closing)
    }
}

// Observe the stable window coordinate space while animating a single snapshot
// wrapper inside the fullScreenCover host superview.
private struct ReaderExitPan: UIViewRepresentable {
    var motion: ReaderExitMotion
    var active: Bool
    var scrolling: Bool
    var reduceMotion: Bool
    var closeRequested: Bool
    var onClosingChange: (Bool) -> Void
    var onDismiss: () -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.apply(config: self)
    }

    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.teardownOnDismantle()
    }

    @MainActor
    final class Probe: UIView, UIGestureRecognizerDelegate {
        private var config: ReaderExitPan?
        private let scrollFreeze = ReaderExitScrollFreeze()
        private weak var activeHostView: UIView?
        private var snapshotWrapper: UIView?
        private var animationToken = 0
        private var closing = false
        private var didCallDismiss = false
        private var lastActive = false
        private var lastCloseRequested = false

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            return recognizer
        }()

        func apply(config newConfig: ReaderExitPan) {
            config = newConfig
            let wasActive = lastActive
            let wasCloseRequested = lastCloseRequested
            lastActive = newConfig.active
            lastCloseRequested = newConfig.closeRequested

            if newConfig.active {
                attachPanIfNeeded()
            } else {
                detach()
                if wasActive && !closing {
                    interruptAndTeardown()
                }
            }

            if newConfig.closeRequested && !wasCloseRequested {
                finishDismiss()
            }
        }

        private func attachPanIfNeeded() {
            guard let window, pan.view !== window else { return }
            detach()
            window.addGestureRecognizer(pan)
        }

        func detach() {
            pan.view?.removeGestureRecognizer(pan)
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil {
                detach()
                if !closing {
                    interruptAndTeardown()
                } else {
                    snapshotWrapper?.removeFromSuperview()
                    snapshotWrapper = nil
                    scrollFreeze.restore()
                }
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if config?.active == true {
                attachPanIfNeeded()
            }
        }

        func teardownOnDismantle() {
            detach()
            if !closing {
                interruptAndTeardown()
            } else {
                snapshotWrapper?.removeFromSuperview()
                snapshotWrapper = nil
                scrollFreeze.restore()
                config?.motion.interrupt()
            }
        }

        private func hostingRootView() -> UIView? {
            var responder: UIResponder? = self
            while let current = responder {
                if let vc = current as? UIViewController, vc.presentingViewController != nil {
                    return vc.view
                }
                responder = current.next
            }
            return window?.rootViewController?.presentedViewController?.view ?? window?.rootViewController?.view
        }

        private func transformTarget() -> UIView? {
            snapshotWrapper ?? activeHostView
        }

        private func beginInteractiveExit() {
            guard let config else { return }
            animationToken += 1
            config.motion.begin()

            // Reuse existing snapshot wrapper if the user catches the view mid-rebound.
            if let existing = snapshotWrapper {
                existing.layer.removeAllAnimations()
                if let hostView = activeHostView {
                    scrollFreeze.freeze(in: hostView)
                }
                return
            }

            guard let hostView = hostingRootView() else { return }
            activeHostView = hostView
            hostView.layer.removeAllAnimations()
            scrollFreeze.freeze(in: hostView)

            if let container = hostView.superview,
               let snapshot = hostView.snapshotView(afterScreenUpdates: false) {
                let wrapper = UIView(frame: hostView.frame)
                wrapper.isUserInteractionEnabled = false
                wrapper.backgroundColor = .clear
                wrapper.layer.cornerCurve = .continuous
                wrapper.layer.masksToBounds = true
                snapshot.frame = wrapper.bounds
                snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                wrapper.addSubview(snapshot)
                container.insertSubview(wrapper, aboveSubview: hostView)
                snapshotWrapper = wrapper
                hostView.isHidden = true
            } else {
                // Fallback without SwiftUI .mask if snapshot creation fails.
                hostView.layer.cornerCurve = .continuous
                hostView.layer.masksToBounds = true
            }
        }

        private func applyLift(_ lift: CGFloat) {
            guard let target = transformTarget() else { return }
            let reduce = config?.reduceMotion ?? false
            let clamped = reduce ? 0 : min(1, max(0, lift))
            let scale = 1 - clamped * 0.24
            target.transform = CGAffineTransform(translationX: 0, y: -clamped * 130)
                .scaledBy(x: scale, y: scale)
            target.layer.cornerRadius = clamped * 48
        }

        private func rebound() {
            guard let target = transformTarget() else {
                restoreLiveView(keepHidden: false)
                return
            }
            animationToken += 1
            let token = animationToken
            let reduce = config?.reduceMotion ?? false
            if reduce {
                restoreLiveView(keepHidden: false)
                return
            }
            UIView.animate(
                springDuration: 0.32,
                bounce: 0.18,
                initialSpringVelocity: 0,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                target.transform = .identity
                target.layer.cornerRadius = 0
            } completion: { [weak self] _ in
                guard let self, self.animationToken == token else { return }
                self.restoreLiveView(keepHidden: false)
            }
        }

        private func finishDismiss() {
            guard !closing, let config else { return }
            closing = true
            config.onClosingChange(true)
            detach()
            if transformTarget() == nil {
                beginInteractiveExit()
            } else {
                animationToken += 1
                config.motion.begin()
                transformTarget()?.layer.removeAllAnimations()
            }
            guard let target = transformTarget() else {
                completeDismissOnce()
                return
            }
            let token = animationToken
            let reduce = config.reduceMotion
            let duration = reduce ? 0.14 : 0.24
            UIView.animate(
                withDuration: duration,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState]
            ) {
                if !reduce {
                    target.transform = CGAffineTransform(translationX: 0, y: -130)
                        .scaledBy(x: 0.76, y: 0.76)
                    target.layer.cornerRadius = 48
                }
                target.alpha = 0
            } completion: { [weak self] _ in
                guard let self, self.animationToken == token else { return }
                self.snapshotWrapper?.removeFromSuperview()
                self.snapshotWrapper = nil
                self.scrollFreeze.restore()
                self.completeDismissOnce()
            }
        }

        private func completeDismissOnce() {
            guard !didCallDismiss else { return }
            didCallDismiss = true
            config?.onDismiss()
        }

        private func restoreLiveView(keepHidden: Bool) {
            if let hostView = activeHostView {
                hostView.layer.removeAllAnimations()
                hostView.transform = .identity
                hostView.layer.cornerRadius = 0
                hostView.alpha = 1
                if !keepHidden {
                    hostView.isHidden = false
                }
            }
            snapshotWrapper?.removeFromSuperview()
            snapshotWrapper = nil
            activeHostView = nil
            scrollFreeze.restore()
            config?.motion.interrupt()
        }

        func interruptAndTeardown() {
            animationToken += 1
            if let target = transformTarget() {
                target.layer.removeAllAnimations()
            }
            restoreLiveView(keepHidden: closing)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard !closing, let hostView = hostingRootView() else { return false }
            if let hostVC = hostView.next as? UIViewController, hostVC.presentedViewController != nil {
                return false
            }
            guard let touchView = touch.view, touchView.isDescendant(of: hostView) else { return false }
            var node: UIView? = touchView
            while let view = node {
                if view is UIControl || (view as? UITextView)?.selectedRange.length ?? 0 > 0 { return false }
                if let scroll = view as? UIScrollView, scroll.isZooming || scroll.isZoomBouncing { return false }
                node = view.superview
            }
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !closing, let window, let config, config.active, gestureRecognizer === pan else { return false }
            let point = pan.location(in: window)
            let delta = pan.translation(in: window)
            return ReaderSwipeDismissPolicy.accepts(
                start: CGPoint(x: point.x - delta.x, y: point.y - delta.y),
                size: window.bounds.size, velocity: pan.velocity(in: window), scrolling: config.scrolling
            )
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UISwipeGestureRecognizer
                || (other.view is UIScrollView && other is UIPanGestureRecognizer)
                || other.name == TXTReaderViewController.nativeCurlPanGestureName
        }

        @objc private func handle() {
            guard !closing else { return }
            let delta = pan.translation(in: window)
            let translation = CGSize(width: delta.x, height: delta.y)
            switch pan.state {
            case .began:
                beginInteractiveExit()
                applyLift(max(0, -translation.height / 320))
            case .changed:
                applyLift(max(0, -translation.height / 320))
            case .ended where ReaderSwipeDismissPolicy.shouldDismiss(translation: translation):
                finishDismiss()
            default:
                rebound()
            }
        }
    }
}
