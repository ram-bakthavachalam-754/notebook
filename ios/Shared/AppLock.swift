import SwiftUI

/// An app that can be locked on its own, as Settings lists it.
struct LockableApp: Identifiable {
    let id: String, title: String, icon: String
}

/// Shown in place of an app that's locked while the rest of Notebook is open.
/// It doesn't ask on its own: idle, sleep and ⌘L lock it while you may be
/// looking at it, and a prompt then would be unwelcome.
struct AppLockedView: View {
    @ObservedObject var model: NotebookModel
    let title: String
    let icon: String
    var tint: Color = .accentColor
    var body: some View {
        VStack(spacing:14) {
            Image(systemName:icon).font(.system(size:28, weight:.medium)).foregroundStyle(.white)
                .frame(width:64, height:64).background(tint.gradient, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
                .overlay(alignment:.bottomTrailing) {
                    Image(systemName:"lock.fill").font(.system(size:13, weight:.bold)).foregroundStyle(.white)
                        .padding(6).background(Color.secondary, in:Circle()).offset(x:8, y:8)
                }
            Text("\(title) is locked").font(.title2.weight(.semibold)).padding(.top, 8)
            Text(Self.prompt).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { Task { await model.unlock() } } label: { Label("Unlock", systemImage:Self.symbol).padding(.horizontal, 10) }
                .keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 4)
        }
        .padding(30)
        .frame(maxWidth:.infinity, maxHeight:.infinity)
        .background(.background)
        .accessibilityIdentifier("app-locked")
    }
    #if os(macOS)
    static let prompt = "Unlock with Touch ID or your Mac password.", symbol = "touchid"
    #else
    static let prompt = "Unlock with Face ID or your passcode.", symbol = "faceid"
    #endif
}

/// Settings: whether the lock covers all of Notebook or only some apps.
/// Changing it needs everything unlocked, so it can't be loosened unseen.
struct LockScopeSection: View {
    @ObservedObject var model: NotebookModel
    let apps: [LockableApp]
    var body: some View {
        Section {
            Picker("Lock", selection:Binding(get:{ model.lockScope }, set:{ model.setLockScope($0) })) {
                Text("The whole app").tag(NotebookModel.LockScope.app)
                Text("Only selected apps").tag(NotebookModel.LockScope.apps)
            }
            .disabled(!model.unlocked)
            if model.lockScope == .apps {
                ForEach(apps) { app in
                    Toggle(isOn:Binding(get:{ model.lockedApps.contains(app.id) }, set:{ model.setLocked(app.id, $0) })) {
                        Label(app.title, systemImage:app.icon)
                    }
                    .disabled(!model.unlocked)
                }
            }
        } footer: {
            if !model.unlocked { Text("Unlock Notebook to change what's locked.") }
            else if model.lockScope == .apps { Text("Other apps open without asking. One unlock opens every locked app until Notebook locks again, and the Agent can't read a locked app's data.") }
        }
        .disabled(!model.lockEnabled)
    }
}
