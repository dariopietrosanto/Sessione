import Foundation

/// Caricamento dei contenuti e ricalcolo del piano, condivisi tra l'app e il server MCP
/// (lo stesso eseguibile avviato con `--mcp`, che Claude usa per leggere e modificare il piano).
enum ContentStore {
    /// Le materie della libreria, unite in content.json nel contenitore (vedi `LibraryStore`).
    static func load() -> ContentBundle {
        if let c = LibraryStore.readPack(at: SharedPaths.contentURL) { return c }
        if let lib = LibraryStore.load() {
            LibraryStore.rebuild(lib)
            return LibraryStore.readPack(at: SharedPaths.contentURL) ?? .empty
        }
        return .empty
    }
}

extension AppState {
    /// Ricalcola il piano da `today` in poi e la preparazione per ogni esame.
    /// Le attività di oggi restano quelle già generate (se ne è stata fatta almeno una),
    /// a meno di `force`: in quel caso si tengono solo quelle già fatte.
    mutating func replan(catalog: Catalog, today: String, force: Bool = false) {
        courseMeta = catalog.meta()
        repairDuplicateTaskIds()
        var existing = dayPlan(today)
        let regenerate = force || !(existing?.frozen ?? false)
        if !regenerate, !catalog.topics.isEmpty {
            // la giornata resta com'è, tranne le attività su argomenti che non esistono più
            existing?.tasks.removeAll { t in !t.done && (t.topicId.map { catalog.topics[$0] == nil } ?? false) }
        }
        let result = Scheduler(catalog: catalog, state: self, today: today).run(existingToday: existing, regenerateToday: regenerate)
        let past = plan.filter { $0.day < today }.suffix(150)
        plan = Array(past) + result.days
        planGeneratedAt = Date()
        updateReadiness(result.projections, catalog: catalog, today: today)
    }

    /// Ricalcolo dopo un cambiamento di argomenti o durate (appunti aggiornati, materie aggiunte o tolte).
    /// Una giornata ancora intatta si rigenera, così non restano stime vecchie; se è già iniziata resta
    /// com'è e le novità entrano da domani: chi ha finito non deve ritrovarsi altre attività.
    mutating func replanAfterContentChange(catalog: Catalog, today: String) {
        let sig = catalog.planSignature
        let changed = contentSignature != sig
        contentSignature = sig
        replan(catalog: catalog, today: today, force: changed && !dayStarted(today))
    }

    /// C'è già un'attività fatta, del tempo cronometrato o un blocco in corso.
    func dayStarted(_ day: String) -> Bool {
        (dayPlan(day)?.tasks.contains { $0.done || (taskTimed?[$0.timerKey] ?? 0) > 0 } ?? false) || focusSession != nil
    }

    private mutating func updateReadiness(_ projections: [String: Scheduler.Projection], catalog: Catalog, today: String) {
        var snaps: [ReadinessSnapshot] = []
        for e in exams where e.active || e.done {
            let r = ReadinessEngine.evaluate(exam: e, at: today, catalog: catalog, state: self)
            let proj = projections[e.id]
            let projected = e.done ? r.value : (proj?.readiness ?? r.value)
            let unplanned = proj?.unplannedMinutes ?? 0
            let status: ReadinessStatus = e.done ? .done : ReadinessEngine.status(projected: projected, target: e.target, unplanned: unplanned)
            snaps.append(ReadinessSnapshot(
                examId: e.id, now: r.value, projected: projected, coverage: r.coverage, memory: r.memory,
                quiz: ReadinessEngine.recentQuizScore(course: e.courseId, state: self), practice: r.practice,
                remainingMinutes: r.remainingMinutes, unplannedMinutes: unplanned, status: status))
            if !e.done {
                var h = history[e.id] ?? []
                h.removeAll { $0.day == today }
                h.append(HistoryPoint(day: today, now: r.value, projected: projected))
                history[e.id] = Array(h.suffix(240))
            }
        }
        readiness = snaps
    }

    /// Un piano salvato da una versione precedente può avere due attività con lo stesso id nello stesso
    /// giorno (riprogrammazione dopo attività già fatte): «Fatto» troverebbe sempre la prima.
    /// Le ripetizioni successive ricevono un suffisso.
    mutating func repairDuplicateTaskIds() {
        for di in plan.indices {
            var seen = Set<String>()
            for ti in plan[di].tasks.indices {
                var id = plan[di].tasks[ti].id
                if seen.contains(id) {
                    var k = 2
                    while seen.contains("\(id)-\(k)") { k += 1 }
                    id = "\(id)-\(k)"
                    plan[di].tasks[ti].id = id
                }
                seen.insert(id)
            }
        }
    }

    func snapshot(_ examId: String) -> ReadinessSnapshot? { readiness.first { $0.examId == examId } }

    /// Giorni recenti (prima di oggi) con attività non completate.
    func missedDays(before today: String, lookback: Int = 7) -> [(day: String, undone: [StudyTask], planned: Int)] {
        let from = Day.add(today, -lookback)
        return plan
            .filter { $0.day >= from && $0.day < today }
            .compactMap { p in
                let undone = p.workTasks.filter { !$0.done }
                return undone.isEmpty ? nil : (p.day, undone, p.plannedMinutes)
            }
    }
}

// MARK: - Modifiche agli argomenti (usate dall'app e da Claude)

extension AppState {
    /// Segna un argomento come già studiato (prima di usare l'app), con la chiarezza percepita 1…5.
    mutating func markStudied(_ id: String, catalog: Catalog, today: String, confidence: Int, daysAgo: Int = 3) {
        guard let t = catalog.topics[id] else { return }
        let c = min(5, max(1, confidence))
        var p = progress(id)
        p.studyDone = catalog.studyMinutes(t, p)
        let d = Day.add(today, -max(0, daysAgo))
        p.studiedOn = d
        p.lastReview = d
        p.confidence = c
        p.stability = Memory.initialTopicStability(confidence: c) * (c >= 4 ? 2 : 1)
        p.focus = c <= 2
        topics[id] = p
    }

    /// Riporta un argomento a "da studiare", tenendo esclusione, durate scelte e note.
    mutating func resetTopic(_ id: String) {
        let old = progress(id)
        var p = TopicProgress()
        p.excluded = old.excluded
        p.studyOverride = old.studyOverride
        p.practiceOverride = old.practiceOverride
        p.note = old.note
        topics[id] = p
    }
}
