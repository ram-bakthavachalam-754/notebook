import SwiftUI
import Charts
import NotebookCore

extension Color {
    /// Focus's own colors: a warm coral while working, a calm teal on a break.
    static let focusTint = Color(red:0.95, green:0.38, blue:0.31)
    static let restTint = Color(red:0.20, green:0.67, blue:0.60)
}

/// The timer's ring: a faint track and the part of the phase that's done.
struct FocusRing: View {
    let progress: Double
    let tint: Color
    var lineWidth: CGFloat = 10
    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.13), lineWidth:lineWidth)
            Circle().trim(from:0, to:progress)
                .stroke(AngularGradient(colors:[tint.opacity(0.55), tint], center:.center, startAngle:.degrees(0), endAngle:.degrees(360 * max(progress, 0.01))),
                        style:StrokeStyle(lineWidth:lineWidth, lineCap:.round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0 ? 1 : 0)
                .animation(.linear(duration:1), value:progress)
        }
    }
}

/// The timer: a ring with the time left, the task, and what can be done now.
/// Idle, it asks for a task (new, or one from before) and how long to focus.
struct FocusTimer: View {
    @ObservedObject var focus: FocusModel
    var dial: CGFloat = 300
    @FocusState private var typing: Bool
    private var tint: Color { focus.phase == .rest ? .restTint : .focusTint }
    var body: some View {
        VStack(spacing:30) {
            TimelineView(.periodic(from:.now, by:1)) { context in face(context.date) }
                .frame(width:dial, height:dial)
            if focus.phase == .idle {
                if let finished = focus.finished { FocusFinished(focus:focus, session:finished) }
                setup
            } else { controls }
            FocusToday(focus:focus)
        }
        .frame(maxWidth:.infinity)
        .animation(.smooth(duration:0.35), value:focus.phase)
        .animation(.smooth(duration:0.35), value:focus.paused)
    }

    private func face(_ now: Date) -> some View {
        ZStack {
            FocusRing(progress:focus.progress(at:now), tint:tint, lineWidth:dial * 0.035)
            VStack(spacing:8) {
                Text(focus.phase == .rest ? "BREAK" : focus.paused ? "PAUSED" : focus.phase == .focus ? "FOCUS" : "READY")
                    .font(.caption.weight(.semibold)).tracking(2.5).foregroundStyle(focus.phase == .idle ? Color.secondary : tint)
                Text(FocusStats.clock(focus.remaining(at:now)))
                    .font(.system(size:dial * 0.21, weight:.light, design:.rounded)).monospacedDigit()
                    .contentTransition(.numericText(countsDown:true))
                    .animation(.default, value:Int(focus.remaining(at:now)))
                    .opacity(focus.paused ? 0.45 : 1)
                if focus.phase != .idle {
                    Text(focus.phase == .rest ? "Step away for a moment" : focus.task)
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2)
                        .frame(maxWidth:dial * 0.62)
                }
            }
        }
        .accessibilityElement(children:.combine)
    }

    private var setup: some View {
        VStack(spacing:18) {
            TextField("What are you working on?", text:$focus.draft)
                .textFieldStyle(.plain).font(.title3).multilineTextAlignment(.center)
                .focused($typing).submitLabel(.go).onSubmit(start)
                .padding(.horizontal, 18).padding(.vertical, 13)
                .background(Color.cardFill, in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous).strokeBorder(typing ? Color.focusTint.opacity(0.6) : Color.cardStroke))
                .frame(maxWidth:440)
            let recent = focus.recentTasks
            if !recent.isEmpty {
                FlowLayout(spacing:8, centered:true) {
                    ForEach(recent.prefix(6), id:\.self) { task in
                        let chosen = FocusStats.normalized(task) == FocusStats.normalized(focus.draft)
                        Button { focus.draft = task } label: {
                            Text(task).font(.callout).lineLimit(1).frame(maxWidth:220)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .foregroundStyle(chosen ? Color.focusTint : .primary)
                                .background(chosen ? Color.focusTint.opacity(0.13) : Color.cardFill, in:Capsule())
                                .overlay(Capsule().strokeBorder(chosen ? Color.focusTint.opacity(0.35) : Color.cardStroke))
                        }
                        .buttonStyle(.plain).help("Work on “\(task)” again, as a new session")
                    }
                }
                .frame(maxWidth:520)
            }
            Picker("Length", selection:$focus.focusMinutes) {
                ForEach([15, 25, 45, 60], id:\.self) { Text("\($0) min").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            let ready = !focus.draft.trimmingCharacters(in:.whitespaces).isEmpty
            Button(action:start) {
                Label("Start Focus", systemImage:"play.fill").font(.headline)
                    .padding(.horizontal, 30).padding(.vertical, 13)
                    .foregroundStyle(.white)
                    .background(Color.focusTint.gradient, in:Capsule())
                    .shadow(color:Color.focusTint.opacity(ready ? 0.3 : 0), radius:10, y:4)
            }
            .buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.45)
            .keyboardShortcut(.return, modifiers:.command)
        }
    }

    private func start() { typing = false; focus.start() }

    private var controls: some View {
        HStack(spacing:22) {
            CircleButton(symbol:focus.phase == .rest ? "forward.end.fill" : "stop.fill", label:focus.phase == .rest ? "Skip Break" : "Stop", tint:tint, prominent:false) { focus.stop() }
                .contextMenu { if focus.phase == .focus { Button("Discard Without Saving", role:.destructive) { focus.discard() } } }
            CircleButton(symbol:focus.paused ? "play.fill" : "pause.fill", label:focus.paused ? "Resume" : "Pause", tint:tint, prominent:true, size:76) {
                focus.paused ? focus.resume() : focus.pause()
            }
            .keyboardShortcut(.space, modifiers:[])
            // Balances the stop button so the main one stays centered.
            Color.clear.frame(width:58, height:58)
        }
    }
}

/// A round button with a symbol; the prominent one is filled with the tint.
private struct CircleButton: View {
    let symbol: String
    let label: String
    let tint: Color
    var prominent: Bool
    var size: CGFloat = 58
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:size * 0.32, weight:.semibold))
                .foregroundStyle(prominent ? Color.white : tint)
                .frame(width:size, height:size)
                .background(prominent ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(Color.cardFill), in:Circle())
                .overlay(Circle().strokeBorder(prominent ? Color.clear : Color.cardStroke))
                .shadow(color:prominent ? tint.opacity(0.3) : .clear, radius:10, y:4)
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

/// After a session ends: what was kept, and a break offered.
private struct FocusFinished: View {
    @ObservedObject var focus: FocusModel
    let session: FocusSession
    var body: some View {
        HStack(spacing:12) {
            Image(systemName:session.completed ? "checkmark.circle.fill" : "clock.badge.checkmark")
                .font(.title2).foregroundStyle(session.completed ? Color.restTint : .secondary)
            VStack(alignment:.leading, spacing:2) {
                Text(session.completed ? "Session complete" : "Saved \(FocusStats.duration(session.focused))").font(.headline)
                Text(session.task).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength:12)
            Button { focus.startBreak() } label: { Label("\(focus.breakMinutes)-min break", systemImage:"cup.and.saucer.fill") }
                .buttonStyle(.bordered).tint(.restTint).controlSize(.large)
            Button { focus.finished = nil } label: { Image(systemName:"xmark").font(.caption.weight(.bold)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss").accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth:520)
        .background(Color.restTint.opacity(0.08), in:RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:NotebookStyle.cardRadius, style:.continuous).strokeBorder(Color.restTint.opacity(0.2)))
        .transition(.move(edge:.top).combined(with:.opacity))
    }
}

/// Today so far: a dot per session (filled when it ran its course) and the total.
struct FocusToday: View {
    @ObservedObject var focus: FocusModel
    var body: some View {
        let today = focus.today
        HStack(spacing:10) {
            if !today.isEmpty {
                HStack(spacing:5) {
                    ForEach(today.reversed().prefix(12)) { session in
                        Circle().fill(session.completed ? Color.focusTint : .clear)
                            .overlay(Circle().strokeBorder(Color.focusTint, lineWidth:1.5))
                            .frame(width:8, height:8)
                    }
                }
            }
            Text(today.isEmpty ? "Nothing yet today" : "\(FocusStats.duration(FocusStats.total(today))) today · \(today.count) \(today.count == 1 ? "session" : "sessions")")
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

// MARK: - History

enum FocusDays {
    /// Sessions by the day they started, newest day first.
    static func group(_ sessions: [FocusSession]) -> [(day: Date, sessions: [FocusSession])] {
        Dictionary(grouping:sessions) { Calendar.current.startOfDay(for:$0.start) }
            .map { ($0.key, $0.value.sorted { $0.start > $1.start }) }
            .sorted { $0.0 > $1.0 }
    }
    static func title(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = Calendar.current.isDate(day, equalTo:Date(), toGranularity:.year)
        return sameYear ? day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) : day.formatted(date:.abbreviated, time:.omitted)
    }
    static func span(_ session: FocusSession) -> String {
        "\(session.start.formatted(date:.omitted, time:.shortened)) – \(session.end.formatted(date:.omitted, time:.shortened))"
    }
}

/// A day's heading: its name and the time focused that day.
struct FocusDayHeader: View {
    let day: Date
    let sessions: [FocusSession]
    var body: some View {
        HStack {
            Text(FocusDays.title(day))
            Spacer()
            Text(FocusStats.duration(FocusStats.total(sessions))).monospacedDigit()
        }
    }
}

/// One session in the history: the task, when, and for how long. A hollow
/// dot marks a session stopped early.
struct FocusSessionRow: View {
    let session: FocusSession
    var body: some View {
        HStack(spacing:12) {
            Circle().fill(session.completed ? Color.focusTint : .clear)
                .overlay(Circle().strokeBorder(Color.focusTint, lineWidth:1.5))
                .frame(width:9, height:9)
            VStack(alignment:.leading, spacing:2) {
                Text(session.task.isEmpty ? "Untitled" : session.task).lineLimit(1)
                Text(FocusDays.span(session)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:8)
            Text(FocusStats.duration(session.focused)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children:.combine)
        .accessibilityHint(session.completed ? "" : "Stopped early")
    }
}

// MARK: - Insights

/// How focus time adds up: totals, a chart of time by day (or month), and
/// the tasks it went to.
struct FocusInsights: View {
    @ObservedObject var focus: FocusModel
    @State private var range = 7
    var body: some View {
        VStack(alignment:.leading, spacing:24) {
            Picker("Range", selection:$range) {
                Text("Week").tag(7); Text("Month").tag(30); Text("Year").tag(365)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth:320)
            if focus.sessions.isEmpty {
                ContentUnavailableView("No sessions yet", systemImage:"timer", description:Text("Start a focus session and your time will add up here."))
                    .frame(maxWidth:.infinity).padding(.top, 30)
            } else { content }
        }
    }
    @ViewBuilder private var content: some View {
        let sessions = FocusStats.within(focus.sessions, days:range)
        let total = FocusStats.total(sessions)
        let done = sessions.filter(\.completed).count
        let streak = FocusStats.streak(focus.sessions)
        LazyVGrid(columns:[GridItem(.adaptive(minimum:150), spacing:12)], spacing:12) {
            StatTile(title:"Focused", value:FocusStats.duration(total), detail:"\(FocusStats.duration(total / Double(range))) a day on average")
            StatTile(title:"Sessions", value:"\(sessions.count)", detail:sessions.isEmpty ? "" : "\(Int((Double(done) / Double(sessions.count) * 100).rounded()))% ran their course")
            StatTile(title:"Streak", value:streak == 1 ? "1 day" : "\(streak) days", detail:streak > 0 ? "Keep it going" : "Focus today to start one", tint:streak > 0 ? .focusTint : .primary)
            StatTile(title:"Longest", value:FocusStats.duration(sessions.map(\.focused).max() ?? 0), detail:sessions.max { $0.focused < $1.focused }?.task ?? "")
        }
        SectionBlock("Focus time") { chart(sessions).card(padding:16) }
        SectionBlock("By task") { tasks(sessions) }
    }

    private func chart(_ sessions: [FocusSession]) -> some View {
        let yearly = range == 365
        let buckets = yearly ? FocusStats.monthly(sessions, months:12) : FocusStats.daily(sessions, days:range)
        let hours = (buckets.map(\.seconds).max() ?? 0) >= 2 * 3600
        let unit = hours ? "Hours" : "Minutes"
        return Chart(buckets, id:\.start) { bucket in
            BarMark(x:.value("Date", bucket.start, unit:yearly ? .month : .day),
                    y:.value(unit, bucket.seconds / (hours ? 3600 : 60)),
                    width:.ratio(range == 30 ? 0.7 : 0.55))
                .foregroundStyle(Color.focusTint.gradient)
                .cornerRadius(4)
        }
        .chartXAxis {
            if yearly { AxisMarks(values:.stride(by:.month)) { AxisValueLabel(format:.dateTime.month(.narrow), centered:true) } }
            else if range == 7 { AxisMarks(values:.stride(by:.day)) { AxisValueLabel(format:.dateTime.weekday(.abbreviated), centered:true) } }
            else { AxisMarks(values:.stride(by:.day, count:7)) { AxisGridLine(); AxisValueLabel(format:.dateTime.month(.abbreviated).day()) } }
        }
        .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { if let v = value.as(Double.self) { Text(hours ? "\(v.formatted())h" : "\(Int(v))m") } } } }
        .frame(height:200)
        .accessibilityLabel("Focus time by \(yearly ? "month" : "day")")
    }

    @ViewBuilder private func tasks(_ sessions: [FocusSession]) -> some View {
        let totals = FocusStats.byTask(sessions)
        let top = totals.first?.seconds ?? 1
        VStack(spacing:14) {
            if totals.isEmpty { Text("No sessions in this range.").foregroundStyle(.secondary).frame(maxWidth:.infinity, alignment:.leading) }
            ForEach(totals.prefix(8), id:\.task) { item in
                VStack(alignment:.leading, spacing:6) {
                    HStack(alignment:.firstTextBaseline) {
                        Text(item.task.isEmpty ? "Untitled" : item.task).lineLimit(1)
                        Spacer(minLength:8)
                        Text(item.sessions == 1 ? "1 session" : "\(item.sessions) sessions").font(.caption).foregroundStyle(.secondary)
                        Text(FocusStats.duration(item.seconds)).font(.callout.weight(.medium)).monospacedDigit().frame(minWidth:56, alignment:.trailing)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(Color.focusTint.opacity(0.12))
                            .overlay(alignment:.leading) { Capsule().fill(Color.focusTint.gradient).frame(width:max(6, proxy.size.width * item.seconds / top)) }
                    }
                    .frame(height:6)
                }
            }
        }
        .card(padding:16)
    }
}

// MARK: - A session on its own

/// One session: when it was, how it went, and the task's time overall.
struct FocusSessionDetail: View {
    @ObservedObject var focus: FocusModel
    let session: FocusSession
    let again: () -> Void
    @State private var deleting = false
    var body: some View {
        let related = focus.sessions.filter { FocusStats.normalized($0.task) == FocusStats.normalized(session.task) }
        VStack(alignment:.leading, spacing:22) {
            PageHeader(title:session.task.isEmpty ? "Untitled" : session.task,
                       subtitle:"\(session.start.formatted(.dateTime.weekday(.wide).month(.wide).day())) · \(FocusDays.span(session))")
            LazyVGrid(columns:[GridItem(.adaptive(minimum:150), spacing:12)], spacing:12) {
                StatTile(title:"Focused", value:FocusStats.duration(session.focused), detail:"of \(FocusStats.duration(session.planned)) planned")
                StatTile(title:"Result", value:session.completed ? "Completed" : "Stopped early", tint:session.completed ? .restTint : .secondary)
                StatTile(title:"On this task", value:FocusStats.duration(FocusStats.total(related)), detail:related.count == 1 ? "1 session" : "\(related.count) sessions in all")
            }
            HStack(spacing:12) {
                Button(action:again) { Label("Focus on This Again", systemImage:"play.fill") }
                    .buttonStyle(.borderedProminent).tint(.focusTint).controlSize(.large)
                Button(role:.destructive) { deleting = true } label: { Label("Delete", systemImage:"trash") }
                    .buttonStyle(.bordered).controlSize(.large)
            }
            Text("Starting again begins a new session; this one stays as it is.").font(.callout).foregroundStyle(.secondary)
        }
        .confirmationDialog("Delete this session?", isPresented:$deleting) {
            Button("Delete Session", role:.destructive) { focus.delete(session) }
        } message: { Text("\(FocusStats.duration(session.focused)) on “\(session.task)” will no longer count in your insights.") }
    }
}
