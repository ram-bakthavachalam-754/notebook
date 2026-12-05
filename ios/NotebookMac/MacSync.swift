import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import NotebookCore

/// iCloud status, "Connect a Device" and "Join Another Mac". A connected Mac
/// shows a pairing code; an iPhone scans it, or another Mac pastes it (Copy Code,
/// then Universal Clipboard). Both show the same six digits and this Mac approves.
struct MacSyncSettings: View {
    @ObservedObject var model: NotebookModel
    @State private var provisioned = false
    @State private var qr: NSImage?
    @State private var pending: [String:Any]?
    @State private var problem: String?
    @State private var polling: Task<Void,Never>?
    @State private var currentCode: String?
    @State private var joinCode = ""
    @State private var joinConfirmation: String?
    @State private var joining: Task<Void,Never>?
    @State private var confirmingNew = false
    var body: some View {
        Form {
            Section {
                LabeledContent("iCloud", value:!provisioned ? "Not set up in this build" : model.connected ? "Connected" : "Not connected")
                Text(model.syncMessage).font(.caption).foregroundStyle(.secondary)
                if provisioned && model.connected { Button("Sync Now") { Task { await model.sync() } }.disabled(model.syncing) }
                if !provisioned {
                    Text("This copy of Notebook isn't signed for iCloud, so it keeps your notebook on this Mac only. A build signed with your developer team syncs with your iPhone; see docs/IOS_SYNC.md.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if provisioned {
                Section("Connect a Device") {
                    if let pending {
                        Text("“\(pending["name"] as? String ?? "A device")” wants to connect. Check that it shows this number:")
                        Text(pending["confirmation"] as? String ?? "").font(.system(.largeTitle, design:.monospaced).weight(.medium)).tracking(4)
                        HStack { Button("Approve") { approve() }.keyboardShortcut(.defaultAction); Button("Cancel") { cancel() } }
                    } else if let qr {
                        HStack(alignment:.top, spacing:16) {
                            Image(nsImage:qr).interpolation(.none).resizable().frame(width:150, height:150)
                            Text("On your iPhone, open Notebook → Settings → Scan pairing code. On another Mac, choose Copy Code here and paste it under Join Another Mac there. Use the same Apple Account on both. The code expires in 10 minutes.").font(.callout)
                        }
                        HStack {
                            Button("Copy Code") { copyCode() }
                            Button("Cancel") { cancel() }
                        }
                    } else {
                        Text("Your iPhone or another Mac gets a complete copy of this notebook and stays in sync through iCloud.").font(.callout).foregroundStyle(.secondary)
                        Button("Show Pairing Code") { begin() }.disabled(joining != nil)
                    }
                    if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
                }
                if model.keyMissing || model.setupWaiting != nil {
                    Section("Can't Reach Your Notebook") {
                        Text(model.keyMissing
                             ? "This Mac is linked to an iCloud notebook, but its key isn't on this Mac or in iCloud Keychain, so the iCloud copy can't be read. If another device still uses Notebook, pair with it. If not, start a new iCloud notebook from the notes on this Mac."
                             : "If another device uses Notebook, pair with it or turn on iCloud Keychain on both. If no device has your notebook any more, start a new iCloud notebook from the notes on this Mac.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Start a New iCloud Notebook…") { confirmingNew = true }.disabled(model.syncing)
                    }
                    .confirmationDialog("Start a new iCloud notebook?", isPresented:$confirmingNew) {
                        Button("Start New Notebook") { Task { await model.startNewNotebook() } }
                    } message: {
                        Text("Everything on this Mac is uploaded to a new notebook in iCloud. The old iCloud copy isn't changed or deleted. Other devices on the old notebook will need to pair with this Mac again.")
                    }
                }
                if !model.connected || joining != nil {
                    Section("Join Another Mac") {
                        if let joinConfirmation {
                            Text("Check that the other Mac shows this number, then approve there:")
                            Text(joinConfirmation).font(.system(.largeTitle, design:.monospaced).weight(.medium)).tracking(4)
                            HStack { ProgressView().controlSize(.small); Text("Waiting for approval…").foregroundStyle(.secondary) }.font(.callout)
                            Button("Cancel") { stopJoining() }
                        } else {
                            Text("Already use Notebook on another Mac? On that Mac, open iCloud, choose Show Pairing Code, then Copy Code, and paste it here. The notes on this Mac are kept and added to that notebook.").font(.callout).foregroundStyle(.secondary)
                            HStack {
                                TextField("Pairing code", text:$joinCode, prompt:Text("notebook://pair/…")).autocorrectionDisabled().onSubmit { join() }
                                Button("Paste") { joinCode = NSPasteboard.general.string(forType:.string) ?? "" }
                                Button("Join") { join() }.disabled(joinCode.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || joining != nil || qr != nil)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { provisioned = CloudSync.provisioned(container:await model.cloud.containerID) }
        .onDisappear { if qr != nil || pending != nil { cancel() }; stopJoining() }
    }
    private func begin() {
        problem = nil
        Task {
            do {
                let code = try await model.cloud.beginPairing()
                qr = Self.qrImage(code); currentCode = code
                polling = Task {
                    while !Task.isCancelled, pending == nil {
                        try? await Task.sleep(for:.seconds(3))
                        if let request = try? await model.cloud.pendingPairing() { pending = request }
                    }
                }
            } catch { problem = error.localizedDescription }
        }
    }
    private func approve() {
        guard let code = pending?["confirmation"] as? String else { return }
        Task {
            do { try await model.cloud.approvePairing(confirmation:code); reset(); await model.sync() }
            catch { problem = error.localizedDescription }
        }
    }
    private func copyCode() {
        guard let code = currentCode else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType:.string)
    }
    /// The same steps the iPhone takes after scanning: send a request, show the
    /// six digits, and wait for the other Mac to approve.
    private func join() {
        guard joining == nil else { return }
        problem = nil
        let code = joinCode.trimmingCharacters(in:.whitespacesAndNewlines)
        joining = Task {
            defer { joining = nil; joinConfirmation = nil }
            do {
                joinConfirmation = try await model.cloud.requestPairing(code:code, name:Host.current().localizedName ?? "Mac")
                joinCode = "" // Don't keep the code's secret around.
                while !Task.isCancelled {
                    try await Task.sleep(for:.seconds(3))
                    if try await model.cloud.finishPairing() {
                        model.reload()
                        Task { await model.sync() } // The download shows in the iCloud status above.
                        break
                    }
                }
            } catch is CancellationError { }
            catch { problem = error.localizedDescription }
        }
    }
    private func stopJoining() { joining?.cancel(); joining = nil; joinConfirmation = nil }
    private func cancel() { polling?.cancel(); Task { await model.cloud.cancelPairing() }; reset() }
    private func reset() { polling?.cancel(); polling = nil; qr = nil; pending = nil; currentCode = nil }
    static func qrImage(_ value: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator(); filter.message = Data(value.utf8)
        guard let output = filter.outputImage?.transformed(by:CGAffineTransform(scaleX:8, y:8)),
              let image = CIContext().createCGImage(output, from:output.extent) else { return nil }
        return NSImage(cgImage:image, size:NSSize(width:output.extent.width, height:output.extent.height))
    }
}

/// Sync at a glance, in the toolbar: an iCloud symbol and when this Mac last
/// synced. Click for what's waiting to upload, any problem, and Sync Now.
struct SyncStatusButton: View {
    @ObservedObject var model: NotebookModel
    @State private var showing = false
    @State private var provisioned = true
    var body: some View {
        TimelineView(.periodic(from:.now, by:30)) { context in
            Button { showing.toggle() } label: {
                HStack(spacing:5) {
                    Image(systemName:symbol).foregroundStyle(model.syncFailed ? .red : .secondary)
                        .symbolEffect(.pulse, isActive:model.syncing)
                    Text(short(now:context.date)).font(.caption).foregroundStyle(model.syncFailed ? .red : .secondary).monospacedDigit()
                }
            }
            .help("iCloud sync: " + model.syncMessage)
        }
        .popover(isPresented:$showing, arrowEdge:.bottom) { details.padding(14).frame(width:280) }
        .task { provisioned = CloudSync.provisioned(container:await model.cloud.containerID) }
    }
    private var symbol: String {
        if !provisioned || !model.connected { return "icloud.slash" }
        if model.syncFailed { return "exclamationmark.icloud" }
        if model.syncing { return "arrow.triangle.2.circlepath.icloud" }
        return model.syncPending > 0 ? "icloud.and.arrow.up" : "checkmark.icloud"
    }
    private func short(now: Date) -> String {
        if !provisioned || !model.connected { return "This Mac only" }
        if model.syncFailed { return "Sync problem" }
        if model.syncing { return "Syncing…" }
        if model.syncPending > 0 { return "\(model.syncPending) to upload" }
        return model.lastSynced.map { "Synced " + ago($0, now:now) } ?? "Not synced yet"
    }
    private func ago(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 60 ? "just now" : date.formatted(.relative(presentation:.named, unitsStyle:.abbreviated))
    }
    private var details: some View {
        VStack(alignment:.leading, spacing:8) {
            Text("iCloud Sync").font(.headline)
            Text(!provisioned ? "This build isn't signed for iCloud, so the notebook stays on this Mac." : !model.connected ? "Not connected. Pair this Mac in Settings → iCloud." : model.syncMessage)
                .font(.callout).foregroundStyle(model.syncFailed ? .red : .primary).fixedSize(horizontal:false, vertical:true)
            if provisioned && model.connected {
                Grid(alignment:.leading, horizontalSpacing:12, verticalSpacing:4) {
                    GridRow { Text("Last synced").foregroundStyle(.secondary); Text(model.lastSynced.map { $0.formatted(date:.abbreviated, time:.standard) } ?? "Not yet") }
                    GridRow { Text("To upload").foregroundStyle(.secondary); Text(model.syncPending == 0 ? "Nothing" : "\(model.syncPending) change\(model.syncPending == 1 ? "" : "s")") }
                }
                .font(.callout)
                Text("Notebook checks iCloud every 20 seconds while it's open and unlocked. Changes from another device usually arrive within a minute.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
                Button { Task { await model.sync() } } label: { Label("Sync Now", systemImage:"arrow.triangle.2.circlepath") }.disabled(model.syncing)
            }
        }
    }
}
