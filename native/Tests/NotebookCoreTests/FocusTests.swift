import XCTest
@testable import NotebookCore

final class FocusTests: XCTestCase {
    private var calendar: Calendar { var c = Calendar(identifier:.gregorian); c.timeZone = TimeZone(identifier:"America/Los_Angeles")!; return c }
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from:DateComponents(year:2026, month:12, day:day, hour:hour, minute:minute))!
    }
    private func session(_ task: String, day: Int, hour: Int, minutes: Double = 25, completed: Bool = true) -> FocusSession {
        let start = date(day, hour)
        return FocusSession(task:task, start:start, end:start.addingTimeInterval(minutes * 60), focused:minutes * 60, planned:25 * 60, completed:completed)
    }

    func testRecordRoundTrip() {
        let original = session("Write report", day:3, hour:9, minutes:12, completed:false)
        let restored = FocusSession(record:original.record)
        XCTAssertEqual(restored, original)
        XCTAssertNil(FocusSession(record:["id":"x"]))
    }

    func testDailyIncludesEmptyDaysOldestFirst() {
        let sessions = [session("A", day:4, hour:9), session("A", day:4, hour:14), session("B", day:2, hour:9, minutes:50)]
        let buckets = FocusStats.daily(sessions, days:3, endingAt:date(4, 20), calendar:calendar)
        XCTAssertEqual(buckets.map(\.seconds), [3000, 0, 3000])
        XCTAssertEqual(buckets.first?.start, calendar.startOfDay(for:date(2, 0)))
    }

    func testByTaskGroupsTitlesIgnoringCase() {
        let sessions = [session("Write report", day:1, hour:9), session("write  report", day:2, hour:9), session("Email", day:2, hour:11, minutes:60)]
        let totals = FocusStats.byTask(sessions)
        XCTAssertEqual(totals.map(\.sessions), [1, 2])
        XCTAssertEqual(totals[1].seconds, 3000)
        XCTAssertEqual(totals[1].task, "write  report") // the latest spelling
    }

    func testStreakCountsFromTodayOrYesterday() {
        let sessions = [session("A", day:1, hour:9), session("A", day:2, hour:9), session("A", day:3, hour:9)]
        XCTAssertEqual(FocusStats.streak(sessions, now:date(3, 22), calendar:calendar), 3)
        XCTAssertEqual(FocusStats.streak(sessions, now:date(4, 8), calendar:calendar), 3)
        XCTAssertEqual(FocusStats.streak(sessions, now:date(5, 8), calendar:calendar), 0)
    }

    func testRecentTasksAreDistinctNewestFirst() {
        let sessions = [session("A", day:1, hour:9), session("B", day:2, hour:9), session("a", day:3, hour:9)]
        XCTAssertEqual(FocusStats.recentTasks(sessions), ["a", "B"])
    }

    func testWithinDays() {
        let sessions = [session("A", day:1, hour:9), session("A", day:3, hour:9)]
        XCTAssertEqual(FocusStats.within(sessions, days:2, of:date(4, 12), calendar:calendar).count, 1)
    }

    func testFormatting() {
        XCTAssertEqual(FocusStats.duration(0), "0m")
        XCTAssertEqual(FocusStats.duration(40), "40s")
        XCTAssertEqual(FocusStats.duration(25 * 60), "25m")
        XCTAssertEqual(FocusStats.duration(85 * 60), "1h 25m")
        XCTAssertEqual(FocusStats.duration(7200), "2h")
        XCTAssertEqual(FocusStats.clock(25 * 60), "25:00")
        XCTAssertEqual(FocusStats.clock(59.2), "01:00")
        XCTAssertEqual(FocusStats.clock(3700), "1:01:40")
    }
}
