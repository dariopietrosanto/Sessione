import SwiftUI

struct ReviewView: View {
    @EnvironmentObject var model: AppModel
    @Binding var quiz: QuizConfig?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Ripasso e quiz", subtitle: "Rispondi a voce o per iscritto prima di girare la carta, poi valuta onestamente: le domande sbagliate tornano presto, quelle facili sempre più di rado.")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 16)], spacing: 16) {
                    ForEach(model.catalog.orderedCourses) { c in
                        courseCard(c)
                    }
                }
                history
            }
            .page()
        }
        .background(Color.page)
        .navigationTitle("Ripasso e quiz")
    }

    func courseCard(_ c: CourseContent) -> some View {
        let color = Color(hex: c.color)
        let seen = c.questions.filter { model.state.cards[$0.id] != nil }.count
        let due = model.dueCount(course: c.id)
        let exam = model.nextExam(course: c.id)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: c.symbol).foregroundStyle(color)
                    Text(c.name).font(.headline)
                    Spacer()
                    if due > 0 {
                        Text("\(due) in scadenza").font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.orange.opacity(0.15), in: Capsule()).foregroundStyle(.orange)
                    }
                }
                ProgressBar(value: Double(seen) / Double(max(1, c.questions.count)), tint: color, height: 6)
                Text("\(seen) di \(c.questions.count) domande viste · \(c.glossary.count) termini di lessico")
                    .font(.caption).foregroundStyle(.secondary)
                Button { quiz = QuizConfig(courseId: c.id, mode: .daily, examId: exam?.id, size: model.state.prefs.quizSize) } label: {
                    Label(due > 0 ? "Quiz del giorno · \(min(due, model.state.prefs.quizSize)) in scadenza" : "Quiz del giorno", systemImage: "bolt.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(color).controlSize(.large)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        quizButton("Test di preparazione", "gauge.with.dots.needle.67percent",
                                   QuizConfig(courseId: c.id, mode: .diagnostic, examId: exam?.id, size: model.state.prefs.diagnosticSize))
                        quizButton("Simulazione a tempo", "stopwatch", QuizConfig(courseId: c.id, mode: .mock, examId: exam?.id, size: model.state.prefs.diagnosticSize, timed: true))
                    }
                    GridRow {
                        quizButton("Domande sbagliate", "arrow.uturn.backward", QuizConfig(courseId: c.id, mode: .weak, examId: exam?.id, size: 12))
                            .disabled(seen == 0)
                        quizButton("Lessico", "character.book.closed", QuizConfig(courseId: c.id, mode: .glossary, size: 20))
                    }
                }
                .controlSize(.regular)
            }
        }
    }

    func quizButton(_ title: String, _ symbol: String, _ cfg: QuizConfig) -> some View {
        Button { quiz = cfg } label: {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var history: some View {
        let recent = model.state.quizzes.sorted { $0.date > $1.date }.prefix(15)
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Ultimi quiz")
            if recent.isEmpty {
                Text("Ancora nessun quiz.").foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
            ForEach(Array(recent)) { q in
                HStack {
                    CourseBadge(courseId: q.courseId)
                    Text(QuizMode(rawValue: q.mode)?.title ?? q.mode)
                    Text(q.date.formatted(.dateTime.day().month().hour().minute())).foregroundStyle(.secondary)
                    Spacer()
                    if let cov = q.coverage {
                        Text("copertura \(percent(cov))").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("\(percent(q.score)) su \(q.total)").monospacedDigit().fontWeight(.semibold)
                        .foregroundStyle(q.score >= 0.8 ? .green : q.score >= 0.6 ? .orange : .red)
                }
                .font(.callout)
            }
            }
            .padding(recent.isEmpty ? 0 : 14)
            .background(recent.isEmpty ? Color.clear : Color.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - Sessione di quiz

struct QuizSessionView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let config: QuizConfig

    @State private var cards: [QuizCard] = []
    @State private var index = 0
    @State private var revealed = false
    @State private var answers: [(QuizCard, Int)] = []
    @State private var finished = false
    @State private var weak: [String] = []
    @State private var started = Date()
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var color: Color { model.state.color(config.courseId) }

    var body: some View {
        VStack(spacing: 0) {
            top
            Divider()
            if cards.isEmpty {
                ContentUnavailableView("Nessuna domanda disponibile", systemImage: "tray",
                                       description: Text("Studia prima qualche capitolo di questo corso, oppure scegli un'altra modalità."))
            } else if finished {
                results
            } else {
                question
            }
        }
        .onAppear {
            cards = model.buildQuiz(config)
            started = Date()
        }
        .onReceive(tick) { now = $0 }
    }

    var top: some View {
        HStack {
            CourseBadge(courseId: config.courseId)
            Text(config.mode.title).font(.headline)
            Spacer()
            if !cards.isEmpty && !finished {
                Text("\(min(index + 1, cards.count)) / \(cards.count)").monospacedDigit().foregroundStyle(.secondary)
                ProgressBar(value: Double(index) / Double(max(1, cards.count)), tint: color, height: 6).frame(width: 140)
            }
            Text(elapsed).monospacedDigit().foregroundStyle(config.timed ? .primary : .secondary)
                .help(config.timed ? "Simulazione a tempo: circa 1,5 minuti a domanda" : "Tempo trascorso")
            Button(finished ? "Chiudi" : "Termina") {
                if !finished && !answers.isEmpty { finish() } else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    var elapsed: String {
        let s = Int(now.timeIntervalSince(started))
        if config.timed {
            let budget = Int(Double(cards.count) * 90)
            let left = max(0, budget - s)
            return String(format: "⏱ %d:%02d", left / 60, left % 60)
        }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    var question: some View {
        let card = cards[min(index, cards.count - 1)]
        return VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 6) {
                        if let tid = card.topicId, let t = model.catalog.topics[tid] { Text(t.title).lineLimit(1) }
                        Text(card.label)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    MarkdownText(text: card.prompt).font(.system(size: 19, weight: .medium)).lineSpacing(3)
                    if revealed {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("RISPOSTA").font(.caption.weight(.bold)).foregroundStyle(color)
                            MarkdownText(text: card.answer).font(.body)
                            if let n = card.note { MarkdownText(text: n).font(.callout).foregroundStyle(.secondary) }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
            }
            .background(Color.page)
            Divider()
            HStack(spacing: 10) {
                if !revealed {
                    Text("Rispondi prima a voce o su carta, poi gira la carta.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { revealed = true } label: { Label("Mostra risposta", systemImage: "eye").frame(minWidth: 160) }
                        .buttonStyle(.borderedProminent).tint(color)
                        .keyboardShortcut(.space, modifiers: [])
                } else {
                    Spacer()
                    grade(1, "Non la sapevo", .red)
                    grade(2, "Parziale", .orange)
                    grade(3, "La sapevo", .green)
                    grade(4, "Facile", .blue)
                }
            }
            .padding(16)
        }
    }

    func grade(_ g: Int, _ label: String, _ tint: Color) -> some View {
        Button {
            let card = cards[index]
            model.state.gradeCard(card.id, grade: g)
            answers.append((card, g))
            revealed = false
            if index + 1 >= cards.count { finish() } else { index += 1 }
        } label: {
            VStack(spacing: 2) {
                Text(label)
                Text("\(g)").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(minWidth: 96)
        }
        .tint(tint)
        .keyboardShortcut(KeyEquivalent(Character("\(g)")), modifiers: [])
    }

    func finish() {
        weak = model.finishQuiz(config, answers: answers)
        finished = true
    }

    var results: some View {
        let score = answers.isEmpty ? 0 : answers.map { QuizBuilder.score($0.1) }.reduce(0, +) / Double(answers.count)
        var byTopic: [String: [Int]] = [:]
        for (c, g) in answers { byTopic[c.topicId ?? "Lessico", default: []].append(g) }
        let exam = config.examId.flatMap { id in model.state.exams.first { $0.id == id } }
        let coverage = exam.map { model.breakdown($0).coverage }
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 20) {
                    ZStack {
                        Ring(value: score, tint: score >= 0.8 ? .green : score >= 0.6 ? .orange : .red, lineWidth: 12).frame(width: 110, height: 110)
                        Text(percent(score)).font(.title.weight(.bold)).monospacedDigit()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verdict(score)).font(.title2.weight(.semibold))
                        Text("\(answers.count) risposte · \(answers.filter { $0.1 >= 3 }.count) giuste, \(answers.filter { $0.1 == 2 }.count) parziali")
                            .foregroundStyle(.secondary)
                        if (config.mode == .diagnostic || config.mode == .mock), let coverage {
                            Text("Su ciò che hai studiato rispondi bene al \(percent(score)); il programma studiato è il \(percent(coverage)). Stima di preparazione reale: **\(percent(score * coverage))**.")
                                .font(.callout)
                        }
                    }
                }
                if !weak.isEmpty {
                    Label("Messi a focus (ripassi più frequenti): " + weak.compactMap { model.catalog.topics[$0]?.title }.joined(separator: ", "),
                          systemImage: "scope")
                        .foregroundStyle(.orange)
                }
                Text("Per argomento").font(.headline)
                ForEach(byTopic.keys.sorted(), id: \.self) { k in
                    let gs = byTopic[k]!
                    let s = gs.map(QuizBuilder.score).reduce(0, +) / Double(gs.count)
                    HStack {
                        Text(model.catalog.topics[k]?.title ?? k).lineLimit(1)
                        Spacer()
                        ProgressBar(value: s, tint: s >= 0.8 ? .green : s >= 0.6 ? .orange : .red, height: 6).frame(width: 160)
                        Text("\(percent(s)) · \(gs.count)").monospacedDigit().frame(width: 70, alignment: .trailing)
                    }
                    .font(.callout)
                }
            }
            .padding(24)
        }
    }

    func verdict(_ s: Double) -> String {
        switch s {
        case 0.9...: return "Ottimo"
        case 0.75..<0.9: return "Buono"
        case 0.6..<0.75: return "Da consolidare"
        default: return "Serve ripassare"
        }
    }
}
