import XCTest
@testable import NotebookCore

/// Keeping a single device's notebook recoverable: which iCloud notebook a new
/// device joins, re-uploading for a new notebook, and exporting.
final class NotebookRecoveryTests: XCTestCase {
    func store() throws -> RecordStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
        return try RecordStore(url:dir.appendingPathComponent("notebook.sqlite"))
    }
    let a = "6f1c1d2e-0000-4000-8000-000000000001", b = "6f1c1d2e-0000-4000-8000-000000000002"

    func testANewAccountStartsANotebook() {
        XCTAssertEqual(CloudSync.setupChoice(zones:[], keyed:[]), .create)
        // Pairing and shared-item zones aren't notebooks.
        XCTAssertEqual(CloudSync.setupChoice(zones:["NotebookPairing", "Share-abc", "_defaultZone"], keyed:[]), .create)
    }
    func testANewDeviceJoinsTheNotebookWhoseKeyItHas() {
        XCTAssertEqual(CloudSync.setupChoice(zones:["Notebook-" + a, "NotebookPairing"], keyed:[a]), .join(a))
        // An old notebook without a key doesn't get in the way.
        XCTAssertEqual(CloudSync.setupChoice(zones:["Notebook-" + a, "Notebook-" + b], keyed:[b]), .join(b))
    }
    func testItNeverStartsASecondNotebookBesideOneItCantRead() {
        guard case .wait = CloudSync.setupChoice(zones:["Notebook-" + a], keyed:[]) else { return XCTFail("should wait for the key") }
    }
    func testItDoesntGuessBetweenTwoNotebooks() {
        guard case .wait = CloudSync.setupChoice(zones:["Notebook-" + a, "Notebook-" + b], keyed:[a, b]) else { return XCTFail("should not pick one") }
    }
    func testANewNotebookUploadsEverythingAgain() throws {
        let s = try store()
        try s.save(kind:"notes", record:["id":"n1", "title":"Mine"])
        try s.receive([Revision(kind:"notes", entity:"n2", parents:[], payload:try jsonString(["title":"From the iPhone"]), device:"phone")])
        try s.markUploaded(try s.revisions(pending:true).map(\.id))
        XCTAssertEqual(try s.pendingCount(), 0)
        try s.markAllPending()
        XCTAssertEqual(try s.pendingCount(), 2)
        XCTAssertEqual(Set(try s.records("notes").compactMap { $0["title"] as? String }), ["Mine", "From the iPhone"])
    }
    func testExportHoldsEveryRecordWithoutSyncBookkeeping() throws {
        let s = try store()
        try s.save(kind:"notes", record:["id":"n1", "title":"Groceries"])
        try s.save(kind:"journal", record:["id":"j1", "content":"A good day"])
        _ = try s.setKey("theme", value:"dark")
        let export = try JSONSerialization.jsonObject(with:try s.exportJSON()) as! [String:Any]
        XCTAssertEqual(export["format"] as? String, "notebook-export")
        let records = export["records"] as! [String:[[String:Any]]]
        XCTAssertEqual(records["notes"]?.first?["title"] as? String, "Groceries")
        XCTAssertEqual(records["journal"]?.first?["content"] as? String, "A good day")
        XCTAssertNil(records["finance"])
        XCTAssertFalse(records.values.joined().contains { $0.keys.contains { $0.hasPrefix("_sync") } })
        XCTAssertEqual((export["values"] as? [String:Any])?["theme"] as? String, "dark")
    }
}
