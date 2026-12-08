import SwiftUI
import AppKit
import Combine
import NotebookCore

/// Focus in the menu bar, always: Notebook's icon that starts a session or a break,
/// and while one runs, the time left and a menu to pause, resume, restart or
/// stop it. Its menu also opens Notebook.
///
/// A plain AppKit status item, kept apart from SwiftUI's scenes on purpose:
/// a MenuBarExtra ticking each second rebuilds the app's whole main menu, and
/// after unlocking that never settled.
@MainActor final class FocusStatusItem: NSObject, NSMenuDelegate {
    static let shared = FocusStatusItem()
    /// Opens a Notebook window when every one was closed; set by the window.
    var openWindow: (() -> Void)?
    private weak var notebook: NotebookModel?
    private var item: NSStatusItem?
    private var tick: Timer?
    private var watch: AnyCancellable?

    func attach(_ notebook: NotebookModel) {
        self.notebook = notebook
        let focus = notebook.focus
        watch = focus.$phase.combineLatest(focus.$pausedRemaining)
            .receive(on:DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
    }

    private func update() {
        guard let focus = notebook?.focus else { return }
        if item == nil {
            let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
            let menu = NSMenu(); menu.delegate = self; item.menu = menu
            item.button?.imagePosition = .imageLeading
            self.item = item
        }
        if item?.button?.image == nil { item?.button?.image = Self.icon }
        // Idle, it's just the icon.
        guard focus.phase != .idle else { tick?.invalidate(); tick = nil; item?.button?.title = ""; shownColor = nil; return }
        if tick == nil {
            let timer = Timer(timeInterval:1, repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.redraw() } }
            RunLoop.main.add(timer, forMode:.common); tick = timer
        }
        redraw()
    }

    private func redraw() {
        guard let focus = notebook?.focus, let button = item?.button else { return }
        // Paused, the time is dimmed; on a break it's marked with a cup.
        let title = " " + (focus.phase == .rest ? "☕︎ " : "") + FocusStats.clock(focus.remaining())
        let color: NSColor = focus.paused ? .secondaryLabelColor : .labelColor
        if button.title != title || shownColor != color {
            shownColor = color
            button.attributedTitle = NSAttributedString(string:title, attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:NSFont.systemFontSize, weight:.regular), .foregroundColor:color])
        }
    }
    private var shownColor: NSColor?

    /// Notebook's own app icon, sized for the menu bar.
    private static let icon: NSImage = {
        let image = (NSApp.applicationIconImage ?? NSImage()).copy() as! NSImage
        image.size = NSSize(width:18, height:18)
        image.accessibilityDescription = "Notebook Focus"
        return image
    }()

    /// The menu is built as it opens, so it always matches the timer.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let notebook else { return }
        let focus = notebook.focus
        // A family policy can leave Focus off; then the menu only opens Notebook.
        if MacSection.visible(notebook.agent.policy).contains(.focus) {
            if focus.phase == .idle { startItems(menu, notebook) } else { runningItems(menu, notebook) }
            menu.addItem(.separator())
        }
        add(menu, "Open Focus") { [weak self] in self?.open(section:MacSection.focus.rawValue) }
        add(menu, "Open Notebook") { [weak self] in self?.open(section:nil) }
    }

    /// Nothing running: start on a recent task, a new one, or a break.
    private func startItems(_ menu: NSMenu, _ notebook: NotebookModel) {
        let focus = notebook.focus
        // Task names stay private while Notebook is locked.
        let recent = notebook.canOpen("focus") ? Array(focus.recentTasks.prefix(5)) : []
        if !recent.isEmpty {
            menu.addItem(.sectionHeader(title:"Focus On (\(focus.focusMinutes) min)"))
            for task in recent { add(menu, task) { focus.draft = task; focus.start() } }
        }
        add(menu, "New Focus Session…") { [weak self] in self?.open(section:MacSection.focus.rawValue) }
        add(menu, "Take a \(focus.breakMinutes)-Minute Break") { focus.startBreak() }
    }

    /// A session or break running or paused: what it is and its controls.
    private func runningItems(_ menu: NSMenu, _ notebook: NotebookModel) {
        let focus = notebook.focus, rest = focus.phase == .rest
        let heading = rest ? "On a break" : notebook.canOpen("focus") ? focus.task : "Focusing"
        menu.addItem(NSMenuItem(title:heading, action:nil, keyEquivalent:""))
        menu.addItem(.separator())
        add(menu, focus.paused ? "Resume" : "Pause") { focus.paused ? focus.resume() : focus.pause() }
        // Restart: the same task (or break) again from full length, keeping nothing.
        add(menu, "Restart") {
            let task = focus.task; focus.discard()
            if rest { focus.startBreak() } else { focus.draft = task; focus.start() }
        }
        add(menu, rest ? "End Break" : "Stop Session") { focus.stop() }
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: @escaping () -> Void) {
        let entry = NSMenuItem(title:title, action:#selector(run(_:)), keyEquivalent:"")
        entry.target = self; entry.representedObject = action
        menu.addItem(entry)
    }

    @objc private func run(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }

    /// Brings Notebook forward, opening a window if every one was closed.
    private func open(section: String?) {
        let windows = NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix(NotebookMacApp.mainWindow) == true }
        if windows.isEmpty {
            // Before any window has opened there's no openWindow yet; reopening
            // the app asks SwiftUI for one, as a click on the Dock icon does.
            if let openWindow { openWindow() } else { NSWorkspace.shared.openApplication(at:Bundle.main.bundleURL, configuration:.init()) }
        }
        NSApp.activate(ignoringOtherApps:true)
        for window in windows {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        guard let section else { return }
        // A window just opened needs a moment before it hears the request.
        DispatchQueue.main.asyncAfter(deadline:.now() + (windows.isEmpty ? 0.4 : 0)) {
            NotificationCenter.default.post(name:.notebookShowSection, object:section)
        }
    }
}
