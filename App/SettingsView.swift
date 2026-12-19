import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ExamsSettings().tabItem { Label("Esami", systemImage: "graduationcap") }
            AvailabilitySettings().tabItem { Label("Disponibilità", systemImage: "clock") }
            StudySettings().tabItem { Label("Studio", systemImage: "brain.head.profile") }
            FocusSettings().tabItem { Label("Concentrazione", systemImage: "moon.fill") }
            ClaudeSettings().tabItem { Label("Claude", systemImage: "sparkles") }
            MaterialsSettings().tabItem { Label("Materie", systemImage: "books.vertical") }
        }
        .padding(20)
    }
}

struct ExamsSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var scopeExam: Exam?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Solo gli esami attivi entrano nel piano. La finestra finale sono gli ultimi giorni prima dell'esame, riservati a simulazione e ripasso completo.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(model.state.exams.sorted { $0.day < $1.day }) { e in
                    ExamEditorRow(exam: e) { scopeExam = e }
                }
            }
            HStack {
                Menu("Aggiungi esame") {
                    ForEach(model.catalog.orderedCourses) { c in
                        Button(c.name) {
                            model.updateExam(Exam(id: "\(c.id)-\(UUID().uuidString.prefix(6))", courseId: c.id, title: "Appello",
                                                  day: Day.add(model.today, 30), active: true, confirmed: false, topicIds: nil,
                                                  finalDays: 3, target: 0.85))
                        }
                    }
                }
                .fixedSize()
                Spacer()
            }
        }
        .sheet(item: $scopeExam) { e in ScopeEditor(exam: e).environmentObject(model) }
    }
}

struct ExamEditorRow: View {
    @EnvironmentObject var model: AppModel
    let exam: Exam
    let editScope: () -> Void

    var body: some View {
        let binding = Binding<Exam>(get: { exam }, set: { model.updateExam($0) })
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("", isOn: binding.active).labelsHidden().toggleStyle(.switch).controlSize(.small)
                CourseBadge(courseId: exam.courseId)
                TextField("Titolo", text: binding.title).textFieldStyle(.plain).font(.body.weight(.medium))
                DatePicker("", selection: Binding(get: { Day.date(exam.day) }, set: { binding.wrappedValue.day = Day.key($0) }),
                           displayedComponents: .date).labelsHidden().frame(width: 120)
                Toggle("confermata", isOn: binding.confirmed).toggleStyle(.checkbox)
                Button(role: .destructive) { model.deleteExam(exam.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            HStack(spacing: 16) {
                Stepper("Finestra finale: \(exam.finalDays) g", value: binding.finalDays, in: 1...10)
                HStack {
                    Text("Obiettivo \(percent(exam.target))")
                    Slider(value: binding.target, in: 0.6...0.98, step: 0.01).frame(width: 120)
                }
                Button(exam.topicIds == nil ? "Programma: tutto" : "Programma: \(exam.topicIds!.count) argomenti", action: editScope)
                Toggle("sostenuto", isOn: binding.done).toggleStyle(.checkbox)
            }
            .font(.callout)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
        .opacity(exam.active ? 1 : 0.6)
    }
}

struct ScopeEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let exam: Exam
    @State private var selected: Set<String> = []

    var body: some View {
        let topics = model.catalog.courses[exam.courseId]?.topics ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Programma di «\(exam.title)»").font(.headline)
            List(topics) { t in
                Toggle(isOn: Binding(get: { selected.contains(t.id) }, set: { on in
                    if on { selected.insert(t.id) } else { selected.remove(t.id) }
                })) {
                    Text("\(t.number). \(t.title)")
                }
            }
            HStack {
                Button("Tutti") { selected = Set(topics.map(\.id)) }
                Button("Nessuno") { selected = [] }
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Salva") {
                    var e = exam
                    e.topicIds = selected.count == topics.count ? nil : topics.map(\.id).filter { selected.contains($0) }
                    model.updateExam(e)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520, height: 520)
        .onAppear {
            selected = Set(exam.topicIds ?? topics.map(\.id))
        }
    }
}

struct AvailabilitySettings: View {
    @EnvironmentObject var model: AppModel
    @State private var newDay = Date()
    @State private var newMinutes = 0
    @State private var newNote = ""
    private let names = ["Lunedì", "Martedì", "Mercoledì", "Giovedì", "Venerdì", "Sabato", "Domenica"]

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ore di studio per giorno").font(.headline)
                Text("Tempo netto per studio, ripassi e quiz (lezioni escluse).").font(.caption).foregroundStyle(.secondary)
                ForEach(0..<7, id: \.self) { i in
                    Stepper(value: Binding(get: { model.state.availability.weekday[i] }, set: {
                        model.state.availability.weekday[i] = $0
                        model.replan()
                    }), in: 0...720, step: 30) {
                        HStack {
                            Text(names[i]).frame(width: 90, alignment: .leading)
                            Text(formatMinutes(model.state.availability.weekday[i])).monospacedDigit()
                        }
                    }
                }
                let week = model.state.availability.weekday.reduce(0, +)
                Text("Totale settimana: \(formatMinutes(week))").font(.callout.weight(.medium)).padding(.top, 6)
            }
            .frame(width: 280)
            VStack(alignment: .leading, spacing: 8) {
                Text("Eccezioni (giorni speciali)").font(.headline)
                List {
                    ForEach(model.state.availability.overrides.keys.sorted(), id: \.self) { d in
                        HStack {
                            Text(Day.short(d)).frame(width: 100, alignment: .leading)
                            Text(formatMinutes(model.state.availability.overrides[d] ?? 0)).monospacedDigit().frame(width: 60, alignment: .leading)
                            Text(model.state.availability.notes[d] ?? "").foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                model.state.availability.overrides[d] = nil
                                model.state.availability.notes[d] = nil
                                model.replan()
                            } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
                HStack {
                    DatePicker("", selection: $newDay, displayedComponents: .date).labelsHidden()
                    Stepper(formatMinutes(newMinutes), value: $newMinutes, in: 0...720, step: 30).frame(width: 120)
                    TextField("Motivo", text: $newNote)
                    Button("Aggiungi") {
                        let k = Day.key(newDay)
                        model.state.availability.overrides[k] = newMinutes
                        if !newNote.isEmpty { model.state.availability.notes[k] = newNote }
                        newNote = ""
                        model.replan()
                    }
                }
            }
        }
    }
}

struct StudySettings: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let p = Binding<Preferences>(get: { model.state.prefs }, set: { model.state.prefs = $0; model.replan() })
        Form {
            Section("Ripetizione dilazionata") {
                HStack {
                    Text("Soglia di ripasso: \(percent(model.state.prefs.retentionTarget))")
                    Slider(value: p.retentionTarget, in: 0.7...0.95, step: 0.01)
                }
                Text("Un argomento torna a ripasso quando la probabilità stimata di ricordarlo scende sotto la soglia (5 punti in più per gli argomenti a focus). Più alta = ripassi più frequenti.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Quiz") {
                Stepper("Domande nel quiz del giorno: \(model.state.prefs.quizSize)", value: p.quizSize, in: 4...30)
                Stepper("Domande nei test di preparazione: \(model.state.prefs.diagnosticSize)", value: p.diagnosticSize, in: 8...50)
                Toggle("Includi termini del glossario nel quiz del giorno", isOn: p.glossaryInQuiz)
                Toggle("Test di preparazione ogni domenica", isOn: p.weeklyDiagnostic)
            }
            Section("Giornata") {
                Stepper("Corsi diversi al giorno (massimo): \(model.state.prefs.maxCoursesPerDay)", value: p.maxCoursesPerDay, in: 1...4)
                Stepper("Blocco di concentrazione: \(model.state.prefs.focusMinutes) min", value: p.focusMinutes, in: 15...120, step: 5)
                Stepper("Pausa tra due blocchi: \(model.state.prefs.breakMinutes) min", value: p.breakMinutes, in: 0...30, step: 5)
                Text("Il cronometro copre tutto il tempo dell'attività: se è più lunga di un blocco la divide in blocchi con una pausa in mezzo (90 min → 50 · pausa 10 · 40). Le pause non contano come studio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Full immersione

struct FocusSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("focusModeEnabled") private var enabled = true
    @AppStorage("focusOnShortcut") private var onName = "Sessione Focus On"
    @AppStorage("focusOffShortcut") private var offName = "Sessione Focus Off"
    @AppStorage("atollEnabled") private var atollEnabled = true
    @State private var installed: Set<String>? = nil
    @State private var testResult: String?
    @State private var atollResult: String?

    var body: some View {
        Form {
            Section("Non disturbare durante lo studio") {
                Toggle("Attiva Full immersione quando parte un blocco di studio", isOn: $enabled)
                HStack(spacing: 8) {
                    Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(ready ? .green : .orange)
                    Text(ready ? "Pronto: i due comandi rapidi sono installati." : "Mancano i due comandi rapidi: finché non li aggiungi, il Non disturbare non parte.")
                        .font(.callout)
                }
                if !ready {
                    HStack {
                        Button {
                            FocusMode.installBundledShortcuts()
                        } label: { Label("Installa i due comandi rapidi", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.borderedProminent)
                        Button("Controlla di nuovo") { check() }
                    }
                    Text("Si apre Comandi Rapidi due volte: premi «Aggiungi comando rapido» per **Sessione Focus On** e per **Sessione Focus Off**, poi torna qui. macOS non permette alle app di accendere Full immersione direttamente: lo fa un comando rapido, che Sessione avvia all'inizio e alla fine di ogni blocco.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack {
                        Button("Prova: accendi") { FocusMode.run(onName) { ok in testResult = ok ? "Acceso ✓" : "Comando «\(onName)» non riuscito" } }
                        Button("Spegni") { FocusMode.run(offName) { ok in testResult = ok ? "Spento ✓" : "Comando «\(offName)» non riuscito" } }
                        if let testResult { Text(testResult).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                Text("Vale per il timer nell'app, nella barra dei menu e per il pulsante ▶︎ del widget. A fine blocco si spegne prima dell'avviso, che così arriva.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notch (Atoll)") {
                Toggle("Mostra il blocco di studio nel notch con Atoll", isOn: $atollEnabled)
                    .disabled(!AtollBridge.isInstalled)
                HStack(spacing: 8) {
                    Image(systemName: AtollBridge.isRunning ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(AtollBridge.isRunning ? .green : .secondary)
                    Text(!AtollBridge.isInstalled ? "Atoll non è installato." : AtollBridge.isRunning ? "Atoll è aperto." : "Atoll è installato ma non è aperto.")
                        .font(.callout)
                    Spacer()
                    Button("Prova per 15 secondi") {
                        let course = model.catalog.orderedCourses.first
                        let info = AtollBridge.Info(title: "Prova di Sessione", courseShort: course?.short ?? "S",
                                                    colorHex: course?.color ?? "#4F84FE",
                                                    detail: "Studio · 50 min", end: Date().addingTimeInterval(15), paused: false)
                        AtollBridge.shared.show(info) { error in atollResult = error.map { "Atoll: \($0)" } ?? "Mostrato ✓ (guarda il notch)" }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if !model.timer.isRunning { AtollBridge.shared.hide() } }
                    }
                    .disabled(!AtollBridge.isRunning || !atollEnabled)
                }
                if let atollResult { Text(atollResult).font(.caption).foregroundStyle(.secondary) }
                Text("Durante un blocco, ai lati del notch compaiono la sigla della materia nel suo colore e il conto alla rovescia; all'avvio Atoll mostra per qualche secondo titolo e durata. In Atoll → Impostazioni → Estensioni puoi togliere il permesso a Sessione.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Avanzate") {
                TextField("Nome del comando che accende", text: $onName)
                TextField("Nome del comando che spegne", text: $offName)
                Button("Apri Comandi Rapidi") { FocusMode.openShortcutsApp() }
                Text("Puoi modificare i due comandi per usare una tua modalità (es. «Studio») invece di Non disturbare, e scegliere in Impostazioni di Sistema → Full immersione quali app e persone lasciar passare.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { check() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
    }

    var ready: Bool {
        guard let installed else { return model.focusReady }
        return installed.contains(onName) && installed.contains(offName)
    }

    func check() {
        Task {
            installed = await FocusMode.installedShortcuts()
            model.refreshFocusReady()
        }
    }
}

// MARK: - Claude

struct ClaudeSettings: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("claudeModel") private var claudeModel = "sonnet"
    @AppStorage("claudePath") private var claudePath = ""
    @AppStorage("claudeReadNotes") private var readNotes = true
    @State private var registerOutput: String?
    @State private var registering = false

    var body: some View {
        Form {
            Section("Chat nell'app") {
                LabeledContent("Claude Code") {
                    if let p = ClaudeChat.findClaude() {
                        Label(p, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                    } else {
                        Label("non trovato", systemImage: "xmark.circle").foregroundStyle(.red)
                    }
                }
                TextField("Percorso di claude (vuoto = automatico)", text: $claudePath)
                Picker("Modello", selection: $claudeModel) {
                    Text("Sonnet (veloce)").tag("sonnet")
                    Text("Opus (più accurato)").tag("opus")
                    Text("Haiku (rapidissimo)").tag("haiku")
                    Text("Predefinito di Claude Code").tag("")
                }
                Toggle("Può leggere i materiali delle materie (solo lettura)", isOn: $readNotes)
                Text("La chat usa Claude Code con il tuo account (nessuna chiave API). Claude vede e modifica solo il piano di Sessione tramite il suo server MCP; con l'opzione sopra può anche leggere i file nelle cartelle delle materie per rispondere sulle materie. Apri la chat con ⌘J.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Usa Sessione anche dal tuo Claude Code") {
                Text("Così puoi dire «l'esame di DS è il 9 febbraio» anche in una sessione di Claude Code nel terminale o nell'app desktop, e il piano si aggiorna.")
                    .font(.callout)
                HStack {
                    Text(ClaudeChat.registerCommand).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                    Spacer()
                    Button("Copia") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ClaudeChat.registerCommand, forType: .string)
                    }
                }
                HStack {
                    Button("Aggiungi a Claude Code") {
                        registering = true
                        Task {
                            let (ok, out) = await model.chat.registerInClaudeCode()
                            registering = false
                            registerOutput = (ok ? "Fatto. " : "Non riuscito. ") + out.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .disabled(registering || ClaudeChat.findClaude() == nil)
                    if registering { ProgressView().controlSize(.small) }
                }
                if let registerOutput { Text(registerOutput).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                Text("Registra il server MCP «sessione» nella configurazione utente di Claude Code (~/.claude.json). Per toglierlo: claude mcp remove --scope user sessione")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
