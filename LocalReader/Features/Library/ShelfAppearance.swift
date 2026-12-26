import SwiftUI

enum ShelfMode: String, Codable, CaseIterable, Identifiable {
    case grid, wall, list, minimal
    var id: Self { self }
    var usesColumns: Bool { self == .grid || self == .wall }
    var title: String {
        switch self {
        case .grid: return "网格"
        case .wall: return "封面墙"
        case .list: return "列表"
        case .minimal: return "极简"
        }
    }
    var icon: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .wall: return "square.grid.3x3.fill"
        case .list: return "list.bullet.rectangle"
        case .minimal: return "text.justify"
        }
    }
}

enum ShelfProgress: String, Codable, CaseIterable {
    case both, bar, number, hidden
    var title: String {
        switch self {
        case .both: return "进度条与读数"
        case .bar: return "进度条"
        case .number: return "读数"
        case .hidden: return "隐藏"
        }
    }
    var showsBar: Bool { self == .both || self == .bar }
    var showsNumber: Bool { self == .both || self == .number }
}

struct ShelfStyle: Codable, Equatable {
    var columns = 0
    var showTitle = true
    var showAuthor = true
    var showFormat = true
    var spine = true
    var compact = false
    var progress = ShelfProgress.both

    func gap(_ mode: ShelfMode) -> CGFloat {
        if mode == .wall { return compact ? 4 : 9 }
        if columns >= 3 { return compact ? 7 : 12 }
        return compact ? 10 : 18
    }

    func columnCount(mode: ShelfMode, usableWidth: CGFloat, type: DynamicTypeSize) -> Int {
        guard mode.usesColumns else { return 1 }
        let spacing = gap(mode)
        let auto = columns == 0
        let minimum: CGFloat
        if type.isAccessibilitySize {
            minimum = type >= .accessibility3 ? 200 : 145
        } else if type >= .xxLarge {
            minimum = 104
        } else {
            minimum = 74
        }
        let target = auto ? max(minimum, mode == .wall ? 102 : 142) : minimum
        let capacity = max(1, Int((max(0, usableWidth) + spacing) / (target + spacing)))
        return min(auto ? 4 : columns, capacity)
    }
}

/// Shared display choices only. Navigation, book IDs and selection never enter defaults.
struct ShelfAppearance: Codable, Equatable {
    var mode: ShelfMode = .grid
    var showContinueReadingCard: Bool = true
    private var styles: [String: ShelfStyle] = [:]

    private enum CodingKeys: String, CodingKey {
        case mode
        case showContinueReadingCard
        case styles
    }

    init(mode: ShelfMode = .grid, showContinueReadingCard: Bool = true) {
        self.mode = mode
        self.showContinueReadingCard = showContinueReadingCard
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(ShelfMode.self, forKey: .mode) ?? .grid
        showContinueReadingCard = try container.decodeIfPresent(Bool.self, forKey: .showContinueReadingCard) ?? true
        styles = try container.decodeIfPresent([String: ShelfStyle].self, forKey: .styles) ?? [:]
    }

    var style: ShelfStyle {
        get {
            if let style = styles[mode.rawValue] { return style }
            switch mode {
            case .grid, .list: return ShelfStyle()
            case .wall: return ShelfStyle(showTitle: false, showAuthor: false, showFormat: false, progress: .bar)
            case .minimal: return ShelfStyle(showAuthor: false, showFormat: false, spine: false, progress: .number)
            }
        }
        set { styles[mode.rawValue] = newValue }
    }

    static func decode(_ value: Data) -> Self {
        guard let prefs = try? JSONDecoder().decode(Self.self, from: value),
              prefs.styles.keys.allSatisfy({ ShelfMode(rawValue: $0) != nil }),
              prefs.styles.values.allSatisfy({ [0, 2, 3, 4].contains($0.columns) }) else { return Self() }
        return prefs
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

struct ShelfAppearancePanel: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: ShelfAppearance
    let apply: (ShelfAppearance) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("布局") {
                    HStack(spacing: 4) {
                        ForEach(ShelfMode.allCases) { mode in
                            Button {
                                draft.mode = mode
                            } label: {
                                VStack(spacing: 9) {
                                    Image(systemName: mode.icon).font(.title2)
                                    Text(mode.title).font(.caption.weight(.medium))
                                }
                                .frame(maxWidth: .infinity, minHeight: 74)
                                .background(Color.accentColor.opacity(mode == draft.mode ? 0.13 : 0),
                                            in: RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(mode == draft.mode ? Color.accentColor : .primary)
                            .accessibilityLabel(mode.title)
                            .accessibilityAddTraits(mode == draft.mode ? .isSelected : [])
                            .accessibilityIdentifier("shelf-mode-\(mode.rawValue)")
                        }
                    }
                }
                if draft.mode.usesColumns {
                    Section {
                        Picker("列数", selection: $draft.style.columns) {
                            Text("自动").tag(0)
                            ForEach(2...4, id: \.self) { Text("\($0) 列").tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text("屏幕较窄或字号较大时会自动减少列数，保留你的设置。")
                    }
                }
                Section("显示内容") {
                    if draft.mode == .grid { Toggle("书名", isOn: $draft.style.showTitle) }
                    if draft.mode == .grid || draft.mode == .list {
                        Toggle("作者", isOn: $draft.style.showAuthor)
                    }
                    if draft.mode != .minimal {
                        Toggle("格式角标", isOn: $draft.style.showFormat)
                        Toggle("书脊阴影", isOn: $draft.style.spine)
                    }
                    if draft.mode == .wall || draft.mode == .minimal {
                        Toggle(draft.mode == .wall ? "底边进度线" : "进度读数", isOn: Binding(
                            get: { draft.style.progress != .hidden },
                            set: { draft.style.progress = $0 ? (draft.mode == .wall ? .bar : .number) : .hidden }
                        ))
                    } else {
                        Picker("阅读进度", selection: $draft.style.progress) {
                            ForEach(ShelfProgress.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    Toggle("紧凑间距", isOn: $draft.style.compact)
                }
                Section {
                    Toggle("顶部「继续阅读」横卡", isOn: $draft.showContinueReadingCard)
                        .accessibilityIdentifier("shelf-toggle-continue-reading")
                }
                Button("恢复当前布局默认值") {
                    var defaults = ShelfAppearance()
                    defaults.mode = draft.mode
                    draft.style = defaults.style
                }
            }
            .navigationTitle("书架外观")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { apply(draft); dismiss() }
                        .accessibilityIdentifier("shelf-apply")
                }
            }
        }
    }
}
