import SwiftUI
import UniformTypeIdentifiers

/// Finestre di scelta dei pacchetti di materie.
enum PackPanels {
    static var types: [UTType] { [.json] + [UTType(filenameExtension: "sessione")].compactMap { $0 } }

    @MainActor
    static func choosePack(title: String) -> URL? {
        let p = NSOpenPanel()
        p.title = title
        p.message = "Scegli un pacchetto di materie di Sessione (file .json)."
        p.allowedContentTypes = types
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        return p.runModal() == .OK ? p.url : nil
    }

    @MainActor
    static func saveLocation(name: String) -> URL? {
        let p = NSSavePanel()
        p.title = "Esporta materie"
        p.allowedContentTypes = [.json]
        p.nameFieldStringValue = name + ".json"
        return p.runModal() == .OK ? p.url : nil
    }
}

// MARK: - Primo avvio

/// Al posto delle pagine finché non c'è nessuna materia.
struct WelcomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var courseSheet: CourseSheetRequest?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Benvenuto in Sessione",
                           subtitle: "Il pianificatore della sessione d'esami: ogni giorno ti dice cosa studiare e cosa ripassare, e quanto sei pronto per ogni esame. Per cominciare servono le materie.")
                    .padding(.bottom, 6)
                step(1, "Le tue materie", symbol: "books.vertical") {
                    Text("Una materia è l'elenco dei suoi argomenti, ciascuno con il tempo di studio, le domande di autoverifica e il PDF da aprire. Il modo più rapido: dai a Claude i PDF del corso (slide, dispense, libro) e controlla quello che propone.")
                    HStack(spacing: 10) {
                        Button("Crea dai PDF con Claude…", systemImage: "sparkles") { courseSheet = CourseSheetRequest(claude: true) }
                            .buttonStyle(.borderedProminent)
                        Button("Crea a mano…", systemImage: "square.and.pencil") { courseSheet = CourseSheetRequest(claude: false) }
                        Menu("Ho un pacchetto") {
                            Button("Importa un pacchetto…") {
                                if let u = PackPanels.choosePack(title: "Importa materie") { model.addPack(at: u, linked: false) }
                            }
                            Button("Collega un pacchetto…") {
                                if let u = PackPanels.choosePack(title: "Collega materie") { model.addPack(at: u, linked: true) }
                            }
                        }
                        .fixedSize()
                    }
                    .controlSize(.large)
                    Text("Un pacchetto è un file .json di Sessione, per esempio esportato da un compagno. Importato viene copiato nell'app; collegato viene riletto ogni volta che il file cambia, utile se lo genera uno script dai tuoi appunti.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                step(2, "Le date degli esami", symbol: "graduationcap") {
                    Text("Poi aggiungi gli appelli in Impostazioni → Esami, con la data e gli argomenti in programma. Il piano si calcola da solo e si aggiorna quando cambi una data o salti un giorno.")
                    SettingsLink { Label("Apri le Impostazioni", systemImage: "gearshape") }
                }
                step(3, "Claude, se vuoi", symbol: "sparkles") {
                    if let path = ClaudeChat.findClaude() {
                        Label("Claude Code è installato (\(path)).", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("La chat (⌘J) usa il tuo account Claude, senza chiavi API: risponde sulle materie, cambia le date degli esami e ripianifica quando non riesci a seguire il piano. Se ti chiede di accedere, apri il Terminale, esegui `claude` e poi `/login`.")
                    } else {
                        Text("Per la chat installa Claude Code e accedi con il tuo account Claude (abbonamento Pro o Max, oppure chiave API): nel Terminale esegui `claude` e poi `/login`. Senza Claude l'app funziona lo stesso, solo senza chat.")
                        Link("Come si installa Claude Code", destination: URL(string: "https://claude.com/claude-code")!)
                    }
                }
            }
            .page(maxWidth: 820)
        }
        .background(Color.page)
        .navigationTitle("Benvenuto")
        .courseSheet($courseSheet, model: model)
    }

    private func step<C: View>(_ n: Int, _ title: String, symbol: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: symbol).font(.headline)
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }
}

// MARK: - Impostazioni → Materie

struct MaterialsSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var courseSheet: CourseSheetRequest?
    @State private var removing: LibrarySource?
    @State private var exportSelection: Set<String> = []
    @State private var exportResult: String?

    var body: some View {
        Form {
            Section {
                if model.library.sources.isEmpty {
                    Text("Ancora nessuna materia: importa o collega un pacchetto.").foregroundStyle(.secondary)
                }
                ForEach(model.library.sources) { s in
                    SourceRow(source: s, onRemove: { removing = s }) { c in
                        courseSheet = CourseSheetRequest(course: model.catalog.courses[c.id] ?? c, sourceId: s.id)
                    }
                }
            } header: {
                Text("Fonti delle materie")
            } footer: {
                Text("Un pacchetto importato è copiato nell'app. Uno collegato viene riletto ogni volta che il file cambia; se ha un comando di aggiornamento, l'app lo esegue quando uno dei file da cui è generato diventa più recente.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Aggiungi") {
                HStack {
                    Button("Dai PDF con Claude…", systemImage: "sparkles") { courseSheet = CourseSheetRequest(claude: true) }
                    Button("A mano…", systemImage: "square.and.pencil") { courseSheet = CourseSheetRequest(claude: false) }
                    Spacer()
                }
                HStack {
                    Button("Importa un pacchetto…", systemImage: "square.and.arrow.down") {
                        if let u = PackPanels.choosePack(title: "Importa materie") { model.addPack(at: u, linked: false) }
                    }
                    Button("Collega un pacchetto…", systemImage: "link") {
                        if let u = PackPanels.choosePack(title: "Collega materie") { model.addPack(at: u, linked: true) }
                    }
                    Spacer()
                }
            }
            if !model.catalog.orderedCourses.isEmpty {
                Section {
                    ForEach(model.catalog.orderedCourses) { c in
                        Toggle(isOn: Binding(get: { exportSelection.contains(c.id) },
                                             set: { if $0 { exportSelection.insert(c.id) } else { exportSelection.remove(c.id) } })) {
                            Text(c.name)
                        }
                    }
                    HStack {
                        Button("Esporta…", systemImage: "square.and.arrow.up") { export() }
                            .disabled(exportSelection.isEmpty)
                        if let exportResult { Text(exportResult).font(.caption).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("Condividi")
                } footer: {
                    Text("Crea un pacchetto con le materie scelte, da dare a chi usa Sessione. Contiene argomenti, durate, domande e glossario, non i PDF: chi lo riceve mette i PDF accanto al file, nelle stesse cartelle.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let w = model.content.warnings, !w.isEmpty {
                Section("Avvisi") {
                    ForEach(w, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                }
            }
            Section("Dati") {
                LabeledContent("Archivio", value: SharedPaths.container.path)
                Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting([SharedPaths.stateURL]) }
            }
        }
        .formStyle(.grouped)
        .courseSheet($courseSheet, model: model)
        .confirmationDialog(removing.map { "Togliere «\($0.name)»?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { s in
            Button("Togli dalla libreria", role: .destructive) { model.removeSource(s.id) }
        } message: { s in
            Text("Le sue materie escono dal piano. Esami e progressi restano salvati e tornano se aggiungi di nuovo il pacchetto." + (s.isLinked ? " Il file non viene cancellato." : ""))
        }
    }

    private func export() {
        let names = model.catalog.orderedCourses.filter { exportSelection.contains($0.id) }.map(\.short)
        guard let url = PackPanels.saveLocation(name: "Sessione - " + names.joined(separator: " ")) else { return }
        do {
            try model.exportCourses(exportSelection, name: names.joined(separator: ", "), to: url)
            exportResult = "Salvato in \(url.lastPathComponent)"
        } catch {
            exportResult = "Non riuscito: \(error.localizedDescription)"
        }
    }
}

struct SourceRow: View {
    @EnvironmentObject var model: AppModel
    let source: LibrarySource
    let onRemove: () -> Void
    var onEdit: ((CourseContent) -> Void)? = nil
    @State private var command = ""

    var body: some View {
        let courses = source.bundle.courses
        let topics = courses.reduce(0) { $0 + $1.topics.count }
        let questions = courses.reduce(0) { $0 + $1.questions.count }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: source.isLinked ? "link" : "tray.full").foregroundStyle(.secondary)
                Text(source.name).font(.body.weight(.medium))
                Pill(text: source.isLinked ? "Collegato" : "Importato")
                Spacer()
                if let p = source.path, FileManager.default.fileExists(atPath: p) {
                    Button("Mostra nel Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                Button("Togli", systemImage: "trash", role: .destructive) { onRemove() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Text(courses.map(\.short).joined(separator: " · ") + " — \(topics) argomenti, \(questions) domande · aggiornato il \(updated)"
                 + (source.isLinked ? " · si modifica nel file collegato" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if let p = source.path {
                Text(p).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            if !source.isLinked, let onEdit {
                HStack(spacing: 6) {
                    ForEach(courses) { c in
                        Button("Modifica \(c.short)", systemImage: "pencil") { onEdit(c) }
                    }
                }
                .controlSize(.small)
            }
            if source.isLinked {
                Text("Comando di aggiornamento (facoltativo)").font(.caption).foregroundStyle(.secondary)
                TextField("Comando di aggiornamento", text: $command, prompt: Text("es. python3 genera_pacchetto.py"), axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .lineLimit(1...4)
                HStack {
                    Button("Salva il comando") { model.setUpdateCommand(source.id, command) }
                        .disabled(command == (source.updateCommand ?? ""))
                    Button("Aggiorna ora") { model.updateSources(force: true, only: source.id) }
                        .disabled((source.updateCommand ?? "").isEmpty || model.refreshing)
                    if model.refreshing { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
        .onAppear { command = source.updateCommand ?? "" }
        .onChange(of: source.updateCommand) { _, c in command = c ?? "" }
    }

    private var updated: String {
        let g = source.bundle.generatedAt
        guard g.count >= 16 else { return "—" }
        return Day.dayMonth(String(g.prefix(10))) + " alle " + String(g.dropFirst(11).prefix(5))
    }
}
