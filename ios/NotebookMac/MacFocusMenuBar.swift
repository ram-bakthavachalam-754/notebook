import SwiftUI
import AppKit
import Combine
import NotebookCore

/// Whether the Focus timer is in the menu bar: only while a session or break
/// is running or paused.
@MainActor final class FocusMenuBarState: ObservableObject {
    @Published var shown = false
    private var watch: AnyCancellable?
    init(_ focus: FocusModel?) {
        watch = focus?.$phase.map { $0 != .idle }.removeDuplicates().sink { [weak self] in self?.shown = $0 }
    }
}

/// The time left, in the menu bar, ticking each second while it runs.
struct FocusMenuBarLabel: View {
    @ObservedObject var focus: FocusModel
    @State private var now = Date()
    private let tick = Timer.publish(every:1, on:.main, in:.common).autoconnect()
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:focus.phase == .rest ? "cup.and.saucer" : focus.paused ? "pause.circle" : "timer")
            Text(FocusStats.clock(focus.remaining(at:now))).monospacedDigit()
        }
        .onReceive(tick) { now = $0 }
    }
}

/// The menu under the menu bar timer: what's being timed, its controls, and a
/// way back into Notebook.
struct FocusMenuBarMenu: View {
    @ObservedObject var notebook: NotebookModel
    @ObservedObject var focus: FocusModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(focus.phase == .rest ? "On a break" : notebook.unlocked ? focus.task : "Focusing" /* the task stays private while locked */)
        Divider()
        if focus.paused { Button("Resume") { focus.resume() } }
        else { Button("Pause") { focus.pause() } }
        Button(focus.phase == .rest ? "End Break" : "Stop Session") { focus.stop() }
        Divider()
        Button("Open Focus") { open(section:MacSection.focus.rawValue) }
        Button("Open Notebook") { open(section:nil) }
    }
    /// Brings Notebook forward, opening a window if every one was closed.
    private func open(section: String?) {
        let hasWindow = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(NotebookMacApp.mainWindow) == true }
        if !hasWindow { openWindow(id:NotebookMacApp.mainWindow) }
        NSApp.activate(ignoringOtherApps:true)
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(NotebookMacApp.mainWindow) == true {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        guard let section else { return }
        // A window just opened needs a moment before it hears the request.
        DispatchQueue.main.asyncAfter(deadline:.now() + (hasWindow ? 0 : 0.4)) {
            NotificationCenter.default.post(name:.notebookShowSection, object:section)
        }
    }
}
