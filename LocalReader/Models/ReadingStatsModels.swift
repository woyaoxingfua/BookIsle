import Foundation

enum PrivateReadingStatsMode: String, Codable, CaseIterable, Identifiable {
    case totalTimeOnly
    case excluded

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .totalTimeOnly: return "仅计入总时长"
        case .excluded: return "完全不计入统计"
        }
    }
}

enum ReadingStatsClock {
    struct Slice {
        let start: Date
        let end: Date
        let units: Int
        var seconds: TimeInterval { end.timeIntervalSince(start) }
    }

    // Split only active spans. Calendar boundaries also handle repeated hours at DST changes.
    static func slices(ending end: Date, duration: TimeInterval, units: Int,
                       active: [DateInterval], calendar: Calendar) -> [Slice] {
        let spans = active.isEmpty ? [DateInterval(start: end.addingTimeInterval(-duration), end: end)] : active
        var result: [Slice] = []
        var elapsed = 0.0, assigned = 0
        for span in spans {
            var start = span.start
            repeat {
                let boundary = calendar.dateInterval(of: .hour, for: start)?.end ?? span.end
                let stop = boundary > start ? min(boundary, span.end) : span.end
                elapsed += stop.timeIntervalSince(start)
                let share = duration > 0 ? min(1, elapsed / duration) : 1
                let cumulative = share >= 1 ? units : Int((Double(units) * share).rounded())
                result.append(Slice(start: start, end: stop, units: cumulative - assigned))
                assigned = cumulative
                start = stop
            } while start < span.end
        }
        return result
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1
        )
    }
}

struct BookReadingStat: Identifiable, Hashable {
    let bookId: String
    let title: String
    let format: BookFormat
    let durationSeconds: Double
    let sessionCount: Int
    let progression: Double

    var id: String { bookId }
}

struct TagReadingStat: Identifiable, Hashable {
    let tag: String
    let durationSeconds: Double
    let bookCount: Int

    var id: String { tag }
}

struct ReadingCompletion: Identifiable, Hashable {
    let bookId: String
    let title: String
    let format: BookFormat
    let completedAt: Date

    var id: String { bookId }
}

struct ReadingHeatmapDay: Identifiable, Hashable {
    let day: Int
    let dayKey: String
    let seconds: Double
    let level: Int

    var id: Int { day }
}

struct DailyBookReadingDetail: Identifiable, Hashable {
    let bookId: String
    let title: String
    let format: BookFormat
    let durationSeconds: Double
    let sessionCount: Int

    var id: String { bookId }
}

/// 前台活跃阅读计时器：
/// - 切后台、锁屏或非活跃状态暂停计时，不累计离开时间。
/// - 单段无交互停留超过 `maxUnattendedSegmentSeconds` 自动封顶，避免开屏挂机虚增时长。
struct ActiveReadingTimer: Equatable {
    static let maxUnattendedSegmentSeconds: TimeInterval = 600

    private(set) var activeIntervals: [DateInterval] = []

    private mutating func account(from start: Date, to end: Date) {
        guard end > start else { return }
        accumulatedSeconds += end.timeIntervalSince(start)
        if let last = activeIntervals.last, last.end == start {
            activeIntervals[activeIntervals.count - 1] = DateInterval(start: last.start, end: end)
        } else {
            activeIntervals.append(DateInterval(start: start, end: end))
        }
    }

    private(set) var accumulatedSeconds: TimeInterval = 0
    private(set) var activeSegmentStart: Date?
    private(set) var lastInteractionAt: Date?
    private(set) var isRunning: Bool = false

    mutating func startOrResume(at now: Date = Date()) {
        guard !isRunning else { return }
        isRunning = true
        activeSegmentStart = now
        lastInteractionAt = now
    }

    mutating func recordInteraction(at now: Date = Date()) {
        guard isRunning else { return }
        if let segmentStart = activeSegmentStart {
            let effectiveEnd = cappedEnd(for: segmentStart, lastInteraction: lastInteractionAt, candidateEnd: now)
            account(from: segmentStart, to: effectiveEnd)
        }
        activeSegmentStart = now
        lastInteractionAt = now
    }

    mutating func pause(at now: Date = Date()) {
        guard isRunning else { return }
        if let segmentStart = activeSegmentStart {
            let effectiveEnd = cappedEnd(for: segmentStart, lastInteraction: lastInteractionAt, candidateEnd: now)
            account(from: segmentStart, to: effectiveEnd)
        }
        activeSegmentStart = nil
        lastInteractionAt = nil
        isRunning = false
    }

    mutating func finish(at now: Date = Date()) -> TimeInterval {
        if isRunning {
            pause(at: now)
        }
        return max(0, accumulatedSeconds)
    }

    private func cappedEnd(for segmentStart: Date, lastInteraction: Date?, candidateEnd: Date) -> Date {
        guard candidateEnd > segmentStart else { return segmentStart }
        let anchor = max(segmentStart, lastInteraction ?? segmentStart)
        let cap = anchor.addingTimeInterval(Self.maxUnattendedSegmentSeconds)
        return min(candidateEnd, cap)
    }
}

struct ReadingStatsSummary: Equatable {
    var totalDurationSeconds: Double = 0
    var todayDurationSeconds: Double = 0
    var dailyDurationSeconds: [String: Double] = [:]
    var totalUnits: Int = 0
    var privateDurationSeconds: Double = 0
    var privateUnits: Int = 0
    var privateCompletionCount: Int = 0
    var completedBooks: [ReadingCompletion] = []
    var hourlyDurationSeconds: [Int: Double] = [:]
    var bookStats: [BookReadingStat] = []
    var tagStats: [TagReadingStat] = []

    var peakHour: Int? {
        guard let best = hourlyDurationSeconds.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }), best.value > 0 else { return nil }
        return best.key
    }

    var favoriteReadingPeriodText: String {
        guard let hour = peakHour else { return "暂无数据" }
        let label: String
        switch hour {
        case 0...4: label = "凌晨"
        case 5...8: label = "清晨"
        case 9...11: label = "上午"
        case 12...13: label = "午间"
        case 14...17: label = "下午"
        case 18...21: label = "晚间"
        default: label = "深夜"
        }
        return String(format: "%@（高峰 %02d:00）", label, hour)
    }

    /// Estimated reading speed in "pages" (progress units) per minute.
    var estimatedPagesPerMinute: Double? {
        let minutes = totalDurationSeconds / 60
        guard minutes > 0, totalUnits > 0 else { return nil }
        return Double(totalUnits) / minutes
    }

    var totalCompletionCount: Int {
        completedBooks.count + privateCompletionCount
    }

    func todayGoalProgress(goalMinutes: Int) -> Double {
        let targetSeconds = Double(max(goalMinutes, 1) * 60)
        return min(max(todayDurationSeconds / targetSeconds, 0), 1)
    }

    func goalAchievedDays(goalMinutes: Int) -> Int {
        let targetSeconds = Double(max(goalMinutes, 1) * 60)
        return dailyDurationSeconds.values.filter { $0 >= targetSeconds }.count
    }

    func currentStreakDays(now: Date = Date(), calendar: Calendar = .current) -> Int {
        let startDay = calendar.startOfDay(for: now)
        let todayKey = ReadingStatsClock.dayKey(for: startDay, calendar: calendar)
        var cursor: Date
        if (dailyDurationSeconds[todayKey] ?? 0) > 0 {
            cursor = startDay
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: startDay),
                  (dailyDurationSeconds[ReadingStatsClock.dayKey(for: yesterday, calendar: calendar)] ?? 0) > 0 {
            cursor = yesterday
        } else {
            return 0
        }
        var streak = 0
        while streak < 3650 {
            let key = ReadingStatsClock.dayKey(for: cursor, calendar: calendar)
            guard (dailyDurationSeconds[key] ?? 0) > 0 else { break }
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    func longestStreakDays(calendar: Calendar = .current) -> Int {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let dates = dailyDurationSeconds
            .filter { $0.value > 0 }
            .compactMap { formatter.date(from: $0.key) }
            .sorted()
        guard !dates.isEmpty else { return 0 }
        var best = 1
        var run = 1
        for i in 1..<dates.count {
            let diff = calendar.dateComponents([.day], from: dates[i - 1], to: dates[i]).day ?? 0
            if diff == 1 {
                run += 1
                best = max(best, run)
            } else if diff > 1 {
                run = 1
            }
        }
        return best
    }

    func heatmapDays(
        year: Int,
        month: Int,
        calendar: Calendar = .current
    ) -> [ReadingHeatmapDay] {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        guard
            let firstDay = calendar.date(from: components),
            let range = calendar.range(of: .day, in: .month, for: firstDay)
        else {
            return []
        }
        return range.map { day in
            var dayComponents = components
            dayComponents.day = day
            let date = calendar.date(from: dayComponents) ?? firstDay
            let key = ReadingStatsClock.dayKey(for: date, calendar: calendar)
            let seconds = dailyDurationSeconds[key] ?? 0
            let level: Int
            if seconds <= 0 {
                level = 0
            } else if seconds < 900 {
                level = 1
            } else if seconds < 1800 {
                level = 2
            } else if seconds < 3600 {
                level = 3
            } else {
                level = 4
            }
            return ReadingHeatmapDay(day: day, dayKey: key, seconds: seconds, level: level)
        }
    }
}
