import SwiftUI

extension StudyTask {
    /// Il completamento chiede una valutazione (chiarezza a fine capitolo, esito del ripasso).
    var needsRating: Bool {
        ((kind == .study || kind == .recovery) && isFinalChunk) || kind == .review || kind == .finalReview
    }

    func quizConfig() -> QuizConfig {
        let mode: QuizMode = kind == .mock ? .mock : kind == .diagnostic ? .diagnostic : .daily
        return QuizConfig(courseId: courseId, mode: mode, examId: examId, size: questionCount ?? 10,
                          taskId: id, taskDay: day, timed: kind == .mock)
    }
}

struct TodayView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    @Binding var quiz: QuizConfig?
    @Binding var completion: StudyTask?
    @Binding var selection: SidebarItem?
    @AppStorage("onboardingDismissed") private var onboardingDismissed = false

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                let wide = geo.size.width > 930
                Group {
                    if wide {
                        HStack(alignment: .top, spacing: 24) {
                            VStack(alignment: .leading, spacing: 20) { main }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 20) { side }
                                .frame(width: 310)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            main
                            side
                        }
                    }
                }
                .page(maxWidth: 1240)
            }
        }
        .background(Color.page)
        .navigationTitle("Oggi")
    }

    @ViewBuilder var main: some View {
        let plan = model.todayPlan
        DayHeader(plan: plan)
        if let exam = plan?.tasks.first(where: { $0.kind == .exam }) {
            ExamDayBanner(task: exam)
        }
        CheckInCard()
        NewTopicsCard()
        if !onboardingDismissed && model.state.topics.values.filter(\.isStudied).isEmpty {
            onboarding
        }
        let work = plan?.workTasks ?? []
        let pending = work.filter { !$0.done }
        let hero = timer.task.flatMap { t in pending.first { $0.id == t.id } } ?? pending.first
        if let hero {
            NowCard(task: hero, quiz: $quiz, completion: $completion)
        }
        if work.isEmpty {
            RestDayCard(capacity: plan?.capacity ?? 0, note: plan?.note)
        } else {
            TaskListCard(pending: pending.filter { $0.id != hero?.id }, done: work.filter(\.done),
                         quiz: $quiz, completion: $completion)
        }
        if pending.isEmpty && !(plan?.tasks.contains { $0.kind == .exam } ?? false) {
            AdvanceCard(freeDay: work.isEmpty)
        }
    }

    @ViewBuilder var side: some View {
        ExamsPanel(selection: $selection)
        FocusPanel(quiz: $quiz)
        TomorrowPanel()
        ClaudeHintCard()
    }

    var onboarding: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Il piano parte da zero", systemImage: "hand.wave.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button { onboardingDismissed = true } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
                Text("Indica i capitoli che hai già studiato: andranno a ripasso invece che a studio e la preparazione partirà dal valore reale.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Segna in Materie") { selection = .courses }
                    Button {
                        model.chatOpen = true
                        model.chat.draft = "Ho già studiato: "
                    } label: { Label("Dillo a Claude", systemImage: "sparkles") }
                }
                .controlSize(.regular)
            }
        }
    }
}

// MARK: - Intestazione

struct DayHeader: View {
    @EnvironmentObject var model: AppModel
    let plan: DayPlan?

    var body: some View {
        let planned = plan?.plannedMinutes ?? 0
        let done = plan?.doneMinutes ?? 0
        let p = plan?.progress ?? 0
        let work = plan?.workTasks ?? []
        let left = work.filter { !$0.done }
        let streak = model.state.streak()
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(Day.long(model.today)).font(.system(size: 30, weight: .bold))
                HStack(spacing: 10) {
                    if work.isEmpty {
                        Text("Nessuna attività in programma").foregroundStyle(.secondary)
                    } else if left.isEmpty {
                        Label("Giornata completata", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    } else {
                        Text("\(left.count) attività · \(formatMinutes(left.reduce(0) { $0 + $1.minutes })) rimasti")
                            .foregroundStyle(.secondary)
                    }
                    if let note = plan?.note { Pill(text: note, tint: .indigo, symbol: "calendar") }
                    if streak > 0 { Pill(text: "\(streak) \(streak == 1 ? "giorno" : "giorni") di fila", tint: .orange, symbol: "flame.fill") }
                }
                .font(.callout)
            }
            Spacer()
            if planned > 0 {
                HStack(spacing: 14) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(formatMinutes(done)).font(.title3.weight(.semibold)).monospacedDigit()
                        Text("di \(formatMinutes(planned))").font(.caption).foregroundStyle(.secondary)
                        if let t = model.state.timerLog[model.today], t > 0 {
                            Label("\(formatMinutes(t)) col timer", systemImage: "timer").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    ZStack {
                        Ring(value: p, tint: p >= 1 ? .green : .accentColor, lineWidth: 9)
                        Text(percent(p)).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                    }
                    .frame(width: 70, height: 70)
                }
            }
        }
    }
}

struct ExamDayBanner: View {
    @EnvironmentObject var model: AppModel
    let task: StudyTask
    var body: some View {
        let color = model.state.color(task.courseId)
        HStack(spacing: 12) {
            Image(systemName: "graduationcap.fill").font(.title2).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(color, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Oggi: \(task.title)").font(.headline)
                Text("In bocca al lupo. Il resto della giornata è leggero di proposito.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Controllo dei giorni passati

struct CheckInCard: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("checkinDismissed") private var dismissed = ""
    @State private var showList = false

    var body: some View {
        let missed = model.state.missedDays(before: model.today, lookback: 3)
        if let last = missed.last, last.day > dismissed {
            let minutes = missed.flatMap(\.undone).reduce(0) { $0 + $1.minutes }
            let count = missed.flatMap(\.undone).count
            let dayLabel = Day.offset(from: last.day, to: model.today) == 1 ? "Ieri" : Day.short(last.day)
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "arrow.uturn.backward.circle.fill").font(.title2).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(missed.count == 1 ? "\(dayLabel) sono rimaste \(count) attività (\(formatMinutes(minutes)))" :
                                    "Negli ultimi giorni sono rimaste \(count) attività (\(formatMinutes(minutes)))")
                                .font(.headline)
                            Text("Il piano le ha già redistribuite nei prossimi giorni. Se le avevi fatte, spuntale; se vuoi capire l'impatto sugli esami o cambiare qualcosa, chiedi a Claude.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    if showList {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(missed.flatMap(\.undone)) { t in
                                HStack(spacing: 8) {
                                    Button { model.setTask(t, done: true) } label: { Image(systemName: "circle") }
                                        .buttonStyle(.borderless)
                                    CourseTag(courseId: t.courseId).font(.caption)
                                    Text(t.title).font(.callout).lineLimit(1)
                                    Spacer()
                                    Text(Day.short(t.day)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.leading, 36)
                    }
                    HStack {
                        Spacer()
                        Button("Ok, va bene così") { dismissed = last.day }
                        Button(showList ? "Chiudi elenco" : "Le avevo fatte…") { withAnimation(.snappy) { showList.toggle() } }
                        Button {
                            model.chatOpen = true
                            model.chat.send("Non ho completato il piano: sono rimaste \(count) attività (\(formatMinutes(minutes))) tra \(missed.map { Day.short($0.day) }.joined(separator: ", ")). Dimmi l'impatto sugli esami e come conviene recuperare.")
                            dismissed = last.day
                        } label: { Label("Rivedi con Claude", systemImage: "sparkles") }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }
}

// MARK: - Capitoli nuovi nel materiale

/// Un esame con un programma scelto a mano non riceve da solo i capitoli aggiunti agli appunti: si chiede qui.
struct NewTopicsCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ForEach(model.state.exams.filter { !$0.done && $0.day >= model.today }) { exam in
            let topics = model.state.newTopics(for: exam, catalog: model.catalog)
            if !topics.isEmpty {
                let minutes = topics.reduce(0) { sum, t in
                    let p = model.state.progress(t.id)
                    return sum + model.catalog.studyMinutes(t, p) + model.catalog.practiceMinutes(t, p)
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "text.badge.plus").font(.title2).foregroundStyle(model.state.color(exam.courseId))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(topics.count == 1 ? "Un capitolo nuovo in \(model.state.short(exam.courseId))"
                                                       : "\(topics.count) capitoli nuovi in \(model.state.short(exam.courseId))")
                                    .font(.headline)
                                Text(topics.map { "\($0.number). \($0.title)" }.joined(separator: " · "))
                                    .font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("Non \(topics.count == 1 ? "è" : "sono") nel programma di «\(exam.title)» (\(Day.dayMonth(exam.day))): \(formatMinutes(minutes)) tra studio ed esercizi.")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        HStack {
                            Spacer()
                            Button("Lascia fuori") { model.decideNewTopics(exam, add: false) }
                            Button("Aggiungi al programma") { model.decideNewTopics(exam, add: true) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Anticipare il lavoro dei prossimi giorni

/// A giornata finita (o libera): portarsi avanti, solo se lo si vuole.
struct AdvanceCard: View {
    @EnvironmentObject var model: AppModel
    let freeDay: Bool

    var body: some View {
        let offers = model.state.advanceOffers(today: model.today)
        if let all = offers.last {
            let day = model.dayName(all.day)
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "forward.circle.fill").font(.title2).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(freeDay ? "Vuoi portarti avanti?" : "Hai ancora tempo?").font(.headline)
                            Text(day == "domani" ? "Puoi anticipare a oggi una parte di domani: domani avrai altrettanto tempo in meno."
                                                 : "Puoi anticipare a oggi una parte di \(day): quel giorno avrai altrettanto tempo in meno.")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        ForEach(offers) { o in
                            Button(AdvanceMenu.label(o, all: all)) { withAnimation(.snappy) { model.advance(o) } }
                                .help(AdvanceMenu.contents(o, model: model))
                        }
                    }
                    .padding(.leading, 34)
                }
            }
        }
    }
}

/// Lo stesso, in un menu: nel riquadro «Domani», in qualunque momento della giornata.
struct AdvanceMenu: View {
    @EnvironmentObject var model: AppModel

    static func label(_ o: AdvanceOffer, all: AdvanceOffer) -> String {
        o == all && all.tasks.count > 1 ? "Tutto · \(formatMinutes(o.minutes))" : formatMinutes(o.minutes)
    }

    @MainActor static func contents(_ o: AdvanceOffer, model: AppModel) -> String {
        o.tasks.map { "\(model.state.short($0.courseId)) · \($0.kind.label) · \($0.title) (\(formatMinutes($0.minutes)))" }.joined(separator: "\n")
    }

    var body: some View {
        let offers = model.state.advanceOffers(today: model.today)
        if let all = offers.last {
            let day = model.dayName(all.day)
            Menu {
                ForEach(offers) { o in
                    Button(Self.label(o, all: all)) { withAnimation(.snappy) { model.advance(o) } }
                }
            } label: {
                Label(day == "domani" ? "Anticipa a oggi" : "Anticipa da \(day)", systemImage: "forward")
            }
            .fixedSize()
            .help("Porta a oggi una parte del lavoro: quel giorno avrai altrettanto tempo in meno")
        }
    }
}

// MARK: - Attività corrente

struct NowCard: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    let task: StudyTask
    @Binding var quiz: QuizConfig?
    @Binding var completion: StudyTask?
    func phaseCaption(rest: Bool, done: Double) -> String {
        if timer.paused { return "Sospeso" }
        let left = formatMinutes(Int((timer.focusRemaining / 60).rounded(.up)))
        if rest { return "Alzati, bevi, niente schermo. Poi restano \(left) di studio." }
        let progress = "\(formatMinutes(Int(done / 60))) di \(formatMinutes(task.minutes))"
        if let next = timer.next, next.phase == .rest {
            return "\(progress) · pausa di \(Int(next.seconds / 60)) min tra \(timer.remainingText)"
        }
        return timer.blockCount > 1 ? "\(progress) · ultimo blocco" : progress
    }

    var body: some View {
        let color = model.state.color(task.courseId)
        let running = timer.task?.id == task.id
        let timed = model.state.timed(task)
        let left = model.timerMinutes(for: task)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(running ? "IN CORSO" : "ADESSO").font(.caption.weight(.heavy)).foregroundStyle(color)
                Text("·").foregroundStyle(.secondary)
                CourseTag(courseId: task.courseId).font(.caption)
                Text(task.kind.label).font(.caption).foregroundStyle(.secondary)
                if task.isFinalChunk && task.kind == .study { Pill(text: "ultimo blocco", tint: .green) }
                if let from = task.advancedFrom {
                    Pill(text: running ? "anticipata da \(model.dayName(from))" : "anticipata", tint: .accentColor, symbol: "forward.fill")
                    if !running {
                        Button("Rimetti a \(model.dayName(from))") { withAnimation(.snappy) { model.putBack(task) } }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                Spacer()
                Label(formatMinutes(task.minutes), systemImage: "clock").font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: task.kind.symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 48, height: 48)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if !task.detail.isEmpty {
                        Text(task.detail).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if running {
                let rest = timer.phase == .rest
                // il cronometro copre ciò che mancava all'avvio: il resto dell'attività era già fatto
                let done = max(0, Double(task.minutes * 60) - timer.focusTotal) + (timer.focusTotal - timer.focusRemaining)
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(rest ? "PAUSA" : "STUDIO RIMASTO")
                            .font(.caption2.weight(.bold)).foregroundStyle(rest ? Color.teal : color)
                        Text(timer.displayText).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                    }
                    .frame(minWidth: 132, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressBar(value: rest ? timer.progress : min(1, done / Double(max(1, task.minutes) * 60)), tint: rest ? .teal : color, height: 8)
                        Text(phaseCaption(rest: rest, done: done)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if rest {
                        Button("Salta la pausa") { timer.skipRest() }.controlSize(.large)
                    }
                    Button { timer.togglePause() } label: { Image(systemName: timer.paused ? "play.fill" : "pause.fill").frame(width: 18) }
                        .controlSize(.large)
                        .help(timer.paused ? "Riprendi" : "Sospendi")
                    Button { timer.stop() } label: { Image(systemName: "stop.fill").frame(width: 18) }
                        .controlSize(.large)
                        .help("Ferma: il tempo fatto resta registrato")
                }
            }
            HStack(spacing: 8) {
                if task.kind.isQuizLike {
                    Button { quiz = task.quizConfig() } label: {
                        Label(task.kind == .mock ? "Inizia la simulazione" : "Inizia il quiz", systemImage: "play.fill").padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent).tint(color).controlSize(.large)
                } else if !running {
                    Button { model.startTimer(task) } label: {
                        Label(timed > 0 && task.minutes - timed >= 5 ? "Riprendi · \(formatMinutes(left))" : "Inizia · \(formatMinutes(left))", systemImage: "timer").padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent).tint(color).controlSize(.large)
                    .help("Avvia il cronometro per tutto il tempo dell'attività")
                }
                if let pdf = PDFTarget.forTask(task, model: model) {
                    let isNotes = pdf.title.hasSuffix("appunti completi")
                    OpenPDFButton(target: pdf, label: pdf.page != nil ? "Apri il PDF" : isNotes ? "Apri gli appunti" : "Apri la guida").controlSize(.large)
                    if let tid = task.topicId, let other = isNotes ? PDFTarget.forTopic(tid, model: model) : PDFTarget.notes(tid, model: model) {
                        OpenPDFButton(target: other, label: isNotes ? "Guida" : "Appunti").controlSize(.large)
                    }
                }
                Spacer()
                Button {
                    if task.needsRating { completion = task } else { model.setTask(task, done: true) }
                } label: { Label("Fatto", systemImage: "checkmark") }
                    .controlSize(.large)
                    .help(task.needsRating ? "Segna come fatta (ti chiederò com'è andata)" : "Segna come fatta")
            }
            if !task.kind.isQuizLike && !running {
                let plan = model.timerPlanText(for: task)
                if timed > 0 || plan != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "timer")
                        if timed > 0 { Text("Già fatti \(formatMinutes(timed)) di \(formatMinutes(task.minutes)).") }
                        if let plan { Text("Il cronometro farà: \(plan).") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !task.kind.isQuizLike && !model.focusReady && FocusMode.wanted {
                HStack(spacing: 6) {
                    Image(systemName: "moon.zzz").foregroundStyle(.orange)
                    Text("Il Non disturbare automatico non è ancora configurato.")
                    SettingsLink { Text("Configura (2 clic)") }.buttonStyle(.link)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if running && model.focusReady && FocusMode.wanted {
                Label(timer.phase == .rest ? "Non disturbare sospeso durante la pausa" : "Non disturbare attivo fino a fine blocco", systemImage: "moon.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(radius: 16)
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16).fill(color).frame(width: 5)
        }
    }
}

// MARK: - Elenco attività

struct TaskListCard: View {
    @EnvironmentObject var model: AppModel
    let pending: [StudyTask]
    let done: [StudyTask]
    @Binding var quiz: QuizConfig?
    @Binding var completion: StudyTask?
    @State private var showDone = false

    var body: some View {
        if !pending.isEmpty || !done.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !pending.isEmpty {
                    SectionTitle(title: "Poi", trailing: formatMinutes(pending.reduce(0) { $0 + $1.minutes }))
                    VStack(spacing: 0) {
                        ForEach(Array(pending.enumerated()), id: \.element.id) { i, t in
                            if i > 0 { Divider().padding(.leading, 50) }
                            TaskLine(task: t, quiz: $quiz, completion: $completion)
                        }
                    }
                    .cardStyle()
                }
                if !done.isEmpty {
                    Button {
                        withAnimation(.snappy) { showDone.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right").rotationEffect(.degrees(showDone ? 90 : 0))
                            Text("Completate · \(done.count)")
                            Spacer()
                            Text(formatMinutes(done.reduce(0) { $0 + $1.minutes }))
                        }
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                    if showDone {
                        VStack(spacing: 0) {
                            ForEach(Array(done.enumerated()), id: \.element.id) { i, t in
                                if i > 0 { Divider().padding(.leading, 50) }
                                TaskLine(task: t, quiz: $quiz, completion: $completion)
                            }
                        }
                        .cardStyle()
                    }
                }
            }
        }
    }
}

struct TaskLine: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    let task: StudyTask
    @Binding var quiz: QuizConfig?
    @Binding var completion: StudyTask?
    @State private var hover = false

    var body: some View {
        let color = model.state.color(task.courseId)
        HStack(spacing: 12) {
            Button {
                if task.done { model.setTask(task, done: false) }
                else if task.needsRating { completion = task }
                else { model.setTask(task, done: true) }
            } label: {
                ZStack {
                    Circle().strokeBorder(task.done ? Color.green : color.opacity(0.7), lineWidth: 1.8)
                    if task.done { Circle().fill(Color.green).padding(3); Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white) }
                }
                .frame(width: 22, height: 22)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(task.done ? "Segna come da fare" : "Segna come fatta")
            .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.body.weight(.medium)).strikethrough(task.done).lineLimit(2)
                HStack(spacing: 5) {
                    CourseTag(courseId: task.courseId)
                    Text("·")
                    Image(systemName: task.kind.symbol)
                    Text(task.kind.label)
                    if task.isFinalChunk && task.kind == .study { Text("· ultimo blocco").foregroundStyle(.green) }
                    if let from = task.advancedFrom { Text("· anticipata da \(model.dayName(from))").foregroundStyle(Color.accentColor) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !task.done {
                HStack(spacing: 2) {
                    if task.kind.isQuizLike {
                        Button { quiz = task.quizConfig() } label: { Image(systemName: "play.fill") }
                            .help("Inizia")
                    } else {
                        if let pdf = PDFTarget.forTask(task, model: model) {
                            OpenPDFButton(target: pdf, label: nil)
                        }
                        Button {
                            if timer.task?.id == task.id { timer.stop() } else { model.startTimer(task) }
                        } label: { Image(systemName: timer.task?.id == task.id ? "stop.fill" : "timer") }
                            .help("Avvia il cronometro: \(formatMinutes(model.timerMinutes(for: task)))")
                    }
                }
                .buttonStyle(.borderless)
                .opacity(hover ? 1 : 0.35)
            }
            Text(formatMinutes(task.minutes))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .background(hover ? Color.primary.opacity(0.03) : .clear)
        .opacity(task.done ? 0.55 : 1)
        .onHover { hover = $0 }
        .help(task.detail)
        .contextMenu {
            if let tid = task.topicId {
                if let n = PDFTarget.notes(tid, model: model) { OpenPDFButton(target: n, label: "Apri negli appunti completi") }
                if let g = PDFTarget.forTopic(tid, model: model) { OpenPDFButton(target: g, label: g.page != nil ? "Apri il PDF" : "Apri nella guida") }
                Divider()
                Button(model.state.progress(tid).focus ? "Togli il focus dall'argomento" : "Metti l'argomento a focus") { model.updateTopic(tid) { $0.focus.toggle() } }
                if (model.catalog.questionsByTopic[tid]?.count ?? 0) > 0 {
                    Button("Quiz su questo argomento") { quiz = QuizConfig(courseId: task.courseId, mode: .topic, topicId: tid, size: 10) }
                }
            }
            if !task.done { Button("Segna come fatta senza valutazione") { model.setTask(task, done: true) } }
            if !task.done, let from = task.advancedFrom {
                Button("Rimetti a \(model.dayName(from))") { withAnimation(.snappy) { model.putBack(task) } }
            }
        }
    }
}

struct RestDayCard: View {
    let capacity: Int
    let note: String?
    var body: some View {
        Card(padding: 24) {
            HStack(spacing: 14) {
                Image(systemName: "cup.and.saucer.fill").font(.largeTitle).foregroundStyle(.brown.opacity(0.7))
                VStack(alignment: .leading, spacing: 4) {
                    Text(capacity == 0 ? "Giorno libero" : "Niente in programma").font(.title3.weight(.semibold))
                    Text(capacity == 0 ? "Riposare fa parte del piano\(note.map { ": \($0)" } ?? "")." : "Tutto il lavoro previsto è già sistemato nei prossimi giorni.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Colonna laterale

struct ExamsPanel: View {
    @EnvironmentObject var model: AppModel
    @Binding var selection: SidebarItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Esami")
            VStack(spacing: 0) {
                let exams = model.state.activeExams.filter { $0.day >= model.today }
                if exams.isEmpty {
                    Text("Nessun esame attivo").foregroundStyle(.secondary).padding(14)
                }
                ForEach(Array(exams.enumerated()), id: \.element.id) { i, e in
                    if i > 0 { Divider().padding(.leading, 14) }
                    ExamLine(exam: e)
                        .contentShape(Rectangle())
                        .onTapGesture { selection = .readiness }
                }
            }
            .cardStyle()
        }
    }
}

struct ExamLine: View {
    @EnvironmentObject var model: AppModel
    let exam: Exam

    var body: some View {
        let r = model.readiness(exam.id)
        let color = model.state.color(exam.courseId)
        let days = Day.offset(from: model.today, to: exam.day)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                CourseTag(courseId: exam.courseId).font(.callout)
                Text(exam.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(days == 0 ? "oggi" : days == 1 ? "domani" : "\(days) g")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(days <= 7 ? color : .primary)
            }
            ProgressBar(value: r?.now ?? 0, tint: color, height: 6, marker: exam.target)
            HStack(spacing: 4) {
                Text("\(Day.dayMonth(exam.day))\(exam.confirmed ? "" : " (da confermare)")")
                Spacer()
                if let r {
                    Text("oggi \(percent(r.now)) → \(percent(r.projected))")
                    Image(systemName: statusSymbol(r.status)).foregroundStyle(statusColor(r.status))
                        .help(r.status.label)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .help("Pronto oggi \(percent(r?.now ?? 0)), previsto all'esame \(percent(r?.projected ?? 0)), obiettivo \(percent(exam.target)) (tacca sulla barra)")
    }
}

/// Lo stato ha sempre un simbolo, mai il solo colore (rosso e verde sono anche colori di corso).
func statusSymbol(_ s: ReadinessStatus) -> String {
    switch s {
    case .onTrack: return "checkmark.circle.fill"
    case .atRisk: return "exclamationmark.circle.fill"
    case .behind: return "exclamationmark.triangle.fill"
    case .done: return "flag.fill"
    }
}

func statusColor(_ s: ReadinessStatus) -> Color {
    switch s {
    case .onTrack: return .green
    case .atRisk: return .orange
    case .behind: return .red
    case .done: return .secondary
    }
}

struct FocusPanel: View {
    @EnvironmentObject var model: AppModel
    @Binding var quiz: QuizConfig?

    struct Weak { let id: String; let title: String; let course: String; let retention: Double?; let focus: Bool }

    var weak: [Weak] {
        let courses = Set(model.state.activeExams.map(\.courseId))
        var list: [Weak] = []
        for c in model.catalog.orderedCourses where courses.contains(c.id) {
            for t in c.topics {
                let p = model.state.progress(t.id)
                guard p.isStudied, !p.excluded else { continue }
                let r = model.topicRetention(t.id)
                if p.focus || (r ?? 1) < 0.8 { list.append(Weak(id: t.id, title: t.title, course: c.id, retention: r, focus: p.focus)) }
            }
        }
        return Array(list.sorted { ($0.focus ? 0 : 1, $0.retention ?? 0) < ($1.focus ? 0 : 1, $1.retention ?? 0) }.prefix(5))
    }

    var body: some View {
        let items = weak
        let points = model.state.focusPoints.filter { !$0.done }
        if !items.isEmpty || !points.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(title: "Da rinforzare")
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, w in
                        if i > 0 { Divider().padding(.leading, 14) }
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(w.title).font(.callout).lineLimit(1)
                                HStack(spacing: 4) {
                                    CourseTag(courseId: w.course)
                                    Text("· memoria \(w.retention.map(percent) ?? "—")")
                                    if w.focus { Image(systemName: "scope").foregroundStyle(.orange) }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if (model.catalog.questionsByTopic[w.id]?.count ?? 0) > 0 {
                                Button("Quiz") { quiz = QuizConfig(courseId: w.course, mode: .topic, topicId: w.id, size: 8) }
                                    .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                    }
                    ForEach(points) { fp in
                        Divider().padding(.leading, 14)
                        HStack(alignment: .top, spacing: 8) {
                            Button {
                                if let i = model.state.focusPoints.firstIndex(where: { $0.id == fp.id }) {
                                    model.state.focusPoints[i].done = true
                                    model.save()
                                }
                            } label: { Image(systemName: "circle") }.buttonStyle(.borderless)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fp.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                                CourseTag(courseId: fp.courseId).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9)
                    }
                }
                .cardStyle()
            }
        }
    }
}

struct TomorrowPanel: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let d = Day.add(model.today, 1)
        if let p = model.state.dayPlan(d) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(title: "Domani", trailing: p.workTasks.isEmpty ? (p.capacity == 0 ? "libero" : nil) : formatMinutes(p.plannedMinutes))
                if !p.tasks.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(p.tasks) { t in
                            HStack(spacing: 8) {
                                Circle().fill(model.state.color(t.courseId)).frame(width: 7, height: 7)
                                Text(t.title).font(.callout).lineLimit(1)
                                Spacer()
                                if t.kind != .exam { Text("\(t.minutes)′").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                                if model.state.canAdvance(t, today: model.today) {
                                    Button { withAnimation(.snappy) { model.advance(AdvanceOffer(day: p.day, tasks: [t])) } } label: {
                                        Image(systemName: "forward")
                                    }
                                    .buttonStyle(.borderless).controlSize(.small)
                                    .help("Anticipa a oggi «\(t.title)»")
                                    .accessibilityLabel("Anticipa a oggi \(t.title)")
                                }
                            }
                        }
                    }
                    .padding(14)
                    .cardStyle()
                }
                AdvanceMenu().controlSize(.small)
            }
        }
    }
}

struct ClaudeHintCard: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if !model.chatOpen {
            Button { model.chatOpen = true } label: {
                HStack(alignment: .top, spacing: 10) {
                    ClaudeMark(size: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Chiedi a Claude").font(.callout.weight(.semibold))
                        Text("«L'esame è stato spostato», «sabato non posso», «interrogami sull'ultimo argomento»: aggiorna lui piano ed esami.")
                            .font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .cardStyle()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Valutazione al completamento

struct CompletionSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let task: StudyTask

    var isStudy: Bool { task.kind == .study || task.kind == .recovery }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 6) {
                CourseTag(courseId: task.courseId)
                Text("· \(task.kind.label)").foregroundStyle(.secondary)
            }
            .font(.callout)
            Text(task.title).font(.title2.weight(.semibold))
            if isStudy && !task.isFinalChunk {
                Text("Tempo dell'attività completato. Segnarla come fatta?").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Non ancora") { dismiss() }
                    Button("Fatto") { model.setTask(task, done: true); dismiss() }.buttonStyle(.borderedProminent)
                }
            } else if isStudy {
                Text("Hai finito il capitolo. Quanto ti è chiaro? Serve a decidere quando ripassarlo.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(Array(["Confuso", "Incerto", "Abbastanza", "Chiaro", "Lo spiegherei"].enumerated()), id: \.offset) { i, label in
                        Button {
                            model.setTask(task, done: true, confidence: i + 1)
                            dismiss()
                        } label: {
                            VStack(spacing: 4) {
                                Text("\(i + 1)").font(.title2.weight(.bold))
                                Text(label).font(.caption)
                            }
                            .frame(width: 92, height: 56)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
                    }
                }
            } else {
                Text("Com'è andato il ripasso? Prova prima a ripetere a voce i punti chiave senza guardare.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    gradeButton(1, "Non ricordavo", "xmark.circle", .red)
                    gradeButton(2, "A fatica", "tortoise", .orange)
                    gradeButton(3, "Bene", "checkmark.circle", .green)
                    gradeButton(4, "Facile", "hare", .blue)
                }
            }
            HStack {
                Text("Puoi usare i tasti numerici.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Annulla", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    func gradeButton(_ g: Int, _ label: String, _ symbol: String, _ tint: Color) -> some View {
        Button {
            model.setTask(task, done: true, grade: g)
            dismiss()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title2).foregroundStyle(tint)
                Text(label).font(.caption)
            }
            .frame(width: 112, height: 56)
        }
        .keyboardShortcut(KeyEquivalent(Character("\(g)")), modifiers: [])
    }
}
