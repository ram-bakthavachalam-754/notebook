import Foundation

/// One focus session (a record of the `focus` kind): a task worked on for a
/// stretch of time. Each start is a new session, even for a task worked on
/// before; time is never added to an earlier one.
public struct FocusSession: Identifiable, Equatable, Sendable {
    public var id: String
    public var task: String
    public var start: Date
    public var end: Date
    /// Time spent focused, without pauses.
    public var focused: TimeInterval
    /// How long the session was meant to last.
    public var planned: TimeInterval
    /// True when the timer ran out; false when it was stopped early.
    public var completed: Bool
    public init(id: String = UUID().uuidString.lowercased(), task: String, start: Date, end: Date, focused: TimeInterval, planned: TimeInterval, completed: Bool) {
        self.id = id; self.task = task; self.start = start; self.end = end; self.focused = focused; self.planned = planned; self.completed = completed
    }
    public init?(record: [String:Any]) {
        let iso = ISO8601DateFormatter()
        guard let id = record["id"] as? String, let start = (record["startedAt"] as? String).flatMap(iso.date), let end = (record["endedAt"] as? String).flatMap(iso.date) else { return nil }
        self.id = id
        task = record["task"] as? String ?? ""
        self.start = start; self.end = end
        focused = (record["focusedSeconds"] as? NSNumber)?.doubleValue ?? end.timeIntervalSince(start)
        planned = (record["plannedSeconds"] as? NSNumber)?.doubleValue ?? focused
        completed = record["completed"] as? Bool ?? true
    }
    public var record: [String:Any] {
        let iso = ISO8601DateFormatter()
        return ["id":id, "type":"session", "task":task, "startedAt":iso.string(from:start), "endedAt":iso.string(from:end),
                "focusedSeconds":focused.rounded(), "plannedSeconds":planned.rounded(), "completed":completed, "createdAt":iso.string(from:end)]
    }
}

/// Totals for Focus's insights. A session counts toward the day it started.
public enum FocusStats {
    public struct Bucket: Equatable, Sendable { public let start: Date; public let seconds: TimeInterval }
    public struct TaskTotal: Equatable, Sendable { public let task: String; public let seconds: TimeInterval; public let sessions: Int; public let last: Date }

    public static func total(_ sessions: [FocusSession]) -> TimeInterval { sessions.reduce(0) { $0 + $1.focused } }

    /// The sessions that started on or after the start of the day `days - 1` days before `now`.
    public static func within(_ sessions: [FocusSession], days: Int, of now: Date = Date(), calendar: Calendar = .current) -> [FocusSession] {
        guard let from = calendar.date(byAdding:.day, value:-(days - 1), to:calendar.startOfDay(for:now)) else { return sessions }
        return sessions.filter { $0.start >= from && $0.start <= now.addingTimeInterval(1) }
    }

    /// Focused time per day for the last `days` days, oldest first, with empty days included.
    public static func daily(_ sessions: [FocusSession], days: Int, endingAt now: Date = Date(), calendar: Calendar = .current) -> [Bucket] {
        let today = calendar.startOfDay(for:now)
        var sums: [Date:TimeInterval] = [:]
        for session in sessions { sums[calendar.startOfDay(for:session.start), default:0] += session.focused }
        return (0..<max(days, 0)).reversed().compactMap { back in
            calendar.date(byAdding:.day, value:-back, to:today).map { Bucket(start:$0, seconds:sums[$0] ?? 0) }
        }
    }

    /// Focused time per month for the last `months` months, oldest first.
    public static func monthly(_ sessions: [FocusSession], months: Int, endingAt now: Date = Date(), calendar: Calendar = .current) -> [Bucket] {
        func month(_ date: Date) -> Date { calendar.date(from:calendar.dateComponents([.year, .month], from:date)) ?? date }
        var sums: [Date:TimeInterval] = [:]
        for session in sessions { sums[month(session.start), default:0] += session.focused }
        let current = month(now)
        return (0..<max(months, 0)).reversed().compactMap { back in
            calendar.date(byAdding:.month, value:-back, to:current).map { Bucket(start:$0, seconds:sums[$0] ?? 0) }
        }
    }

    /// Time per task, most first. Titles that differ only in case or spacing are one task.
    public static func byTask(_ sessions: [FocusSession]) -> [TaskTotal] {
        var groups: [String:(task:String, seconds:TimeInterval, sessions:Int, last:Date)] = [:]
        for session in sessions.sorted(by:{ $0.start < $1.start }) {
            let key = normalized(session.task)
            var group = groups[key] ?? (session.task, 0, 0, session.start)
            group.task = session.task; group.seconds += session.focused; group.sessions += 1; group.last = max(group.last, session.start)
            groups[key] = group
        }
        return groups.values.map { TaskTotal(task:$0.task, seconds:$0.seconds, sessions:$0.sessions, last:$0.last) }
            .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.last > $1.last }
    }

    /// Days in a row with at least one session, ending today, or yesterday when nothing's done yet today.
    public static func streak(_ sessions: [FocusSession], now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = Set(sessions.map { calendar.startOfDay(for:$0.start) })
        var day = calendar.startOfDay(for:now)
        if !days.contains(day) { guard let yesterday = calendar.date(byAdding:.day, value:-1, to:day) else { return 0 }; day = yesterday }
        var count = 0
        while days.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding:.day, value:-1, to:day) else { break }
            day = previous
        }
        return count
    }

    /// Tasks worked on before, most recent first, each once.
    public static func recentTasks(_ sessions: [FocusSession], limit: Int = 8) -> [String] {
        var seen = Set<String>(), tasks: [String] = []
        for session in sessions.sorted(by:{ $0.start > $1.start }) where !session.task.isEmpty {
            if seen.insert(normalized(session.task)).inserted { tasks.append(session.task) }
            if tasks.count == limit { break }
        }
        return tasks
    }

    public static func normalized(_ task: String) -> String {
        task.split(whereSeparator:\.isWhitespace).joined(separator:" ").lowercased()
    }

    /// "1h 25m", "25m", "40s".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return total == 0 ? "0m" : "\(total)s" }
        let hours = total / 3600, minutes = (total % 3600) / 60
        if hours == 0 { return "\(minutes)m" }
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }

    /// A countdown: "24:59", or "1:04:59" past an hour.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format:"%d:%02d:%02d", hours, minutes, secs) : String(format:"%02d:%02d", minutes, secs)
    }
}
