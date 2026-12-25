import Foundation

/// Modifiche allo stato condivise tra app e widget (il widget segna le attività come fatte).
extension AppState {
    /// Segna un'attività come fatta o non fatta e aggiorna l'argomento collegato.
    /// - grade: per i ripassi, 1 = non ricordavo … 4 = facile (default 3)
    /// - confidence: per l'ultimo blocco di studio, 1…5 (default 3)
    mutating func setTask(_ id: String, day: String, done: Bool, grade: Int? = nil, confidence: Int? = nil) {
        guard let di = plan.firstIndex(where: { $0.day == day }),
              let ti = plan[di].tasks.firstIndex(where: { $0.id == id }) else { return }
        var task = plan[di].tasks[ti]
        guard task.kind != .exam, task.done != done else { return }
        let ids = task.topicIds ?? (task.topicId.map { [$0] } ?? [])
        if done {
            var undo: [String: TopicProgress] = [:]
            for tid in ids { undo[tid] = progress(tid) }
            for tid in ids {
                var p = progress(tid)
                switch task.kind {
                case .study, .recovery:
                    p.studyDone += task.minutes
                    if task.isFinalChunk && p.studiedOn == nil {
                        p.studiedOn = day
                        p.lastReview = day
                        if let c = confidence { p.confidence = c }
                        p.stability = Memory.initialTopicStability(confidence: confidence ?? 3)
                        if let c = confidence, c <= 2 { p.focus = true }
                    }
                case .practice:
                    p.practiceDone += task.minutes
                case .review, .finalReview:
                    if p.isStudied {
                        let last = p.lastReview ?? p.studiedOn ?? day
                        let elapsed = Double(max(0, Day.offset(from: last, to: day)))
                        p.stability = Memory.reviewed(stability: max(0.5, p.stability), elapsedDays: elapsed, grade: grade ?? 3)
                        p.lastReview = day
                        p.reviews += 1
                        if let g = grade {
                            if g == 1 { p.focus = true }
                            if g == 4 && p.focus && p.reviews >= 2 { p.focus = false }
                        }
                    }
                default:
                    break
                }
                topics[tid] = p
            }
            task.undo = undo.isEmpty ? nil : undo
            task.done = true
            task.doneAt = Date()
            task.grade = grade
        } else {
            if let undo = task.undo {
                for (k, v) in undo { topics[k] = v }
            }
            task.undo = nil
            task.done = false
            task.doneAt = nil
            task.grade = nil
        }
        plan[di].tasks[ti] = task
        plan[di].frozen = true
        if done { removeFromSource(task) }
    }

    /// Un'attività anticipata ma finita dopo mezzanotte: il giorno da cui viene è già cominciato e la
    /// contiene di nuovo, quindi si toglie da lì. (Per un giorno futuro ci pensa il pianificatore.)
    private mutating func removeFromSource(_ task: StudyTask) {
        guard let from = task.advancedFrom, let i = plan.firstIndex(where: { $0.day == from }), plan[i].frozen else { return }
        func group(_ k: TaskKind) -> TaskKind { k == .recovery ? .study : k }
        var left = task.minutes
        for j in plan[i].tasks.indices.reversed() where left > 0 {
            let t = plan[i].tasks[j]
            guard !t.done, t.topicId == task.topicId, group(t.kind) == group(task.kind) else { continue }
            let cut = min(left, t.minutes)
            left -= cut
            if t.minutes - cut < 10 { plan[i].tasks.remove(at: j) } else { plan[i].tasks[j].minutes -= cut }
        }
    }

    /// Aggiorna una scheda dopo una risposta (1 = non sapevo … 4 = facile).
    mutating func gradeCard(_ id: String, grade: Int, at date: Date = Date()) {
        if var c = cards[id] {
            let elapsed = date.timeIntervalSince(c.last) / 86_400
            if elapsed < 0.4 {
                // ripetuta nella stessa giornata: conta poco per la memoria a lungo termine
                c.stability = grade == 1 ? max(0.3, c.stability * 0.6) : max(c.stability, Memory.initialCardStability(grade: grade))
            } else {
                c.stability = Memory.reviewed(stability: c.stability, elapsedDays: elapsed, grade: grade)
            }
            c.reps += 1
            if grade == 1 { c.lapses += 1 }
            c.last = date
            c.lastGrade = grade
            cards[id] = c
        } else {
            cards[id] = CardState(stability: Memory.initialCardStability(grade: grade), last: date, reps: 1,
                                  lapses: grade == 1 ? 1 : 0, lastGrade: grade)
        }
    }

    /// Attività di oggi che il widget mostra: prima le non fatte, nell'ordine del piano.
    func widgetTasks(day: String) -> [StudyTask] {
        guard let p = dayPlan(day) else { return [] }
        return p.tasks.filter { $0.kind != .exam && !$0.done } + p.tasks.filter { $0.kind != .exam && $0.done }
    }
}
