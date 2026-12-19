import Charts
import SwiftUI

struct PlanView: View {
    @EnvironmentObject var model: AppModel
    /// Giorni mostrati: per default tutto il piano, fino all'ultimo esame attivo.
    @AppStorage("planHorizon") private var horizon = 400

    var upcoming: [DayPlan] { model.state.plan.filter { $0.day >= model.today } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Piano", subtitle: "Si ricalcola da solo ogni volta che spunti, salti o cambi qualcosa. Per cambiare date e orari: Impostazioni, oppure dillo a Claude.")
                examCards
                loadChart
                agenda
            }
            .page()
        }
        .background(Color.page)
        .navigationTitle("Piano")
    }

    var examCards: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Fattibilità per esame")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                ForEach(model.state.activeExams) { e in
                    ExamCard(exam: e)
                }
            }
        }
    }

    struct Load: Identifiable {
        let id = UUID()
        let day: Date
        let course: String
        let minutes: Int
    }

    var loadChart: some View {
        let days = upcoming.prefix(horizon)
        var data: [Load] = []
        for d in days {
            var per: [String: Int] = [:]
            for t in d.tasks where t.kind != .exam { per[t.courseId, default: 0] += t.minutes }
            for (c, m) in per { data.append(Load(day: Day.date(d.day), course: model.state.short(c), minutes: m)) }
        }
        let exams = model.state.activeExams.filter { Day.offset(from: model.today, to: $0.day) < horizon }
        let domain = model.catalog.orderedCourses.map(\.short)
        let colors = model.catalog.orderedCourses.map { Color(hex: $0.color) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(title: "Carico giornaliero")
                Picker("", selection: $horizon) {
                    Text("2 settimane").tag(14)
                    Text("5 settimane").tag(35)
                    Text(lastDay.map { "Fino al \(Day.dayMonth($0))" } ?? "Tutto").tag(400)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
            }
            Card {
                Chart {
                    ForEach(data) { l in
                        BarMark(x: .value("Giorno", l.day, unit: .day), y: .value("Ore", Double(l.minutes) / 60))
                            .foregroundStyle(by: .value("Corso", l.course))
                    }
                    ForEach(days, id: \.day) { d in
                        LineMark(x: .value("Giorno", Day.date(d.day), unit: .day), y: .value("Disponibile", Double(d.capacity) / 60))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .interpolationMethod(.stepCenter)
                    }
                    ForEach(exams) { e in
                        RuleMark(x: .value("Esame", Day.date(e.day), unit: .day))
                            .foregroundStyle(Color(hex: model.state.courseMeta[e.courseId]?.color ?? "#888"))
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .annotation(position: .top, alignment: .leading,
                                        overflowResolution: .init(x: .fit(to: .plot), y: .disabled)) {
                                Text(model.state.short(e.courseId)).font(.caption2.weight(.bold))
                            }
                    }
                }
                .chartForegroundStyleScale(domain: domain, range: colors)
                .chartYAxis {
                    AxisMarks(position: .trailing) { v in
                        AxisGridLine()
                        AxisValueLabel { if let h = v.as(Double.self) { Text("\(h.formatted(.number.precision(.fractionLength(0...1)))) h") } }
                    }
                }
                .frame(height: 170)
            }
        }
    }

    /// Settimane da lunedì a domenica, ciascuna in una scheda.
    var agenda: some View {
        let days = Array(upcoming.prefix(horizon))
        var weeks: [[DayPlan]] = []
        for d in days {
            if Day.weekdayIndex(d.day) == 0 || weeks.isEmpty { weeks.append([d]) } else { weeks[weeks.count - 1].append(d) }
        }
        return VStack(alignment: .leading, spacing: 16) {
            SectionTitle(title: "Giorno per giorno")
            ForEach(weeks, id: \.first!.day) { w in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(weekTitle(w)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(formatMinutes(w.reduce(0) { $0 + $1.plannedMinutes })) di studio").font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(w.enumerated()), id: \.element.day) { i, d in
                            if i > 0 { Divider().padding(.leading, 70) }
                            AgendaDay(plan: d)
                        }
                    }
                    .cardStyle()
                }
            }
            if upcoming.count > days.count, let end = lastDay {
                Button {
                    withAnimation(.snappy) { horizon = 400 }
                } label: {
                    Label("Mostra il resto del piano, fino al \(Day.long(end)) (altri \(upcoming.count - days.count) giorni)", systemImage: "chevron.down")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            } else if let end = lastDay {
                Text("Il piano arriva all'ultimo esame attivo (\(Day.long(end))). Gli esami non attivi, come Crypto a giugno, entrano nel piano quando li attivi in Impostazioni o lo chiedi a Claude.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var lastDay: String? { upcoming.last?.day }

    func weekTitle(_ w: [DayPlan]) -> String {
        guard let a = w.first?.day, let b = w.last?.day else { return "" }
        let mon = Day.add(a, -Day.weekdayIndex(a))
        if mon <= model.today && model.today <= Day.add(mon, 6) { return "Questa settimana" }
        if Day.add(mon, -7) <= model.today && model.today < mon { return "Settimana prossima · \(Day.dayMonth(a)) – \(Day.dayMonth(b))" }
        return "\(Day.dayMonth(a)) – \(Day.dayMonth(b))"
    }
}

struct ExamCard: View {
    @EnvironmentObject var model: AppModel
    let exam: Exam
    var body: some View {
        let r = model.readiness(exam.id)
        let color = model.state.color(exam.courseId)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    CourseTag(courseId: exam.courseId).font(.callout)
                    Text(exam.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                }
                HStack(spacing: 14) {
                    ZStack {
                        Ring(value: r?.now ?? 0, tint: color, lineWidth: 8, secondary: r?.projected).frame(width: 64, height: 64)
                        VStack(spacing: 0) {
                            Text(percent(r?.projected ?? 0)).font(.headline.monospacedDigit())
                            Text("previsto").font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(Day.short(exam.day)) · \(Day.relative(exam.day))").font(.callout)
                        Text("Oggi \(percent(r?.now ?? 0)) · obiettivo \(percent(exam.target))").font(.caption).foregroundStyle(.secondary)
                        Text("Lavoro nuovo rimasto: \(formatMinutes(r?.remainingMinutes ?? 0))").font(.caption).foregroundStyle(.secondary)
                        if let r { StatusBadge(status: r.status) }
                    }
                }
                if let r, r.unplannedMinutes > 0 {
                    Label("Non ci sta: mancano \(formatMinutes(r.unplannedMinutes)) di studio prima dell'esame. Aumenta le ore o riduci il programma.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.red)
                }
                if !exam.confirmed {
                    Label("Data provvisoria: aggiornala appena esce (Impostazioni o Claude)", systemImage: "questionmark.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

struct AgendaDay: View {
    @EnvironmentObject var model: AppModel
    let plan: DayPlan

    var body: some View {
        let exam = plan.tasks.first { $0.kind == .exam }
        let isToday = plan.day == model.today
        let wd = Day.weekdayIndex(plan.day)
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Text(["LUN", "MAR", "MER", "GIO", "VEN", "SAB", "DOM"][wd]).font(.caption2.weight(.semibold))
                    .foregroundStyle(isToday ? Color.accentColor : .secondary)
                Text("\(Day.calendar.component(.day, from: Day.date(plan.day)))")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(isToday ? Color.white : wd >= 5 ? .secondary : .primary)
                    .frame(width: 34, height: 34)
                    .background(isToday ? Color.accentColor : .clear, in: Circle())
            }
            .frame(width: 44)
            VStack(alignment: .leading, spacing: 7) {
                if let exam {
                    Label(exam.title, systemImage: "graduationcap.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(model.state.color(exam.courseId), in: Capsule())
                }
                if plan.workTasks.isEmpty {
                    Text(plan.capacity == 0 ? "Libero\(plan.note.map { " · \($0)" } ?? "")" : "Niente in programma")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(plan.workTasks) { t in TaskChip(task: t) }
                    }
                    if let n = plan.note {
                        Label(n, systemImage: "calendar").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(formatMinutes(plan.plannedMinutes)).font(.callout.monospacedDigit().weight(.medium))
                Text("su \(formatMinutes(plan.capacity))").font(.caption2).foregroundStyle(.secondary)
                if plan.day <= model.today && !plan.workTasks.isEmpty {
                    Text(percent(plan.progress)).font(.caption.weight(.bold)).foregroundStyle(plan.progress >= 1 ? .green : .accentColor)
                }
            }
            .padding(.top, 4)
            .frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isToday ? Color.accentColor.opacity(0.05) : .clear)
    }
}

struct TaskChip: View {
    @EnvironmentObject var model: AppModel
    let task: StudyTask
    var body: some View {
        let color = model.state.color(task.courseId)
        HStack(spacing: 5) {
            Image(systemName: task.done ? "checkmark" : task.kind.symbol).font(.caption2.weight(.semibold)).foregroundStyle(color)
            Text(task.title).lineLimit(1)
            Text("\(task.minutes)′").foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .opacity(task.done ? 0.5 : 1)
        .frame(maxWidth: 360, alignment: .leading)
        .help("\(model.state.short(task.courseId)) · \(task.kind.label) · \(formatMinutes(task.minutes))\n\(task.detail)")
    }
}
