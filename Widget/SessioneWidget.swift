import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Azione interattiva: spunta un'attività direttamente dal widget

struct ToggleTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Segna attività di studio"
    static var description = IntentDescription("Segna come fatta (o da fare) un'attività del piano di oggi.")

    @Parameter(title: "Attività") var taskId: String
    @Parameter(title: "Giorno") var day: String

    init() {}
    init(taskId: String, day: String) {
        self.taskId = taskId
        self.day = day
    }

    func perform() async throws -> some IntentResult {
        guard var s = StateIO.load() else { return .result() }
        let done = s.dayPlan(day)?.tasks.first { $0.id == taskId }?.done ?? false
        s.setTask(taskId, day: day, done: !done)
        StateIO.save(s)
        return .result()
    }
}

// MARK: - Timeline

struct StudyEntry: TimelineEntry {
    let date: Date
    let state: AppState?
    var day: String { Day.key(date) }
    var plan: DayPlan? { state?.dayPlan(day) }
}

struct StudyProvider: TimelineProvider {
    func placeholder(in context: Context) -> StudyEntry { StudyEntry(date: Date(), state: nil) }

    func getSnapshot(in context: Context, completion: @escaping (StudyEntry) -> Void) {
        completion(StudyEntry(date: Date(), state: StateIO.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StudyEntry>) -> Void) {
        let now = Date()
        let state = StateIO.load()
        let midnight = Day.calendar.startOfDay(for: now.addingTimeInterval(86_400))
        var next = min(now.addingTimeInterval(30 * 60), midnight)
        var entries = [StudyEntry(date: now, state: state)]
        if let f = state?.focusSession, !f.paused, f.end > now, f.end < midnight {
            entries.append(StudyEntry(date: f.end.addingTimeInterval(1), state: state))
            next = min(next, f.end.addingTimeInterval(1))
        }
        entries.append(StudyEntry(date: midnight, state: state))
        completion(Timeline(entries: entries, policy: .after(next)))
    }
}

// MARK: - Viste

struct SessioneWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: StudyEntry

    var body: some View {
        Group {
            if let state = entry.state {
                switch family {
                case .systemSmall: SmallView(entry: entry, state: state)
                case .systemMedium: MediumView(entry: entry, state: state)
                default: LargeView(entry: entry, state: state)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "graduationcap").font(.title)
                    Text("Apri Sessione per creare il piano").font(.caption).multilineTextAlignment(.center)
                }
            }
        }
        .containerBackground(for: .widget) { Color(nsColor: .windowBackgroundColor) }
    }
}

struct DayRing: View {
    let progress: Double
    var lineWidth: CGFloat = 8
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: lineWidth)
            Circle().trim(from: 0, to: min(1, progress))
                .stroke(progress >= 1 ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
        }
    }
}

struct WidgetBar: View {
    let value: Double
    var tint: Color = .accentColor
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint).frame(width: max(value > 0 ? height : 0, g.size.width * min(1, value))).widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

struct TaskLine: View {
    let task: StudyTask
    let state: AppState
    var compact = false
    var showStart = true
    var body: some View {
        HStack(spacing: 6) {
            Button(intent: ToggleTaskIntent(taskId: task.id, day: task.day)) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.done ? Color.green : state.color(task.courseId))
                    .font(compact ? .callout : .body)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 0) {
                Text(task.title).font(compact ? .caption : .callout).lineLimit(1).strikethrough(task.done)
                if !compact {
                    Text("\(state.short(task.courseId)) · \(task.kind.label)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 2)
            Text("\(task.minutes)′").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            if showStart && !task.done {
                Link(destination: SessioneURL.start(taskId: task.id, day: task.day)) {
                    Image(systemName: task.kind.isQuizLike ? "play.circle" : "play.circle.fill")
                        .font(compact ? .callout : .body)
                        .foregroundStyle(state.color(task.courseId))
                }
                .help(task.kind.isQuizLike ? "Apri il quiz" : "Inizia il blocco di studio (attiva Full immersione)")
            }
        }
        .opacity(task.done ? 0.55 : 1)
    }
}

/// Blocco di concentrazione in corso, con conto alla rovescia dal vivo.
struct FocusBanner: View {
    let session: FocusSession
    let state: AppState
    var compact = false
    var body: some View {
        let color = state.color(session.courseId)
        HStack(spacing: 8) {
            Image(systemName: session.rest == true ? "cup.and.saucer.fill" : "moon.fill").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(session.rest == true ? "Pausa · poi \(session.title)" : session.title).font(.caption.weight(.semibold)).lineLimit(1)
                if session.paused {
                    Text("Sospeso").font(.caption2).foregroundStyle(.secondary)
                } else if session.end > Date() {
                    Text(timerInterval: Date()...session.end, countsDown: true)
                        .font(.system(size: compact ? 15 : 18, weight: .semibold, design: .rounded).monospacedDigit())
                }
            }
            Spacer(minLength: 0)
            Link(destination: SessioneURL.stop) {
                Image(systemName: "stop.circle.fill").font(.title3).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct Countdown: View {
    let exam: Exam
    let state: AppState
    let today: String
    var body: some View {
        VStack(spacing: 0) {
            Text("\(Day.offset(from: today, to: exam.day))").font(.headline.monospacedDigit())
            Text(state.short(exam.courseId)).font(.caption2.weight(.semibold)).foregroundStyle(state.color(exam.courseId))
        }
        .frame(maxWidth: .infinity)
    }
}

struct SmallView: View {
    let entry: StudyEntry
    let state: AppState
    var body: some View {
        let plan = entry.plan
        let next = plan?.workTasks.first { !$0.done }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ZStack {
                    DayRing(progress: plan?.progress ?? 0, lineWidth: 7)
                    Text("\(Int(((plan?.progress ?? 0) * 100).rounded()))%").font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .frame(width: 52, height: 52)
                Spacer()
                if let e = state.activeExams.first(where: { $0.day >= entry.day }) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Day.offset(from: entry.day, to: e.day)) g").font(.title3.weight(.bold).monospacedDigit())
                        Text(state.short(e.courseId)).font(.caption2.weight(.semibold)).foregroundStyle(state.color(e.courseId))
                    }
                }
            }
            Spacer(minLength: 0)
            if let f = state.focusSession, f.isActive() {
                Text(f.rest == true ? "PAUSA" : (f.blocks ?? 1) > 1 ? "BLOCCO \(f.block ?? 1) DI \(f.blocks ?? 1)" : "CONCENTRAZIONE").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                Text(f.title).font(.caption.weight(.semibold)).lineLimit(1)
                if f.paused {
                    Text("In pausa").font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(timerInterval: min(Date(), f.end)...f.end, countsDown: true)
                        .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                }
            } else if let next {
                Text("TOCCA PER INIZIARE").font(.system(size: 9, weight: .bold)).foregroundStyle(state.color(next.courseId))
                Text(next.title).font(.caption.weight(.semibold)).lineLimit(2)
                Text("\(state.short(next.courseId)) · \(next.kind.label) · \(next.minutes)′").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            } else if let plan, !plan.workTasks.isEmpty {
                Label("Giornata completata", systemImage: "checkmark.seal.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
            } else {
                Text("Giorno libero").font(.caption).foregroundStyle(.secondary)
            }
        }
        .widgetURL(smallURL(next))
    }

    func smallURL(_ next: StudyTask?) -> URL {
        if let f = state.focusSession, f.isActive() { return SessioneURL.open }
        if let next { return SessioneURL.start(taskId: next.id, day: next.day) }
        return SessioneURL.open
    }
}

/// Quante attività ancora da fare restano fuori da quelle mostrate (le non fatte vengono per prime).
struct HiddenTasks: View {
    let tasks: [StudyTask]
    let shown: Int
    var body: some View {
        let n = tasks.dropFirst(shown).filter { !$0.done }.count
        if n > 0 { Text(n == 1 ? "+ un'altra" : "+ altre \(n)").font(.caption2).foregroundStyle(.secondary) }
    }
}

struct MediumView: View {
    let entry: StudyEntry
    let state: AppState
    var body: some View {
        let plan = entry.plan
        let tasks = state.widgetTasks(day: entry.day)
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    DayRing(progress: plan?.progress ?? 0, lineWidth: 8)
                    VStack(spacing: 0) {
                        Text("\(Int(((plan?.progress ?? 0) * 100).rounded()))%").font(.system(size: 17, weight: .bold, design: .rounded))
                        Text("\(plan?.workTasks.filter(\.done).count ?? 0)/\(plan?.workTasks.count ?? 0)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 70, height: 70)
                Text(formatMinutes(max(0, (plan?.plannedMinutes ?? 0) - (plan?.doneMinutes ?? 0))) + " restanti")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: 2) {
                    ForEach(state.activeExams.filter { $0.day >= entry.day }.prefix(3)) { e in
                        Countdown(exam: e, state: state, today: entry.day)
                    }
                }
                .frame(width: 90)
            }
            .frame(width: 92)
            VStack(alignment: .leading, spacing: 5) {
                if let f = state.focusSession, f.isActive() {
                    FocusBanner(session: f, state: state, compact: true)
                    let others = tasks.filter { $0.id != f.taskId }
                    ForEach(others.prefix(2)) { t in TaskLine(task: t, state: state, compact: true, showStart: false) }
                    HiddenTasks(tasks: others, shown: 2)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Day.long(entry.day)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        HiddenTasks(tasks: tasks, shown: 4)
                    }
                    if tasks.isEmpty {
                        Text("Nessuna attività oggi").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(tasks.prefix(4)) { t in TaskLine(task: t, state: state, compact: false) }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct LargeView: View {
    let entry: StudyEntry
    let state: AppState
    var body: some View {
        let plan = entry.plan
        let tasks = state.widgetTasks(day: entry.day)
        let shown = state.focusSession?.isActive() == true ? 5 : 7
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Day.long(entry.day)).font(.headline)
                Spacer()
                Text("\(Int(((plan?.progress ?? 0) * 100).rounded()))%").font(.title2.weight(.bold).monospacedDigit())
            }
            WidgetBar(value: plan?.progress ?? 0, height: 8)
            Text("\(formatMinutes(plan?.doneMinutes ?? 0)) di \(formatMinutes(plan?.plannedMinutes ?? 0)) · \(plan?.workTasks.filter(\.done).count ?? 0) di \(plan?.workTasks.count ?? 0) attività")
                .font(.caption).foregroundStyle(.secondary)
            if let f = state.focusSession, f.isActive() {
                FocusBanner(session: f, state: state)
            } else {
                Divider()
            }
            ForEach(tasks.prefix(shown)) { t in
                TaskLine(task: t, state: state, showStart: state.focusSession?.isActive() != true)
            }
            HiddenTasks(tasks: tasks, shown: shown)
            Spacer(minLength: 0)
            Divider()
            Text("PREPARAZIONE").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            ForEach(state.activeExams.filter { $0.day >= entry.day }.prefix(4)) { e in
                let r = state.readiness.first { $0.examId == e.id }
                HStack(spacing: 6) {
                    Text(state.short(e.courseId)).font(.caption.weight(.bold)).foregroundStyle(state.color(e.courseId)).frame(width: 44, alignment: .leading)
                    WidgetBar(value: r?.now ?? 0, tint: state.color(e.courseId), height: 5)
                    Text("\(Int(((r?.now ?? 0) * 100).rounded()))% → \(Int(((r?.projected ?? 0) * 100).rounded()))%")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 74, alignment: .trailing)
                    Text("\(Day.offset(from: entry.day, to: e.day)) g").font(.caption2.monospacedDigit()).frame(width: 30, alignment: .trailing)
                }
            }
        }
    }
}

// MARK: - Widget

struct SessioneWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SessioneToday", provider: StudyProvider()) { entry in
            SessioneWidgetView(entry: entry)
        }
        .configurationDisplayName("Studio di oggi")
        .description("Barra del giorno, attività da spuntare o da avviare (con Full immersione) e conto alla rovescia degli esami.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct SessioneWidgets: WidgetBundle {
    var body: some Widget {
        SessioneWidget()
    }
}
