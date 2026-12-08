import SwiftUI
import NotebookCore

/// Focus on iPhone and iPad: the timer, then the sessions so far by day.
/// Insights are a tap away in the toolbar.
struct NotebookFocus: View {
    @ObservedObject var notebook: NotebookModel
    @ObservedObject var focus: FocusModel
    @State private var deleting: FocusSession?
    @State private var insights = false
    init(notebook: NotebookModel) { self.notebook = notebook; _focus = ObservedObject(wrappedValue:notebook.focus) }
    var body: some View {
        NotebookStack {
            ScrollViewReader { proxy in
                List {
                    FocusTimer(focus:focus, dial:270)
                        .padding(.vertical, 18)
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                        .id("timer")
                    ForEach(FocusDays.group(focus.sessions), id:\.day) { day in
                        Section { ForEach(day.sessions) { session in row(session, proxy) } } header: { FocusDayHeader(day:day.day, sessions:day.sessions) }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Focus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarTrailing) {
                    Button { insights = true } label: { Image(systemName:"chart.bar.xaxis") }
                        .accessibilityLabel("Insights")
                }
            }
            .navigationDestination(isPresented:$insights) {
                ScrollView { FocusInsights(focus:focus).padding(NotebookStyle.pagePadding) }
                    .background(Color.pageBackground).navigationTitle("Insights")
            }
            .scrollDismissesKeyboard(.interactively)
            #if DEBUG
            // Screenshots: --focus-start runs the timer on a sample task; --focus-insights opens Insights.
            .task {
                let args = ProcessInfo.processInfo.arguments
                try? await Task.sleep(for:.seconds(2))
                if args.contains("--focus-start"), focus.phase == .idle { focus.draft = "Write the Q4 plan"; focus.start() }
                if args.contains("--focus-insights") { insights = true }
            }
            #endif
            .onAppear { focus.reload() }
            .onChange(of:notebook.reloadVersion) { _, _ in focus.reload() }
            .onChange(of:notebook.canOpen("focus")) { _, _ in focus.reload() }
            .confirmationDialog("Delete this session?", isPresented:Binding(get:{ deleting != nil }, set:{ if !$0 { deleting = nil } }), titleVisibility:.visible) {
                Button("Delete Session", role:.destructive) { if let deleting { focus.delete(deleting) } }
            }
        }
    }
    /// A tap picks the task for a new session; swipe to delete.
    private func row(_ session: FocusSession, _ proxy: ScrollViewProxy) -> some View {
        Button {
            guard focus.phase == .idle else { return }
            focus.draft = session.task; focus.finished = nil
            withAnimation { proxy.scrollTo("timer", anchor:.top) }
        } label: { FocusSessionRow(session:session) }
        .buttonStyle(.plain)
        .swipeActions { Button(role:.destructive) { deleting = session } label: { Label("Delete", systemImage:"trash") } }
        .contextMenu {
            Button { focus.draft = session.task; focus.finished = nil; withAnimation { proxy.scrollTo("timer", anchor:.top) } } label: { Label("Focus on This Again", systemImage:"play") }
                .disabled(focus.phase != .idle)
            Button(role:.destructive) { deleting = session } label: { Label("Delete", systemImage:"trash") }
        }
    }
}

/// Focus on Home: the running timer, or today's total and the latest sessions.
struct PhoneFocusTile: View {
    @ObservedObject var focus: FocusModel
    let app: NotebookTab
    let open: (String) -> Void
    var body: some View {
        let today = focus.today
        PhoneTile(app:app, meta:today.isEmpty ? "" : "\(FocusStats.duration(FocusStats.total(today))) today", open:open) {
            if focus.phase != .idle {
                TimelineView(.periodic(from:.now, by:1)) { context in
                    HStack(spacing:12) {
                        FocusRing(progress:focus.progress(at:context.date), tint:focus.phase == .rest ? .restTint : .focusTint, lineWidth:4).frame(width:34, height:34)
                        VStack(alignment:.leading, spacing:1) {
                            Text(FocusStats.clock(focus.remaining(at:context.date))).font(.title2.weight(.medium)).monospacedDigit()
                            Text(focus.phase == .rest ? "Break" : focus.paused ? "Paused · \(focus.task)" : focus.task).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if focus.sessions.isEmpty {
                Text("Name a task and start a focus session.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            ForEach(focus.sessions.prefix(focus.phase == .idle ? 4 : 2)) { session in
                PhoneRow(title:session.task, detail:FocusStats.duration(session.focused)) { open(app.id) }
            }
        }
    }
}
