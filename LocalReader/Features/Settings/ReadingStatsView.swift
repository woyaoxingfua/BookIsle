import SwiftUI

struct ReadingStatsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @AppStorage("dailyReadingGoalMinutes") private var dailyGoalMinutes = 30
    @State private var summary = ReadingStatsSummary()
    @State private var monthDate = Date()
    @State private var selectedDayKey: String?
    @State private var selectedDayDetails: [DailyBookReadingDetail] = []
    @State private var showResetConfirm = false

    private var calendar: Calendar { .current }

    private var monthComponents: (year: Int, month: Int) {
        let components = calendar.dateComponents([.year, .month], from: monthDate)
        return (components.year ?? 2026, components.month ?? 1)
    }

    var body: some View {
        List {
            ReadingGoalStreakSection(summary: summary, goalMinutes: $dailyGoalMinutes)

            Section("阅读概览") {
                LabeledContent("累计阅读时长", value: Self.durationText(summary.totalDurationSeconds))
                    .accessibilityIdentifier("stats-total-duration")
                LabeledContent("今日阅读时长", value: Self.durationText(summary.todayDurationSeconds))
                LabeledContent(
                    "估算阅读速度",
                    value: summary.estimatedPagesPerMinute.map { String(format: "约 %.1f 页/分钟", $0) } ?? "暂无数据"
                )
                LabeledContent("普通书架完读书目", value: "\(summary.completedBooks.count) 本")
                LabeledContent("最爱阅读时段", value: summary.favoriteReadingPeriodText)
                    .accessibilityIdentifier("stats-favorite-period")
                if env.isPrivateMode, summary.privateDurationSeconds > 0 {
                    Text("其中私密库阅读时长 \(Self.durationText(summary.privateDurationSeconds))，不显示书名与封面。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("stats-private-total-note")
                }
            }

            Section("月度阅读热力图") {
                HStack {
                    Button {
                        shiftMonth(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Text(verbatim: "\(monthComponents.year) 年 \(monthComponents.month) 月")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        shiftMonth(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderless)
                }
                monthGrid
                    .padding(.vertical, 4)
                if let selected = selectedDay {
                    dayDetailCard(for: selected)
                        .padding(.top, 4)
                }
                Text("点击任意日期可查看当天详情；颜色越深表示阅读越久（0 / 15 分钟 / 30 分钟 / 60 分钟以上）。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if env.isPrivateMode {
                Section("私密库统计隐私") {
                    Picker("私密库书籍统计方式", selection: $env.privateReadingStatsMode) {
                        ForEach(PrivateReadingStatsMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("stats-private-mode")
                    Text("私密库仅汇总时长、阅读量和完读次数，不保存书名或单书明细。关闭后停止记录并隐藏历史汇总，重新开启后可查看原有汇总。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HourlyDistributionSection(summary: summary)

            if !summary.bookStats.isEmpty {
                BookStatsRankingSection(bookStats: summary.bookStats)
            }

            if !summary.tagStats.isEmpty {
                TagStatsDistributionSection(tagStats: summary.tagStats)
            }

            Section("完读记录") {
                if summary.completedBooks.isEmpty && (!env.isPrivateMode || summary.privateCompletionCount == 0) {
                    Text("暂无完读记录")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(summary.completedBooks) { record in
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.title.isEmpty ? "未命名书籍" : record.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("\(record.format.displayName) · \(record.completedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if env.isPrivateMode, summary.privateCompletionCount > 0 {
                    Text("私密库另有 \(summary.privateCompletionCount) 次完读（同一本可重复计次）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("stats-private-completions")
                }
            }

            Section {
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Label("重置阅读统计数据", systemImage: "trash")
                }
                .accessibilityIdentifier("stats-reset-button")
            } footer: {
                Text("清空所有阅读时长、每日记录、完读记录与分书统计，不会删除书籍、阅读进度、书签或笔记。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("阅读统计")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("reading-stats-view")
        .confirmationDialog("确定重置所有阅读统计数据？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("清空统计数据", role: .destructive) {
                if env.resetReadingStats() {
                    selectedDayKey = nil
                    selectedDayDetails = []
                    summary = env.fetchReadingStats(respectPrivacyMode: true)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作不可撤销，但不会影响书架中的书籍、阅读进度与笔记。")
        }
        .task(id: env.statsRevision) {
            refreshStats()
        }
        .onChange(of: env.privateReadingStatsMode) { _, _ in
            refreshStats()
        }
    }

    // A month is bounded to six rows. Measure them together to avoid a lazy
    // grid repeatedly invalidating its enclosing self-sizing list cell.
    private var monthGrid: some View {
        let days = heatmapDays
        let start = calendar.dateInterval(of: .month, for: monthDate)?.start ?? monthDate
        let leading = calendar.component(.weekday, from: start) - 1
        let rows = (days.count + leading + 6) / 7
        return Grid(horizontalSpacing: 5, verticalSpacing: 6) {
            GridRow {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) { weekday in
                    Text(weekday).font(.caption2).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<rows, id: \.self) { row in
                GridRow {
                    ForEach(0..<7, id: \.self) { column in
                        let index = row * 7 + column - leading
                        if days.indices.contains(index) {
                            heatCell(days[index])
                        } else {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }

    private var selectedDay: ReadingHeatmapDay? {
        guard let selectedDayKey else { return nil }
        return heatmapDays.first(where: { $0.dayKey == selectedDayKey })
    }

    private func refreshStats() {
        summary = env.fetchReadingStats(respectPrivacyMode: true)
        if let key = selectedDayKey {
            selectedDayDetails = env.fetchDailyReadingDetails(dayKey: key)
        }
    }

    private func heatCell(_ day: ReadingHeatmapDay) -> some View {
        let isSelected = selectedDayKey == day.dayKey
        return Button {
            if isSelected {
                selectedDayKey = nil
                selectedDayDetails = []
            } else {
                selectedDayKey = day.dayKey
                selectedDayDetails = env.fetchDailyReadingDetails(dayKey: day.dayKey)
            }
        } label: {
            VStack(spacing: 2) {
                Text("\(day.day)")
                    .font(.caption2.monospacedDigit().weight(isSelected ? .bold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(heatColor(level: day.level))
                    .frame(height: 16)
            }
            .frame(maxWidth: .infinity)
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("stats-heatmap-day-\(day.dayKey)")
        .accessibilityLabel("\(day.day) 日，阅读 \(Self.durationText(day.seconds))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func dayDetailCard(for day: ReadingHeatmapDay) -> some View {
        let targetSeconds = Double(max(dailyGoalMinutes, 1) * 60)
        let achieved = day.seconds >= targetSeconds
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: "\(monthComponents.year) 年 \(monthComponents.month) 月 \(day.day) 日")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if achieved {
                    Label("已达标", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Text(day.seconds > 0 ? "未达标" : "未阅读")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("当天总时长", value: Self.durationText(day.seconds))
                .font(.caption)
            if selectedDayDetails.isEmpty {
                Text(day.seconds > 0 ? "暂无分书明细（可能包含已删除书籍或汇总时长）" : "当天暂无阅读记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Divider()
                ForEach(selectedDayDetails) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text("\(item.format.displayName) · \(item.sessionCount) 次")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Self.durationText(item.durationSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stats-heatmap-detail-card")
    }

    private var heatmapDays: [ReadingHeatmapDay] {
        summary.heatmapDays(year: monthComponents.year, month: monthComponents.month, calendar: calendar)
    }

    private func shiftMonth(by delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: monthDate) {
            monthDate = next
            selectedDayKey = nil
            selectedDayDetails = []
        }
    }

    private func heatColor(level: Int) -> Color {
        switch level {
        case 0: return Color(uiColor: .tertiarySystemFill)
        case 1: return Color.accentColor.opacity(0.22)
        case 2: return Color.accentColor.opacity(0.42)
        case 3: return Color.accentColor.opacity(0.65)
        default: return Color.accentColor
        }
    }

    static func durationText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainSeconds = total % 60
        if hours > 0 {
            return "\(hours) 小时 \(minutes) 分钟"
        }
        if minutes > 0 {
            return "\(minutes) 分钟 \(remainSeconds) 秒"
        }
        return "\(remainSeconds) 秒"
    }
}

struct BookTimelineView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let bookId: String

    @State private var bookmarks: [Bookmark] = []
    @State private var highlights: [Highlight] = []

    private struct TimelineItem: Identifiable {
        let id: String
        let date: Date
        let kind: String
        let title: String
        let body: String
        let color: HighlightColor?
        let style: HighlightStyle?
    }

    private var items: [TimelineItem] {
        let bookmarkItems = bookmarks.map { bookmark in
            TimelineItem(
                id: "bookmark-\(bookmark.id)",
                date: bookmark.createdAt,
                kind: "书签",
                title: bookmark.title,
                body: bookmark.excerpt,
                color: nil,
                style: nil
            )
        }
        let highlightItems = highlights.map { highlight in
            TimelineItem(
                id: "highlight-\(highlight.id)",
                date: highlight.updatedAt > highlight.createdAt ? highlight.updatedAt : highlight.createdAt,
                kind: highlight.style.displayName,
                title: highlight.quote,
                body: highlight.note,
                color: highlight.color,
                style: highlight.style
            )
        }
        return (bookmarkItems + highlightItems).sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.id < rhs.id
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView(
                        "还没有书签或划线",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("阅读时添加的书签、划线与笔记会按时间显示在这里。")
                    )
                } else {
                    List(items) { item in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(item.color?.color ?? Color.accentColor)
                                    .frame(width: 11, height: 11)
                                    .padding(.top, 5)
                                Rectangle()
                                    .fill(Color.primary.opacity(0.12))
                                    .frame(width: 2)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.kind)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Text(item.title.isEmpty ? "（无摘录）" : item.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(3)
                                if !item.body.isEmpty {
                                    Text(item.body)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(4)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .accessibilityIdentifier("book-timeline-row")
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("本书笔记时间线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task(id: env.annotationRevision) {
                bookmarks = env.bookmarks(for: bookId)
                highlights = env.highlights(for: bookId)
            }
        }
    }
}


private struct HourlyDistributionSection: View {
    let summary: ReadingStatsSummary

    private var maxSeconds: Double {
        max(summary.hourlyDurationSeconds.values.max() ?? 0, 1)
    }

    var body: some View {
        Section {
            if summary.peakHour == nil {
                Text("暂无分时段阅读数据")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(0..<24, id: \.self) { hour in
                            let val = summary.hourlyDurationSeconds[hour] ?? 0
                            let ratio = val / maxSeconds
                            let isPeak = hour == summary.peakHour
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(isPeak ? Color.accentColor : (val > 0 ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.15)))
                                .frame(maxWidth: .infinity)
                                .frame(height: max(4, CGFloat(ratio) * 64))
                        }
                    }
                    .frame(height: 68, alignment: .bottom)
                    HStack {
                        Text("00")
                        Spacer()
                        Text("06")
                        Spacer()
                        Text("12")
                        Spacer()
                        Text("18")
                        Spacer()
                        Text("24")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("24 小时阅读时段")
        } footer: {
            Text("高亮柱体代表你阅读最集中的时段（仅统计当前书库明细）。")
        }
    }
}

private struct BookStatsRankingSection: View {
    let bookStats: [BookReadingStat]

    var body: some View {
        Section("书籍阅读排行") {
            ForEach(bookStats) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.format.systemImage)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title.isEmpty ? "未命名书籍" : item.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("\(item.format.displayName) · \(item.sessionCount) 次 · 进度 \(Int((min(max(item.progression, 0), 1) * 100).rounded()))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ReadingStatsView.durationText(item.durationSeconds))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct TagStatsDistributionSection: View {
    let tagStats: [TagReadingStat]

    private var maxSeconds: Double {
        max(tagStats.map(\.durationSeconds).max() ?? 0, 1)
    }

    var body: some View {
        Section("标签阅读分布") {
            ForEach(tagStats) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.tag)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(item.bookCount) 本 · \(ReadingStatsView.durationText(item.durationSeconds))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(max(item.durationSeconds / maxSeconds, 0), 1))
                        .tint(Color.accentColor)
                }
                .padding(.vertical, 2)
            }
        }
    }
}


private struct ReadingGoalStreakSection: View {
    let summary: ReadingStatsSummary
    @Binding var goalMinutes: Int

    private var todayMinutes: Int {
        Int((summary.todayDurationSeconds / 60).rounded())
    }

    private var progress: Double {
        summary.todayGoalProgress(goalMinutes: goalMinutes)
    }

    private var achievedToday: Bool {
        progress >= 1.0
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("今日 \(todayMinutes) / \(goalMinutes) 分钟")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
                    if achievedToday {
                        Label("已达标", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                ProgressView(value: progress)
                    .tint(achievedToday ? .green : .accentColor)
            }
            .padding(.vertical, 2)

            HStack(spacing: 12) {
                metricBox(title: "当前连续", value: "\(summary.currentStreakDays()) 天")
                metricBox(title: "历史最长", value: "\(summary.longestStreakDays()) 天")
                metricBox(title: "累计达标", value: "\(summary.goalAchievedDays(goalMinutes: goalMinutes)) 天")
            }
            .padding(.vertical, 4)

            Stepper("每日目标：\(goalMinutes) 分钟", value: $goalMinutes, in: 5...240, step: 5)
                .accessibilityIdentifier("stats-goal-stepper")
        } header: {
            Text("阅读目标与打卡")
        }
    }

    private func metricBox(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.headline.monospacedDigit())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
