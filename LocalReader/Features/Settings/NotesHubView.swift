import SwiftUI
import UIKit

/// 全局笔记与划线中心：仅作用于当前活跃书库（普通模式下绝不触碰私密库），
/// 支持关键词检索、类型筛选与书籍标签联动筛选。
struct NotesHubView: View {
    @EnvironmentObject private var env: AppEnvironment

    enum FilterKind: String, CaseIterable, Identifiable {
        case all = "全部"
        case highlights = "划线"
        case bookmarks = "书签"

        var id: String { rawValue }
    }

    @State private var items: [GlobalNoteItem] = []
    @State private var query = ""
    @State private var kindFilter: FilterKind = .all
    @State private var selectedTag: String?
    @State private var copiedToast: String?
    @State private var quoteCardPayload: QuoteCardPayload?

    private var filteredItems: [GlobalNoteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            switch kindFilter {
            case .all:
                break
            case .highlights:
                guard item.kind == .highlight else { return false }
            case .bookmarks:
                guard item.kind == .bookmark else { return false }
            }
            if let tag = selectedTag {
                guard env.tags(for: item.bookId).contains(tag) else { return false }
            }
            if !trimmed.isEmpty {
                let hit = item.bookTitle.localizedCaseInsensitiveContains(trimmed)
                    || item.quote.localizedCaseInsensitiveContains(trimmed)
                    || item.note.localizedCaseInsensitiveContains(trimmed)
                guard hit else { return false }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索书名、摘录或批注", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("notes-hub-search")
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

                Picker("类型", selection: $kindFilter) {
                    ForEach(FilterKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("notes-hub-kind")

                if !env.allTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            tagFilterChip(title: "全部标签", tag: nil)
                            ForEach(env.allTags, id: \.self) { tag in
                                tagFilterChip(title: "#\(tag)", tag: tag)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    items.isEmpty ? "暂无书签与划线" : "没有符合条件的笔记",
                    systemImage: "highlighter",
                    description: Text(items.isEmpty ? "在阅读器中选中文字划线或下拉添加书签后，会集中显示在这里。" : "可以尝试调整关键词、类型或标签筛选条件。")
                )
            } else {
                List(filteredItems) { item in
                    noteRow(item)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("全部笔记与划线")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let copiedToast {
                Text(copiedToast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.bottom, 18)
                    .transition(.opacity)
            }
        }
        .onAppear {
            reload()
        }
        .onChange(of: env.annotationRevision) { _, _ in
            reload()
        }
        .sheet(item: $quoteCardPayload) { payload in
            QuoteCardPreviewSheet(payload: payload)
        }
    }

    private func reload() {
        items = env.fetchAllGlobalNotes()
        if let tag = selectedTag, !env.allTags.contains(tag) {
            selectedTag = nil
        }
    }

    private func tagFilterChip(title: String, tag: String?) -> some View {
        let selected = selectedTag == tag
        return Button {
            selectedTag = tag
        } label: {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    selected ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func noteRow(_ item: GlobalNoteItem) -> some View {
        let tags = env.tags(for: item.bookId)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: item.kind == .highlight ? "highlighter" : "bookmark.fill")
                    .font(.caption)
                    .foregroundStyle(item.kind == .highlight ? highlightAccent(item.color) : Color.accentColor)
                Text(item.bookTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if !item.quote.isEmpty {
                Text(item.quote)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(4)
            }

            if !item.note.isEmpty {
                Text(item.note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 6) {
                ForEach(tags.prefix(4), id: \.self) { tag in
                    Text("#\(tag)")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                }
                Spacer()
                if item.kind == .highlight && !item.quote.isEmpty {
                    Button {
                        let author = env.books.first(where: { $0.id == item.bookId })?.author ?? ""
                        quoteCardPayload = QuoteCardPayload(
                            quote: item.quote,
                            note: item.note,
                            bookTitle: item.bookTitle,
                            author: author
                        )
                    } label: {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("生成金句卡片")
                }
                Button {
                    let payload = item.note.isEmpty ? item.quote : "\(item.quote)\n批注：\(item.note)"
                    UIPasteboard.general.string = payload
                    withAnimation(.easeInOut(duration: 0.18)) {
                        copiedToast = "已复制到剪贴板"
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        withAnimation(.easeOut(duration: 0.2)) {
                            copiedToast = nil
                        }
                    }
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("复制内容")
            }
        }
    }

    private func highlightAccent(_ color: HighlightColor?) -> Color {
        switch color {
        case .yellow: return .orange
        case .green: return .green
        case .blue: return .blue
        case .none: return .accentColor
        }
    }
}
