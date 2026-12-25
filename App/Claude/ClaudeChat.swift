import AppKit
import Foundation

/// Un elemento della conversazione con Claude.
struct ChatItem: Identifiable, Codable, Hashable {
    enum Role: String, Codable { case user, assistant, tool, error }
    var id = UUID()
    var role: Role
    var text: String
    var toolName: String? = nil
    var toolId: String? = nil
    var toolDetail: String? = nil
    var toolDone = false
    var toolFailed = false
    var date = Date()
}

/// Chat con Claude Code (`claude -p`, abbonamento dell'utente, nessuna chiave API).
/// Claude riceve il server MCP di Sessione (questo stesso eseguibile con `--mcp`) e può quindi
/// leggere il piano e modificarlo: quando cambia qualcosa l'app ricarica lo stato da disco.
@MainActor
final class ClaudeChat: ObservableObject {
    @Published var items: [ChatItem] = []
    @Published var draft = ""
    @Published private(set) var running = false
    @Published private(set) var status: String?
    private(set) var sessionId: String?

    private weak var model: AppModel?
    private var process: Process?
    private var buffer = Data()
    private var stderrText = ""
    private var streamed: Set<String> = []
    private var newMessage = false
    private var gotResult = false
    private var changedState = false

    static let mutatingTools: Set<String> = [
        "update_exam", "add_exam", "delete_exam", "set_exam_scope", "set_availability", "set_weekly_hours",
        "set_task_done", "bring_forward", "update_topics", "set_topic_effort", "add_focus_point", "replan",
    ]

    init(model: AppModel) {
        self.model = model
        load()
    }

    // MARK: - Impostazioni (UserDefaults: valgono solo per l'app)

    static var defaults: UserDefaults { .standard }
    static var customPath: String { defaults.string(forKey: "claudePath") ?? "" }
    static var modelName: String { defaults.string(forKey: "claudeModel") ?? "sonnet" }
    static var readNotes: Bool { defaults.object(forKey: "claudeReadNotes") as? Bool ?? true }

    static func findClaude() -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let candidates = [customPath, "/opt/homebrew/bin/claude", "/usr/local/bin/claude", home + "/.local/bin/claude",
                          home + "/.claude/local/claude", home + "/.npm-global/bin/claude", home + "/.bun/bin/claude"]
        return candidates.first { !$0.isEmpty && fm.isExecutableFile(atPath: $0) }
    }

    /// Ambiente per lanciare Claude Code dall'app (PATH con le installazioni comuni).
    static var processEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["CLAUDECODE"] = nil
        env["CLAUDE_CODE_ENTRYPOINT"] = nil
        // Le versioni recenti di Claude Code collegano i server MCP in background: con -p la risposta
        // partirebbe prima che gli strumenti di Sessione siano disponibili. Così aspetta il collegamento.
        env["MCP_CONNECTION_NONBLOCKING"] = "0"
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        return env
    }

    static var executablePath: String { Bundle.main.executableURL?.path ?? "/Applications/Sessione.app/Contents/MacOS/Sessione" }

    /// Comando per aggiungere Sessione al Claude Code dell'utente (terminale / app desktop).
    static var registerCommand: String { "claude mcp add --scope user sessione -- \"\(executablePath)\" --mcp" }

    private static var workDir: URL {
        let url = SharedPaths.supportDirectory.appendingPathComponent("claude-chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var historyURL: URL { SharedPaths.container.appendingPathComponent("chat.json") }

    // MARK: - Conversazione

    func send(_ raw: String? = nil) {
        let text = (raw ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running else { return }
        if raw == nil { draft = "" }
        items.append(ChatItem(role: .user, text: text))
        guard let claude = Self.findClaude() else {
            items.append(ChatItem(role: .error, text: "Non trovo Claude Code. Installalo (https://claude.com/claude-code) oppure indica il percorso di `claude` in Impostazioni → Claude."))
            save()
            return
        }
        start(claude: claude, prompt: text)
    }

    func stop() {
        process?.terminate()
    }

    func reset() {
        stop()
        items = []
        sessionId = nil
        status = nil
        save()
    }

    private func start(claude: String, prompt: String) {
        guard let model else { return }
        let mcp: [String: Any] = ["mcpServers": ["sessione": ["type": "stdio", "command": Self.executablePath, "args": ["--mcp"]]]]
        let mcpJSON = String(data: (try? JSONSerialization.data(withJSONObject: mcp, options: [.withoutEscapingSlashes])) ?? Data(), encoding: .utf8) ?? "{}"
        let dirs = model.materialDirs
        let notes = Self.readNotes && !dirs.isEmpty

        var args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--mcp-config", mcpJSON, "--strict-mcp-config",
                    "--tools", notes ? "Read,Grep,Glob" : "",
                    "--allowedTools", notes ? "mcp__sessione,Read,Grep,Glob" : "mcp__sessione",
                    "--append-system-prompt", systemPrompt(notes: notes, dirs: dirs, guidance: model.content.assistantNotes)]
        if notes { for d in dirs { args += ["--add-dir", d] } }
        let m = Self.modelName
        if !m.isEmpty { args += ["--model", m] }
        if let sid = sessionId { args += ["--resume", sid] }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = Self.workDir
        p.environment = Self.processEnvironment

        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = inPipe

        buffer = Data()
        stderrText = ""
        streamed = []
        gotResult = false
        changedState = false
        newMessage = true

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
            let reason = proc.terminationReason
            Task { @MainActor in self?.finished(code: code, killed: reason == .uncaughtSignal) }
        }

        do {
            try p.run()
        } catch {
            items.append(ChatItem(role: .error, text: "Impossibile avviare Claude Code: \(error.localizedDescription)"))
            save()
            return
        }
        process = p
        running = true
        status = "Claude sta pensando…"
        inPipe.fileHandleForWriting.write(prompt.data(using: .utf8) ?? Data())
        try? inPipe.fileHandleForWriting.close()
        save()
    }

    private func finished(code: Int32, killed: Bool) {
        if let out = (process?.standardOutput as? Pipe)?.fileHandleForReading {
            out.readabilityHandler = nil
            let rest = out.readDataToEndOfFile()
            if !rest.isEmpty { consume(rest) }
        }
        (process?.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) { handle(line) }
        buffer = Data()
        process = nil
        running = false
        status = nil
        for i in items.indices where items[i].role == .tool && !items[i].toolDone {
            items[i].toolDone = true
            items[i].toolFailed = killed
        }
        if killed {
            items.append(ChatItem(role: .error, text: "Interrotto."))
        } else if code != 0 && !gotResult {
            let err = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            var msg = "Claude Code è terminato con un errore (\(code))."
            if !err.isEmpty { msg += "\n" + String(err.suffix(600)) }
            if err.localizedCaseInsensitiveContains("login") || err.localizedCaseInsensitiveContains("auth") {
                msg += "\nApri il Terminale ed esegui `claude` una volta per accedere."
            }
            items.append(ChatItem(role: .error, text: msg))
        }
        if changedState { model?.syncFromDisk(force: true) }
        save()
    }

    // MARK: - Lettura dello stream JSON (una riga per evento)

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let line = String(data: lineData, encoding: .utf8) { handle(line) }
        }
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        switch type {
        case "system":
            if obj["subtype"] as? String == "init", let sid = obj["session_id"] as? String { sessionId = sid }
        case "stream_event":
            guard let ev = obj["event"] as? [String: Any], let et = ev["type"] as? String else { return }
            if et == "message_start" {
                newMessage = true
                if let id = (ev["message"] as? [String: Any])?["id"] as? String { currentMessage = id }
            } else if et == "content_block_delta", let d = ev["delta"] as? [String: Any],
                      d["type"] as? String == "text_delta", let t = d["text"] as? String {
                appendText(t)
                if let id = currentMessage { streamed.insert(id) }
                status = nil
            } else if et == "content_block_start", let b = ev["content_block"] as? [String: Any],
                      b["type"] as? String == "tool_use", let name = b["name"] as? String {
                status = Self.toolLabel(name, input: [:], running: true)
            }
        case "assistant":
            guard let msg = obj["message"] as? [String: Any], let blocks = msg["content"] as? [[String: Any]] else { return }
            let mid = msg["id"] as? String
            for b in blocks {
                switch b["type"] as? String {
                case "text":
                    if mid == nil || !streamed.contains(mid!), let t = b["text"] as? String { appendText(t) }
                case "tool_use":
                    let id = b["id"] as? String
                    guard !items.contains(where: { $0.toolId != nil && $0.toolId == id }) else { continue }
                    let name = b["name"] as? String ?? "?"
                    let input = b["input"] as? [String: Any] ?? [:]
                    items.append(ChatItem(role: .tool, text: Self.toolLabel(name, input: input, running: false),
                                          toolName: name, toolId: id))
                    status = Self.toolLabel(name, input: input, running: true)
                default: break
                }
            }
        case "user":
            guard let msg = obj["message"] as? [String: Any], let blocks = msg["content"] as? [[String: Any]] else { return }
            for b in blocks where b["type"] as? String == "tool_result" {
                guard let id = b["tool_use_id"] as? String, let i = items.firstIndex(where: { $0.toolId == id }) else { continue }
                items[i].toolDone = true
                items[i].toolFailed = b["is_error"] as? Bool ?? false
                let text = Self.resultText(b["content"])
                let short = Self.shortName(items[i].toolName ?? "")
                if Self.mutatingTools.contains(short) && !items[i].toolFailed {
                    changedState = true
                    if let d = text.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                       let change = o["change"] as? String {
                        items[i].toolDetail = change
                    }
                    model?.syncFromDisk(force: true)
                } else if items[i].toolFailed {
                    items[i].toolDetail = String(text.prefix(200))
                }
                status = "Claude sta pensando…"
            }
        case "result":
            gotResult = true
            if let sid = obj["session_id"] as? String { sessionId = sid }
            let isError = obj["is_error"] as? Bool ?? false
            if isError || obj["subtype"] as? String != "success" {
                var r = (obj["result"] as? String) ?? ((obj["errors"] as? [String])?.joined(separator: "\n")) ?? "errore sconosciuto"
                // Il messaggio d'errore arriva anche come testo dell'assistente: non mostrarlo due volte.
                if let last = items.indices.last, items[last].role == .assistant,
                   items[last].text.trimmingCharacters(in: .whitespacesAndNewlines) == r.trimmingCharacters(in: .whitespacesAndNewlines) {
                    items.removeLast()
                }
                let low = r.lowercased()
                if low.contains("authenticate") || low.contains("401") || low.contains("login") || low.contains("log in") {
                    r += "\n\nClaude Code deve riaccedere al tuo account: apri il Terminale, esegui `claude` e poi `/login`. Poi riprova qui."
                }
                items.append(ChatItem(role: .error, text: r))
            } else if !items.contains(where: { $0.role == .assistant && $0.date >= lastUserDate }), let r = obj["result"] as? String, !r.isEmpty {
                appendText(r)
            }
            status = nil
        default:
            break
        }
    }

    private var currentMessage: String?

    private var lastUserDate: Date { items.last { $0.role == .user }?.date ?? .distantPast }

    private func appendText(_ t: String) {
        if let last = items.indices.last, items[last].role == .assistant {
            if newMessage && !items[last].text.isEmpty && !items[last].text.hasSuffix("\n") { items[last].text += "\n\n" }
            items[last].text += t
        } else {
            items.append(ChatItem(role: .assistant, text: t.trimmingLeadingNewlines))
        }
        newMessage = false
    }

    // MARK: - Etichette degli strumenti

    static func shortName(_ name: String) -> String {
        name.hasPrefix("mcp__sessione__") ? String(name.dropFirst("mcp__sessione__".count)) : name
    }

    static func toolLabel(_ name: String, input: [String: Any], running: Bool) -> String {
        let n = shortName(name)
        switch n {
        case "get_overview": return running ? "Leggo il piano…" : "Letto il piano"
        case "get_plan": return running ? "Guardo il calendario…" : "Letto il calendario"
        case "get_course_progress": return running ? "Guardo i progressi…" : "Letti i progressi " + ((input["course_id"] as? String).map { "di \($0.uppercased())" } ?? "")
        case "get_topic_material", "search_material", "Grep": return running ? "Cerco negli appunti…" : "Cercato negli appunti"
        case "get_quiz_history": return running ? "Guardo i quiz…" : "Letti i risultati dei quiz"
        case "update_exam": return running ? "Aggiorno l'esame…" : "Esame aggiornato"
        case "add_exam": return running ? "Aggiungo l'esame…" : "Esame aggiunto"
        case "delete_exam": return running ? "Elimino l'esame…" : "Esame eliminato"
        case "set_exam_scope": return running ? "Aggiorno il programma…" : "Programma d'esame aggiornato"
        case "set_availability": return running ? "Aggiorno la disponibilità…" : "Disponibilità aggiornata"
        case "set_weekly_hours": return running ? "Aggiorno l'orario…" : "Orario settimanale aggiornato"
        case "set_task_done": return running ? "Aggiorno l'attività…" : "Attività aggiornata"
        case "bring_forward": return running ? "Anticipo il lavoro…" : "Lavoro anticipato"
        case "update_topics": return running ? "Aggiorno gli argomenti…" : "Argomenti aggiornati"
        case "set_topic_effort": return running ? "Aggiorno le durate…" : "Durate aggiornate"
        case "add_focus_point": return running ? "Aggiungo il punto…" : "Punto da curare aggiunto"
        case "replan": return running ? "Ricalcolo il piano…" : "Piano ricalcolato"
        case "Read":
            let f = (input["file_path"] as? String).map { ($0 as NSString).lastPathComponent } ?? "file"
            return running ? "Leggo gli appunti…" : "Letto \(f)"
        case "Glob": return running ? "Cerco i file…" : "Cercati i file"
        default: return running ? "Uso \(n)…" : n
        }
    }

    private static func resultText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        if let arr = content as? [[String: Any]] { return arr.compactMap { $0["text"] as? String }.joined(separator: "\n") }
        return ""
    }

    private func systemPrompt(notes: Bool, dirs: [String], guidance: String?) -> String {
        let t = Day.today
        var s = """
        Sei l'assistente di studio integrato nell'app «Sessione», il pianificatore della sessione d'esami \
        universitaria dell'utente. Rispondi in italiano, in modo diretto e \
        conciso: la chat è un pannello laterale stretto, quindi paragrafi brevi ed elenchi puntati, niente \
        tabelle né titoli. Oggi è \(Day.long(t)) (\(t)).

        Il server MCP «sessione» legge e modifica il piano: i suoi strumenti si chiamano \
        mcp__sessione__<nome> (qui sotto solo <nome>). Prima di rispondere su piano, esami o \
        preparazione chiama mcp__sessione__get_overview: non inventare date, ore o percentuali.
        - Quando l'utente comunica un cambiamento (data d'esame nuova o spostata, appello scelto o \
        annullato, giorni in cui non può studiare o ore diverse, capitoli già studiati, argomenti fuori \
        programma o non ancora spiegati) applicalo subito con gli strumenti: la sua richiesta è il consenso. \
        Se è ambiguo (quale appello? quale capitolo?) fai prima una sola domanda breve.
        - Dopo una modifica riassumi in 1-3 righe cosa è cambiato e l'effetto: preparazione prevista \
        prima → dopo e lo studio che eventualmente non ci sta più (unplanned_study_min).
        - Il piano si ricalcola da solo: non si spostano le singole attività. Fa eccezione bring_forward: se \
        oggi l'utente ha tempo in più e vuole portarsi avanti, anticipa a oggi il lavoro di domani. Se l'utente non ha rispettato \
        il piano guarda missed_last_7_days: chiedi se qualcosa era stato fatto ma non spuntato (allora \
        set_task_done), valuta l'impatto sugli esami e proponi rimedi concreti (ore in più in giorni precisi \
        con set_availability, passare all'appello successivo con update_exam, escludere argomenti, abbassare \
        l'obiettivo). Applica i rimedi solo dopo il suo sì.
        - Non segnare attività come fatte se l'utente non l'ha detto.
        - Domande sulle materie: usa search_material e get_topic_material (gli appunti dell'utente, con risposte \
        modello) e cita il capitolo. Se ti chiede di interrogarlo, una domanda per volta, poi valuta la risposta.
        """
        if let guidance, !guidance.isEmpty {
            s += "\n- Come sono organizzati i materiali dell'utente: " + guidance
        }
        if notes {
            s += "\n- Puoi leggere i materiali delle materie con Read, Grep e Glob in: " + dirs.joined(separator: ", ") + ". Non modificare file."
        }
        return s
    }

    // MARK: - Persistenza

    private struct Saved: Codable {
        var sessionId: String?
        var items: [ChatItem]
    }

    private func save() {
        let saved = Saved(sessionId: sessionId, items: Array(items.suffix(300)))
        if let d = try? StateIO.encoder.encode(saved) { try? d.write(to: Self.historyURL, options: .atomic) }
    }

    private func load() {
        guard let d = try? Data(contentsOf: Self.historyURL), let s = try? StateIO.decoder.decode(Saved.self, from: d) else { return }
        items = s.items
        sessionId = s.sessionId
    }

    /// Registra Sessione come server MCP nel Claude Code dell'utente (`claude mcp add --scope user`).
    func registerInClaudeCode() async -> (Bool, String) {
        guard let claude = Self.findClaude() else { return (false, "Claude Code non trovato.") }
        let exe = Self.executablePath
        return await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: claude)
            p.arguments = ["mcp", "add", "--scope", "user", "sessione", "--", exe, "--mcp"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return (p.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
            } catch {
                return (false, error.localizedDescription)
            }
        }.value
    }
}

private extension String {
    var trimmingLeadingNewlines: String {
        var s = Substring(self)
        while s.first?.isNewline == true { s = s.dropFirst() }
        return String(s)
    }
}
