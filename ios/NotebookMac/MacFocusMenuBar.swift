import SwiftUI
import AppKit
import Combine
import NotebookCore

/// The running Focus timer in the menu bar: the time left, and a menu to
/// pause, resume or stop it, or open Notebook. It's there only while a
/// session or break is running or paused.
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
        guard let focus = notebook?.focus, focus.phase != .idle else {
            tick?.invalidate(); tick = nil
            if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }
            return
        }
        if item == nil {
            let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
            let menu = NSMenu(); menu.delegate = self; item.menu = menu
            item.button?.imagePosition = .imageLeading
            self.item = item
        }
        let symbol = focus.phase == .rest ? "cup.and.saucer" : focus.paused ? "pause.circle" : "timer"
        item?.button?.image = NSImage(systemSymbolName:symbol, accessibilityDescription:"Focus")
        if tick == nil {
            let timer = Timer(timeInterval:1, repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.redraw() } }
            RunLoop.main.add(timer, forMode:.common); tick = timer
        }
        redraw()
    }

    private func redraw() {
        guard let focus = notebook?.focus, let button = item?.button else { return }
        let title = " " + FocusStats.clock(focus.remaining())
        if button.title != title {
            button.attributedTitle = NSAttributedString(string:title, attributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:NSFont.systemFontSize, weight:.regular)])
        }
    }

    /// The menu is built as it opens, so it always matches the timer.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let notebook else { return }
        let focus = notebook.focus
        // The task stays private while Notebook is locked.
        let heading = focus.phase == .rest ? "On a break" : notebook.unlocked ? focus.task : "Focusing"
        menu.addItem(NSMenuItem(title:heading, action:nil, keyEquivalent:""))
        menu.addItem(.separator())
        add(menu, focus.paused ? "Resume" : "Pause") { focus.paused ? focus.resume() : focus.pause() }
        add(menu, focus.phase == .rest ? "End Break" : "Stop Session") { focus.stop() }
        menu.addItem(.separator())
        add(menu, "Open Focus") { [weak self] in self?.open(section:MacSection.focus.rawValue) }
        add(menu, "Open Notebook") { [weak self] in self?.open(section:nil) }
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
        if windows.isEmpty { openWindow?() }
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
