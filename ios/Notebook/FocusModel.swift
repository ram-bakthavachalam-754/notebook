import Foundation
import SwiftUI
import UserNotifications
import NotebookCore
#if os(macOS)
import AppKit
#else
import AudioToolbox
import UIKit
#endif

/// Focus: a pomodoro timer for a named task, and the history of sessions it
/// leaves behind (the `focus` kind, synced like everything else).
///
/// The running timer belongs to this device only: it's kept in UserDefaults so
/// it survives the app quitting, and becomes a session record when it ends.
@MainActor final class FocusModel: ObservableObject {
    enum Phase: String { case idle, focus, rest }

    @Published private(set) var sessions: [FocusSession] = []
    @Published private(set) var phase: Phase = .idle
    /// The task being timed (or about to be).
    @Published var draft = ""
    @Published private(set) var task = ""
    /// When the running phase ends; nil while paused or idle.
    @Published private(set) var endsAt: Date?
    /// Time left, while paused.
    @Published private(set) var pausedRemaining: TimeInterval?
    @Published private(set) var length: TimeInterval = 25 * 60
    /// The session that just ended, until the next one starts or it's dismissed.
    @Published var finished: FocusSession?
    @Published var error: String?
    @Published var focusMinutes = UserDefaults.standard.object(forKey:"focus-minutes") as? Int ?? 25 { didSet { UserDefaults.standard.set(focusMinutes, forKey:"focus-minutes") } }
    @Published var breakMinutes = UserDefaults.standard.object(forKey:"focus-break-minutes") as? Int ?? 5 { didSet { UserDefaults.standard.set(breakMinutes, forKey:"focus-break-minutes") } }

    private weak var notebook: NotebookModel?
    private let store: RecordStore
    private var startedAt: Date?
    private var alarm: Task<Void, Never>?
    private static let stateKey = "focus-timer"
    private static let notificationID = "notebook-focus-timer"
    /// Sessions that ended while Notebook was locked, saved once it's unlocked.
    private static let pendingKey = "focus-pending"

    init(notebook: NotebookModel) {
        self.notebook = notebook; store = notebook.store
        restore(); reload()
    }

    var running: Bool { endsAt != nil }
    var paused: Bool { pausedRemaining != nil }
    func remaining(at now: Date = Date()) -> TimeInterval { pausedRemaining ?? max(0, (endsAt ?? now.addingTimeInterval(TimeInterval(focusMinutes * 60))).timeIntervalSince(now)) }
    /// How much of the phase is done, 0 to 1.
    func progress(at now: Date = Date()) -> Double { phase == .idle ? 0 : min(1, max(0, 1 - remaining(at:now) / max(length, 1))) }
    var recentTasks: [String] { FocusStats.recentTasks(sessions) }
    var today: [FocusSession] { sessions.filter { Calendar.current.isDateInToday($0.start) } }

    // MARK: Records

    func reload() {
        guard notebook?.canOpen("focus") == true else { sessions = []; return }
        do {
            if let pending = UserDefaults.standard.array(forKey:Self.pendingKey) as? [[String:Any]], !pending.isEmpty {
                for record in pending { try store.save(kind:"focus", record:record, resolve:true) }
                UserDefaults.standard.removeObject(forKey:Self.pendingKey)
                Task { await notebook?.sync() }
            }
            // One version of each session: the most recently changed.
            var newest: [String:[String:Any]] = [:]
            for row in try store.records("focus") {
                let entity = row["_syncEntity"] as? String ?? row["id"] as? String ?? ""
                if let kept = newest[entity], (kept["modifiedAt"] as? String ?? "") >= (row["modifiedAt"] as? String ?? "") { continue }
                newest[entity] = row
            }
            sessions = newest.values.compactMap(FocusSession.init(record:)).sorted { $0.start > $1.start }
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ session: FocusSession) {
        var record = session.record
        record["modifiedAt"] = ISO8601DateFormatter().string(from:Date())
        guard notebook?.canOpen("focus") == true else {
            UserDefaults.standard.set((UserDefaults.standard.array(forKey:Self.pendingKey) ?? []) + [record], forKey:Self.pendingKey); return
        }
        do { try store.save(kind:"focus", record:record, resolve:true); reload(); Task { await notebook?.sync() } }
        catch { self.error = error.localizedDescription }
    }

    func delete(_ session: FocusSession) {
        do {
            if var row = try store.records("focus", entity:session.id).first { row["_syncHeads"] = row["_syncAllHeads"]; try store.delete(kind:"focus", record:row) }
            if finished?.id == session.id { finished = nil }
            reload(); Task { await notebook?.sync() }
        } catch { self.error = error.localizedDescription }
    }

    // MARK: Timer

    /// Starts a new session for the draft task. A task worked on before still
    /// gets a session of its own.
    func start() {
        let title = String(draft.split(whereSeparator:\.isNewline).joined(separator:" ").trimmingCharacters(in:.whitespaces).prefix(120))
        guard !title.isEmpty else { return }
        draft = title; task = title; finished = nil
        begin(.focus, minutes:focusMinutes)
    }

    func startBreak() { finished = nil; begin(.rest, minutes:breakMinutes) }

    private func begin(_ phase: Phase, minutes: Int) {
        let now = Date()
        self.phase = phase; length = TimeInterval(max(1, minutes) * 60); startedAt = now
        pausedRemaining = nil; endsAt = now.addingTimeInterval(length)
        schedule(); persist()
    }

    func pause() {
        guard let endsAt else { return }
        pausedRemaining = max(0, endsAt.timeIntervalSinceNow); self.endsAt = nil
        schedule(); persist()
    }

    func resume() {
        guard let left = pausedRemaining else { return }
        endsAt = Date().addingTimeInterval(left); pausedRemaining = nil
        schedule(); persist()
    }

    /// Ends the phase now. Focus of a minute or more is kept as a session
    /// stopped early; a break simply ends.
    func stop() {
        if phase == .focus, let startedAt {
            let focused = length - remaining()
            if focused >= 60 {
                let session = FocusSession(task:task, start:startedAt, end:Date(), focused:focused, planned:length, completed:false)
                save(session); finished = session
            }
        }
        reset()
    }

    /// Starts again from the top without keeping anything.
    func discard() { reset() }

    private func reset() {
        phase = .idle; endsAt = nil; pausedRemaining = nil; startedAt = nil
        schedule(); persist()
    }

    /// Called when the timer reaches zero, or at launch if it did while Notebook was closed.
    private func complete(at end: Date) {
        if phase == .focus, let startedAt {
            let session = FocusSession(task:task, start:startedAt, end:end, focused:length, planned:length, completed:true)
            save(session); finished = session
        } else { finished = nil }
        let wasFocus = phase == .focus
        reset()
        if end.timeIntervalSinceNow > -5 { chime(wasFocus) }
    }

    // MARK: Alarm, notification and saved state

    private func schedule() {
        alarm?.cancel(); alarm = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[Self.notificationID])
        guard let endsAt else { return }
        alarm = Task { [weak self] in
            try? await Task.sleep(for:.seconds(max(0, endsAt.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, self.endsAt == endsAt else { return }
            self.complete(at:endsAt)
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") || ProcessInfo.processInfo.environment["NOTEBOOK_DATA_ROOT"] != nil { return }
        #endif
        let focus = phase == .focus, title = task
        center.requestAuthorization(options:[.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = focus ? "Focus session complete" : "Break's over"
            content.body = focus ? "\(title) — time for a break." : "Ready for the next session?"
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval:max(1, endsAt.timeIntervalSinceNow), repeats:false)
            center.add(UNNotificationRequest(identifier:Self.notificationID, content:content, trigger:trigger))
        }
    }

    private func chime(_ focus: Bool) {
        #if os(macOS)
        NSSound(named:focus ? "Glass" : "Ping")?.play()
        #else
        AudioServicesPlaySystemSound(1013)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    private func persist() {
        guard phase != .idle, let startedAt else { UserDefaults.standard.removeObject(forKey:Self.stateKey); return }
        var state: [String:Any] = ["phase":phase.rawValue, "task":task, "startedAt":startedAt.timeIntervalSince1970, "length":length]
        if let endsAt { state["endsAt"] = endsAt.timeIntervalSince1970 }
        if let pausedRemaining { state["remaining"] = pausedRemaining }
        UserDefaults.standard.set(state, forKey:Self.stateKey)
    }

    private func restore() {
        guard let state = UserDefaults.standard.dictionary(forKey:Self.stateKey), let phase = Phase(rawValue:state["phase"] as? String ?? ""), phase != .idle,
              let started = state["startedAt"] as? Double, let length = state["length"] as? Double else { return }
        self.phase = phase; task = state["task"] as? String ?? ""; draft = task
        startedAt = Date(timeIntervalSince1970:started); self.length = length
        if let left = state["remaining"] as? Double { pausedRemaining = left }
        else if let end = state["endsAt"] as? Double {
            let date = Date(timeIntervalSince1970:end)
            endsAt = date
            // It ran out while Notebook was closed: record it as it would have been.
            if date <= Date() { Task { @MainActor in self.complete(at:date) }; return }
        }
        schedule()
    }
}
