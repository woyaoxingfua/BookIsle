import PDFKit
import SwiftUI
import UIKit

struct ReaderPanelSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let panel: ReaderPanel
    let book: Book
    @ObservedObject var center: ReaderCommandCenter

    var body: some View {
        NavigationStack {
            Group {
                switch panel {
                case .toc:
                    TOCPanel(book: book, center: center)
                case .notes:
                    NotesPanel(book: book, center: center)
                case .search:
                    InBookSearchPanel(book: book, center: center)
                case .appearance:
                    AppearancePanel(bookFormat: book.format, center: center)
                case .txtRules:
                    TXTRulesPanel(book: book)
                }
            }
            .navigationTitle(panel.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents(panel == .appearance ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - TOC

enum TOCFilterHelper {
    static func filterAndOrder(entries: [TOCEntry], query: String, reversed: Bool) -> [TOCEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered: [TOCEntry]
        if trimmed.isEmpty {
            filtered = entries
        } else {
            filtered = entries.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
        }
        return reversed ? Array(filtered.reversed()) : filtered
    }

    static func currentEntryID(in entries: [TOCEntry], chapterIndex: Int?, currentTitle: String) -> String? {
        if let chapterIndex {
            if let match = entries.first(where: {
                if case let .txt(locator) = $0.locator {
                    return locator.chapterIndex == chapterIndex
                }
                return false
            }) {
                return match.id
            }
        }
        let trimmed = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return entries.first(where: { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed })?.id
    }
}

private struct TOCPanel: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @ObservedObject var center: ReaderCommandCenter

    @State private var query = ""
    @State private var reversed = false
    @State private var pdfTab = 0

    private var displayedEntries: [TOCEntry] {
        TOCFilterHelper.filterAndOrder(entries: center.toc, query: query, reversed: reversed)
    }

    private var activeEntryID: String? {
        TOCFilterHelper.currentEntryID(
            in: center.toc,
            chapterIndex: center.currentTXTChapterIndex,
            currentTitle: center.currentTitle
        )
    }

    var body: some View {
        if book.format == .pdf {
            VStack(spacing: 0) {
                Picker("目录视图", selection: $pdfTab) {
                    Text("目录").tag(0)
                    Text("页面缩略图").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityIdentifier("toc-pdf-mode-picker")

                if pdfTab == 1 {
                    if let fileURL = try? env.readerFileURL(for: book) {
                        PDFThumbnailGridView(fileURL: fileURL) { pageIndex, pageCount in
                            let prog = pageCount <= 1 ? 1.0 : Double(pageIndex) / Double(pageCount - 1)
                            center.jump(to: .pdf(PDFLocator(pageIndex: pageIndex, progression: prog)))
                            dismiss()
                        }
                    } else {
                        ContentUnavailableView("无法读取 PDF", systemImage: "doc")
                    }
                } else {
                    tocListBody
                }
            }
        } else {
            tocListBody
        }
    }

    @ViewBuilder
    private var tocListBody: some View {
        if center.toc.isEmpty {
            ContentUnavailableView(
                "没有可用目录",
                systemImage: "list.bullet.indent",
                description: Text("TXT 没有识别到章节标题；PDF 没有书签大纲或 EPUB 没有目录时会显示为空。")
            )
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索章节标题", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("toc-search-field")
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Button {
                        reversed.toggle()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(reversed ? Color.accentColor : Color.primary)
                            .frame(width: 36, height: 36)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(reversed ? "切换为正序" : "切换为倒序")
                    .accessibilityIdentifier("toc-reverse-toggle")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

                if displayedEntries.isEmpty {
                    ContentUnavailableView("未找到匹配章节", systemImage: "magnifyingglass")
                } else {
                    ScrollViewReader { proxy in
                        List(displayedEntries) { entry in
                            let isCurrent = entry.id == activeEntryID
                            Button {
                                center.jump(to: entry.locator)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    if entry.depth > 0 {
                                        Color.clear
                                            .frame(width: CGFloat(min(entry.depth, 5)) * 14, height: 1)
                                    }
                                    Text(entry.title)
                                        .font(entry.depth == 0 ? .body.weight(isCurrent ? .semibold : .medium) : .subheadline.weight(isCurrent ? .semibold : .regular))
                                        .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if isCurrent {
                                        Text("当前")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(entry.id)
                            .accessibilityIdentifier("toc-\(entry.title)")
                            .listRowSeparator(.hidden)
                        }
                        .listStyle(.plain)
                        .onAppear {
                            if let activeEntryID, displayedEntries.contains(where: { $0.id == activeEntryID }) {
                                DispatchQueue.main.async {
                                    proxy.scrollTo(activeEntryID, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct PDFThumbnailGridView: View {
    let fileURL: URL
    let onSelectPage: (Int, Int) -> Void

    @State private var document: PDFDocument?
    @State private var thumbnails: [Int: UIImage] = [:]

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            if let document, document.pageCount > 0 {
                let total = document.pageCount
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(0..<total, id: \.self) { index in
                        Button {
                            onSelectPage(index, total)
                        } label: {
                            VStack(spacing: 4) {
                                Group {
                                    if let img = thumbnails[index] {
                                        Image(uiImage: img)
                                            .resizable()
                                            .scaledToFit()
                                    } else {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(Color(uiColor: .secondarySystemBackground))
                                            .overlay(ProgressView().scaleEffect(0.7))
                                    }
                                }
                                .frame(height: 128)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                                )
                                Text("第 \(index + 1) 页")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .task(id: index) {
                            guard thumbnails[index] == nil, let page = document.page(at: index) else { return }
                            let img = await Task.detached(priority: .utility) {
                                page.thumbnail(of: CGSize(width: 240, height: 320), for: .cropBox)
                            }.value
                            thumbnails[index] = img
                        }
                    }
                }
                .padding(16)
            } else {
                ProgressView("正在加载缩略图…")
                    .padding(32)
            }
        }
        .task {
            document = PDFDocument(url: fileURL)
        }
        .accessibilityIdentifier("pdf-thumbnail-grid")
    }
}

// MARK: - Notes

private struct NotesPanel: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @ObservedObject var center: ReaderCommandCenter

    @State private var tab = 0
    @State private var editingHighlight: Highlight?
    @State private var quoteCardPayload: QuoteCardPayload?

    var body: some View {
        VStack(spacing: 0) {
            Picker("类型", selection: $tab) {
                Text("书签 \(center.bookmarks.count)").tag(0)
                Text("划线 \(center.highlights.count)").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 6)

            if tab == 0 {
                bookmarksList
            } else {
                highlightsList
            }
        }
        .sheet(item: $editingHighlight) { highlight in
            HighlightEditorView(selection: nil, existing: highlight, bookId: book.id)
                .environmentObject(env)
        }
        .sheet(item: $quoteCardPayload) { payload in
            QuoteCardPreviewSheet(payload: payload)
        }
    }

    @ViewBuilder
    private var bookmarksList: some View {
        if center.bookmarks.isEmpty {
            ContentUnavailableView(
                "还没有书签",
                systemImage: "bookmark",
                description: Text("阅读时点右上角的书签按钮，即可保存当前位置。")
            )
        } else {
            List(center.bookmarks) { bookmark in
                Button {
                    center.jump(to: bookmark.locator)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(bookmark.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !bookmark.excerpt.isEmpty {
                            Text(bookmark.excerpt)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        Text(bookmark.createdAt, style: .date)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing) {
                    Button("删除", role: .destructive) {
                        env.deleteBookmark(id: bookmark.id)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private var highlightsList: some View {
        if center.highlights.isEmpty {
            ContentUnavailableView(
                "还没有划线",
                systemImage: "highlighter",
                description: Text("长按选中正文，在菜单里选择「划线 / 笔记」。")
            )
        } else {
            List(center.highlights) { highlight in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(highlight.color.color)
                            .frame(width: 10, height: 10)
                            .padding(.top, 5)
                        Button {
                            center.jump(to: highlight.locator)
                            dismiss()
                        } label: {
                            Text(highlight.quote)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Button {
                            quoteCardPayload = QuoteCardPayload(
                                quote: highlight.quote,
                                note: highlight.note,
                                bookTitle: book.title,
                                author: book.author
                            )
                        } label: {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.subheadline)
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("生成金句卡片")
                        Button {
                            editingHighlight = highlight
                        } label: {
                            Image(systemName: "pencil")
                                .font(.subheadline)
                                .padding(6)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("编辑划线")
                    }
                    if !highlight.note.isEmpty {
                        Button {
                            center.jump(to: highlight.locator)
                            dismiss()
                        } label: {
                            Text(highlight.note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
                .swipeActions(edge: .trailing) {
                    Button("删除", role: .destructive) {
                        env.deleteHighlight(id: highlight.id)
                    }
                    Button("编辑") {
                        editingHighlight = highlight
                    }
                    .tint(.blue)
                }
            }
            .listStyle(.plain)
        }
    }
}

// MARK: - In-book search

private struct InBookSearchPanel: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @ObservedObject var center: ReaderCommandCenter

    @State private var query = ""
    @State private var results: [SearchHit] = []
    @State private var isSearching = false
    @State private var didSearch = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索本书内容", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(runSearch)
                    .accessibilityIdentifier("book-search-field")
                if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                        didSearch = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                Button("搜索", action: runSearch)
                    .font(.subheadline.weight(.medium))
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("book-search-submit")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if isSearching {
                Spacer()
                ProgressView("正在搜索…")
                Spacer()
            } else if didSearch, results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if !results.isEmpty {
                List(results) { hit in
                    Button {
                        if let locator = hit.locator {
                            center.jump(to: locator)
                            dismiss()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            if !hit.title.isEmpty {
                                Text(hit.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(hit.snippet)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("search-hit")
                }
                .listStyle(.plain)
            } else {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text("输入关键词搜索这本书")
                        .font(.headline)
                    Text("中文 1–2 个字也可搜索；扫描版 PDF 没有文本层时结果为空。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                }
                Spacer()
            }
        }
        .onChange(of: query) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchTask?.cancel()
                results = []
                didSearch = false
                isSearching = false
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        isSearching = true
        didSearch = true
        let database = env.database
        let bookId = book.id
        let conversion = env.preferences.chineseConversion
        searchTask = Task {
            let hits = await Task.detached(priority: .userInitiated) {
                var queries = [trimmed]
                let inverseMode: ChineseConversionMode? = switch conversion {
                case .none: nil
                case .simplifiedToTraditional: .traditionalToSimplified
                case .traditionalToSimplified: .simplifiedToTraditional
                }
                if let inverseMode {
                    let alt = ChineseVariantConverter.convert(trimmed, mode: inverseMode)
                    if alt != trimmed && !alt.isEmpty { queries.append(alt) }
                }
                var merged: [SearchHit] = []
                var seen = Set<String>()
                for q in queries {
                    let found = (try? database.searchContent(query: q, bookId: bookId, limit: 80)) ?? []
                    for hit in found where seen.insert(hit.id).inserted {
                        merged.append(hit)
                    }
                }
                return merged
            }.value
            guard !Task.isCancelled else { return }
            results = hits
            isSearching = false
        }
    }
}

// MARK: - Appearance

private struct AppearancePanel: View {
    @EnvironmentObject private var env: AppEnvironment
    let bookFormat: BookFormat
    @ObservedObject var center: ReaderCommandCenter

    @State private var epubDraft = EPUBTypography.load()
    @State private var showFontImporter = false
    @State private var localMessage: String?
    @State private var editingCustomTheme: CustomReaderTheme?

    private var selectedFont: (family: ReaderFontFamily, id: String?) {
        if bookFormat == .epub, let epubDraft {
            return (epubDraft.fontFamily, epubDraft.customFontID)
        }
        return (env.preferences.fontFamily, env.preferences.customFontID)
    }

    private func selectFont(_ family: ReaderFontFamily, id: String?) {
        if bookFormat == .epub {
            let effective = epubDraft ?? EPUBTypography(inheriting: env.preferences)
            if effective.preset == .original && effective.overridePublisherFont {
                epubDraft = effective.editingPreservingPreset {
                    $0.fontFamily = family
                    $0.customFontID = id
                }
            } else {
                epubDraft = effective.editing {
                    $0.fontFamily = family
                    $0.customFontID = id
                }
            }
        } else {
            var next = env.preferences
            next.fontFamily = family
            next.customFontID = id
            env.preferences = next
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("主题")
                    .font(.headline)
                HStack(spacing: 10) {
                    ForEach(ReaderTheme.allCases, id: \.self) { theme in
                        let selected = env.preferences.activeCustomThemeID == nil && env.preferences.theme == theme
                        Button {
                            var next = env.preferences
                            next.theme = theme
                            next.activeCustomThemeID = nil
                            env.preferences = next
                        } label: {
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(theme.swiftUIBackground)
                                    .frame(height: 46)
                                    .overlay {
                                        Text("Aa")
                                            .font(.system(size: 17, weight: .semibold, design: .serif))
                                            .foregroundStyle(theme.swiftUIText)
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1)
                                    }
                                Text(theme.displayName)
                                    .font(.caption)
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("theme-\(theme.rawValue)")
                    }
                }

                customThemesSection

                if bookFormat == .epub {
                    if center.epubIsFixedLayout == false {
                        EPUBTypographyControls(inherited: env.preferences, selection: $epubDraft)
                        if epubDraft?.preset != .original || epubDraft?.overridePublisherFont == true {
                            fontControls
                        }
                    } else {
                        Text(center.epubIsFixedLayout == true ? "固定版 EPUB 保留原书排版。" : "正在识别 EPUB 版式…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if bookFormat == .txt || (bookFormat == .pdf && env.preferences.pdfDisplayLayoutMode == .textReflow) {
                    fontControls
                    sharedTextControls
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("翻页与手势")
                        .font(.headline)
                    Text("点击热区")
                        .font(.subheadline)
                    Picker("点击热区", selection: binding(\.pageTurnTapPreset)) {
                        ForEach(PageTurnTapPreset.allCases, id: \.self) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("appearance-tap-preset")

                    if bookFormat == .txt {
                        Text("翻页模式")
                            .font(.subheadline)
                        pageTurnModeSelector
                        Text("覆盖与平移支持左右跟手拖拽翻页；仿真为水平左右卷页动效。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if bookFormat == .epub {
                        Text("翻页模式")
                            .font(.subheadline)
                        Picker(
                            "EPUB 翻页方式",
                            selection: Binding(
                                get: { env.preferences.pageTurnMode == .verticalScroll ? PageTurnMode.verticalScroll : PageTurnMode.coverSmooth },
                                set: { mode in
                                    var next = env.preferences
                                    next.pageTurnMode = mode
                                    env.preferences = next.clamped()
                                }
                            )
                        ) {
                            Text("左右分页").tag(PageTurnMode.coverSmooth)
                            Text("上下滚动").tag(PageTurnMode.verticalScroll)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("appearance-epub-page-mode")
                        Text("EPUB 由内置排版引擎渲染，支持左右分页与上下连续滚动（不支持自定义卷页动画）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Text("左边缘上下滑动可调节屏幕亮度（仅左侧窄条触发，不与正文滚动和上滑退出手势冲突）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("简繁转换")
                        .font(.headline)
                    Picker("简繁转换", selection: binding(\.chineseConversion)) {
                        ForEach(ChineseConversionMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("appearance-chinese-conversion")
                    Text("纯本地渲染层实时转换，不修改原书文件；TXT 与 EPUB 重排同步生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if bookFormat == .pdf {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("PDF 阅读增强（类 KOReader）")
                            .font(.headline)
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                            spacing: 8
                        ) {
                            ForEach(PDFDisplayLayoutMode.allCases) { mode in
                                let selected = env.preferences.pdfDisplayLayoutMode == mode
                                Button {
                                    var next = env.preferences
                                    next.pdfDisplayLayoutMode = mode
                                    env.preferences = next.clamped()
                                } label: {
                                    Text(mode.displayName)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? Color.white : Color.primary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(
                                            selected ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .accessibilityIdentifier("appearance-pdf-layout-mode")
                        Text("「适应宽度」自动撑满屏宽并支持点击 85% 屏高平滑步进（保留 15% 重叠防丢行）；「左右单页」适合横屏或大字版；「文本重排」将可提取文字按当前字体字号重排。双击页面可在适宽/整页间切换。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle("自动切白边（奇偶页独立裁切）", isOn: binding(\.pdfAutoCropWhitespace))
                            .accessibilityIdentifier("appearance-pdf-auto-crop")
                        Toggle("纸白/护眼主题柔光着色", isOn: binding(\.pdfWarmPaperFilter))
                            .accessibilityIdentifier("appearance-pdf-warm-paper")
                        Toggle("纯黑模式下 PDF 暗色反色滤镜", isOn: binding(\.pdfNightInvertFilter))
                            .accessibilityIdentifier("appearance-pdf-night-invert")
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("阅读方向")
                        .font(.headline)
                    Picker("阅读方向", selection: binding(\.readerOrientation)) {
                        ForEach(ReaderOrientationPreference.allCases) { pref in
                            Text(pref.displayName).tag(pref)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("appearance-reader-orientation")
                    Text("可锁定横屏阅读 PDF 双栏文献或长文，退出阅读器后自动恢复跟随系统。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                readerInfoControls
                nightDimControls
                autoTurnControls

                if bookFormat == .txt {
                    preview
                }
            }
            .padding(18)
        }
        .onDisappear {
            // Apply a single reflow after editing instead of repaginating on every slider tick.
            if bookFormat == .epub, center.epubIsFixedLayout == false, center.epubTypography != epubDraft {
                EPUBTypography.save(epubDraft)
                center.epubTypography = epubDraft
            }
        }
        .fileImporter(
            isPresented: $showFontImporter,
            allowedContentTypes: CustomFontManager.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                let previous = env.preferences
                let imported = env.importCustomFonts(from: urls)
                if bookFormat == .epub, let first = imported.first {
                    // Import selects the first face globally. Keep TXT's choice intact.
                    env.preferences = previous
                    selectFont(selectedFont.family, id: first.id)
                }
                if let message = env.alertMessage {
                    localMessage = message
                    env.alertMessage = nil
                } else if imported.isEmpty {
                    localMessage = "未导入字体，请确认文件为有效的 TTF / OTF / TTC 字体。"
                }
            case let .failure(error):
                if (error as NSError).code != NSUserCancelledError {
                    localMessage = "选择字体失败：\(error.localizedDescription)"
                }
            }
        }
        .sheet(item: $editingCustomTheme) { theme in
            CustomThemeEditorSheet(initialTheme: theme)
                .environmentObject(env)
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
    }

    @ViewBuilder
    private var fontControls: some View {
        Text("字体")
            .font(.headline)
        HStack(spacing: 10) {
            ForEach(ReaderFontFamily.allCases, id: \.self) { family in
                let selected = selectedFont.family == family && selectedFont.id == nil
                Button {
                    selectFont(family, id: nil)
                } label: {
                    Text(family.displayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            selected ? Color.accentColor.opacity(0.14) : Color(uiColor: .secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(
                                    selected ? Color.accentColor : Color.primary.opacity(0.12),
                                    lineWidth: selected ? 2 : 1
                                )
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("appearance-font-\(family.rawValue)")
            }
        }

        if !env.customFonts.isEmpty {
            VStack(spacing: 8) {
                ForEach(env.customFonts) { face in
                    let selected = selectedFont.id == face.id
                    HStack(spacing: 8) {
                        Button {
                            selectFont(selectedFont.family, id: face.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(face.displayName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(face.postScriptName)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                selected ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 1.5 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("appearance-font-custom-\(face.id)")

                        Button {
                            env.removeCustomFont(fileName: face.fileName)
                            if let id = epubDraft?.customFontID, env.fontManager.face(withID: id) == nil {
                                epubDraft?.customFontID = nil
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("移除字体 \(face.displayName)")
                    }
                }
            }
        }

        Button {
            showFontImporter = true
        } label: {
            Label("导入自定义字体（TTF / OTF / TTC）", systemImage: "plus.circle")
                .font(.subheadline.weight(.medium))
        }
        .accessibilityIdentifier("appearance-font-import")

        Text("字体文件在本机保存，随整库备份。TXT 和 EPUB 可独立选用字体。若文件缺失，会回退到内置字体。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var sharedTextControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            sliderRow(
                title: "字号",
                value: Binding(
                    get: { env.preferences.fontSize },
                    set: { value in
                        var p = env.preferences
                        p.fontSize = value
                        env.preferences = p.clamped()
                    }
                ),
                range: 14...32,
                step: 1,
                valueText: "\(Int(env.preferences.fontSize)) pt",
                identifier: "appearance-font-size"
            )
            sliderRow(
                title: "行距",
                value: Binding(
                    get: { env.preferences.lineSpacing },
                    set: { value in
                        var p = env.preferences
                        p.lineSpacing = value
                        env.preferences = p.clamped()
                    }
                ),
                range: 2...16,
                step: 1,
                valueText: "\(Int(env.preferences.lineSpacing))",
                identifier: "appearance-line-spacing"
            )
            sliderRow(
                title: "段距",
                value: Binding(
                    get: { env.preferences.paragraphSpacing },
                    set: { value in
                        var p = env.preferences
                        p.paragraphSpacing = value
                        env.preferences = p.clamped()
                    }
                ),
                range: 0...16,
                step: 1,
                valueText: "\(Int(env.preferences.paragraphSpacing))",
                identifier: "appearance-paragraph-spacing"
            )
            sliderRow(
                title: "页边距",
                value: Binding(
                    get: { env.preferences.horizontalPadding },
                    set: { value in
                        var p = env.preferences
                        p.horizontalPadding = value
                        env.preferences = p.clamped()
                    }
                ),
                range: 12...44,
                step: 2,
                valueText: "\(Int(env.preferences.horizontalPadding))",
                identifier: "appearance-padding"
            )
        }

        VStack(alignment: .leading, spacing: 10) {
            Toggle(
                "首行缩进两字",
                isOn: Binding(
                    get: { env.preferences.firstLineIndent },
                    set: { value in
                        var p = env.preferences
                        p.firstLineIndent = value
                        env.preferences = p.clamped()
                    }
                )
            )
            .accessibilityIdentifier("appearance-first-line-indent")

            Toggle(
                "两端对齐",
                isOn: Binding(
                    get: { env.preferences.textAlignment == .justify },
                    set: { value in
                        var p = env.preferences
                        p.textAlignment = value ? .justify : .left
                        env.preferences = p.clamped()
                    }
                )
            )
            .accessibilityIdentifier("appearance-justify-text")
        }

        if bookFormat == .txt {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("跟随 TXT 时增强 EPUB 排版", isOn: binding(\.epubEnhancedLayout))
                    .accessibilityIdentifier("appearance-epub-layout")
                Text("在 EPUB 阅读外观中可独立设置正文排版。独立设置后，此开关不再影响 EPUB。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var customThemesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自定义主题方案")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    editingCustomTheme = CustomReaderTheme(name: "我的主题")
                } label: {
                    Label("新建方案", systemImage: "plus.circle")
                        .font(.caption.weight(.medium))
                }
                .accessibilityIdentifier("custom-theme-add")
            }
            if !env.customThemes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(env.customThemes) { theme in
                            let selected = env.preferences.activeCustomThemeID == theme.id
                            Button {
                                var next = env.preferences
                                next.activeCustomThemeID = theme.id
                                env.preferences = next
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(theme.swiftUIBackground)
                                        if let url = env.themeBackgroundImageURL(for: theme) {
                                            ThemeThumbnail(url: url)
                                                .opacity(theme.backgroundImageOpacity)
                                        }
                                        Text("Aa")
                                            .font(.system(size: 16, weight: .semibold, design: .serif))
                                            .foregroundStyle(theme.swiftUIText)
                                    }
                                    .frame(width: 72, height: 46)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1)
                                    }
                                    Text(theme.name)
                                        .font(.caption2)
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: 72)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("编辑") { editingCustomTheme = theme }
                                Button("删除", role: .destructive) { env.deleteCustomTheme(id: theme.id) }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var readerInfoControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("阅读信息栏")
                .font(.headline)
            Toggle("页眉显示章节名", isOn: binding(\.showReaderHeader))
                .accessibilityIdentifier("appearance-show-header")
            Toggle("页脚显示时间、电量与进度", isOn: binding(\.showReaderFooter))
                .accessibilityIdentifier("appearance-show-footer")
        }
    }

    @ViewBuilder
    private var nightDimControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("夜间护眼调暗")
                    .font(.headline)
                Spacer()
                Text("\(Int((env.preferences.nightDimOpacity * 100).rounded()))%")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: binding(\.nightDimOpacity), in: 0...0.65, step: 0.05)
                .accessibilityIdentifier("appearance-night-dim")
            Toggle("暖色柔光滤镜", isOn: binding(\.nightWarmFilter))
                .accessibilityIdentifier("appearance-night-warm")
            Text("在暗光环境下提供低于系统最低亮度的叠加调暗效果，仅作用于阅读器内。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var autoTurnControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自动翻页")
                    .font(.headline)
                Spacer()
                Text("\(Int(env.preferences.autoTurnIntervalSeconds.rounded())) 秒/页")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: binding(\.autoTurnIntervalSeconds), in: 2...60, step: 1)
                .accessibilityIdentifier("appearance-autoturn-interval")
            Text("在阅读器底部点击「自动」开始；打开菜单、切换后台或到达书末时会自动暂停。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var preview: some View {
        let theme = env.preferences.theme
        return AppearancePreviewLabel(
            preferences: env.preferences,
            font: env.resolvedFont(
                for: env.preferences,
                size: CGFloat(env.preferences.fontSize * 0.82)
            )
        )
            .padding(CGFloat(max(14, env.preferences.horizontalPadding * 0.55)))
            .background(theme.swiftUIBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.08)))
    }

    private var pageTurnModeSelector: some View {
        HStack(spacing: 6) {
            ForEach(PageTurnMode.allCases, id: \.self) { mode in
                pageTurnButton(for: mode)
            }
        }
        .accessibilityIdentifier("appearance-page-turn-mode")
    }

    private func pageTurnButton(for mode: PageTurnMode) -> some View {
        let selected = env.preferences.pageTurnMode == mode
        let fillColor = selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill)
        let strokeColor = selected ? Color.accentColor : Color.clear
        let textColor = selected ? Color.accentColor : Color.primary
        return Button {
            binding(\.pageTurnMode).wrappedValue = mode
        } label: {
            Text(mode.displayName)
                .font(.caption.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fillColor))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(strokeColor, lineWidth: 1.2))
                .foregroundStyle(textColor)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("page-turn-\(mode.rawValue)")
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ReaderPreferences, T>) -> Binding<T> {
        Binding(
            get: { env.preferences[keyPath: keyPath] },
            set: { value in
                var next = env.preferences
                next[keyPath: keyPath] = value
                env.preferences = next.clamped()
            }
        )
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        valueText: String,
        identifier: String
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline)
                .frame(width: 46, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .accessibilityIdentifier(identifier)
            Text(valueText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }
}

struct AppearancePreviewLabel: UIViewRepresentable {
    let preferences: ReaderPreferences
    let font: UIFont
    var epub: EPUBTypography? = nil

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.backgroundColor = .clear
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        configure(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        configure(uiView)
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fitted.height.rounded(.up))
    }

    private func configure(_ label: UILabel) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = CGFloat(preferences.lineSpacing * 0.65)
        paragraph.paragraphSpacing = CGFloat(preferences.paragraphSpacing * 0.65)
        paragraph.alignment = preferences.textAlignment.nsTextAlignment
        paragraph.firstLineHeadIndent = preferences.firstLineIndent ? font.pointSize * 2 : 0
        paragraph.lineBreakMode = .byWordWrapping
        var sample = "春江潮水连海平，海上明月共潮生。\n滟滟随波千万里，何处春江无月明。"
        if let epub {
            // Keep the slider preview local. The real publication reflows once on dismissal.
            paragraph.lineSpacing = 0
            paragraph.minimumLineHeight = font.pointSize * CGFloat(epub.lineHeight)
            paragraph.maximumLineHeight = paragraph.minimumLineHeight
            paragraph.paragraphSpacing = font.pointSize * CGFloat(epub.paragraphSpacing)
            paragraph.firstLineHeadIndent = epub.firstLineIndent ? 2 * font.pointSize : 0
            paragraph.alignment = epub.justified ? .justified : .left
            sample = "天刚亮，远处的山还笼在一层薄雾里。\n“听，船来了。”"
            label.numberOfLines = 4
        }
        label.attributedText = NSAttributedString(
            string: sample,
            attributes: [
                .font: font,
                .foregroundColor: preferences.theme.textColor,
                .paragraphStyle: paragraph,
            ]
        )
    }
}

// MARK: - Highlight editor

struct HighlightEditorView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let selection: ReaderTextSelection?
    let existing: Highlight?
    let bookId: String

    @State private var color: HighlightColor
    @State private var note: String
    @State private var style: HighlightStyle

    init(selection: ReaderTextSelection?, existing: Highlight?, bookId: String) {
        self.selection = selection
        self.existing = existing
        self.bookId = bookId
        _color = State(initialValue: existing?.color ?? .yellow)
        _note = State(initialValue: existing?.note ?? "")
        _style = State(initialValue: existing?.style ?? .highlight)
    }

    private var quote: String {
        existing?.quote ?? selection?.quote ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("摘录") {
                    Text(quote)
                        .font(.body)
                        .lineLimit(8)
                        .textSelection(.enabled)
                }

                Section("划线颜色") {
                    HStack(spacing: 12) {
                        ForEach(HighlightColor.allCases, id: \.self) { candidate in
                            Button {
                                color = candidate
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(candidate.color)
                                        .frame(width: 22, height: 22)
                                    Text(candidate.displayName)
                                        .font(.subheadline)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    color == candidate ? Color.accentColor.opacity(0.14) : Color.clear,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        color == candidate ? Color.accentColor : Color.clear,
                                        lineWidth: 1.5
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 3)
                }

                Section("划线样式") {
                    Picker("划线样式", selection: $style) {
                        ForEach(HighlightStyle.allCases, id: \.self) { candidate in
                            Text(candidate.displayName).tag(candidate)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("highlight-style-picker")
                }

                Section("笔记") {
                    TextEditor(text: $note)
                        .frame(minHeight: 130)
                        .overlay(alignment: .topLeading) {
                            if note.isEmpty {
                                Text("写下想法（可选）")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                if existing != nil {
                    Section {
                        Button("删除划线", role: .destructive) {
                            if let existing {
                                env.deleteHighlight(id: existing.id)
                            }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "新建划线" : "编辑笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        if var existing {
            existing.color = color
            existing.style = style
            existing.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            env.updateHighlight(existing)
        } else if let selection {
            env.addHighlight(
                bookId: bookId,
                locator: selection.locator,
                quote: selection.quote,
                color: color,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                txtRangeStart: selection.txtRangeStart,
                txtRangeEnd: selection.txtRangeEnd,
                pdfRects: selection.pdfRects,
                style: style,
                pdfStartPage: selection.pdfStartPage,
                pdfStartCharOffset: selection.pdfStartCharOffset,
                pdfEndPage: selection.pdfEndPage,
                pdfEndCharOffset: selection.pdfEndCharOffset,
                pdfPageRects: selection.pdfPageRects
            )
        }
        dismiss()
    }
}


private struct ThemeThumbnail: View {
    let url: URL
    @State private var image: UIImage?
    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 20
        return cache
    }()

    var body: some View {
        Color.clear.overlay {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .task(id: url) {
            image = Self.cache.object(forKey: url as NSURL)
            guard image == nil else { return }
            let source = url
            let thumb = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: source.path)?.preparingThumbnail(of: CGSize(width: 540, height: 360))
            }.value
            guard !Task.isCancelled, let thumb else { return }
            Self.cache.setObject(thumb, forKey: source as NSURL)
            image = thumb
        }
    }
}

private struct CustomThemeEditorSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var themeId: String
    @State private var name: String
    @State private var backgroundColor: Color
    @State private var textColor: Color
    @State private var backgroundImageName: String?
    @State private var backgroundImageOpacity: Double
    @State private var showImagePicker = false

    init(initialTheme: CustomReaderTheme) {
        _themeId = State(initialValue: initialTheme.id)
        _name = State(initialValue: initialTheme.name)
        _backgroundColor = State(initialValue: initialTheme.swiftUIBackground)
        _textColor = State(initialValue: initialTheme.swiftUIText)
        _backgroundImageName = State(initialValue: initialTheme.backgroundImageName)
        _backgroundImageOpacity = State(initialValue: initialTheme.backgroundImageOpacity)
    }

    @State private var imageTask: Task<Void, Never>?
    @State private var draftImages = Set<String>()

    var body: some View {
        NavigationStack {
            Form {
                Section("方案预览") {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(backgroundColor)
                        if let name = backgroundImageName, LibraryPaths.isSafeFileName(name) {
                            ThemeThumbnail(url: env.paths.themesDir.appendingPathComponent(name))
                                .opacity(backgroundImageOpacity)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("第一章 山海之间")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(textColor.opacity(0.65))
                            Text("静夜阅读时，柔和的背景肌理与文字对比能让眼睛保持长久舒适。")
                                .font(.system(size: 16, design: .serif))
                                .foregroundStyle(textColor)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }

                Section("名称与颜色") {
                    TextField("方案名称", text: $name)
                        .accessibilityIdentifier("custom-theme-name")
                    ColorPicker("背景颜色", selection: $backgroundColor, supportsOpacity: false)
                    ColorPicker("文字颜色", selection: $textColor, supportsOpacity: false)
                }

                Section("背景图片（可选）") {
                    Button {
                        showImagePicker = true
                    } label: {
                        Label(backgroundImageName == nil ? "选择背景图片" : "更换背景图片", systemImage: "photo")
                    }
                    if backgroundImageName != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("图片不透明度：\(Int((backgroundImageOpacity * 100).rounded()))%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $backgroundImageOpacity, in: 0.1...1.0, step: 0.05)
                        }
                        Button("移除背景图片", role: .destructive) {
                            backgroundImageName = nil
                        }
                    }
                }
            }
            .navigationTitle("自定义阅读主题")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存并应用") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let theme = CustomReaderTheme(
                            id: themeId,
                            name: trimmed.isEmpty ? "自定义主题" : trimmed,
                            backgroundHex: CustomThemeColorCodec.hexString(from: backgroundColor),
                            textHex: CustomThemeColorCodec.hexString(from: textColor),
                            backgroundImageName: backgroundImageName,
                            backgroundImageOpacity: backgroundImageOpacity
                        )
                        if env.saveCustomTheme(theme, activate: true) {
                            dismiss()
                        }
                    }
                    .accessibilityIdentifier("custom-theme-save")
                }
            }
            .fileImporter(isPresented: $showImagePicker, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                let folder = env.paths.themesDir
                imageTask?.cancel()
                imageTask = Task {
                    do {
                        let name = try await Task.detached(priority: .userInitiated) {
                            try CustomThemeStore.importBackgroundImage(from: url, into: folder)
                        }.value
                        guard !Task.isCancelled else {
                            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                            return
                        }
                        draftImages.insert(name)
                        backgroundImageName = name
                    } catch {
                        if !Task.isCancelled { env.alertMessage = "无法导入背景图片。" }
                    }
                }
            }
            .onDisappear {
                imageTask?.cancel()
                let kept = Set(env.customThemes.compactMap(\.backgroundImageName))
                for name in draftImages.subtracting(kept) where LibraryPaths.isSafeFileName(name) {
                    try? FileManager.default.removeItem(at: env.paths.themesDir.appendingPathComponent(name))
                }
            }
        }
    }
}
