import SwiftUI
import UniformTypeIdentifiers

/// This sheet owns transient previews only. No preference, disk cache or shared
/// thumbnail cache contains a title, an image, or an identifier from the vault.
struct LibraryCoverEditor: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var owner: AppDatabase?
    @State private var drafts: [LibraryCoverDraft]
    @State private var excluded: Set<String>
    @State private var picking = false
    @State private var confirming = false
    @State private var working = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    init(books: [Book]) {
        let editable = books.count > 1 ? books.filter { $0.format == .txt } : books
        _drafts = State(initialValue: editable.map { book in
            LibraryCoverDraft(book: book, recipe: Self.next(for: book, after: book.coverRecipe))
        })
        let protected = editable.filter { $0.coverRecipe?.source == .custom }.map(\.id)
        _excluded = State(initialValue: editable.count > 1 ? Set(protected) : [])
    }

    private static func next(for book: Book, after previous: LibraryCoverRecipe?) -> LibraryCoverRecipe {
        if let previous, previous.source == .generated {
            return .generated(hash: String(previous.seed, radix: 16), variant: 1)
        }
        return .generated(hash: book.fileHash)
    }

    var body: some View {
        NavigationStack {
            Group {
                if owner === env.database {
                    editor
                } else {
                    Color.clear
                }
            }
            .navigationTitle(drafts.count > 1 ? "批量更换封面" : "更换封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(working)
                        .accessibilityIdentifier("cover-editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("应用") { confirming = true }
                            .disabled(drafts.count == excluded.count || env.isLibraryBusy)
                            .accessibilityIdentifier("cover-editor-apply")
                    }
                }
            }
        }
        .interactiveDismissDisabled(working)
        .onAppear {
            guard owner == nil else { return }
            let available = Set(env.books.map(\.id))
            guard !drafts.isEmpty, drafts.allSatisfy({ available.contains($0.book.id) }) else {
                dismiss()
                return
            }
            owner = env.database
        }
        .onChange(of: ObjectIdentifier(env.database)) { _, _ in
            operation?.cancel()
            drafts = []
            dismiss()
        }
        .onDisappear { operation?.cancel() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            guard owner === env.database, drafts.count == 1 else { return }
            switch result {
            case .success(let url): chooseImage(url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { message = "无法打开所选图片。" }
            }
        }
        .confirmationDialog(
            "替换 \(drafts.count - excluded.count) 本书的书架封面？",
            isPresented: $confirming, titleVisibility: .visible
        ) {
            Button("确认替换", role: .destructive) { apply() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("现有书架封面将被替换，原书文件和阅读记录会保留。")
        }
        .alert("封面", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") {}
        } message: {
            Text(message ?? "")
        }
    }

    private var editor: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                if drafts.count > 1 {
                    Text("已选 \(drafts.count - excluded.count) / \(drafts.count) 本 TXT。可逐本换图，取消勾选会保留旧封面。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach($drafts, id: \.book.id) { $draft in
                    if drafts.count == 1 {
                        singlePreview($draft)
                    } else {
                        batchPreview($draft)
                        Divider()
                    }
                }
            }
            .padding()
        }
        .disabled(working)
    }

    private func singlePreview(_ draft: Binding<LibraryCoverDraft>) -> some View {
        let value = draft.wrappedValue
        return VStack(spacing: 18) {
            LibraryCoverPreview(draft: value)
                .frame(maxWidth: 218)
                .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 5)
            Text(value.book.title)
                .font(.headline)
                .multilineTextAlignment(.center)
            templateGrid(draft)
            HStack(spacing: 12) {
                nextButton(draft)
                    .buttonStyle(.borderedProminent)
                Button {
                    let base = value.recipe.source == .generated
                        ? value.recipe
                        : .generated(hash: value.book.fileHash)
                    draft.wrappedValue = LibraryCoverDraft(
                        book: value.book,
                        recipe: base.withPalette(base.palette + 1)
                    )
                } label: {
                    Label("换配色", systemImage: "paintpalette")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("cover-editor-palette")
            }
            Button { picking = true } label: {
                Label("从文件选择图片", systemImage: "photo")
            }
            .accessibilityIdentifier("cover-editor-custom")
            if value.book.format == .epub || value.book.format == .pdf {
                Button { restoreEmbedded(value.book) } label: {
                    Label("恢复原书封面", systemImage: "book.closed")
                }
                .accessibilityIdentifier("cover-editor-restore-embedded")
            }
            Text("图片会居中裁剪为 2:3，确认替换后生效。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func batchPreview(_ draft: Binding<LibraryCoverDraft>) -> some View {
        let book = draft.wrappedValue.book
        let selected = !excluded.contains(book.id)
        return HStack(spacing: 16) {
            LibraryCoverPreview(draft: draft.wrappedValue, compact: true)
                .frame(width: 94)
                .opacity(selected ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { !excluded.contains(book.id) },
                    set: { if $0 { excluded.remove(book.id) } else { excluded.insert(book.id) } }
                )) {
                    Text(book.title).font(.headline).lineLimit(3)
                }
                if book.coverRecipe?.source == .custom {
                    Text("原封面为自选图片").font(.caption).foregroundStyle(.secondary)
                }
                nextButton(draft).buttonStyle(.bordered).disabled(!selected)
            }
        }
    }

    private func templateGrid(_ draft: Binding<LibraryCoverDraft>) -> some View {
        let value = draft.wrappedValue
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(LibraryCoverRecipe.Template.allCases, id: \.self) { template in
                let selected = value.recipe.source == .generated && value.recipe.template == template
                let fill = selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill)
                let stroke = selected ? Color.accentColor : Color.clear
                let fg = selected ? Color.accentColor : Color.primary
                Button {
                    let seed = value.recipe.source == .generated
                        ? String(value.recipe.seed, radix: 16) : value.book.fileHash
                    draft.wrappedValue = LibraryCoverDraft(
                        book: value.book,
                        recipe: .generated(hash: seed, template: template, palette: value.recipe.source == .generated ? value.recipe.palette : nil)
                    )
                } label: {
                    Text(template.label)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(stroke, lineWidth: 1.2))
                        .foregroundStyle(fg)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cover-template-\(template.rawValue)")
            }
        }
    }

    private func nextButton(_ draft: Binding<LibraryCoverDraft>) -> some View {
        Button {
            let current = draft.wrappedValue
            var next = Self.next(for: current.book, after: current.recipe)
            if current.recipe.template == next.template {
                next = Self.next(for: current.book, after: next)
            }
            draft.wrappedValue = LibraryCoverDraft(book: current.book, recipe: next)
        } label: {
            Label("换一张", systemImage: "shuffle")
        }
        .accessibilityIdentifier("cover-editor-next")
    }

    private func chooseImage(_ url: URL) {
        working = true
        operation = Task {
            defer { working = false }
            do {
                let jpeg = try await LibraryCoverRenderer.shared.customJPEG(from: url)
                guard !Task.isCancelled, owner === env.database, let book = drafts.first?.book else { return }
                drafts[0] = LibraryCoverDraft(book: book, recipe: .custom, customJPEG: jpeg)
            } catch {
                if owner === env.database { message = LibraryCoverError.invalidImage.localizedDescription }
            }
        }
    }

    private func restoreEmbedded(_ book: Book) {
        guard let owner, owner === env.database, !working else { return }
        working = true
        operation = Task {
            defer { working = false }
            do {
                let fileURL = try env.readerFileURL(for: book)
                guard let image = await BookImporter.extractEmbeddedCover(for: book.format, at: fileURL),
                      let jpeg = image.jpegData(compressionQuality: 0.86) else {
                    if owner === env.database { message = "原书文件未包含内置封面。" }
                    return
                }
                guard !Task.isCancelled, owner === env.database else { return }
                drafts[0] = LibraryCoverDraft(book: book, recipe: .embedded, customJPEG: jpeg)
            } catch {
                if owner === env.database { message = "读取原书封面失败：\(error.localizedDescription)" }
            }
        }
    }

    private func apply() {
        guard let owner, owner === env.database, !working else { return }
        let selected = drafts.filter { !excluded.contains($0.book.id) }
        working = true
        operation = Task {
            defer { working = false }
            do {
                try await env.applyCoverDrafts(selected, in: owner)
                if owner === env.database { dismiss() }
            } catch {
                if owner === env.database { message = error.localizedDescription }
            }
        }
    }
}

private struct LibraryCoverPreview: View {
    @Environment(\.colorScheme) private var scheme
    private struct PreviewKey: Hashable { let draft: LibraryCoverDraft; let night: Bool }
    let draft: LibraryCoverDraft
    var compact = false
    @State private var image: UIImage?

    var body: some View {
        Color.secondary.opacity(0.1)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(draft.recipe.template?.label ?? "自选图片")
            .task(id: PreviewKey(draft: draft, night: scheme == .dark)) {
                image = nil
                let preview = await LibraryCoverRenderer.shared.preview(draft, compact: compact, night: scheme == .dark)
                if !Task.isCancelled { image = preview }
            }
            .onDisappear { image = nil }
    }
}
