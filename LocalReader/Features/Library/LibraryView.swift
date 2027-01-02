import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum CollectionPickerMode: String, Identifiable {
    case add
    case remove

    var id: String { rawValue }

    var title: String {
        switch self {
        case .add: return "加入合集"
        case .remove: return "移出合集"
        }
    }
}

enum LibrarySortOption: String, CaseIterable, Identifiable {
    case recent
    case added
    case title
    case progress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: return "最近阅读"
        case .added: return "最近导入"
        case .title: return "书名"
        case .progress: return "阅读进度"
        }
    }

    var systemImage: String {
        switch self {
        case .recent: return "clock"
        case .added: return "square.and.arrow.down"
        case .title: return "textformat"
        case .progress: return "chart.bar.fill"
        }
    }
}

enum LibraryFilterOption: String, CaseIterable, Identifiable {
    case all
    case unread
    case reading
    case finished

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .unread: return "未读"
        case .reading: return "在读"
        case .finished: return "已读完"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "books.vertical"
        case .unread: return "circle"
        case .reading: return "book"
        case .finished: return "checkmark.circle"
        }
    }
}

enum LibraryQuery {
    static func apply(
        books: [Book],
        sort: LibrarySortOption,
        filter: LibraryFilterOption
    ) -> [Book] {
        let filtered = books.filter { book in
            switch filter {
            case .all:
                return true
            case .unread:
                return book.progression <= 0.001
            case .reading:
                return book.progression > 0.001 && !book.isFinished
            case .finished:
                return book.isFinished
            }
        }

        return filtered.enumerated().sorted { lhs, rhs in
            let left = lhs.element
            let right = rhs.element

            if left.isPinned != right.isPinned {
                return left.isPinned
            }

            switch sort {
            case .recent:
                let leftDate = left.lastOpenedAt ?? left.addedAt
                let rightDate = right.lastOpenedAt ?? right.addedAt
                if leftDate != rightDate {
                    return leftDate > rightDate
                }
            case .added:
                if left.addedAt != right.addedAt {
                    return left.addedAt > right.addedAt
                }
            case .title:
                let order = left.title.localizedStandardCompare(right.title)
                if order != .orderedSame {
                    return order == .orderedAscending
                }
            case .progress:
                if left.progression != right.progression {
                    return left.progression > right.progression
                }
            }

            // Stable, deterministic tie-breakers for equal primary keys.
            if left.addedAt != right.addedAt {
                return left.addedAt > right.addedAt
            }
            let titleOrder = left.title.localizedStandardCompare(right.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            if left.id != right.id {
                return left.id < right.id
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

struct LibraryView: View {
    @EnvironmentObject private var env: AppEnvironment
    let onOpen: (Book, ReadingLocator?) -> Void
    let onImport: () -> Void
    let onSettings: () -> Void
    let onVaultEntry: () -> Void
    var hideSettingsButton: Bool = false

    @AppStorage("librarySortOption") private var sortOptionRaw = LibrarySortOption.recent.rawValue
    @AppStorage("libraryFilterOption") private var filterOptionRaw = LibraryFilterOption.all.rawValue
    @AppStorage("shelfAppearance.v1") private var appearanceData = Data()
    @State private var editingAppearance = false
    @State private var exportBooks: CoverSelection?
    @State private var coverEdit: CoverSelection?
    @State private var visibleBook: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct CoverSelection: Identifiable {
        let id = UUID()
        let books: [Book]
    }

    private var appearance: ShelfAppearance { ShelfAppearance.decode(appearanceData) }
    private var selectedTXT: [Book] {
        env.books.filter { $0.format == .txt && selectedBookIDs.contains($0.id) }
    }

    @StateObject private var contentSearch = SearchCoordinator()
    @State private var searchText = ""
    @State private var searchFormatFilter: BookFormat?
    @State private var pendingDelete: Book?
    @State private var detailBook: Book?
    @State private var requestedAppend: (Book, ReadingLocator, ObjectIdentifier)?
    @State private var isDropTargeted = false
    @State private var passphraseTask: Task<Void, Never>?
    @State private var selectedCollectionID: String?
    @State private var selectedTag: String?
    @State private var showCollectionManager = false
    @State private var showFolderImporter = false
    @State private var showZIPImporter = false
    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<String> = []
    @State private var showBatchDeleteConfirm = false
    @State private var showBatchVaultGate = false
    @State private var collectionPickerMode: CollectionPickerMode?

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedSort: LibrarySortOption {
        LibrarySortOption(rawValue: sortOptionRaw) ?? .recent
    }

    private var selectedFilter: LibraryFilterOption {
        LibraryFilterOption(rawValue: filterOptionRaw) ?? .all
    }

    private var filteredBooks: [Book] {
        let base = selectedTag.map { tag in
            env.books.filter { env.tags(for: $0.id).contains(tag) }
        } ?? env.books
        return LibraryQuery.apply(books: base, sort: selectedSort, filter: selectedFilter)
    }

    private var allCollectionBookIDs: Set<String> {
        env.collectionBookIDs.values.reduce(into: Set<String>()) { partial, ids in
            partial.formUnion(ids)
        }
    }

    private var ungroupedBooks: [Book] {
        let grouped = allCollectionBookIDs
        return filteredBooks.filter { !grouped.contains($0.id) }
    }

    private var selectionBooks: [Book] {
        selectedCollectionID == nil ? filteredBooks : selectedCollectionBooks
    }

    private var selectedCollectionBooks: [Book] {
        guard let selectedCollectionID else { return filteredBooks }
        let ids = env.collectionBookIDs[selectedCollectionID] ?? []
        return LibraryQuery.apply(
            books: env.books.filter { ids.contains($0.id) },
            sort: selectedSort,
            filter: selectedFilter
        )
    }

    private var combinedHits: [SearchHit] { env.searchHits + contentSearch.hits }

    private var filteredSearchHits: [SearchHit] {
        guard let searchFormatFilter else { return combinedHits }
        return combinedHits.filter { $0.format == searchFormatFilter }
    }

    private var searchResultSummary: String {
        if let format = searchFormatFilter {
            return "找到 \(filteredSearchHits.count) 条结果 · \(format.displayName) 格式（共 \(combinedHits.count) 条）"
        }
        return "找到 \(combinedHits.count) 条结果"
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                if !trimmedSearch.isEmpty {
                    searchResultsView
                } else if env.books.isEmpty {
                    emptyStateView
                } else if !isSelecting, let selectedCollectionID, !env.collections.contains(where: { $0.id == selectedCollectionID }) {
                    shelfView
                } else if !isSelecting, filteredBooks.isEmpty, env.collections.isEmpty {
                    filteredEmptyStateView
                } else {
                    shelfView
                }

                statusOverlay
                if isSelecting {
                    selectionActionBar
                }
            }
            .background(
                NavigationBarEntryInstaller {
                    if !env.isPrivateMode, !isSelecting, !env.isLibraryBusy {
                        onVaultEntry()
                    }
                }
                .frame(width: 0, height: 0)
            )
            .navigationTitle(env.isPrivateMode ? "私密书架" : "我的书架")
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(env.isPrivateMode ? "搜索私密书籍" : "搜索书名、作者或正文")
            )
            .onChange(of: searchText) { _, newValue in
                handleSearchTextChange(newValue)
            }
            .onSubmit(of: .search) {
                handleSearchSubmit()
            }
            .onChange(of: env.isPrivateMode) { _, _ in
                passphraseTask?.cancel()
                searchText = ""
                searchFormatFilter = nil
                pendingDelete = nil
                detailBook = nil
                requestedAppend = nil
                coverEdit = nil
                exportBooks = nil
                editingAppearance = false
                visibleBook = nil
                selectedCollectionID = nil
                exitSelectionMode()
            }
            .onChange(of: env.collections.map(\.id)) { _, ids in
                if let selected = selectedCollectionID, !ids.contains(selected) {
                    selectedCollectionID = nil
                }
            }
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") {
                            exitSelectionMode()
                        }
                        .accessibilityIdentifier("library-select-cancel")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { editingAppearance = true } label: { Image(systemName: "square.grid.2x2") }
                            .accessibilityLabel("书架外观")
                            .accessibilityIdentifier("library-selection-appearance")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(selectedBookIDs.count == selectionBooks.count && !selectionBooks.isEmpty ? "取消全选" : "全选") {
                            if selectedBookIDs.count == selectionBooks.count && !selectionBooks.isEmpty {
                                selectedBookIDs.removeAll()
                            } else {
                                selectedBookIDs = Set(selectionBooks.map(\.id))
                            }
                        }
                        .accessibilityIdentifier("library-select-all")
                    }
                } else {
                    if env.isPrivateMode {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                env.lockPrivateVault()
                            } label: {
                                Image(systemName: "lock")
                            }
                            .accessibilityLabel("退出私密书架")
                            .accessibilityIdentifier("vault-lock")
                        }
                    }
                    if !hideSettingsButton {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: onSettings) {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("设置与备份")
                            .accessibilityIdentifier("library-settings")
                            .accessibilityAction(named: "更多操作") {
                                if !env.isPrivateMode && !env.isLibraryBusy { onVaultEntry() }
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button { editingAppearance = true } label: {
                                Label("书架外观", systemImage: "square.grid.2x2")
                            }
                            Section("排序") {
                                ForEach(LibrarySortOption.allCases) { option in
                                    Button {
                                        sortOptionRaw = option.rawValue
                                    } label: {
                                        Label(
                                            option.title,
                                            systemImage: selectedSort == option ? "checkmark" : option.systemImage
                                        )
                                    }
                                }
                            }
                            Section("筛选") {
                                ForEach(LibraryFilterOption.allCases) { option in
                                    Button {
                                        filterOptionRaw = option.rawValue
                                    } label: {
                                        Label(
                                            option.title,
                                            systemImage: selectedFilter == option ? "checkmark" : option.systemImage
                                        )
                                    }
                                }
                            }
                        } label: {
                            Image(
                                systemName: selectedFilter == .all
                                    ? "arrow.up.arrow.down.circle"
                                    : "line.3.horizontal.decrease.circle.fill"
                            )
                        }
                        .accessibilityLabel("排序与筛选")
                        .accessibilityIdentifier("library-sort-filter")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: onImport) {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("导入电子书")
                        .accessibilityIdentifier("library-import")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                showCollectionManager = true
                            } label: {
                                Label("合集管理", systemImage: "folder")
                            }
                            Divider()
                            Button {
                                showFolderImporter = true
                            } label: {
                                Label("导入文件夹…", systemImage: "folder.badge.plus")
                            }
                            Button {
                                showZIPImporter = true
                            } label: {
                                Label("导入 ZIP 压缩包…", systemImage: "doc.zipper")
                            }
                            Divider()
                            Button {
                                enterSelectionMode()
                            } label: {
                                Label("多选与批量操作", systemImage: "checkmark.circle")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("更多操作")
                        .accessibilityIdentifier("library-batch-import")
                    }
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                if urls.count == 1, let single = urls.first {
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: single.path, isDirectory: &isDirectory), isDirectory.boolValue {
                        env.importFolder(single)
                        return true
                    }
                    if single.pathExtension.lowercased() == "zip" {
                        env.importArchive(single)
                        return true
                    }
                }
                let bookURLs = urls.filter { ["txt", "epub", "pdf"].contains($0.pathExtension.lowercased()) }
                guard !bookURLs.isEmpty else {
                    env.alertMessage = "请拖入 TXT、EPUB 或 PDF 文件。"
                    return false
                }
                env.importFiles(bookURLs)
                return true
            } isTargeted: { isDropTargeted = $0 }
        }
        .sheet(isPresented: $editingAppearance) {
            ShelfAppearancePanel(draft: appearance) { appearanceData = $0.data }
        }
        .sheet(item: $exportBooks) { request in
            if !env.isPrivateMode { BookTransferExportView(books: request.books) }
        }
        .sheet(item: $coverEdit) { edit in
            LibraryCoverEditor(books: edit.books)
        }
        .confirmationDialog(
            "删除书籍",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { book in
            Button("删除《\(book.title)》及其笔记", role: .destructive) {
                env.deleteBook(book)
                pendingDelete = nil
            }
            Button("取消", role: .cancel) {
                pendingDelete = nil
            }
        } message: { _ in
            Text("原始文件、阅读进度、书签和划线笔记都会从本机移除，无法撤销。")
        }
        .sheet(item: $detailBook, onDismiss: {
            defer { requestedAppend = nil }
            guard let (book, locator, owner) = requestedAppend, ObjectIdentifier(env.database) == owner,
                  env.books.contains(where: { $0.id == book.id && $0.fileHash == book.fileHash }) else { return }
            onOpen(book, locator)
        }) { book in
            BookDetailView(bookId: book.id, openAppend: { current, locator in
                requestedAppend = (current, locator, ObjectIdentifier(env.database))
                detailBook = nil
            })
            .environmentObject(env)
        }
        .fileImporter(
            isPresented: $showFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first { env.importFolder(url) }
            case let .failure(error):
                if (error as NSError).code != NSUserCancelledError {
                    env.alertMessage = "选择文件夹失败：\(error.localizedDescription)"
                }
            }
        }
        .fileImporter(
            isPresented: $showZIPImporter,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first { env.importArchive(url) }
            case let .failure(error):
                if (error as NSError).code != NSUserCancelledError {
                    env.alertMessage = "选择 ZIP 失败：\(error.localizedDescription)"
                }
            }
        }
        .sheet(isPresented: $showCollectionManager) {
            CollectionManagerView()
                .environmentObject(env)
        }
        .sheet(item: $collectionPickerMode) { mode in
            CollectionPickerSheet(title: mode.title) { collectionID in
                let ids = Array(selectedBookIDs)
                let ok: Bool
                switch mode {
                case .add:
                    ok = env.batchAddBooksToCollection(bookIds: ids, collectionId: collectionID)
                case .remove:
                    ok = env.batchRemoveBooksFromCollection(bookIds: ids, collectionId: collectionID)
                }
                if ok { exitSelectionMode() }
            }
            .environmentObject(env)
        }
        .sheet(isPresented: $showBatchVaultGate) {
            VaultGateSheet(title: "验证身份以移出私密库") {
                let ids = Array(selectedBookIDs)
                Task { @MainActor in
                    let ok = await env.batchMoveBooksOutOfPrivate(ids: ids)
                    if ok { exitSelectionMode() }
                }
            }
            .environmentObject(env)
        }
        .confirmationDialog(
            "批量删除书籍",
            isPresented: $showBatchDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除选中的 \(selectedBookIDs.count) 本及其笔记", role: .destructive) {
                let ids = Array(selectedBookIDs)
                Task { @MainActor in
                    if await env.batchDeleteBooks(ids: ids) {
                        exitSelectionMode()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("原始文件、阅读进度、书签和划线笔记都会从本机移除，无法撤销。")
        }
        .onChange(of: env.allTags) { _, tags in
            if let current = selectedTag, !tags.contains(current) {
                selectedTag = nil
            }
        }
        .onChange(of: env.searchRevision) { _, _ in contentSearch.reset() }
        .onDisappear {
            contentSearch.stop()
            passphraseTask?.cancel()
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label(
                env.isPrivateMode ? "私密书架还是空的" : "书架还是空的",
                systemImage: env.isPrivateMode ? "lock.shield" : "books.vertical"
            )
        } description: {
            Text(
                env.isPrivateMode
                    ? "导入本机 TXT、EPUB 或 PDF，将直接加密存入私密库。"
                    : "导入本机 TXT、EPUB 或 PDF，书和笔记只保存在这台设备。"
            )
        } actions: {
            Button("导入电子书", action: onImport)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }

    private var filteredEmptyStateView: some View {
        ContentUnavailableView {
            Label("没有符合条件的书籍", systemImage: selectedFilter.systemImage)
        } description: {
            if let selectedTag {
                Text("当前筛选为“\(selectedFilter.title)” · 标签“#\(selectedTag)”，可以切换或清除筛选条件。")
            } else {
                Text("当前筛选为“\(selectedFilter.title)”，可以切换筛选条件查看其他书籍。")
            }
        } actions: {
            Button("查看全部") {
                filterOptionRaw = LibraryFilterOption.all.rawValue
                selectedTag = nil
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("library-filter-reset")
        }
    }

    private var shelfView: some View {
        GeometryReader { geometry in
            shelfContent(width: max(0, geometry.size.width - 36))
        }
    }

    private func shelfContent(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isSelecting {
                    Text("已选 \(selectedBookIDs.count) / \(selectionBooks.count) 本，点击书籍卡片勾选")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 18)
                    bookGrid(selectionBooks, width: width)
                } else if let selectedCollectionID,
                          let collection = env.collections.first(where: { $0.id == selectedCollectionID }) {
                    HStack {
                        Button {
                            self.selectedCollectionID = nil
                        } label: {
                            Label("全部书籍", systemImage: "chevron.left")
                                .font(.subheadline.weight(.medium))
                        }
                        .accessibilityIdentifier("collection-back-all")
                        Spacer()
                        Text("\(collection.name) · \(selectedCollectionBooks.count) 本")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 18)
                    if selectedCollectionBooks.isEmpty {
                        Text("这个合集里还没有符合条件的书籍，可从“全部书籍”进入多选后批量加入合集。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 18)
                            .padding(.top, 24)
                    } else {
                        bookGrid(selectedCollectionBooks, width: width)
                    }
                } else {
                    if appearance.showContinueReadingCard, let recent = continueReadingBook {
                        continueReadingCard(for: recent)
                    }
                    if !env.allTags.isEmpty {
                        tagFilterStrip
                    }
                    if !env.collections.isEmpty {
                        collectionStrip
                    }
                    if ungroupedBooks.isEmpty && !env.collections.isEmpty {
                        Text("所有书籍都已归入合集，点击上方合集卡片展开查看。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 18)
                            .padding(.top, 12)
                    } else {
                        bookGrid(ungroupedBooks, width: width)
                    }
                }
            }
            .frame(width: width + 36, alignment: .leading)
            .padding(.top, 10)
            .padding(.bottom, isSelecting ? 170 : 44)
        }
        .scrollPosition(id: $visibleBook, anchor: .top)
        .scrollDismissesKeyboard(.immediately)
    }

    private var continueReadingBook: Book? {
        env.books
            .filter { $0.lastOpenedAt != nil }
            .max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }
    }

    private func continueReadingCard(for book: Book) -> some View {
        let coverURL = book.coverRecipe?.source == .generated ? nil : (env.isPrivateMode ? nil : env.coverURL(for: book))
        let pct = Int((min(max(book.progression, 0), 1) * 100).rounded())
        return Button {
            onOpen(book, nil)
        } label: {
            HStack(spacing: 14) {
                BookCoverImage(book: book, url: coverURL, cache: env.shelfCovers)
                    .frame(width: 48, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
                VStack(alignment: .leading, spacing: 5) {
                    Text("继续阅读")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(book.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    ProgressView(value: min(max(book.progression, 0), 1))
                        .tint(Color.accentColor)
                    Text("\(book.format.displayName) · 已读 \(pct)%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18)
        .accessibilityIdentifier("shelf-continue-reading-card")
    }

    private var tagFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tagChip(title: "全部标签", tag: nil)
                ForEach(env.allTags, id: \.self) { tag in
                    tagChip(title: "#\(tag)", tag: tag)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 2)
        }
    }

    private func tagChip(title: String, tag: String?) -> some View {
        let isSelected = selectedTag == tag
        return Button {
            selectedTag = tag
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    isSelected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private var collectionStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("合集")
                .font(.headline)
                .padding(.horizontal, 18)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(env.collections) { collection in
                        CollectionFolderCard(
                            collection: collection,
                            bookCount: env.bookIDs(inCollection: collection.id).count,
                            onOpen: { selectedCollectionID = collection.id },
                            onManage: { showCollectionManager = true }
                        )
                        .frame(width: 156)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func bookGrid(_ books: [Book], width: CGFloat) -> some View {
        let prefs = appearance
        let style = prefs.style
        let mode = prefs.mode
        let count = style.columnCount(mode: mode, usableWidth: width, type: typeSize)
        let gap = style.gap(mode)
        let cellWidth = max(0, (width - gap * CGFloat(count - 1)) / CGFloat(count))
        let item = GridItem(.fixed(cellWidth), spacing: gap, alignment: .top)
        let rowSpacing: CGFloat = mode == .grid ? (style.compact ? 14 : 24) : (mode == .wall ? gap : 0)
        return LazyVGrid(
            columns: Array(repeating: item, count: count),
            alignment: .leading,
            spacing: rowSpacing
        ) {
            ForEach(books) { book in
                BookCardView(
                    book: book,
                    coverURL: mode == .minimal || book.coverRecipe?.source == .generated ? nil : (env.isPrivateMode ? nil : env.coverURL(for: book)),
                    coverCache: env.shelfCovers,
                    onOpen: { onOpen(book, nil) },
                    onInfo: { detailBook = book },
                    onDelete: { pendingDelete = book },
                    isSelecting: isSelecting,
                    isSelected: selectedBookIDs.contains(book.id),
                    onToggleSelection: { toggleSelection(book) },
                    appearance: prefs,
                    onEditCover: { coverEdit = CoverSelection(books: [book]) },
                    onExport: env.isPrivateMode ? nil : { exportBooks = CoverSelection(books: [book]) },
                    onTogglePin: { _ = env.setBookPinned(bookId: book.id, pinned: !book.isPinned) }
                )
                .id(book.id)
            }
        }
        .scrollTargetLayout()
        .frame(width: width, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.top, 4)
    }

    private var selectionActionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text(selectedBookIDs.isEmpty ? "请选择书籍" : "已选 \(selectedBookIDs.count) 本")
                    .foregroundStyle(.secondary)
                if !env.isPrivateMode && !selectedBookIDs.isEmpty {
                    Button("导出") {
                        exportBooks = CoverSelection(books: env.books.filter { selectedBookIDs.contains($0.id) })
                    }.accessibilityIdentifier("library-batch-export")
                }
                let txt = selectedTXT
                if !txt.isEmpty {
                    Button("更换 TXT 封面（\(txt.count)）") { coverEdit = CoverSelection(books: txt) }
                        .disabled(env.isLibraryBusy)
                        .accessibilityIdentifier("library-batch-cover")
                }
            }
            .font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                batchActionButton(
                    title: "加入合集",
                    systemImage: "folder.badge.plus",
                    identifier: "library-batch-collection"
                ) {
                    guard !selectedBookIDs.isEmpty else { return }
                    collectionPickerMode = .add
                }
                batchActionButton(
                    title: "移出合集",
                    systemImage: "folder.badge.minus",
                    identifier: "library-batch-remove-collection"
                ) {
                    guard !selectedBookIDs.isEmpty else { return }
                    collectionPickerMode = .remove
                }
                if env.isPrivateMode {
                    batchActionButton(
                        title: "移出私密库",
                        systemImage: "tray.and.arrow.up",
                        identifier: "library-batch-private"
                    ) {
                        guard !selectedBookIDs.isEmpty else { return }
                        showBatchVaultGate = true
                    }
                }
                batchActionButton(
                    title: "删除",
                    systemImage: "trash",
                    identifier: "library-batch-delete",
                    destructive: true
                ) {
                    guard !selectedBookIDs.isEmpty else { return }
                    showBatchDeleteConfirm = true
                }
            }
            .disabled(selectedBookIDs.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func batchActionButton(
        title: String,
        systemImage: String,
        identifier: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(destructive ? Color.red : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(selectedBookIDs.isEmpty ? 0.45 : 1)
        .accessibilityIdentifier(identifier)
    }

    private func enterSelectionMode() {
        selectedBookIDs.removeAll()
        isSelecting = true
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedBookIDs.removeAll()
    }

    private func toggleSelection(_ book: Book) {
        if selectedBookIDs.contains(book.id) {
            selectedBookIDs.remove(book.id)
        } else {
            selectedBookIDs.insert(book.id)
        }
    }

    private var searchResultsView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if !contentSearch.running {
                    Button {
                        contentSearch.start(trimmedSearch, books: env.books, environment: env)
                    } label: {
                        Label(contentSearch.started ? "重新搜索全部正文" : "在全部书籍正文中搜索", systemImage: "text.magnifyingglass")
                    }
                    .accessibilityIdentifier("search-all-content")
                    .disabled(env.isLibraryBusy)
                }
                SearchProgress(search: contentSearch)
                if combinedHits.isEmpty {
                    if !contentSearch.started {
                        Text("没有匹配的书名或作者").foregroundStyle(.secondary)
                    } else if !contentSearch.running && contentSearch.message == nil {
                        ContentUnavailableView.search(text: trimmedSearch)
                            .padding(.top, 72)
                    }
                } else {
                    searchFormatFilterBar
                    Text(searchResultSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    if filteredSearchHits.isEmpty {
                        filteredSearchEmptyState
                    } else {
                        ForEach(filteredSearchHits) { hit in
                            Button {
                                if let book = env.books.first(where: { $0.id == hit.bookId }) {
                                    onOpen(book, hit.locator)
                                }
                            } label: {
                                SearchResultRow(hit: hit)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("global-search-hit")
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 44)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var searchFormatFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                searchFormatChip(
                    title: "全部",
                    format: nil,
                    identifier: "global-search-filter-all"
                )
                ForEach(BookFormat.allCases, id: \.self) { format in
                    searchFormatChip(
                        title: format.displayName,
                        format: format,
                        identifier: "global-search-filter-\(format.rawValue)"
                    )
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func searchFormatChip(
        title: String,
        format: BookFormat?,
        identifier: String
    ) -> some View {
        let isSelected = searchFormatFilter == format
        return Button {
            searchFormatFilter = format
        } label: {
            Text(title)
                .font(.footnote.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(
                    isSelected
                        ? Color.accentColor
                        : Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(
                            isSelected ? Color.clear : Color.primary.opacity(0.10),
                            lineWidth: 1
                        )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var filteredSearchEmptyState: some View {
        ContentUnavailableView {
            Label("该格式暂无结果", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            if let format = searchFormatFilter {
                Text("当前只看 \(format.displayName)，其他格式共有 \(combinedHits.count) 条匹配，可切换格式查看。")
            } else {
                Text("当前筛选条件下没有匹配结果。")
            }
        } actions: {
            Button("查看全部格式") {
                searchFormatFilter = nil
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("global-search-filter-reset")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 36)
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if env.isImporting {
            HStack(spacing: 10) {
                ProgressView()
                Text(env.importStatus ?? "正在导入…")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .padding(.bottom, 20)
        } else if let status = env.importStatus {
            Text(status)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.bottom, 20)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func handleSearchTextChange(_ newValue: String) {
        contentSearch.reset()
        passphraseTask?.cancel()
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !env.isPrivateMode, !trimmed.isEmpty {
            passphraseTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                let matches = await VaultGateVerifier.shared.matchesSearch(trimmed)
                guard !Task.isCancelled, matches else { return }
                await MainActor.run {
                    guard !env.isPrivateMode else { return }
                    searchText = ""
                    env.updateSearch(query: "")
                    onVaultEntry()
                }
            }
        }
        env.updateSearch(query: newValue)
        if trimmed.isEmpty {
            searchFormatFilter = nil
        }
    }

    private func handleSearchSubmit() {
        handleSearchTextChange(searchText)
    }
}

struct BookCardView: View {
    let book: Book
    let coverURL: URL?
    var coverCache: ShelfCoverCache? = nil
    let onOpen: () -> Void
    let onInfo: () -> Void
    let onDelete: () -> Void
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: (() -> Void)? = nil

    var appearance = ShelfAppearance()
    var onEditCover: (() -> Void)?
    var onExport: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
    private var mode: ShelfMode { appearance.mode }
    private var style: ShelfStyle { appearance.style }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isSelecting { onToggleSelection?() } else { onOpen() }
            } label: {
                card
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("book-\(book.format.rawValue)")
            .accessibilityLabel("\(book.title)，\(displayAuthor)\(isSelecting ? (isSelected ? "，已选中" : "，未选中") : "")")
            .accessibilityValue(progressLabel)
            if !mode.usesColumns { actions }
        }
        .padding(.horizontal, isSelecting && !mode.usesColumns ? 9 : 0)
        .overlay(alignment: mode == .wall ? .bottomTrailing : .topTrailing) {
            if mode.usesColumns {
                actions.padding(mode == .wall ? 3 : 6)
                    .frame(maxWidth: .infinity, alignment: isSelecting ? .leading : .trailing)
            }
        }
        .overlay {
            if isSelecting && isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if !mode.usesColumns { Divider() }
        }
        .contextMenu { if !isSelecting { menuItems } }
    }

    @ViewBuilder private var actions: some View {
        if isSelecting {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .background(.regularMaterial, in: Circle())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            Menu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .font(.caption.bold())
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.08)))
            }
            .accessibilityLabel("书籍操作")
            .accessibilityIdentifier("book-menu-\(book.format.rawValue)")
        }
    }

    @ViewBuilder private var menuItems: some View {
        if let onTogglePin {
            Button(action: onTogglePin) {
                Label(book.isPinned ? "取消置顶" : "置顶到书架", systemImage: book.isPinned ? "pin.slash" : "pin")
            }
        }
        Button(action: onInfo) { Label("书籍信息", systemImage: "info.circle") }
        if let onExport {
            Button(action: onExport) { Label("导出本书与阅读数据", systemImage: "square.and.arrow.up") }
        }
        if let onEditCover {
            Button(action: onEditCover) { Label("更换封面", systemImage: "photo") }
        }
        Button(role: .destructive, action: onDelete) { Label("删除书籍", systemImage: "trash") }
    }

    @ViewBuilder private var card: some View {
        switch mode {
        case .grid:
            VStack(alignment: .leading, spacing: style.compact ? 5 : 8) {
                cover
                metadata
            }
        case .wall:
            cover
        case .list:
            HStack(spacing: 14) {
                cover.frame(width: style.compact ? 54 : 70)
                VStack(alignment: .leading, spacing: 6) { metadata }
            }
            .padding(.vertical, style.compact ? 8 : 14)
        case .minimal:
            HStack(spacing: 8) {
                if book.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
                Text(book.title).font(.body).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if style.progress.showsNumber { number.layoutPriority(1) }
            }
            .padding(.vertical, style.compact ? 8 : 14)
            .frame(minHeight: 44)
        }
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                BookCoverImage(book: book, url: coverURL, cache: coverCache)
            }
            .overlay(alignment: .leading) {
                if style.spine {
                    LinearGradient(colors: [.black.opacity(0.18), .white.opacity(0.12), .black.opacity(0.10), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 10)
                }
            }
            .overlay(alignment: .topLeading) {
                if book.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.62), in: Circle())
                        .padding(5)
                        .accessibilityLabel("已置顶")
                }
            }
            .overlay(alignment: mode == .wall ? .bottomLeading : .bottomTrailing) {
                if style.showFormat {
                    Text(book.format.displayName)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(5)
                }
            }
            .overlay(alignment: .bottom) {
                if mode == .wall && style.progress.showsBar {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear).tint(progressColor)
                        .background(.white.opacity(0.6))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: mode == .wall ? 4 : 8, style: .continuous))
            .shadow(color: .black.opacity(0.13), radius: mode == .wall ? 2 : 5, y: 3)
    }

    @ViewBuilder private var metadata: some View {
        if style.showTitle || mode == .list {
            Text(book.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2, reservesSpace: mode == .grid)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if style.showAuthor {
            Text(displayAuthor)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if style.progress != .hidden {
            VStack(alignment: .leading, spacing: 4) {
                if style.progress.showsBar { ProgressView(value: progress).tint(progressColor) }
                if style.progress.showsNumber { number }
            }
        }
    }

    private var progress: Double { min(max(book.progression, 0), 1) }

    private var number: some View {
        Text(progressLabel)
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1, reservesSpace: true)
    }

    private var displayAuthor: String {
        book.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未知作者" : book.author
    }

    private var progressLabel: String {
        if book.txtAppendStartUTF16 != nil { return "有更新" }
        if book.progression <= 0.001 { return "未读" }
        if book.progression >= 0.999 { return "已读完" }
        return "已读 \(Int((book.progression * 100).rounded()))%"
    }

    private var progressColor: Color {
        book.isFinished ? .green : .accentColor
    }
}

struct BookDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let bookId: String
    var openAppend: ((Book, ReadingLocator) -> Void)?

    @State private var bookmarks: [Bookmark] = []
    @State private var highlights: [Highlight] = []
    @State private var sharePayload: SharePayload?
    @State private var showResetConfirm = false
    @State private var showDeleteConfirm = false
    @State private var showMoveOutConfirm = false
    @State private var isMoving = false
    @State private var verifyMoveOut = false
    @State private var localMessage: String?
    @State private var showTimeline = false
    @State private var exportSingle = false
    @State private var showImportNote = false
    @State private var showEditMetadata = false
    @State private var showEditTags = false
    @State private var showTXTRules = false
    @State private var indexEnabled = false
    @State private var indexSegmentCount = 0
    @State private var indexWorking = false
    @State private var indexMessage: String?

    private var currentBook: Book? {
        if let book = env.books.first(where: { $0.id == bookId }) {
            return book
        }
        return try? env.database.book(id: bookId)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let book = currentBook {
                    TXTRevisionHost(book: book, openAppend: openAppend) { actions in
                        detailForm(for: book, revision: actions)
                    }
                } else {
                    ContentUnavailableView(
                        "书籍不存在",
                        systemImage: "book.closed",
                        description: Text("这本书可能已被删除。")
                    )
                }
            }
            .navigationTitle("书籍信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task(id: env.annotationRevision) {
                refreshAnnotations()
                refreshIndexStatus()
            }
            .task(id: env.searchIndexRevision) {
                refreshIndexStatus()
            }
            .sheet(item: $sharePayload) { payload in
                ShareSheet(activityItems: [payload.url], onComplete: {
                    if payload.url.standardizedFileURL.pathComponents.contains("LocalReaderExports") {
                        try? FileManager.default.removeItem(at: payload.url)
                    }
                })
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $exportSingle) {
                if let book = currentBook, !env.isPrivateMode { BookTransferExportView(books: [book]) }
            }
            .sheet(isPresented: $showImportNote) {
                ImportNoteEditor(ids: [bookId]).environmentObject(env)
            }
            .sheet(isPresented: $showEditMetadata) {
                if let book = currentBook {
                    BookMetadataEditorSheet(book: book)
                        .environmentObject(env)
                }
            }
            .sheet(isPresented: $showEditTags) {
                if let book = currentBook {
                    BookTagEditorSheet(book: book)
                        .environmentObject(env)
                }
            }
            .sheet(isPresented: $showTXTRules) {
                if let book = currentBook {
                    NavigationStack {
                        TXTRulesPanel(book: book)
                            .environmentObject(env)
                            .navigationTitle("文本净化与批量替换")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { showTXTRules = false }
                                }
                            }
                    }
                }
            }
            .sheet(isPresented: $showTimeline) {
                BookTimelineView(bookId: bookId)
                    .environmentObject(env)
            }
            .confirmationDialog(
                "重置阅读进度",
                isPresented: $showResetConfirm,
                titleVisibility: .visible
            ) {
                Button("确认重置", role: .destructive) {
                    env.resetProgress(bookId: bookId)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清除这本书的阅读位置和进度，书签与划线笔记不会受影响。")
            }
            .confirmationDialog(
                "删除本书",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除《\(currentBook?.title ?? "本书")》及其笔记", role: .destructive) {
                    guard let book = currentBook else {
                        dismiss()
                        return
                    }
                    env.deleteBook(book)
                    if !env.books.contains(where: { $0.id == bookId }) {
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("原始文件、阅读进度、书签和划线笔记都会从本机移除，无法撤销。")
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
        .confirmationDialog(
            "移出私密库",
            isPresented: $showMoveOutConfirm,
            titleVisibility: .visible
        ) {
            Button("移出到普通书架") { verifyMoveOut = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("移出后会恢复为普通书库文件，并出现在普通书架中。")
        }
        .sheet(isPresented: $verifyMoveOut) {
            VaultGateSheet(title: "验证身份以移出私密库") {
                Task {
                    isMoving = true
                    _ = await env.moveBookOutOfPrivate(bookId: bookId)
                    isMoving = false
                    if !env.books.contains(where: { $0.id == bookId }) {
                        dismiss()
                    }
                }
            }
            .environmentObject(env)
        }
    }

    private func detailForm(for book: Book, revision: TXTRevisionActions) -> some View {
        Form {
            Section("书籍") {
                LabeledContent("书名", value: book.title)
                LabeledContent("作者", value: book.author.isEmpty ? "未知作者" : book.author)
                Button {
                    showEditMetadata = true
                } label: {
                    Label("编辑书名与作者", systemImage: "pencil")
                }
                .accessibilityIdentifier("book-detail-edit-metadata")
                Button {
                    showEditTags = true
                } label: {
                    HStack {
                        Label("标签", systemImage: "tag")
                        Spacer()
                        let tags = env.tags(for: book.id)
                        Text(tags.isEmpty ? "添加标签" : tags.joined(separator: "、"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityIdentifier("book-detail-edit-tags")
                Button { showImportNote = true } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("推荐语与感想", systemImage: "text.bubble")
                        Text(book.importNote ?? "记下为什么想读这本书")
                            .foregroundStyle(.secondary).font(.subheadline).lineLimit(4)
                    }
                }
                .accessibilityIdentifier("book-detail-note")
                Toggle(
                    isOn: Binding(
                        get: { book.isPinned },
                        set: { env.setBookPinned(bookId: book.id, pinned: $0) }
                    )
                ) {
                    Label("置顶到书架", systemImage: "pin")
                }
                .accessibilityIdentifier("book-detail-pin-toggle")
                LabeledContent("格式", value: book.format.displayName)
                LabeledContent("文件大小", value: formattedFileSize(book.fileSize))
                LabeledContent("导入时间", value: formattedDate(book.addedAt))
                LabeledContent(
                    "最近阅读",
                    value: book.lastOpenedAt.map(formattedDate) ?? "尚未阅读"
                )
            }

            Section("阅读与笔记") {
                LabeledContent("进度", value: book.txtAppendStartUTF16 == nil
                               ? progressDescription(book.progression) : "有更新 · " + min(99, Int(book.progression * 100)).description + "%")
                LabeledContent("书签数", value: "\(bookmarks.count)")
                LabeledContent("划线数", value: "\(highlights.count)")
            }

            Section {
                LabeledContent(
                    "本书索引",
                    value: indexEnabled ? "已建立 · \(indexSegmentCount) 条片段" : "未建立"
                )
                if indexWorking {
                    ProgressView("正在处理本书索引…")
                }
                Button(indexEnabled ? "重新建立本书索引" : "建立本书索引") {
                    rebuildIndex(for: book)
                }
                .disabled(indexWorking || env.isLibraryBusy)
                .accessibilityIdentifier("book-index-rebuild")
                if indexEnabled || indexSegmentCount > 0 {
                    Button("清除本书索引") { clearIndex(for: book) }
                        .disabled(indexWorking || env.isLibraryBusy)
                        .accessibilityIdentifier("book-index-clear")
                }
                if let indexMessage {
                    Text(indexMessage).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("全文搜索")
            } footer: {
                Text("只处理当前书籍，不改动其他书的索引。清除索引不会删除原书、进度、书签、划线或笔记。")
            }
            if book.format == .txt {
                Section {
                    Button {
                        showTXTRules = true
                    } label: {
                        Label("文本净化与批量替换", systemImage: "wand.and.stars")
                    }
                    .accessibilityIdentifier("book-detail-txt-rules")
                    revision
                }
            }

            Section("操作") {
                if !env.isPrivateMode {
                    Button { exportSingle = true } label: {
                        Label("导出本书与阅读数据", systemImage: "square.and.arrow.up.on.square")
                    }.accessibilityIdentifier("book-detail-transfer")
                }
                if book.format == .txt || book.format == .pdf {
                    PureLibroSingleProgressButton(book: book) { message in
                        localMessage = message
                    }
                    .environmentObject(env)
                }
                Button {
                    showTimeline = true
                } label: {
                    Label("本书笔记时间线", systemImage: "clock.arrow.circlepath")
                }
                .accessibilityIdentifier("book-detail-timeline")

                Button {
                    exportNotes(for: book)
                } label: {
                    Label("导出本书书签与笔记", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("book-detail-export-notes")
                .disabled(bookmarks.isEmpty && highlights.isEmpty)

                Button {
                    showResetConfirm = true
                } label: {
                    Label("重置阅读进度", systemImage: "arrow.counterclockwise")
                }
                .accessibilityIdentifier("book-detail-reset-progress")

                if env.isPrivateMode {
                    Button {
                        showMoveOutConfirm = true
                    } label: {
                        Label("移出私密库", systemImage: "tray.and.arrow.up")
                    }
                    .disabled(isMoving)
                    .accessibilityIdentifier("book-detail-move-out-private")
                }

                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("删除本书", systemImage: "trash")
                }
                .accessibilityIdentifier("book-detail-delete")
            }
        }
    }

    private func refreshIndexStatus() {
        let status = env.searchIndexStatus(for: bookId)
        indexEnabled = status.enabled
        indexSegmentCount = status.count
    }

    private func rebuildIndex(for book: Book) {
        guard !indexWorking else { return }
        indexWorking = true
        indexMessage = nil
        Task {
            defer { indexWorking = false }
            if let count = await env.rebuildSearchIndex(for: book) {
                indexMessage = count > 0
                    ? "本书索引已更新，共 \(count) 条片段。"
                    : "未提取到可索引正文，本书当前未建立全文索引。"
            }
            refreshIndexStatus()
        }
    }

    private func clearIndex(for book: Book) {
        guard !indexWorking else { return }
        indexWorking = true
        indexMessage = nil
        Task {
            defer { indexWorking = false }
            if await env.clearSearchIndex(for: book) {
                indexMessage = "本书索引已清除，原书和阅读记录均已保留。"
            }
            refreshIndexStatus()
        }
    }

    private func refreshAnnotations() {
        bookmarks = env.bookmarks(for: bookId)
        highlights = env.highlights(for: bookId)
    }

    private func exportNotes(for book: Book) {
        do {
            let url = try NotesExportService.export(
                book: book,
                bookmarks: bookmarks,
                highlights: highlights
            )
            sharePayload = SharePayload(url: url)
        } catch {
            localMessage = "导出书签与笔记失败：\(error.localizedDescription)"
        }
    }

    private func formattedFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private func progressDescription(_ progression: Double) -> String {
        if progression <= 0.001 { return "未读" }
        if progression >= 0.999 { return "已读完" }
        return "已读 \(Int((progression * 100).rounded()))%"
    }
}

private struct BookMetadataEditorSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let book: Book

    @State private var title: String
    @State private var author: String

    init(book: Book) {
        self.book = book
        _title = State(initialValue: book.title)
        _author = State(initialValue: book.author)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("书名", text: $title)
                        .accessibilityIdentifier("book-metadata-title")
                    TextField("作者（可选）", text: $author)
                        .accessibilityIdentifier("book-metadata-author")
                } footer: {
                    Text("仅修改书架显示信息，不会更改原书文件。")
                }
            }
            .navigationTitle("编辑书籍信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if env.updateBookMetadata(bookId: book.id, title: title, author: author) {
                            dismiss()
                        }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("book-metadata-save")
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct BookTagEditorSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let book: Book

    @State private var selectedTags: [String]
    @State private var input = ""

    init(book: Book) {
        self.book = book
        _selectedTags = State(initialValue: [])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("当前标签（\(selectedTags.count)/12）") {
                    if selectedTags.isEmpty {
                        Text("尚未添加标签")
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(selectedTags, id: \.self) { tag in
                                    Button {
                                        selectedTags.removeAll { $0 == tag }
                                    } label: {
                                        Label(tag, systemImage: "xmark.circle.fill")
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("新增标签") {
                    HStack {
                        TextField("例如：科幻、待读、睡前", text: $input)
                            .accessibilityIdentifier("book-tag-input")
                            .onSubmit(addInputTag)
                        Button("添加", action: addInputTag)
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedTags.count >= 12)
                    }
                }

                if !env.allTags.isEmpty {
                    Section("已有标签（点选切换）") {
                        ForEach(env.allTags, id: \.self) { tag in
                            let chosen = selectedTags.contains(tag)
                            Button {
                                if chosen {
                                    selectedTags.removeAll { $0 == tag }
                                } else if selectedTags.count < 12 {
                                    selectedTags.append(tag)
                                }
                            } label: {
                                HStack {
                                    Text("#\(tag)")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if chosen {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("编辑标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if env.setTags(selectedTags, for: book.id) {
                            dismiss()
                        }
                    }
                    .accessibilityIdentifier("book-tag-save")
                }
            }
            .onAppear {
                selectedTags = env.tags(for: book.id)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addInputTag() {
        let trimmed = String(input.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        guard !trimmed.isEmpty, !selectedTags.contains(trimmed), selectedTags.count < 12 else {
            input = ""
            return
        }
        selectedTags.append(trimmed)
        input = ""
    }
}

@MainActor
final class ShelfCoverCache {
    struct Key: Hashable {
        let path: String?
        let url: URL?
        let recipe: LibraryCoverRecipe?
        let title: String
        let author: String
        let night: Bool
        let scope: UUID?
    }

    let id = UUID()
    private var store: PrivateVaultStore?
    private var images: [Key: UIImage] = [:]
    private var order: [Key] = []
    private var valid = true

    init(store: PrivateVaultStore? = nil) { self.store = store }

    func invalidate() {
        valid = false
        store = nil
        images.removeAll()
        order.removeAll()
    }

    func load(_ key: Key, book: Book) async -> UIImage? {
        guard valid, !Task.isCancelled, key.scope == id else { return nil }
        if let cached = images[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return cached
        }
        let image: UIImage?
        if let recipe = key.recipe, recipe.source == .generated {
            image = await LibraryCoverRenderer.shared.preview(
                LibraryCoverDraft(book: book, recipe: recipe), compact: true, night: key.night)
        } else if let store, let path = key.path {
            image = await LibraryCoverRenderer.shared.privateThumbnail(path, store: store)
        } else if let url = key.url {
            image = await LibraryCoverRenderer.thumbnail(at: url, maxPixelSize: 840)
        } else { return nil }
        guard valid, !Task.isCancelled, let image else { return nil }
        if images[key] == nil {
            if order.count >= 24 { images.removeValue(forKey: order.removeFirst()) }
            order.append(key)
            images[key] = image
        }
        return images[key]
    }
}

struct BookCoverImage: View {
    @Environment(\.colorScheme) private var scheme
    let book: Book
    private var title: String { book.title }
    private var author: String { book.author }
    private var format: BookFormat { book.format }
    let url: URL?
    let cache: ShelfCoverCache?
    @State private var loaded: (ShelfCoverCache.Key, UIImage)?

    var body: some View {
        let key = ShelfCoverCache.Key(path: book.coverPath, url: url, recipe: book.coverRecipe,
                                      title: title, author: author, night: scheme == .dark, scope: cache?.id)
        ZStack {
            if let loaded, loaded.0 == key {
                Image(uiImage: loaded.1)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                LinearGradient(
                    colors: [Color(red: 0.20, green: 0.31, blue: 0.27), Color(red: 0.45, green: 0.56, blue: 0.46)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: format.systemImage)
                        .font(.title2)
                    Text(title)
                        .font(.headline)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                    Text(author)
                        .font(.caption)
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.9))
                .padding(16)
            }
        }
        .task(id: key) {
            if loaded?.0 == key { return }
            loaded = nil
            if let cache, let image = await cache.load(key, book: book), !Task.isCancelled {
                loaded = (key, image)
            } else if cache == nil, let url,
                      let image = await LibraryCoverRenderer.thumbnail(at: url, maxPixelSize: 840), !Task.isCancelled {
                loaded = (key, image)
            }
        }
    }
}

struct SearchResultRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(hit.format.displayName)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(hit.format == .txt ? Color.orange.opacity(0.16) : Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(hit.format == .txt ? Color.orange : Color.accentColor)
                Text(hit.bookTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(hit.title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(hit.snippet)
                .font(.footnote)
                .foregroundStyle(.primary.opacity(0.86))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
