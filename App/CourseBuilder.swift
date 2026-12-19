import Foundation
import PDFKit

// Creazione di una materia dai PDF con Claude Code: l'app estrae il testo di ogni PDF pagina per
// pagina in file .txt (più veloce ed economico che far leggere i PDF), Claude li legge con
// Read/Grep e restituisce la materia come JSON validato dallo schema (--json-schema).

struct OutlineItem: Hashable {
    let level: Int
    let title: String
    let page: Int
}

/// Testo e struttura di un PDF.
struct PDFDigest: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let pages: Int
    let pageWords: [Int]
    let outline: [OutlineItem]
    let textFile: String

    var words: Int { pageWords.reduce(0, +) }
    var title: String { url.deletingPathExtension().lastPathComponent }
    /// Ha un livello di testo (non è una scansione).
    var hasText: Bool { pages > 0 && words / max(1, pages) >= 8 }
    var looksLikeSlides: Bool { words / max(1, pages) < 120 }

    func words(from first: Int, to last: Int) -> Int {
        guard pages > 0 else { return 0 }
        let a = max(1, min(first, pages)), b = max(a, min(last, pages))
        return pageWords[(a - 1)...(b - 1)].reduce(0, +)
    }

    /// Testo di una pagina senza spazi e righe vuote ripetuti (le slide ne hanno moltissimi).
    static func compact(_ s: String) -> String {
        var lines: [String] = []
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            // via i blocchi incorporati senza testo (per esempio le formule <latexit> di Keynote, in base64)
            let line = raw.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{a0}" })
                .filter { $0.count <= 100 && !$0.hasPrefix("<latexit") && !$0.hasPrefix("</latexit") }
                .joined(separator: " ")
            if line.isEmpty && (lines.last?.isEmpty ?? true) { continue }
            lines.append(line)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Legge il PDF; con `dir` scrive il testo pagina per pagina in `dir/textName`.
    static func make(_ url: URL, textName: String, writeTo dir: URL?) -> PDFDigest? {
        guard let doc = PDFDocument(url: url) else { return nil }
        var text = ""
        var words: [Int] = []
        for i in 0..<doc.pageCount {
            let t = compact(doc.page(at: i)?.string ?? "")
            words.append(t.split(whereSeparator: { $0.isWhitespace }).count)
            text += "\n=== pagina \(i + 1) ===\n" + t + "\n"
        }
        var items: [OutlineItem] = []
        func visit(_ o: PDFOutline, level: Int) {
            for i in 0..<o.numberOfChildren {
                guard let c = o.child(at: i) else { continue }
                if let label = c.label, !label.isEmpty, let p = c.destination?.page {
                    items.append(OutlineItem(level: level, title: label, page: doc.index(for: p) + 1))
                }
                if level < 2 { visit(c, level: level + 1) }
            }
        }
        if let root = doc.outlineRoot { visit(root, level: 0) }
        if let dir { try? text.write(to: dir.appendingPathComponent(textName), atomically: true, encoding: .utf8) }
        return PDFDigest(url: url, pages: doc.pageCount, pageWords: words, outline: items, textFile: textName)
    }
}

@MainActor
final class CourseBuilder: ObservableObject {
    enum Phase: Equatable { case idle, reading, thinking, done, failed }

    @Published var phase: Phase = .idle
    @Published var steps: [String] = []
    @Published var error: String?
    @Published private(set) var digests: [PDFDigest] = []
    @Published private(set) var startedAt: Date?
    /// La materia restituita da Claude (JSON dello schema).
    private(set) var result: [String: Any]?

    private var process: Process?
    private var buffer = Data()
    private var stderrText = ""
    private var workDir: URL?
    private var cancelled = false

    var running: Bool { phase == .reading || phase == .thinking }

    func start(files: [URL], name: String, notes: String) {
        guard !running else { return }
        guard let claude = ClaudeChat.findClaude() else {
            fail("Claude Code non è installato. Installalo e accedi con il tuo account (nel Terminale: `claude`, poi `/login`).")
            return
        }
        cancelled = false
        error = nil
        result = nil
        steps = ["Estraggo il testo dai PDF…"]
        startedAt = Date()
        phase = .reading
        let dir = SharedPaths.supportDirectory.appendingPathComponent("nuove-materie/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        workDir = dir
        Task.detached {
            var used = Set<String>()
            var digests: [PDFDigest] = []
            for f in files {
                var base = f.deletingPathExtension().lastPathComponent
                while used.contains(base.lowercased()) { base += "-2" }
                used.insert(base.lowercased())
                if let d = PDFDigest.make(f, textName: base + ".txt", writeTo: dir) { digests.append(d) }
            }
            let index = Self.indexText(digests)
            try? index.write(to: dir.appendingPathComponent("indice.md"), atomically: true, encoding: .utf8)
            let found = digests
            await MainActor.run {
                guard !self.cancelled else { return }
                self.digests = found
                if found.isEmpty {
                    self.fail("Non riesco a leggere questi PDF.")
                    return
                }
                let pages = found.reduce(0) { $0 + $1.pages }
                self.steps.append("\(found.count) PDF, \(pages) pagine. Claude legge il materiale e costruisce la materia: può richiedere qualche minuto.")
                let scanned = found.filter { !$0.hasText }
                if !scanned.isEmpty {
                    self.steps.append("Senza testo (scansioni?): " + scanned.map(\.title).joined(separator: ", ") + ". Claude li legge come immagini, più lentamente.")
                }
                self.run(claude: claude, dir: dir, name: name, notes: notes, scanned: scanned)
            }
        }
    }

    func cancel() {
        cancelled = true
        process?.terminate()
        process = nil
        cleanup()
        if running { phase = .idle }
    }

    private func fail(_ message: String) {
        error = message
        phase = .failed
        cleanup()
    }

    private func cleanup() {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
        workDir = nil
    }

    // MARK: - Claude Code

    private func run(claude: String, dir: URL, name: String, notes: String, scanned: [PDFDigest]) {
        phase = .thinking
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
                    "--mcp-config", "{\"mcpServers\":{}}", "--strict-mcp-config",
                    "--tools", "Read,Grep,Glob", "--allowedTools", "Read,Grep,Glob",
                    "--json-schema", Self.schema]
        for d in Set(scanned.map { $0.url.deletingLastPathComponent().path }) { args += ["--add-dir", d] }
        let m = ClaudeChat.modelName
        if !m.isEmpty { args += ["--model", m] }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = ClaudeChat.processEnvironment
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = inPipe
        buffer = Data()
        stderrText = ""
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in self?.consume(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.stderrText += s }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.finished(code: code) }
        }
        do {
            try p.run()
        } catch {
            fail("Impossibile avviare Claude Code: \(error.localizedDescription)")
            return
        }
        process = p
        let prompt = Self.prompt(name: name, notes: notes, scanned: scanned)
        inPipe.fileHandleForWriting.write(prompt.data(using: .utf8) ?? Data())
        try? inPipe.fileHandleForWriting.close()
    }

    private func finished(code: Int32) {
        if let out = (process?.standardOutput as? Pipe)?.fileHandleForReading {
            out.readabilityHandler = nil
            let rest = out.readDataToEndOfFile()
            if !rest.isEmpty { consume(rest) }
        }
        (process?.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process = nil
        guard !cancelled, phase == .thinking else { return }
        let err = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        fail("Claude Code si è fermato senza restituire la materia (codice \(code))." + (err.isEmpty ? "" : "\n" + String(err.suffix(500))))
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            handle(line)
        }
    }

    private func handle(_ line: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let type = obj["type"] as? String else { return }
        switch type {
        case "assistant":
            guard let msg = obj["message"] as? [String: Any], let blocks = msg["content"] as? [[String: Any]] else { return }
            for b in blocks where b["type"] as? String == "tool_use" {
                let input = b["input"] as? [String: Any] ?? [:]
                switch b["name"] as? String {
                case "Read":
                    let file = ((input["file_path"] as? String) ?? "").split(separator: "/").last.map(String.init) ?? "file"
                    if let pages = input["pages"] as? String { steps.append("Legge \(file), pagine \(pages)") }
                    else if let off = input["offset"] as? Int { steps.append("Legge \(file) dalla riga \(off)") }
                    else { steps.append("Legge \(file)") }
                case "Grep": steps.append("Cerca «\(input["pattern"] as? String ?? "")»")
                case "Glob": steps.append("Elenca i file")
                case "StructuredOutput": steps.append("Scrive la materia…")
                default: break
                }
            }
        case "result":
            let isError = obj["is_error"] as? Bool ?? false
            if !isError, let s = obj["structured_output"] as? [String: Any] {
                result = s
            } else if !isError, let r = obj["result"] as? String, let s = Self.parseJSON(r) {
                result = s
            }
            if let result, (result["topics"] as? [Any])?.isEmpty == false {
                phase = .done
                cleanup()
            } else {
                var r = (obj["result"] as? String) ?? ((obj["errors"] as? [String])?.joined(separator: "\n")) ?? "nessuna materia nella risposta"
                let low = r.lowercased()
                if low.contains("authenticate") || low.contains("401") || low.contains("login") || low.contains("oauth") {
                    r += "\n\nClaude Code deve riaccedere al tuo account: apri il Terminale, esegui `claude` e poi `/login`. Poi riprova."
                }
                fail(r)
            }
        default:
            break
        }
    }

    private static func parseJSON(_ text: String) -> [String: Any]? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}") else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8))) as? [String: Any]
    }

    // MARK: - Istruzioni

    nonisolated static func indexText(_ digests: [PDFDigest]) -> String {
        var s = "# Materiali del corso\n"
        for d in digests {
            s += "\n## \(d.url.lastPathComponent)\n"
            s += "- testo: \(d.textFile)\n- pagine: \(d.pages), parole: \(d.words) (\(d.words / max(1, d.pages)) a pagina"
            s += d.hasText ? (d.looksLikeSlides ? ", probabilmente slide)\n" : ")\n") : ", nessun testo: probabilmente una scansione; PDF: \(d.url.path))\n"
            if !d.outline.isEmpty {
                s += "- segnalibri:\n"
                for o in d.outline.prefix(400) {
                    s += String(repeating: "  ", count: o.level + 1) + "- p. \(o.page): \(o.title)\n"
                }
            }
        }
        return s
    }

    static func prompt(name: String, notes: String, scanned: [PDFDigest]) -> String {
        var s = """
        Costruisci la materia «\(name)» per Sessione, un pianificatore di studio per la sessione d'esami.

        Nella cartella di lavoro ci sono indice.md (i documenti del corso con pagine, parole e segnalibri) \
        e un file .txt per ogni PDF con il testo pagina per pagina (righe «=== pagina N ===»). Leggi \
        indice.md, poi i .txt con Read (i file lunghi a blocchi, con offset e limit) o Grep per trovare \
        titoli e sezioni. Leggi abbastanza da capire davvero di cosa parla ogni parte.

        Restituisci la materia nel formato JSON richiesto:
        - topics: gli argomenti nell'ordine in cui conviene studiarli (di solito quello del corso). Ogni \
        argomento è un'unità di studio coerente, da 30 minuti a 4 ore di primo studio: dividi i capitoli \
        lunghi, accorpa le sezioni brevi, salta indice, premesse e bibliografia. Se più documenti coprono \
        lo stesso argomento (per esempio slide e dispense), scegli quello su cui studiarlo e nomina \
        l'altro in summary.
          - title: titolo breve e chiaro, nella stessa lingua del materiale per tutti gli argomenti \
        (materiale in inglese: titoli in inglese).
          - kind: theory (teoria), exercises (esercizi o problemi d'esame), lab (attività pratica), \
        project (progetto), synthesis (quadro d'insieme o ripasso).
          - file, first_page, last_page: il PDF (nome come in indice.md) e le pagine dove si studia.
          - outline_title: il segnalibro corrispondente, esattamente come in indice.md, se c'è.
          - study_minutes: minuti di primo studio approfondito per uno studente medio, comprensione \
        compresa. Orientamento: libro o dispense dense 4–6 minuti a pagina, appunti normali 3–4, slide \
        1–2 a slide; di più con formule, dimostrazioni o codice.
          - practice_minutes: minuti di esercizi e applicazione pratica (0 se è solo teoria).
          - summary: una riga in italiano su cosa contiene.
          - questions: 3–6 domande di autoverifica come all'esame, con una risposta modello concisa e \
        corretta secondo il materiale, nella lingua del materiale.
        - glossary: 10–40 termini tecnici chiave. Se il materiale è in inglese: term è il termine inglese \
        e translation solo la sua traduzione italiana, in poche parole (se un termine si usa così com'è, \
        ripetilo); una spiegazione breve, se serve, va in note. Altrimenti translation è una definizione \
        in poche parole.
        - warnings: solo problemi del materiale che l'utente deve conoscere (pagine illeggibili, \
        documenti fuori tema, parti saltate e perché); nessuna nota sul procedimento. I .txt sono \
        un'estrazione automatica che l'utente non vede: non segnalarne i difetti se il contenuto si \
        capisce comunque. Vuoto se non ce ne sono.

        Non inventare contenuti che non sono nel materiale.
        """
        if !scanned.isEmpty {
            s += "\n\nI PDF senza testo (vedi indice.md) puoi leggerli direttamente con Read e il parametro pages, al massimo 20 pagine alla volta."
        }
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { s += "\n\nIndicazioni dell'utente: " + n }
        return s
    }

    static let schema: String = {
        let question: [String: Any] = ["type": "object", "properties": ["q": ["type": "string"], "a": ["type": "string"]],
                                       "required": ["q", "a"], "additionalProperties": false]
        let topic: [String: Any] = [
            "type": "object",
            "properties": [
                "title": ["type": "string"],
                "kind": ["type": "string", "enum": ["theory", "exercises", "lab", "project", "synthesis"]],
                "file": ["type": "string"],
                "first_page": ["type": "integer", "minimum": 1],
                "last_page": ["type": "integer", "minimum": 1],
                "outline_title": ["type": "string"],
                "study_minutes": ["type": "integer", "minimum": 0],
                "practice_minutes": ["type": "integer", "minimum": 0],
                "summary": ["type": "string"],
                "questions": ["type": "array", "items": question],
            ],
            "required": ["title", "kind", "file", "first_page", "last_page", "study_minutes", "practice_minutes", "questions"],
        ]
        let term: [String: Any] = ["type": "object",
                                   "properties": ["term": ["type": "string"], "translation": ["type": "string"], "note": ["type": "string"]],
                                   "required": ["term", "translation"]]
        let root: [String: Any] = [
            "type": "object",
            "properties": [
                "topics": ["type": "array", "minItems": 1, "items": topic],
                "glossary": ["type": "array", "items": term],
                "warnings": ["type": "array", "items": ["type": "string"]],
            ],
            "required": ["topics", "glossary"],
        ]
        let d = (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])) ?? Data()
        return String(data: d, encoding: .utf8) ?? "{}"
    }()
}
