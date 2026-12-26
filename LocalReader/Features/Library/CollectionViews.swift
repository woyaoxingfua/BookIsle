import SwiftUI

struct CollectionFolderCard: View {
    let collection: BookCollection
    let bookCount: Int
    let onOpen: () -> Void
    let onManage: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(height: 92)
                    Image(systemName: "folder.fill")
                        .font(.system(size: 38, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.leading, 16)
                        .padding(.bottom, 12)
                    Text("\(bookCount) 本")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
                Text(collection.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("collection-card-\(collection.id)")
        .contextMenu {
            Button(action: onOpen) {
                Label("打开合集", systemImage: "folder")
            }
            Button(action: onManage) {
                Label("管理合集", systemImage: "folder.badge.gearshape")
            }
        }
    }
}

struct CollectionManagerView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var renameTarget: BookCollection?
    @State private var renameText = ""
    @State private var deleteTarget: BookCollection?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        TextField("新合集名称", text: $newName)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("collection-new-name")
                        Button("创建") {
                            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            if env.createCollection(name: trimmed) != nil {
                                newName = ""
                            }
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("collection-create")
                    }
                } header: {
                    Text("新建合集")
                } footer: {
                    Text("合集保存在当前书库数据库中；普通模式与私密书架各自使用独立数据库，私密合集不会进入普通备份。")
                }

                Section("我的合集") {
                    if env.collections.isEmpty {
                        Text("还没有合集，可把系列丛书归入同一个合集卡片。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(env.collections) { collection in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(collection.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(env.bookIDs(inCollection: collection.id).count) 本书")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    renameTarget = collection
                                    renameText = collection.name
                                } label: {
                                    Image(systemName: "pencil")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("重命名合集 \(collection.name)")
                            }
                            .accessibilityIdentifier("collection-row-\(collection.id)")
                            .swipeActions(edge: .trailing) {
                                Button("删除", role: .destructive) {
                                    deleteTarget = collection
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("合集管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("collections-done")
                }
            }
            .alert(
                "重命名合集",
                isPresented: Binding(
                    get: { renameTarget != nil },
                    set: { if !$0 { renameTarget = nil } }
                )
            ) {
                TextField("合集名称", text: $renameText)
                Button("保存") {
                    if let target = renameTarget {
                        env.renameCollection(id: target.id, name: renameText)
                    }
                    renameTarget = nil
                }
                Button("取消", role: .cancel) { renameTarget = nil }
            }
            .confirmationDialog(
                "删除合集",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { collection in
                Button("删除《\(collection.name)》", role: .destructive) {
                    env.deleteCollection(id: collection.id)
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: { _ in
                Text("只会删除合集分组，不会删除其中的书籍。")
            }
        }
    }
}

struct CollectionPickerSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let title: String
    let onSelect: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                if env.collections.isEmpty {
                    Text("还没有合集，请先在“合集管理”中创建。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(env.collections) { collection in
                        Button {
                            onSelect(collection.id)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text(collection.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(env.bookIDs(inCollection: collection.id).count) 本")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("collection-picker-row")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
