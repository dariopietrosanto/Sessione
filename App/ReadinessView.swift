import Charts
import SwiftUI

struct ReadinessView: View {
    @EnvironmentObject var model: AppModel
    @Binding var quiz: QuizConfig?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Preparazione", subtitle: "Pronto oggi: quanto del programma sapresti se l'esame fosse oggi. Previsto: lo stesso valore il giorno dell'esame, se segui il piano. Il test di preparazione lo misura davvero: fanne uno a settimana.")
                ForEach(model.state.exams.filter { $0.active || $0.done }.sorted { $0.day < $1.day }) { e in
                    ExamReadinessCard(exam: e, quiz: $quiz)
                }
            }
            .page()
        }
        .background(Color.page)
        .navigationTitle("Preparazione")
    }
}

struct ExamReadinessCard: View {
    @EnvironmentObject var model: AppModel
    let exam: Exam
    @Binding var quiz: QuizConfig?

    var body: some View {
        let b = model.breakdown(exam)
        let snap = model.readiness(exam.id)
        let color = model.state.color(exam.courseId)
        let tests = model.state.quizzes.filter { $0.examId == exam.id && ($0.mode == "diagnostic" || $0.mode == "mock") }.sorted { $0.date > $1.date }
        Card(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            CourseTag(courseId: exam.courseId).font(.title3)
                            Text(exam.title).font(.title3.weight(.semibold))
                        }
                        Text("\(Day.long(exam.day)) · \(Day.relative(exam.day))\(exam.confirmed ? "" : " · data da confermare")").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let s = snap { StatusBadge(status: s.status) }
                }
                HStack(alignment: .top, spacing: 28) {
                    VStack(spacing: 8) {
                        ZStack {
                            Ring(value: b.value, tint: color, lineWidth: 14, secondary: snap?.projected).frame(width: 140, height: 140)
                            VStack(spacing: 0) {
                                Text(percent(b.value)).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                                Text("pronto oggi").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text("previsto all'esame **\(percent(snap?.projected ?? b.value))**").font(.callout)
                        Text("obiettivo \(percent(exam.target))").font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        metric("Copertura del programma", b.coverage, "argomenti studiati, pesati per carico", color)
                        metric("Memoria", b.memory, "probabilità stimata di ricordare ciò che hai studiato", .purple)
                        metric("Esercizi", b.practice, "parte pratica completata", .teal)
                        if let q = b.quizMastery {
                            metric("Padronanza nei quiz", q, "ritenzione delle domande già viste", .blue)
                        }
                        if let last = tests.first {
                            let est = last.score * (last.coverage ?? 1)
                            HStack {
                                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.secondary)
                                Text("Ultimo test (\(last.date.formatted(.dateTime.day().month()))): \(percent(last.score)) su \(last.total) domande → stima reale \(percent(est))")
                                    .font(.callout)
                            }
                        }
                        HStack {
                            Button {
                                quiz = QuizConfig(courseId: exam.courseId, mode: .diagnostic, examId: exam.id, size: model.state.prefs.diagnosticSize)
                            } label: { Label("Fai un test di preparazione", systemImage: "gauge.with.dots.needle.67percent") }
                                .buttonStyle(.borderedProminent).tint(color)
                            Button {
                                quiz = QuizConfig(courseId: exam.courseId, mode: .mock, examId: exam.id, size: model.state.prefs.diagnosticSize, timed: true)
                            } label: { Label("Simulazione a tempo", systemImage: "stopwatch") }
                            if exam.day <= model.today && !exam.done {
                                Button("Segna come sostenuto") {
                                    var e = exam
                                    e.done = true
                                    model.updateExam(e)
                                }
                            }
                        }
                    }
                }
                history(color)
                weakest(b)
            }
        }
    }

    func metric(_ title: String, _ v: Double, _ help: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                Text(percent(v)).font(.callout.monospacedDigit())
            }
            ProgressBar(value: v, tint: tint, height: 7)
            Text(help).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 420)
    }

    @ViewBuilder
    func history(_ color: Color) -> some View {
        let pts = model.state.history[exam.id] ?? []
        if pts.count >= 2 {
            Chart {
                ForEach(pts, id: \.day) { p in
                    LineMark(x: .value("Giorno", Day.date(p.day), unit: .day), y: .value("Pronto", p.now))
                        .foregroundStyle(by: .value("Serie", "Pronto oggi"))
                    LineMark(x: .value("Giorno", Day.date(p.day), unit: .day), y: .value("Previsto", p.projected))
                        .foregroundStyle(by: .value("Serie", "Previsto all'esame"))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
                }
                RuleMark(y: .value("Obiettivo", exam.target)).foregroundStyle(.green.opacity(0.6))
            }
            .chartForegroundStyleScale(["Pronto oggi": color, "Previsto all'esame": color.opacity(0.5)])
            .chartYScale(domain: 0...1)
            .chartYAxis { AxisMarks(format: FloatingPointFormatStyle<Double>.Percent()) }
            .frame(height: 160)
        }
    }

    @ViewBuilder
    func weakest(_ b: ReadinessBreakdown) -> some View {
        let studiedWeak = b.weakest.filter { model.state.progress($0).isStudied }
        if !studiedWeak.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Punti deboli tra gli argomenti studiati").font(.headline)
                ForEach(studiedWeak, id: \.self) { id in
                    HStack {
                        Text(model.catalog.topics[id]?.title ?? id).lineLimit(1)
                        Spacer()
                        Text(model.topicRetention(id).map(percent) ?? "—").monospacedDigit().foregroundStyle(.secondary)
                        if (model.catalog.questionsByTopic[id]?.count ?? 0) > 0 {
                            Button("Quiz") { quiz = QuizConfig(courseId: exam.courseId, mode: .topic, topicId: id, size: 10) }
                                .controlSize(.small)
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }
}
