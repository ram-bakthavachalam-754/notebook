import SwiftUI
import NotebookCore

/// Focus's list rows that aren't sessions.
let focusTimer = "__timer__", focusInsights = "__insights__"

/// Focus's middle column: the timer and insights, then every session by day.
struct MacFocusList: View {
    @ObservedObject var focus: FocusModel
    @Binding var selection: String?
    @State private var deleting: FocusSession?
    var body: some View {
        List(selection:$selection) {
            Section {
                HStack {
                    Label("Timer", systemImage:"timer")
                    Spacer()
                    if focus.phase != .idle {
                        TimelineView(.periodic(from:.now, by:1)) { context in
                            Text(FocusStats.clock(focus.remaining(at:context.date))).monospacedDigit()
                                .foregroundStyle(focus.phase == .rest ? Color.restTint : .focusTint)
                        }
                    }
                }
                .tag(focusTimer)
                Label("Insights", systemImage:"chart.bar.xaxis").tag(focusInsights)
            }
            ForEach(FocusDays.group(focus.sessions), id:\.day) { day in
                Section { ForEach(day.sessions) { session in row(session) } } header: { FocusDayHeader(day:day.day, sessions:day.sessions) }
            }
        }
        .environment(\.defaultMinListRowHeight, 34)
        .overlay {
            if focus.sessions.isEmpty {
                Text("Sessions you finish are listed here.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            }
        }
        .onAppear { focus.reload() }
        .confirmationDialog("Delete this session?", isPresented:Binding(get:{ deleting != nil }, set:{ if !$0 { deleting = nil } })) {
            Button("Delete Session", role:.destructive) {
                if let deleting { if selection == deleting.id { selection = focusTimer }; focus.delete(deleting) }
            }
        }
    }
    private func row(_ session: FocusSession) -> some View {
        FocusSessionRow(session:session).tag(session.id)
            .contextMenu {
                Button { focus.draft = session.task; focus.finished = nil; selection = focusTimer } label: { Label("Focus on This Again", systemImage:"play") }
                    .disabled(focus.phase != .idle)
                Divider()
                Button(role:.destructive) { deleting = session } label: { Label("Delete…", systemImage:"trash") }
            }
    }
}

/// Focus's right-hand pane: the timer, insights, or a session.
struct MacFocusDetail: View {
    @ObservedObject var focus: FocusModel
    @Binding var selection: String?
    var body: some View {
        if selection == focusInsights {
            ScrollView {
                VStack(alignment:.leading, spacing:22) {
                    PageHeader(title:"Insights", subtitle:"Where your focus time goes.")
                    FocusInsights(focus:focus)
                }
                .pageColumn()
            }
        } else if let session = focus.sessions.first(where:{ $0.id == selection }) {
            ScrollView {
                FocusSessionDetail(focus:focus, session:session) {
                    if focus.phase == .idle { focus.draft = session.task; focus.finished = nil }
                    selection = focusTimer
                }
                .pageColumn()
            }
        } else {
            ScrollView {
                FocusTimer(focus:focus, dial:320)
                    .padding(.horizontal, NotebookStyle.pagePadding).padding(.vertical, 40)
                    .frame(maxWidth:.infinity)
            }
            .defaultScrollAnchor(.center)
        }
    }
}
