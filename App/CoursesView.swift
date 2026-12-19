import SwiftUI

struct CoursesView: View {
    @EnvironmentObject var model: AppModel
    @Binding var selectedCourse: String
    @Binding var quiz: QuizConfig?
    @State private var newPoint = ""
    @State private var courseSheet: CourseSheetRequest?

    var course: CourseContent? { model.catalog.courses[selectedCourse] ?? model.catalog.orderedCourses.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Picker("Corso", selection: $selectedCourse) {
                        ForEach(model.catalog.orderedCourses) { c in Text(c.short).tag(c.id) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if let course, let source = model.editableSource(for: course.id) {
                        Button("Modifica", systemImage: "pencil") { courseSheet = CourseSheetRequest(course: course, sourceId: source.id) }
                    }
                    Menu {
                        Button("Dai PDF con Claude…", systemImage: "sparkles") { courseSheet = CourseSheetRequest(claude: true) }
                        Button("A mano…", systemImage: "square.and.pencil") { courseSheet = CourseSheetRequest(claude: false) }
                    } label: {
                        Label("Nuova materia", systemImage: "plus")
                    }
                    .fixedSize()
                }
                if let course {
                    header(course)
                    documents(course)
                    topics(course)
                    focusPoints(course)
                }
            }
            .page()
        }
        .background(Color.page)
        .navigationTitle(course?.name ?? "Materie")
        .courseSheet($courseSheet, model: model)
        .onAppear {
            if model.catalog.courses[selectedCourse] == nil { selectedCourse = model.catalog.orderedCourses.first?.id ?? "" }
        }
    }

    func header(_ c: CourseContent) -> some View {
        let topics = c.topics.filter { !model.state.progress($0.id).excluded }
        let studied = topics.filter { model.state.progress($0.id).isStudied }.count
        let seen = c.questions.filter { model.state.cards[$0.id] != nil }.count
        let gseen = c.glossary.filter { model.state.cards[$0.id] != nil }.count
        let rets = topics.compactMap { model.topicRetention($0.id) }
        let avg = rets.isEmpty ? nil : rets.reduce(0, +) / Double(rets.count)
        let exam = model.nextExam(course: c.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(systemName: c.symbol).font(.system(size: 24, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Color(hex: c.color).gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                PageHeader(title: c.name, subtitle: exam.map { "\($0.title) · \(Day.long($0.day)) · \(Day.relative($0.day))" } ?? "Nessun esame attivo nel piano")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 10)], spacing: 10) {
                StatTile(title: "Argomenti studiati", value: "\(studied) / \(topics.count)", symbol: "book.closed", tint: Color(hex: c.color))
                StatTile(title: "Ritenzione media", value: avg.map(percent) ?? "—", subtitle: "sugli argomenti studiati", symbol: "brain.head.profile", tint: .purple)
                StatTile(title: "Domande viste", value: "\(seen) / \(c.questions.count)", subtitle: "\(model.dueCount(course: c.id)) da ripassare", symbol: "questionmark.bubble", tint: .blue)
                StatTile(title: "Lessico", value: "\(gseen) / \(c.glossary.count)", subtitle: "termini del glossario", symbol: "character.book.closed", tint: .teal)
            }
        }
    }

    func documents(_ c: CourseContent) -> some View {
        HStack(spacing: 8) {
            ForEach(c.pdfs, id: \.path) { pdf in
                OpenPDFButton(target: PDFTarget(path: c.resolve(pdf.path), title: pdf.title, chapter: nil), label: pdf.title)
            }
            Spacer()
        }
        .controlSize(.small)
    }

    func topics(_ c: CourseContent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(title: "Argomenti")
                Text((c.notesPdf != nil ? "Studio sugli appunti completi, chiusura e ripassi sulla guida · " : "") + "menu ⋯: «Già studiato», focus, durate").font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(c.topics.enumerated()), id: \.element.id) { i, t in
                    if i > 0 { Divider().padding(.leading, 56) }
                    TopicRow(topic: t, courseId: c.id, quiz: $quiz)
                }
            }
            .cardStyle()
        }
    }

    func focusPoints(_ c: CourseContent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Punti da curare")
            Text("Le cose su cui vuoi insistere (una dimostrazione, una formula, un tipo di esercizio): compaiono in Oggi finché non le spunti.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
            ForEach(model.state.focusPoints.filter { $0.courseId == c.id }) { fp in
                HStack {
                    Button {
                        if let i = model.state.focusPoints.firstIndex(where: { $0.id == fp.id }) {
                            model.state.focusPoints[i].done.toggle()
                            model.save()
                        }
                    } label: { Image(systemName: fp.done ? "checkmark.circle.fill" : "circle") }
                        .buttonStyle(.borderless)
                    Text(fp.text).strikethrough(fp.done).foregroundStyle(fp.done ? .secondary : .primary)
                    Spacer()
                    Button {
                        model.state.focusPoints.removeAll { $0.id == fp.id }
                        model.save()
                    } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Nuovo punto (es. «la dimostrazione del teorema principale»)", text: $newPoint)
                    .onSubmit(addPoint)
                Button("Aggiungi", action: addPoint).disabled(newPoint.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            }
            .padding(14)
            .cardStyle()
        }
    }

    func addPoint() {
        let t = newPoint.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        model.state.focusPoints.append(FocusPoint(courseId: selectedCourse, text: t))
        newPoint = ""
        model.save()
    }
}

struct TopicRow: View {
    @EnvironmentObject var model: AppModel
    let topic: TopicContent
    let courseId: String
    @Binding var quiz: QuizConfig?
    @State private var editing = false

    var body: some View {
        let p = model.state.progress(topic.id)
        let total = model.catalog.studyMinutes(topic, p)
        let studyFrac = p.isStudied ? 1 : Double(p.studyDone) / Double(max(1, total))
        let ret = model.topicRetention(topic.id)
        let color = model.state.color(courseId)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(p.isStudied ? color : color.opacity(0.12))
                if p.isStudied {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                } else {
                    Circle().trim(from: 0, to: studyFrac).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)).padding(1.5)
                    Text("\(topic.number)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(color)
                }
            }
            .frame(width: 28, height: 28)
            .padding(.leading, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(topic.title).font(.body.weight(.medium)).lineLimit(1)
                    if p.focus { Pill(text: "focus", tint: .orange, symbol: "scope") }
                    if p.excluded { Pill(text: "escluso", tint: .secondary) }
                }
                HStack(spacing: 6) {
                    Text(stage(p, studyFrac)).fontWeight(.semibold).foregroundStyle(stageColor(p, studyFrac))
                    Text("·")
                    Text(topic.kindLabel)
                    Text("·")
                    Text(formatMinutes(total))
                    if let ref = topic.notesRef { Text("· appunti \(ref)") }
                    if topic.questionCount > 0 { Text("· \(topic.questionCount) domande") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if let ret {
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("memoria").font(.caption2).foregroundStyle(.secondary)
                        Text(percent(ret)).font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(ret < 0.8 ? .orange : .primary)
                    }
                    if let next = model.nextReviewDay(topic.id) {
                        Text(next <= model.today ? "ripasso: ora" : "ripasso \(Day.dayMonth(next))").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            ConfidencePicker(value: p.confidence) { v in model.updateTopic(topic.id, replanAfter: false) { $0.confidence = v } }
                .frame(width: 56)
            menu(p)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .opacity(p.excluded ? 0.5 : 1)
        .popover(isPresented: $editing) { EffortEditor(topic: topic) }
    }

    func stage(_ p: TopicProgress, _ f: Double) -> String {
        if p.excluded { return "Fuori piano" }
        if !p.isStudied { return f > 0 ? "In corso \(percent(f))" : "Da studiare" }
        if p.reviews >= 3 { return "Consolidato" }
        return p.reviews == 0 ? "Studiato" : "Ripassato ×\(p.reviews)"
    }

    func stageColor(_ p: TopicProgress, _ f: Double) -> Color {
        if !p.isStudied { return f > 0 ? .blue : .secondary }
        return p.reviews >= 3 ? .green : .teal
    }

    func menu(_ p: TopicProgress) -> some View {
        Menu {
            if let n = PDFTarget.notes(topic.id, model: model) {
                OpenPDFButton(target: n, label: "Apri negli appunti completi")
            }
            if let pdf = PDFTarget.forTopic(topic.id, model: model) {
                OpenPDFButton(target: pdf, label: pdf.page != nil ? "Apri il PDF" : "Apri nella guida")
            }
            if topic.questionCount > 0 {
                Button("Quiz su questo argomento") { quiz = QuizConfig(courseId: courseId, mode: .topic, topicId: topic.id, size: 12) }
            }
            Divider()
            Menu("Già studiato…") {
                ForEach(Array(["1 · confuso", "2 · incerto", "3 · abbastanza chiaro", "4 · chiaro", "5 · lo spiegherei"].enumerated()), id: \.offset) { i, l in
                    Button(l) { model.markStudied(topic.id, confidence: i + 1) }
                }
            }
            Button(p.focus ? "Togli il focus" : "Metti a focus (ripassi più frequenti)") { model.updateTopic(topic.id) { $0.focus.toggle() } }
            Button(p.excluded ? "Includi nel piano" : "Escludi dal piano (non ancora spiegato / fuori programma)") {
                model.updateTopic(topic.id) { $0.excluded.toggle() }
            }
            Button("Modifica durate…") { editing = true }
            Divider()
            Button("Azzera progressi", role: .destructive) { model.resetTopic(topic.id) }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .frame(width: 28)
    }
}

struct EffortEditor: View {
    @EnvironmentObject var model: AppModel
    let topic: TopicContent
    @State private var study = 60
    @State private var practice = 0

    var estimateText: String {
        if let ref = topic.notesRef, let w = topic.notesWords {
            return "Stima: \(formatMinutes(topic.studyMinutes)) di studio (appunti completi \(ref), circa \(w) parole, più la chiusura sulla guida) e \(formatMinutes(topic.practiceMinutes)) di esercizi. Se ci metti di più o di meno, correggi qui."
        }
        return "Stima dalla lunghezza del capitolo della guida: \(formatMinutes(topic.studyMinutes)) di studio, \(formatMinutes(topic.practiceMinutes)) di esercizi."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(topic.title).font(.headline)
            Text(estimateText).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Stepper("Studio: \(formatMinutes(study))", value: $study, in: 10...900, step: 15)
            Stepper("Esercizi: \(formatMinutes(practice))", value: $practice, in: 0...600, step: 15)
            HStack {
                Button("Ripristina stima") {
                    model.updateTopic(topic.id) { $0.studyOverride = nil; $0.practiceOverride = nil }
                }
                Spacer()
                Button("Salva") {
                    model.updateTopic(topic.id) { $0.studyOverride = study; $0.practiceOverride = practice }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear {
            let p = model.state.progress(topic.id)
            study = model.catalog.studyMinutes(topic, p)
            practice = model.catalog.practiceMinutes(topic, p)
        }
    }
}
