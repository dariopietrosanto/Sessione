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
        noteNewTopics(catalog: catalog, today: today)
        let sig = catalog.planSignature
        let changed = contentSignature != sig
        contentSignature = sig
        replan(catalog: catalog, today: today, force: changed && !dayStarted(today))
    }

    /// C'è già un'attività fatta, del tempo cronometrato o un blocco in corso.
    func dayStarted(_ day: String) -> Bool {
        (dayPlan(day)?.tasks.contains { $0.done || (taskTimed?[$0.timerKey] ?? 0) > 0 } ?? false) || focusSession != nil
    }

    /// Un esame con un programma scelto a mano non riceve da solo i capitoli aggiunti dopo al materiale:
    /// si annotano qui, e «Oggi» chiede se aggiungerli. Gli esami su tutto il corso li hanno già.
    private mutating func noteNewTopics(catalog: Catalog, today: String) {
        guard !catalog.topics.isEmpty else { return }
        let ids = Set(catalog.topics.keys)
        if let known = knownTopics.map(Set.init) {
            let added = ids.subtracting(known)
            for e in exams where !added.isEmpty && !e.done && e.day >= today {
                guard let scope = e.topicIds else { continue }
                let fresh = (catalog.courses[e.courseId]?.topics ?? []).map(\.id)
                    .filter { added.contains($0) && !scope.contains($0) }
                if !fresh.isEmpty { newTopics = (newTopics ?? [:]).merging([e.id: fresh]) { $0 + $1 } }
            }
            // l'unione: una materia tolta e poi rimessa non porta argomenti «nuovi»
            knownTopics = known.union(ids).sorted()
        } else {
            knownTopics = ids.sorted()
        }
    }

    /// Argomenti nuovi del materiale, fuori dal programma dell'esame, su cui non si è ancora deciso.
    func newTopics(for exam: Exam, catalog: Catalog) -> [TopicContent] {
        guard let scope = exam.topicIds, let ids = newTopics?[exam.id] else { return [] }
        return (catalog.courses[exam.courseId]?.topics ?? []).filter {
            ids.contains($0.id) && !scope.contains($0.id) && !progress($0.id).excluded
        }
    }

    /// Aggiunge al programma dell'esame gli argomenti nuovi, oppure li lascia fuori.
    mutating func decideNewTopics(examId: String, add: Bool, catalog: Catalog) {
        if add, let i = exams.firstIndex(where: { $0.id == examId }), let scope = exams[i].topicIds {
            let wanted = Set(scope).union(newTopics(for: exams[i], catalog: catalog).map(\.id))
            let all = (catalog.courses[exams[i].courseId]?.topics ?? []).map(\.id)
            exams[i].topicIds = all.allSatisfy(wanted.contains) ? nil : all.filter(wanted.contains)
        }
        newTopics?[examId] = nil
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

// MARK: - Anticipare a oggi il lavoro dei prossimi giorni

/// Una quantità di lavoro che si può anticipare a oggi: le attività (l'ultima può essere una parte).
struct AdvanceOffer: Hashable, Identifiable {
    let day: String
    let tasks: [StudyTask]
    var minutes: Int { tasks.reduce(0) { $0 + $1.minutes } }
    var id: Int { minutes }
}

extension AppState {
    /// Si anticipano studio, esercizi, recuperi e ripassi. Quiz e simulazioni restano nel loro giorno, e un
    /// ripasso non ha senso il giorno stesso in cui l'argomento è stato studiato o ripassato.
    func canAdvance(_ t: StudyTask, today: String) -> Bool {
        guard t.day > today, !t.done, let id = t.topicId else { return false }
        switch t.kind {
        case .study, .practice, .recovery: return true
        case .review:
            let p = progress(id)
            guard p.lastReview != today && p.studiedOn != today else { return false }
            return !(dayPlan(today)?.tasks.contains {
                $0.kind != .practice && !$0.kind.isQuizLike && ($0.topicId == id || $0.topicIds?.contains(id) ?? false)
            } ?? false)
        default: return false
        }
    }

    /// Il primo giorno dopo oggi con del lavoro da anticipare: di solito domani. Non si va oltre un esame.
    func advanceable(today: String) -> AdvanceOffer? {
        guard dayPlan(today) != nil else { return nil }
        for p in plan where p.day > today && p.day <= Day.add(today, 7) {
            if p.tasks.contains(where: { $0.kind == .exam }) { return nil }
            let list = p.tasks.filter { canAdvance($0, today: today) }
            // prima lo studio e gli esercizi, poi i ripassi: farli un giorno prima serve meno
            if !list.isEmpty { return AdvanceOffer(day: p.day, tasks: list.filter { $0.kind != .review } + list.filter { $0.kind == .review }) }
        }
        return nil
    }

    /// Circa mezz'ora, un'ora, due ore, tutto: le scelte da mostrare, senza doppioni.
    func advanceOffers(today: String) -> [AdvanceOffer] {
        guard let all = advanceable(today: today) else { return [] }
        var out: [AdvanceOffer] = []
        for target in [30, 60, 120] {
            let o = all.part(target)
            if o.minutes > (out.last?.minutes ?? 0) && o.minutes < all.minutes { out.append(o) }
        }
        return out + [all]
    }

    /// Porta a oggi le attività scelte; il prossimo `replan` le toglie dal giorno da cui vengono.
    mutating func advance(_ offer: AdvanceOffer, today: String) {
        guard let i = plan.firstIndex(where: { $0.day == today }), let source = dayPlan(offer.day) else { return }
        for t in offer.tasks where source.tasks.contains(where: { $0.id == t.id }) && canAdvance(t, today: today) {
            if let j = plan[i].tasks.firstIndex(where: {
                !$0.done && $0.advancedFrom == offer.day && $0.kind == t.kind && $0.topicId == t.topicId && $0.id != focusSession?.taskId
            }) {
                plan[i].tasks[j].minutes += t.minutes       // un altro pezzo della stessa attività
                continue
            }
            var new = t
            new.day = today
            new.advancedFrom = offer.day
            var n = 1
            repeat {
                new.id = "\(today)|\(t.kind.rawValue)|\(t.topicId ?? "")|a\(n)"
                n += 1
            } while plan[i].tasks.contains { $0.id == new.id }
            plan[i].tasks.append(new)
        }
        plan[i].frozen = true
    }

    /// Rimette al suo giorno un'attività anticipata e non ancora fatta.
    mutating func putBack(_ id: String, today: String) {
        guard let i = plan.firstIndex(where: { $0.day == today }) else { return }
        plan[i].tasks.removeAll { $0.id == id && $0.advancedFrom != nil && !$0.done }
    }
}

extension AdvanceOffer {
    /// Circa `minutes` di lavoro, nell'ordine: l'ultima attività si divide, se non ne resta un pezzetto.
    func part(_ minutes: Int) -> AdvanceOffer {
        var left = minutes
        var out: [StudyTask] = []
        for t in tasks where left >= 15 {
            var new = t
            if t.kind == .review {
                guard t.minutes <= left + 10 else { continue }
            } else {
                new.minutes = min(t.minutes, max(left, 25))
                if t.minutes - new.minutes < 20 { new.minutes = t.minutes }
            }
            out.append(new)
            left -= new.minutes
        }
        return AdvanceOffer(day: day, tasks: out)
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
