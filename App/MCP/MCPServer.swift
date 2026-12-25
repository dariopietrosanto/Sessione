import Foundation

/// Server MCP (Model Context Protocol) su stdin/stdout: `Sessione --mcp`.
/// Lo avvia Claude Code (dalla chat dell'app, o dal terminale se l'utente lo registra) per
/// leggere il piano e modificarlo: date d'esame, disponibilità, argomenti già studiati,
/// attività fatte. Ogni modifica ricalcola il piano e salva state.json; l'app la vede subito.
final class MCPServer {
    private let content = ContentStore.load()
    private lazy var catalog = Catalog(content)
    private let out = FileHandle.standardOutput

    struct ToolError: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }

    static let instructions = """
    Sessione è il pianificatore di studio dell'utente (esami universitari). Il piano giornaliero \
    viene calcolato automaticamente da disponibilità, date d'esame, programma e memoria stimata: \
    non si modificano le singole attività future, si cambiano i vincoli (date, ore, argomenti \
    già studiati, programma) e il piano si ricalcola da solo. Per studiare oggi una parte del lavoro \
    dei prossimi giorni c'è bring_forward. Leggi sempre lo stato con \
    get_overview prima di rispondere su piano o esami. Date nel formato YYYY-MM-DD.
    """

    func run() {
        setvbuf(stdout, nil, _IONBF, 0)
        while let line = readLine(strippingNewline: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, let data = t.data(using: .utf8),
                  let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            handle(msg)
        }
    }

    private func handle(_ msg: [String: Any]) {
        let id = msg["id"]
        guard let method = msg["method"] as? String else { return }
        let params = msg["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            reply(id, [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "sessione", "version": "1.0"],
                "instructions": Self.instructions,
            ])
        case "ping":
            reply(id, [:])
        case "tools/list":
            reply(id, ["tools": MCPTools.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try call(name, args)
                reply(id, ["content": [["type": "text", "text": text]], "isError": false])
            } catch {
                reply(id, ["content": [["type": "text", "text": "Errore: \(error.localizedDescription)"]], "isError": true])
            }
        default:
            if id != nil && !(id is NSNull) {
                send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Metodo non supportato: \(method)"]])
            }
        }
    }

    private func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id, !(id is NSNull) else { return }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ obj: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        out.write(data)
    }

    // MARK: - Strumenti

    private var today: String { Day.today }

    private func loadState() -> AppState {
        if let s = StateIO.load() { return s }
        var s = AppState.makeDefault()
        s.replan(catalog: catalog, today: today)
        return s
    }

    func call(_ name: String, _ a: [String: Any]) throws -> String {
        switch name {
        case "get_overview": return json(overview(loadState()))
        case "get_plan": return json(try plan(loadState(), a))
        case "get_course_progress": return json(try courseProgress(loadState(), a))
        case "get_topic_material": return json(try topicMaterial(a))
        case "search_material": return json(try search(a))
        case "get_quiz_history": return json(quizHistory(loadState(), a))
        case "update_exam": return try mutate { try self.updateExam(&$0, a) }
        case "add_exam": return try mutate { try self.addExam(&$0, a) }
        case "delete_exam": return try mutate { try self.deleteExam(&$0, a) }
        case "set_exam_scope": return try mutate { try self.setScope(&$0, a) }
        case "set_availability": return try mutate { try self.setAvailability(&$0, a) }
        case "set_weekly_hours": return try mutate { try self.setWeekly(&$0, a) }
        case "set_task_done": return try mutate { try self.setTaskDone(&$0, a) }
        case "update_topics": return try mutate { try self.updateTopics(&$0, a) }
        case "set_topic_effort": return try mutate { try self.setEffort(&$0, a) }
        case "bring_forward": return try mutate { try self.bringForward(&$0, a) }
        case "add_focus_point": return try mutate { try self.addFocus(&$0, a) }
        case "replan":
            let force = a["regenerate_today"] as? Bool ?? false
            return try mutate(force: force) { _ in force ? "Piano ricalcolato, attività di oggi rigenerate (tenute quelle già fatte)." : "Piano ricalcolato." }
        default: throw ToolError("strumento sconosciuto: \(name)")
        }
    }

    /// Applica una modifica, ricalcola il piano, salva e riporta l'effetto sulla preparazione.
    private func mutate(force: Bool = false, _ body: (inout AppState) throws -> String) throws -> String {
        var s = loadState()
        let before = Dictionary(uniqueKeysWithValues: s.readiness.map { ($0.examId, $0) })
        let summary = try body(&s)
        s.replan(catalog: catalog, today: today, force: force)
        StateIO.save(s)
        var effects: [[String: Any]] = []
        for e in s.activeExams {
            guard let r = s.snapshot(e.id) else { continue }
            var d: [String: Any] = [
                "exam": "\(catalog.courseShort(e.courseId)) · \(e.title) · \(e.day)",
                "projected_at_exam": pct(r.projected), "ready_now": pct(r.now), "status": r.status.rawValue,
            ]
            if let b = before[e.id] {
                d["projected_before"] = pct(b.projected)
                if b.unplannedMinutes != r.unplannedMinutes { d["unplanned_before_min"] = b.unplannedMinutes }
            }
            if r.unplannedMinutes > 0 { d["unplanned_study_min"] = r.unplannedMinutes }
            effects.append(d)
        }
        let t = s.dayPlan(today)
        return json([
            "ok": true, "change": summary, "readiness_after": effects,
            "today_after": ["planned": formatMinutes(t?.plannedMinutes ?? 0), "tasks": (t?.workTasks ?? []).map { taskLine($0) }],
        ] as [String: Any])
    }

    // MARK: Lettura

    private func overview(_ s: AppState) -> [String: Any] {
        let t = today
        let tp = s.dayPlan(t)
        var avail: [[String: Any]] = []
        for i in 0..<14 {
            let d = Day.add(t, i)
            var row: [String: Any] = ["date": d, "day": Day.short(d), "available": formatMinutes(s.availability.minutes(on: d))]
            if let n = s.availability.notes[d] { row["note"] = n }
            if let p = s.dayPlan(d) { row["planned"] = formatMinutes(p.plannedMinutes) }
            avail.append(row)
        }
        let missed = s.missedDays(before: t).map { m -> [String: Any] in
            ["date": m.day, "day": Day.short(m.day), "planned": formatMinutes(m.planned),
             "undone": m.undone.map { taskLine($0) }]
        }
        return [
            "today": t, "today_label": Day.long(t), "streak_days": s.streak(today: t),
            "courses": catalog.orderedCourses.map { ["id": $0.id, "short": $0.short, "name": $0.name] },
            "exams": s.exams.sorted { $0.day < $1.day }.map { examInfo($0, s) },
            "today_plan": [
                "available": formatMinutes(tp?.capacity ?? 0), "planned": formatMinutes(tp?.plannedMinutes ?? 0),
                "done": formatMinutes(tp?.doneMinutes ?? 0), "note": tp?.note ?? "",
                "tasks": (tp?.tasks ?? []).map { taskLine($0) },
            ] as [String: Any],
            "missed_last_7_days": missed,
            "next_14_days": avail,
            "weekly_hours_mon_to_sun": s.availability.weekday.map { formatMinutes($0) },
            "focus_points": s.focusPoints.filter { !$0.done }.map { "\(catalog.courseShort($0.courseId)): \($0.text)" },
            "settings": ["retention_target": pct(s.prefs.retentionTarget), "max_courses_per_day": s.prefs.maxCoursesPerDay],
        ]
    }

    private func plan(_ s: AppState, _ a: [String: Any]) throws -> [String: Any] {
        let from = try optDate(a["from"]) ?? today
        let n = min(90, max(1, a["days"] as? Int ?? 14))
        let to = Day.add(from, n - 1)
        let detailed = a["detailed"] as? Bool ?? false
        let days = s.plan.filter { $0.day >= from && $0.day <= to }.map { p -> [String: Any] in
            var d: [String: Any] = [
                "date": p.day, "day": Day.short(p.day), "available": formatMinutes(p.capacity),
                "planned": formatMinutes(p.plannedMinutes),
                "tasks": p.tasks.map { detailed ? taskDetail($0) : taskLine($0) },
            ]
            if let note = p.note { d["note"] = note }
            if p.day < today { d["completed"] = "\(p.workTasks.filter(\.done).count)/\(p.workTasks.count)" }
            return d
        }
        return ["from": from, "to": to, "days": days]
    }

    private func courseProgress(_ s: AppState, _ a: [String: Any]) throws -> [String: Any] {
        let c = try course(a["course_id"])
        let topics = c.topics.map { t -> [String: Any] in
            let p = s.progress(t.id)
            let total = catalog.studyMinutes(t, p)
            var d: [String: Any] = [
                "id": t.id, "n": t.number, "title": t.title, "kind": t.kind,
                "status": status(p, total), "study": formatMinutes(total),
                "practice": formatMinutes(catalog.practiceMinutes(t, p)), "questions": t.questionCount,
            ]
            if let ref = t.notesRef { d["full_notes"] = ref }
            if p.confidence > 0 { d["confidence_1_5"] = p.confidence }
            if p.focus { d["focus"] = true }
            if let r = retention(p) { d["memory"] = pct(r) }
            if let n = nextReview(p, s) { d["next_review"] = n }
            return d
        }
        let exams = s.exams.filter { $0.courseId == c.id }.sorted { $0.day < $1.day }.map { examInfo($0, s) }
        let quizzes = s.quizzes.filter { $0.courseId == c.id }.sorted { $0.date > $1.date }.prefix(8).map(quizLine)
        return ["course": c.name, "short": c.short, "exams": exams, "topics": topics, "recent_quizzes": Array(quizzes)]
    }

    private func topicMaterial(_ a: [String: Any]) throws -> [String: Any] {
        guard let id = a["topic_id"] as? String, let t = catalog.topics[id] else { throw ToolError("topic_id mancante o sconosciuto (vedi get_course_progress)") }
        let max = min(60, a["max_questions"] as? Int ?? 25)
        let qs = (catalog.questionsByTopic[id] ?? []).prefix(max).map { ["label": $0.label, "question": $0.q, "answer": $0.a] }
        let notes = (t.notes ?? []).map { n -> String in
            let head = n.chapter.map { "cap. \($0) \(n.chapterTitle)" } ?? n.chapterTitle
            return n.sections.map { head + " — " + $0.joined(separator: "; ") } ?? head
        }
        return ["topic": t.title, "course": catalog.courseShort(catalog.topicCourse[id] ?? ""), "kind": t.kindLabel,
                "study_guide_chapter": t.pdfTitle, "full_notes": notes, "estimated_study": formatMinutes(t.studyMinutes),
                "questions_with_answers": Array(qs)]
    }

    private func search(_ a: [String: Any]) throws -> [String: Any] {
        guard let q = a["query"] as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty else { throw ToolError("query mancante") }
        let words = q.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 }
        guard !words.isEmpty else { throw ToolError("query troppo corta") }
        let courses = try (a["course_id"] as? String).map { [try course($0)] } ?? catalog.orderedCourses
        func score(_ text: String) -> Int {
            let l = text.lowercased()
            return words.reduce(0) { $0 + (l.contains($1) ? 1 : 0) }
        }
        var hits: [(Int, [String: Any])] = []
        for c in courses {
            for t in c.topics {
                let sc = score(t.title) * 3
                if sc > 0 { hits.append((sc, ["type": "topic", "course": c.short, "topic_id": t.id, "title": t.title])) }
            }
            for qq in c.questions {
                let sc = score(qq.q) * 2 + score(qq.a)
                if sc > 0 {
                    hits.append((sc, ["type": "question", "course": c.short, "topic_id": qq.topicId,
                                      "topic": catalog.topics[qq.topicId]?.title ?? "", "question": qq.q,
                                      "answer": String(qq.a.prefix(900))]))
                }
            }
            for g in c.glossary {
                let sc = score(g.en + " " + g.it) * 2 + score(g.note)
                if sc > 0 { hits.append((sc, ["type": "term", "course": c.short, "en": g.en, "it": g.it, "note": g.note])) }
            }
        }
        let top = hits.sorted { $0.0 > $1.0 }.prefix(min(30, a["limit"] as? Int ?? 15)).map(\.1)
        return ["query": q, "results": Array(top)]
    }

    private func quizHistory(_ s: AppState, _ a: [String: Any]) -> [String: Any] {
        let cid = a["course_id"] as? String
        let n = min(50, a["limit"] as? Int ?? 15)
        let list = s.quizzes.filter { cid == nil || $0.courseId == cid }.sorted { $0.date > $1.date }.prefix(n).map(quizLine)
        return ["quizzes": Array(list)]
    }

    // MARK: Modifiche

    private func updateExam(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        let i = try examIndex(s, a["exam_id"])
        var e = s.exams[i]
        var changes: [String] = []
        if let d = try optDate(a["date"]) { changes.append("data \(e.day) → \(d)"); e.day = d }
        if let t = a["title"] as? String, !t.isEmpty { e.title = t; changes.append("titolo «\(t)»") }
        if let v = a["active"] as? Bool { e.active = v; changes.append(v ? "attivato" : "disattivato") }
        if let v = a["confirmed"] as? Bool { e.confirmed = v; changes.append(v ? "data confermata" : "data provvisoria") }
        if let v = a["target"] as? Double { e.target = min(0.99, max(0.5, v > 1 ? v / 100 : v)); changes.append("obiettivo \(pct(e.target))") }
        if let v = a["final_review_days"] as? Int { e.finalDays = min(10, max(0, v)); changes.append("giorni di ripasso finale \(e.finalDays)") }
        if let v = a["done"] as? Bool { e.done = v; changes.append(v ? "segnato come sostenuto" : "segnato come da sostenere") }
        if let g = a["grade"] as? String { e.grade = g; changes.append("voto \(g)") }
        guard !changes.isEmpty else { throw ToolError("nessun campo da modificare") }
        s.exams[i] = e
        return "\(catalog.courseShort(e.courseId)) «\(e.title)»: " + changes.joined(separator: ", ")
    }

    private func addExam(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        let c = try course(a["course_id"])
        guard let d = try optDate(a["date"]) else { throw ToolError("date mancante") }
        let title = (a["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Appello del \(Day.dayMonth(d))"
        var id = "\(c.id)-\(d)"
        var k = 2
        while s.exams.contains(where: { $0.id == id }) { id = "\(c.id)-\(d)-\(k)"; k += 1 }
        let scope = try (a["topic_ids"] as? [String]).map { try validTopics($0, course: c.id) }
        var e = Exam(id: id, courseId: c.id, title: title, day: d, active: a["active"] as? Bool ?? true,
                     confirmed: a["confirmed"] as? Bool ?? true, topicIds: scope,
                     finalDays: min(10, max(0, a["final_review_days"] as? Int ?? 3)), target: 0.85)
        if let v = a["target"] as? Double { e.target = min(0.99, max(0.5, v > 1 ? v / 100 : v)) }
        s.exams.append(e)
        return "Aggiunto \(c.short) «\(title)» il \(d) (id \(id))\(e.active ? "" : ", non attivo")"
    }

    private func deleteExam(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        let i = try examIndex(s, a["exam_id"])
        let e = s.exams.remove(at: i)
        s.history[e.id] = nil
        s.newTopics?[e.id] = nil
        return "Eliminato \(catalog.courseShort(e.courseId)) «\(e.title)» del \(e.day)"
    }

    private func setScope(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        let i = try examIndex(s, a["exam_id"])
        if let ids = a["topic_ids"] as? [String], !ids.isEmpty {
            s.exams[i].topicIds = try validTopics(ids, course: s.exams[i].courseId)
            s.newTopics?[s.exams[i].id] = nil
            return "Programma di «\(s.exams[i].title)»: \(ids.count) argomenti"
        }
        s.exams[i].topicIds = nil
        s.newTopics?[s.exams[i].id] = nil
        return "Programma di «\(s.exams[i].title)»: tutto il corso"
    }

    private func setAvailability(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        var days: [String] = []
        if let list = a["dates"] as? [String] {
            days = try list.map { d in guard let v = try optDate(d) else { throw ToolError("data non valida") }; return v }
        }
        if let from = try optDate(a["from"]) {
            let to = try optDate(a["to"]) ?? from
            let n = Day.offset(from: from, to: to)
            guard n >= 0, n <= 180 else { throw ToolError("intervallo non valido (massimo 180 giorni)") }
            days += (0...n).map { Day.add(from, $0) }
        }
        guard !days.isEmpty else { throw ToolError("indica dates oppure from/to") }
        let note = a["note"] as? String
        if let m = a["minutes"] as? Int {
            for d in days {
                s.availability.overrides[d] = min(720, max(0, m))
                if let note, !note.isEmpty { s.availability.notes[d] = note }
            }
            return "\(days.count) giorni (\(days.first!)…\(days.last!)): \(formatMinutes(m)) disponibili" + (note.map { " — \($0)" } ?? "")
        }
        for d in days {
            s.availability.overrides[d] = nil
            s.availability.notes[d] = nil
        }
        return "\(days.count) giorni riportati all'orario settimanale normale"
    }

    private func setWeekly(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        guard let m = a["minutes_monday_to_sunday"] as? [Int], m.count == 7 else { throw ToolError("servono 7 valori in minuti, da lunedì a domenica") }
        s.availability.weekday = m.map { min(720, max(0, $0)) }
        return "Orario settimanale: " + zip(["lun", "mar", "mer", "gio", "ven", "sab", "dom"], m).map { "\($0) \(formatMinutes($1))" }.joined(separator: ", ")
    }

    private func setTaskDone(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        guard let id = a["task_id"] as? String else { throw ToolError("task_id mancante") }
        guard let day = s.plan.first(where: { $0.tasks.contains { $0.id == id } })?.day,
              let task = s.dayPlan(day)?.tasks.first(where: { $0.id == id }) else { throw ToolError("attività non trovata (gli id cambiano quando il piano si ricalcola: rileggi get_overview)") }
        let done = a["done"] as? Bool ?? true
        s.setTask(id, day: day, done: done, grade: (a["grade"] as? Int).map { min(4, max(1, $0)) },
                  confidence: (a["confidence"] as? Int).map { min(5, max(1, $0)) })
        return "«\(task.title)» del \(day) segnata come \(done ? "fatta" : "da fare")"
    }

    private func bringForward(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        if let ids = a["put_back_task_ids"] as? [String], !ids.isEmpty {
            let tasks = s.dayPlan(today)?.tasks.filter { ids.contains($0.id) && $0.advancedFrom != nil && !$0.done } ?? []
            guard !tasks.isEmpty else { throw ToolError("nessuna di queste attività è anticipata e ancora da fare") }
            for t in tasks { s.putBack(t.id, today: today) }
            return "Rimesse al loro giorno: " + tasks.map { "«\($0.title)» (\(formatMinutes($0.minutes)))" }.joined(separator: ", ")
        }
        guard let all = s.advanceable(today: today) else { throw ToolError("nei prossimi giorni non c'è studio da anticipare") }
        let offer: AdvanceOffer
        if let ids = a["task_ids"] as? [String], !ids.isEmpty {
            offer = AdvanceOffer(day: all.day, tasks: all.tasks.filter { ids.contains($0.id) })
            guard offer.tasks.count == ids.count else { throw ToolError("si possono anticipare solo queste attività del \(all.day): " + all.tasks.map(\.id).joined(separator: ", ")) }
        } else if let m = a["minutes"] as? Int {
            guard m >= 15 else { throw ToolError("minutes: almeno 15") }
            offer = all.part(m)
        } else { offer = all }
        s.advance(offer, today: today)
        return "Anticipati a oggi \(formatMinutes(offer.minutes)) da \(Day.short(offer.day)): " + offer.tasks.map { "«\($0.title)»" }.joined(separator: ", ")
            + ". Quel giorno ha altrettanto tempo in meno."
    }

    private func updateTopics(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        guard let ids = a["topic_ids"] as? [String], !ids.isEmpty else { throw ToolError("topic_ids mancante") }
        guard let action = a["action"] as? String else { throw ToolError("action mancante") }
        for id in ids where catalog.topics[id] == nil { throw ToolError("argomento sconosciuto: \(id)") }
        for id in ids {
            switch action {
            case "studied":
                s.markStudied(id, catalog: catalog, today: today, confidence: a["confidence"] as? Int ?? 3, daysAgo: a["days_ago"] as? Int ?? 3)
            case "reset": s.resetTopic(id)
            case "focus": s.topics[id, default: TopicProgress()].focus = true
            case "unfocus": s.topics[id, default: TopicProgress()].focus = false
            case "exclude": s.topics[id, default: TopicProgress()].excluded = true
            case "include": s.topics[id, default: TopicProgress()].excluded = false
            default: throw ToolError("action non valida: \(action)")
            }
        }
        let names = ids.compactMap { catalog.topics[$0].map { "\($0.number). \($0.title)" } }
        return "\(action): " + names.joined(separator: "; ")
    }

    private func setEffort(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        guard let id = a["topic_id"] as? String, let t = catalog.topics[id] else { throw ToolError("topic_id sconosciuto") }
        var p = s.progress(id)
        if a["reset"] as? Bool == true {
            p.studyOverride = nil
            p.practiceOverride = nil
        }
        if let m = a["study_minutes"] as? Int { p.studyOverride = min(1200, max(10, m)) }
        if let m = a["practice_minutes"] as? Int { p.practiceOverride = min(900, max(0, m)) }
        s.topics[id] = p
        return "«\(t.title)»: studio \(formatMinutes(catalog.studyMinutes(t, p))), esercizi \(formatMinutes(catalog.practiceMinutes(t, p)))"
    }

    private func addFocus(_ s: inout AppState, _ a: [String: Any]) throws -> String {
        let c = try course(a["course_id"])
        guard let text = a["text"] as? String, !text.isEmpty else { throw ToolError("text mancante") }
        s.focusPoints.append(FocusPoint(courseId: c.id, text: text))
        return "Punto da curare aggiunto a \(c.short): \(text)"
    }

    // MARK: - Utilità

    private func course(_ v: Any?) throws -> CourseContent {
        guard let id = (v as? String)?.lowercased(), let c = catalog.courses[id] ?? catalog.orderedCourses.first(where: { $0.short.lowercased() == id }) else {
            throw ToolError("course_id non valido; corsi: " + catalog.orderedCourses.map { "\($0.id) (\($0.short))" }.joined(separator: ", "))
        }
        return c
    }

    private func examIndex(_ s: AppState, _ v: Any?) throws -> Int {
        guard let id = v as? String, let i = s.exams.firstIndex(where: { $0.id == id }) else {
            throw ToolError("exam_id non valido; esami: " + s.exams.map(\.id).joined(separator: ", "))
        }
        return i
    }

    private func optDate(_ v: Any?) throws -> String? {
        guard let str = v as? String, !str.isEmpty else { return nil }
        let d = String(str.prefix(10))
        guard d.count == 10, Day.key(Day.date(d)) == d else { throw ToolError("data non valida «\(str)»: usa YYYY-MM-DD") }
        return d
    }

    private func validTopics(_ ids: [String], course: String) throws -> [String] {
        for id in ids where catalog.topicCourse[id] != course { throw ToolError("l'argomento \(id) non è del corso \(course)") }
        return ids
    }

    private func examInfo(_ e: Exam, _ s: AppState) -> [String: Any] {
        var d: [String: Any] = [
            "id": e.id, "course_id": e.courseId, "course": catalog.courseShort(e.courseId), "title": e.title,
            "date": e.day, "date_label": Day.long(e.day), "days_left": Day.offset(from: today, to: e.day),
            "active_in_plan": e.active, "date_confirmed": e.confirmed, "passed": e.done,
            "target": pct(e.target), "final_review_days": e.finalDays,
            "scope": e.topicIds.map { ids in ids.compactMap { catalog.topics[$0].map { "\($0.number). \($0.title)" } }.joined(separator: "; ") } ?? "tutto il corso",
        ]
        if let g = e.grade { d["grade"] = g }
        let fresh = s.newTopics(for: e, catalog: catalog)
        if !fresh.isEmpty { d["new_topics_outside_scope"] = fresh.map { ["id": $0.id, "title": "\($0.number). \($0.title)"] } }
        if let r = s.snapshot(e.id) {
            var rd: [String: Any] = [
                "ready_now": pct(r.now), "projected_at_exam": pct(r.projected), "coverage": pct(r.coverage),
                "memory": pct(r.memory), "status": r.status.rawValue, "new_work_left": formatMinutes(r.remainingMinutes),
            ]
            if r.unplannedMinutes > 0 { rd["unplanned_study_min"] = r.unplannedMinutes }
            if let q = r.quiz { rd["recent_quiz_score"] = pct(q) }
            d["readiness"] = rd
        }
        return d
    }

    private func taskLine(_ t: StudyTask) -> [String: Any] {
        var d: [String: Any] = ["id": t.id, "course": catalog.courseShort(t.courseId), "kind": t.kind.rawValue,
                                "title": t.title, "minutes": t.minutes, "done": t.done]
        if let tid = t.topicId { d["topic_id"] = tid }
        if let from = t.advancedFrom { d["brought_forward_from"] = from }
        return d
    }

    private func taskDetail(_ t: StudyTask) -> [String: Any] {
        var d = taskLine(t)
        d["detail"] = t.detail
        return d
    }

    private func quizLine(_ q: QuizRecord) -> [String: Any] {
        var d: [String: Any] = ["date": Day.key(q.date), "course": catalog.courseShort(q.courseId), "mode": q.mode,
                                "questions": q.total, "score": pct(q.score)]
        if let c = q.coverage { d["coverage"] = pct(c) }
        return d
    }

    private func status(_ p: TopicProgress, _ total: Int) -> String {
        if p.excluded { return "excluded" }
        if p.isStudied { return p.reviews > 0 ? "studied, reviewed \(p.reviews)x" : "studied" }
        return p.studyDone > 0 ? "in progress \(pct(Double(p.studyDone) / Double(max(1, total))))" : "to study"
    }

    private func retention(_ p: TopicProgress) -> Double? {
        guard p.isStudied, let last = p.lastReview ?? p.studiedOn else { return nil }
        return Memory.retrievability(stability: max(0.3, p.stability), elapsedDays: Double(Day.offset(from: last, to: today)))
    }

    private func nextReview(_ p: TopicProgress, _ s: AppState) -> String? {
        guard p.isStudied, let last = p.lastReview ?? p.studiedOn else { return nil }
        let target = p.focus ? min(0.95, s.prefs.retentionTarget + 0.05) : s.prefs.retentionTarget
        return Day.add(last, max(1, Int(Memory.interval(stability: max(0.3, p.stability), target: target))))
    }

    private func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }

    private func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes, .sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }
}
