import SwiftUI
import UniformTypeIdentifiers

/// Richiesta di aprire l'editor: materia nuova (dai PDF con Claude o a mano) o da modificare.
struct CourseSheetRequest: Identifiable {
    let id = UUID()
    var course: CourseContent? = nil
    var sourceId: String? = nil
    var claude: Bool = true
}

extension View {
    /// Presenta l'editor delle materie quando `request` non è nil.
    func courseSheet(_ request: Binding<CourseSheetRequest?>, model: AppModel) -> some View {
        sheet(item: request) { r in
            CourseSheet(request: r)
                .environmentObject(model)
                .frame(width: 880, height: 660)
        }
    }
}

struct CourseSheet: View {
    enum Stage { case setup, building, editing }

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let request: CourseSheetRequest
    @StateObject private var builder = CourseBuilder()
    @State private var stage: Stage
    @State private var useClaude: Bool
    @State private var name = ""
    @State private var short = ""
    @State private var shortEdited = false
    @State private var color = CourseDraft.palette[0]
    @State private var symbol = "book.closed"
    @State private var files: [URL] = []
    @State private var notes = ""
    @State private var draft: CourseDraft?

    init(request: CourseSheetRequest) {
        self.request = request
        _stage = State(initialValue: request.course == nil ? .setup : .editing)
        _useClaude = State(initialValue: request.claude)
        _draft = State(initialValue: request.course.map(CourseDraft.init(course:)))
    }

    var body: some View {
        Group {
            switch stage {
            case .setup: setup
            case .building: building
            case .editing: editing
            }
        }
        .padding(22)
        .onAppear {
            let used = Set(model.catalog.orderedCourses.map { $0.color.uppercased() })
            color = CourseDraft.palette.first { !used.contains($0.uppercased()) } ?? CourseDraft.palette[model.catalog.orderedCourses.count % CourseDraft.palette.count]
        }
        .onChange(of: builder.phase) { _, phase in
            guard phase == .done, let result = builder.result else { return }
            draft = CourseDraft(claude: result, digests: builder.digests, id: model.newCourseId(short: short),
                                name: name, short: short, color: color, symbol: symbol)
            stage = .editing
        }
        .onDisappear { builder.cancel() }
    }

    // MARK: - Nome, colore e modo

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nuova materia").font(.title2.bold())
            Form {
                Section {
                    TextField("Nome", text: $name, prompt: Text("es. Sistemi distribuiti"))
                        .onChange(of: name) { _, n in if !shortEdited { short = CourseDraft.suggestedShort(n) } }
                    TextField("Sigla", text: Binding(get: { short }, set: { short = $0; shortEdited = true }), prompt: Text("es. SD"))
                    LabeledContent("Colore") { ColorSwatches(selection: $color) }
                    LabeledContent("Simbolo") { SymbolChoices(selection: $symbol, tint: Color(hex: color)) }
                }
                Section {
                    Picker("Come la creo", selection: $useClaude) {
                        Text("Dai PDF, con Claude").tag(true)
                        Text("A mano").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if useClaude {
                        ForEach(files, id: \.self) { f in
                            HStack {
                                Image(systemName: "doc.richtext").foregroundStyle(.secondary)
                                Text(f.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button { files.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                            }
                        }
                        Button("Aggiungi PDF…", systemImage: "plus") { addFiles() }
                        TextField("Indicazioni per Claude", text: $notes,
                                  prompt: Text("facoltative: es. il programma arriva al capitolo 8; l'esame è orale"), axis: .vertical)
                            .lineLimit(2...4)
                        Text("Claude legge il testo dei PDF con il tuo account Claude e propone gli argomenti con i tempi di studio, le domande di autoverifica e il glossario. Poi li controlli e li correggi qui. Per un corso intero servono alcuni minuti.")
                            .font(.caption).foregroundStyle(.secondary)
                        if ClaudeChat.findClaude() == nil {
                            Label("Claude Code non è installato: installalo e accedi (nel Terminale `claude`, poi `/login`), oppure crea la materia a mano.", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    } else {
                        Text("Inserisci gli argomenti con il tempo di studio di ciascuno. A ogni argomento puoi collegare un PDF e la pagina da cui aprirlo.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Annulla") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(useClaude ? "Crea con Claude" : "Continua") { next() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
        }
    }

    static func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private var canContinue: Bool {
        let ok = !name.trimmingCharacters(in: .whitespaces).isEmpty && !short.trimmingCharacters(in: .whitespaces).isEmpty
        return useClaude ? ok && !files.isEmpty && ClaudeChat.findClaude() != nil : ok
    }

    private func addFiles() {
        let p = NSOpenPanel()
        p.title = "PDF della materia"
        p.message = "Slide, dispense, appunti o libro del corso."
        p.allowedContentTypes = [.pdf]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for u in p.urls where !files.contains(u) { files.append(u) }
    }

    private func next() {
        if useClaude {
            stage = .building
            builder.start(files: files, name: name, notes: notes)
        } else {
            var d = CourseDraft(id: model.newCourseId(short: short), name: name, short: short, color: color, symbol: symbol)
            d.topics = [CourseDraft.Topic(id: d.id + ".1", title: "")]
            draft = d
            stage = .editing
        }
    }

    // MARK: - Claude al lavoro

    private var building: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if builder.running { ProgressView().controlSize(.small) }
                Text(builder.phase == .failed ? "Non è andata" : "Claude sta costruendo «\(name)»").font(.title2.bold())
                Spacer()
                if builder.running, let start = builder.startedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(Self.elapsed(ctx.date.timeIntervalSince(start)))
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(builder.steps.enumerated()), id: \.offset) { i, s in
                            Label(s, systemImage: i == builder.steps.count - 1 && builder.running ? "ellipsis.circle" : "checkmark.circle")
                                .font(.callout)
                                .foregroundStyle(i == builder.steps.count - 1 && builder.running ? .primary : .secondary)
                                .id(i)
                        }
                        if let e = builder.error {
                            Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled).padding(.top, 6)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
                .cardStyle()
                .onChange(of: builder.steps.count) { _, n in withAnimation { proxy.scrollTo(n - 1, anchor: .bottom) } }
            }
            HStack {
                if builder.phase == .failed {
                    Button("Indietro") { stage = .setup }
                    Spacer()
                    Button("Riprova") { builder.start(files: files, name: name, notes: notes) }.buttonStyle(.borderedProminent)
                } else {
                    Text("Puoi lasciare aperta questa finestra e fare altro.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Interrompi") { builder.cancel(); stage = .setup }
                }
            }
        }
    }

    // MARK: - Revisione

    @ViewBuilder
    private var editing: some View {
        if let binding = Binding($draft) {
            VStack(alignment: .leading, spacing: 12) {
                CourseEditorView(draft: binding, isNew: request.course == nil)
                HStack {
                    Button("Annulla") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(request.course == nil ? "Aggiungi la materia" : "Salva") {
                        model.saveCourse(binding.wrappedValue.course(), sourceId: request.sourceId)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid(binding.wrappedValue))
                }
            }
        }
    }

    private func valid(_ d: CourseDraft) -> Bool {
        !d.name.trimmingCharacters(in: .whitespaces).isEmpty && !d.short.trimmingCharacters(in: .whitespaces).isEmpty
            && !d.topics.isEmpty && d.topics.allSatisfy { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// Argomenti, tempi e documenti di una materia.
struct CourseEditorView: View {
    @Binding var draft: CourseDraft
    let isNew: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: draft.symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Color(hex: draft.color).gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Nome", text: $draft.name).textFieldStyle(.plain).font(.title2.bold())
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Sigla", text: $draft.short).frame(width: 70)
                Menu {
                    ForEach(CourseDraft.palette, id: \.self) { hex in
                        Button { draft.color = hex } label: { Label(hex, systemImage: "circle.fill") }
                    }
                } label: { Circle().fill(Color(hex: draft.color)).frame(width: 16, height: 16) }
                .fixedSize()
                .help("Colore")
            }
            if !draft.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(draft.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                }
            }
            Text(isNew ? "Controlla argomenti e tempi: sono stime da correggere se conosci il corso. Trascina per cambiare l'ordine." : "Trascina per cambiare l'ordine. I progressi restano legati agli argomenti anche se li rinomini.")
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach($draft.topics) { $t in
                    TopicEditRow(topic: $t, number: (draft.topics.firstIndex { $0.id == t.id } ?? 0) + 1, pdfs: draft.pdfs) {
                        draft.topics.removeAll { $0.id == t.id }
                    }
                }
                .onMove { draft.topics.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            HStack {
                Button("Aggiungi argomento", systemImage: "plus") {
                    draft.topics.append(CourseDraft.Topic(id: "\(draft.id).\(UUID().uuidString.prefix(8).lowercased())", title: "Nuovo argomento"))
                }
                Button("Aggiungi PDF…", systemImage: "doc.badge.plus") { addPDFs() }
                    .help("I PDF della materia, da collegare agli argomenti")
                Spacer()
                if !draft.glossary.isEmpty { Text("\(draft.glossary.count) termini nel glossario").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var summary: String {
        var parts = ["\(draft.topics.count) argomenti", "studio \(formatMinutes(draft.totalStudy))"]
        if draft.totalPractice > 0 { parts.append("esercizi \(formatMinutes(draft.totalPractice))") }
        if draft.questionCount > 0 { parts.append("\(draft.questionCount) domande") }
        return parts.joined(separator: " · ")
    }

    private func addPDFs() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.pdf]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for u in p.urls where !draft.pdfs.contains(where: { $0.path == u.path }) {
            draft.pdfs.append(PDFRef(title: u.deletingPathExtension().lastPathComponent, path: u.path))
        }
    }
}

struct TopicEditRow: View {
    @Binding var topic: CourseDraft.Topic
    let number: Int
    let pdfs: [PDFRef]
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Titolo dell'argomento", text: $topic.title).textFieldStyle(.plain).font(.body.weight(.medium))
                HStack(spacing: 8) {
                    Picker("Tipo", selection: $topic.kind) {
                        ForEach(CourseDraft.kinds, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden().fixedSize()
                    Menu(pdfs.first { $0.path == topic.pdfPath }?.title ?? (topic.pdfPath == nil ? "Nessun PDF" : "PDF")) {
                        Button("Nessun PDF") { topic.pdfPath = nil }
                        ForEach(pdfs, id: \.path) { p in Button(p.title) { topic.pdfPath = p.path } }
                    }
                    .fixedSize()
                    if topic.pdfPath != nil {
                        Text("pagine")
                        TextField("da", value: $topic.firstPage, format: .number).frame(width: 46)
                        Text("–")
                        TextField("a", value: $topic.lastPage, format: .number).frame(width: 46)
                    }
                    if !topic.questions.isEmpty { Text("· \(topic.questions.count) domande").foregroundStyle(.secondary) }
                }
                .font(.caption)
                .controlSize(.small)
                if let s = topic.summary, !s.isEmpty {
                    Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            minutesField("Studio", $topic.studyMinutes)
            minutesField("Esercizi", $topic.practiceMinutes)
            Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Togli l'argomento")
                .padding(.top, 14)
        }
        .padding(.vertical, 4)
    }

    private func minutesField(_ label: String, _ value: Binding<Int>) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                TextField(label, value: value, format: .number).multilineTextAlignment(.trailing).frame(width: 46)
                Text("min").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ColorSwatches: View {
    @Binding var selection: String
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(CourseDraft.palette.enumerated()), id: \.element) { i, hex in
                Button { selection = hex } label: {
                    Circle().fill(Color(hex: hex)).frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(.primary.opacity(selection == hex ? 0.9 : 0), lineWidth: 2).padding(-3))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Colore \(i + 1)")
                .accessibilityAddTraits(selection == hex ? .isSelected : [])
            }
        }
        .padding(.vertical, 3)
    }
}

struct SymbolChoices: View {
    @Binding var selection: String
    let tint: Color
    var body: some View {
        HStack(spacing: 4) {
            ForEach(CourseDraft.symbols, id: \.self) { s in
                Button { selection = s } label: {
                    Image(systemName: s).font(.system(size: 13))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(selection == s ? .white : .secondary)
                        .background(selection == s ? tint : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(s)
                .accessibilityAddTraits(selection == s ? .isSelected : [])
            }
        }
    }
}
