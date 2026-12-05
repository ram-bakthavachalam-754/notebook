#if DEBUG
import Foundation
import NotebookCore

/// A small, realistic library for screenshots: notes with tags, journal
/// entries, accounts, links, conversations and a document. Only fills an
/// empty test library (DEBUG builds, --seed-demo).
@MainActor enum DemoSeed {
    static func seed(model: NotebookModel, finance: FinanceModel) {
        let store = model.store
        guard (try? store.records("notes").isEmpty) ?? false, (try? store.records("journal").isEmpty) ?? false else { print("seed-demo: library is not empty, left alone"); return }
        let iso = ISO8601DateFormatter()
        func ago(_ hours: Double) -> String { iso.string(from:Date().addingTimeInterval(-hours * 3600)) }
        let notes: [(String, String, [String], Bool)] = [
            ("Q4 planning", "<h2>Goals</h2><ul><li>Ship the native Mac app</li><li>Move the agent to the local model</li><li>Quarterly portfolio rebalance</li></ul><p>Review progress every <b>Friday</b> afternoon.</p>", ["work", "planning"], true),
            ("Reading list", "<p>Books to read before the end of the year:</p><ul><li><i>The Making of the Atomic Bomb</i></li><li><i>Working in Public</i></li><li><i>The Art of Doing Science and Engineering</i></li></ul>", ["books"], true),
            ("Kitchen remodel ideas", "<p>Open shelving on the left wall, quartz counters, warmer under-cabinet lighting. Get three quotes by mid-November.</p>", ["home"], false),
            ("Trip to Kyoto", "<p>Fushimi Inari at sunrise, Arashiyama in the afternoon. Book the ryokan for the second week of April.</p>", ["travel"], false),
            ("Meeting notes — design review", "<p>Agreed to simplify the sidebar and move filters into the toolbar. Follow up with the icon set.</p>", ["work"], false),
            ("Sourdough", "<p>500 g flour, 350 g water, 100 g starter, 10 g salt. Bulk ferment 5 hours, cold proof overnight.</p>", ["recipes"], false),
            ("Gift ideas", "<ul><li>Noise-cancelling headphones</li><li>Pottery class</li><li>A good chef's knife</li></ul>", ["family"], false),
        ]
        _ = try? store.setKey("app_notes", value:["notes":notes.enumerated().map { i, n in ["id":"demo-n\(i)", "title":n.0, "content":n.1, "tags":n.2, "pinned":n.3, "createdAt":ago(Double(i) * 30 + 2), "modifiedAt":ago(Double(i) * 30 + 2)] }])
        let entries: [(Double, String, String, [String])] = [
            (0, "happy", "<p>Long walk by the bay this morning. Finished the timestamp fix and the agent finally feels quick on the local model.</p>", ["walk"]),
            (1, "amazing", "<p>Dinner with the whole family. The kids planned the menu themselves.</p>", ["family"]),
            (3, "neutral", "<p>Quiet day. Caught up on reading and cleaned up the garage.</p>", []),
            (6, "stressed", "<p>Deadline crunch. Need to block focus time next week.</p>", ["work"]),
            (12, "happy", "<p>First cold morning of autumn. Made soup.</p>", []),
            (34, "sad", "<p>Missed the concert, the car wouldn't start.</p>", []),
        ]
        _ = try? store.setKey("app_journal", value:["entries":entries.enumerated().map { i, e in ["id":"demo-j\(i)", "date":JournalDates.stored(Date().addingTimeInterval(-e.0 * 86400)), "mood":e.1, "content":e.2, "tags":e.3, "createdAt":ago(e.0 * 24), "modifiedAt":ago(e.0 * 24)] }])
        let accounts: [[String:Any]] = [["id":"demo-a1", "name":"Brokerage", "type":"brokerage", "cashBalance":4210.55], ["id":"demo-a2", "name":"Roth IRA", "type":"roth_ira", "cashBalance":820.0], ["id":"demo-a3", "name":"401(k)", "type":"401k", "cashBalance":0.0]]
        let buys: [(String, String, Double, Double)] = [("demo-a1", "AAPL", 40, 151.2), ("demo-a1", "NVDA", 60, 48.5), ("demo-a1", "MSFT", 15, 310.0), ("demo-a2", "VTI", 80, 205.4), ("demo-a2", "GOOGL", 25, 121.9), ("demo-a3", "VOO", 55, 380.1), ("demo-a3", "AMZN", 20, 132.6)]
        let txns = buys.enumerated().map { i, b in ["id":"demo-x\(i)", "accountId":b.0, "type":"buy", "ticker":b.1, "quantity":b.2, "pricePerShare":b.3, "date":String(ago(Double(i + 1) * 24 * 90).prefix(10))] as [String:Any] }
        try? store.setFinance(["app_portfolio":["accounts":accounts, "transactions":txns], "app_portfolio-history":["snapshots":(0..<60).map { (n: Int) -> [String:Any] in ["id":String(ago(Double(60 - n) * 24).prefix(10)), "date":String(ago(Double(60 - n) * 24).prefix(10)), "totalValue":104_000 + Double(n) * 260 + sin(Double(n) / 4) * 1_800] }], "app_spending":[String:Any]()])
        let reading = model.links.addCollection("Reading")
        let links: [(String, String, String)] = [("https://www.apple.com/macos/", "macOS — Apple", "apple.com"), ("https://developer.apple.com/design/human-interface-guidelines/", "Human Interface Guidelines", "developer.apple.com"), ("https://en.wikipedia.org/wiki/Saturn", "Saturn — Wikipedia", "en.wikipedia.org"), ("https://www.nytimes.com/section/technology", "Technology — The New York Times", "nytimes.com")]
        for (i, l) in links.enumerated() {
            var raw: [String:Any] = ["id":"demo-l\(i)", "type":"link", "url":l.0, "title":l.1, "site":l.2, "note":"", "tags":[String](), "savedBy":"Mac", "createdAt":ago(Double(i) * 20)]
            if i % 2 == 1, let reading { raw["collection"] = reading.id }
            _ = try? store.save(kind:"links", record:raw)
        }
        _ = try? store.setKey("app_agentThreads", value:["threads":[["id":"demo-t1", "title":"How did my portfolio do this month?", "createdAt":ago(5), "modifiedAt":ago(5)], ["id":"demo-t2", "title":"Plan a weekend in Kyoto", "createdAt":ago(50), "modifiedAt":ago(50)]]])
        _ = try? store.setKey("app_agentMessages", value:["messages":[["id":"demo-m1", "threadID":"demo-t1", "role":"user", "content":"How did my portfolio do this month?", "runID":"r1", "runAt":ago(5), "sequence":0, "createdAt":ago(5)], ["id":"demo-m2", "threadID":"demo-t1", "role":"assistant", "content":"Your portfolio is up **3.8%** this month, led by **NVDA (+11%)** and **MSFT (+5%)**. The Roth IRA lagged slightly because VTI was flat.\n\n- Brokerage: +5.1%\n- Roth IRA: +1.2%\n- 401(k): +2.9%", "runID":"r1", "runAt":ago(5), "sequence":1, "createdAt":ago(5)]]])
        let focusTasks = ["Write the Q4 plan", "Code review", "Read: Working in Public", "Design the Focus app", "Inbox zero"]
        for day in 0..<12 where day % 5 != 4 {
            for slot in 0..<(day == 0 ? 3 : 2 + day % 3) {
                let start = Calendar.current.startOfDay(for:Date().addingTimeInterval(-Double(day) * 86400)).addingTimeInterval(Double(9 + slot * 2) * 3600)
                guard start < Date() else { continue }
                let completed = (day + slot) % 4 != 3, minutes = completed ? [25.0, 25, 45, 50][(day + slot) % 4] : 14
                let session = FocusSession(task:focusTasks[(day * 2 + slot) % focusTasks.count], start:start, end:start.addingTimeInterval(minutes * 60), focused:minutes * 60, planned:max(minutes, 25) * 60, completed:completed)
                _ = try? store.save(kind:"focus", record:session.record)
            }
        }
        model.reload(); finance.reload(); model.links.reload(); model.agent.reload(); model.focus.reload()
        model.trading.saveSettings(["watchlist":["AAPL", "NVDA", "TSLA", "AMD"]])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Lease renewal.txt")
        try? "Lease renewal\n\nThe lease for 42 Harbor Street renews on January 1, 2027 for twelve months. Monthly rent rises from $2,850 to $2,960. Notice to vacate must be given 60 days before the end of the term. Pets remain allowed with the existing deposit.".write(to:file, atomically:true, encoding:.utf8)
        Task { _ = await model.documents.importFiles([file], source:"documents"); print("seed-demo: seeded") }
    }
}
#endif
