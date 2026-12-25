import Foundation

/// Pianificatore: simula giorno per giorno, da oggi all'ultimo esame attivo, lo stato di ogni
/// argomento (quanto è stato studiato, quanto lo ricordi) e distribuisce il tempo disponibile.
///
/// Regole, in ordine di priorità per ogni giorno:
/// 1. Giorno d'esame: segnaposto dell'esame e solo un quarto del tempo per il resto.
/// 2. Finestra finale (gli ultimi `finalDays` giorni prima di un esame): recupero di ciò che manca,
///    simulazione d'esame il primo giorno, ripasso finale di tutti gli argomenti (prima i più deboli
///    alla data dell'esame), giorno prima leggero.
/// 3. Ripassi dilazionati: un argomento torna quando la ritenzione stimata scende sotto la soglia
///    (più alta per gli argomenti segnati "focus"). Massimo ~35% della giornata.
/// 4. Quiz quotidiani di richiamo attivo (al massimo due corsi; la domenica test di preparazione).
/// 5. Studio nuovo ed esercizi: ogni esame è un "flusso" di lavoro con una scadenza (inizio della
///    finestra finale). Il tempo va ai flussi in proporzione al ritmo richiesto
///    (lavoro rimasto / tempo disponibile fino alla scadenza), al massimo N corsi al giorno,
///    blocchi di almeno 45 minuti. Così il corso più urgente avanza di più, ma tutti avanzano
///    (studio intercalato), e se resti indietro il piano si ricalcola da solo.
///
/// Lavoro anticipato a oggi (`StudyTask.advancedFrom`): si aggiunge alla giornata di oggi e si toglie
/// da quella da cui viene, che per il resto si ripartisce come se quel lavoro ci fosse ancora. Se a fine
/// giornata non è stato fatto, il giorno d'origine riprende tutto il suo tempo.
struct Scheduler {
    let catalog: Catalog
    let state: AppState
    let today: String

    struct Projection: Hashable {
        var readiness: Double
        var unplannedMinutes: Int
    }

    struct Result {
        var days: [DayPlan]
        var projections: [String: Projection]
    }

    struct SimTopic {
        let id: String
        let courseId: String
        let title: String
        let number: Int
        let order: Int
        let studyTotal: Int
        let practiceTotal: Int
        var studyDone: Int
        var practiceDone: Int
        var studied: Bool
        var stability: Double
        var last: Int?
        var studiedDay: Int?
        var focus: Bool
        var questions: Int
        var reviews: Int
        var notesRef: String? = nil
        var place: String? = nil             // «Dispense, pp. 12–30» (materie create nell'app)

        var studyRemaining: Int { studied ? 0 : max(0, studyTotal - studyDone) }
        var practiceRemaining: Int { max(0, practiceTotal - practiceDone) }
        var remaining: Int { studyRemaining + practiceRemaining }

        func r(_ d: Int) -> Double {
            guard studied else { return Double(min(studyDone, studyTotal)) / Double(max(1, studyTotal)) * 0.4 }
            guard let last else { return 1 }
            return Memory.retrievability(stability: stability, elapsedDays: Double(d - last))
        }

        var reviewMinutes: Int { Scheduler.round5(Double(studyTotal) * 0.2, 15, 40) }
        var finalReviewMinutes: Int { Scheduler.round5(Double(studyTotal) * 0.25, 20, 50) }
    }

    struct ExamInfo {
        let exam: Exam
        let offset: Int
        let scope: [String]
        var deadline: Int { offset - exam.finalDays - 1 }
        var windowStart: Int { offset - exam.finalDays }
    }

    struct Stream {
        let exam: ExamInfo
        let topicIds: [String]
    }

    /// Minuti di un giorno già portati avanti nei giorni prima.
    struct Advanced {
        var total = 0
        var review = 0
        var recovery: [String: Int] = [:]    // esame -> minuti
        var study: [String: Int] = [:]       // esame -> minuti di studio ed esercizi
        var topics: Set<String> = []         // argomenti studiati in anticipo

        mutating func add(_ t: StudyTask) {
            total += t.minutes
            if let id = t.topicId, t.kind == .study || t.kind == .recovery { topics.insert(id) }
            switch t.kind {
            case .review: review += t.minutes
            case .recovery: recovery[t.examId ?? "", default: 0] += t.minutes
            default: study[t.examId ?? "", default: 0] += t.minutes
            }
        }
    }

    static func round5(_ x: Double, _ lo: Int, _ hi: Int) -> Int {
        let v = Int((x / 5).rounded()) * 5
        return min(hi, max(lo, v))
    }

    // MARK: -

    func run(existingToday: DayPlan?, regenerateToday: Bool) -> Result {
        var topics: [String: SimTopic] = [:]
        for c in catalog.orderedCourses {
            for t in c.topics {
                let p = state.progress(t.id)
                if p.excluded { continue }
                var last: Int?
                if let l = p.lastReview ?? p.studiedOn { last = Day.offset(from: today, to: l) }
                topics[t.id] = SimTopic(
                    id: t.id, courseId: c.id, title: t.title, number: t.number, order: t.order,
                    studyTotal: catalog.studyMinutes(t, p), practiceTotal: catalog.practiceMinutes(t, p),
                    studyDone: p.studyDone, practiceDone: p.practiceDone, studied: p.isStudied,
                    stability: p.stability > 0 ? p.stability : 2.5, last: last,
                    studiedDay: p.studiedOn.map { Day.offset(from: today, to: $0) },
                    focus: p.focus, questions: catalog.questionsByTopic[t.id]?.count ?? 0, reviews: p.reviews,
                    notesRef: t.notesRef, place: t.location)
            }
        }

        let exams: [ExamInfo] = state.activeExams.compactMap { e in
            let off = Day.offset(from: today, to: e.day)
            guard off >= 0 else { return nil }
            let scope = catalog.scope(of: e, state: state).map(\.id).filter { topics[$0] != nil }
            return ExamInfo(exam: e, offset: off, scope: scope)
        }.sorted { $0.offset < $1.offset }

        guard let horizon = exams.map(\.offset).max() else {
            return Result(days: existingToday.map { [$0] } ?? [], projections: [:])
        }

        var covered: [String: Set<String>] = [:]
        var streams: [Stream] = []
        for e in exams {
            let c = e.exam.courseId
            let ids = e.scope.filter { !(covered[c]?.contains($0) ?? false) }
            covered[c, default: []].formUnion(ids)
            streams.append(Stream(exam: e, topicIds: ids))
        }

        // argomento -> offset degli esami che lo includono
        var topicExams: [String: [Int]] = [:]
        for e in exams { for id in e.scope { topicExams[id, default: []].append(e.offset) } }

        // Attività di oggi che restano: tutte, oppure (se si rigenera) quelle fatte e quelle anticipate.
        let keptToday: [StudyTask] = (existingToday?.tasks ?? []).filter { t in
            !regenerateToday || t.done || (t.advancedFrom != nil && t.topicId.map { topics[$0] != nil } ?? false)
        }
        // Dal giorno d'origine si toglie solo ciò che è stato fatto, o che oggi è ancora in programma.
        var advanced: [String: Advanced] = [:]
        for p in state.plan where p.day < today {
            for t in p.tasks where t.done { if let from = t.advancedFrom { advanced[from, default: Advanced()].add(t) } }
        }
        for t in keptToday { if let from = t.advancedFrom { advanced[from, default: Advanced()].add(t) } }

        let hours: [Int] = (0...horizon).map { state.availability.minutes(on: Day.add(today, $0)) }
        let caps: [Int] = (0...horizon).map { max(0, hours[$0] - (advanced[Day.add(today, $0)]?.total ?? 0)) }
        let target = state.prefs.retentionTarget
        let maxCourses = max(1, state.prefs.maxCoursesPerDay)
        let quizSize = max(4, state.prefs.quizSize)
        let diagSize = max(8, state.prefs.diagnosticSize)
        var finalReviewed: [String: Set<String>] = [:]
        var credits: [String: Double] = [:]
        var days: [DayPlan] = []
        var projections: [String: Projection] = [:]

        func meta(_ c: String) -> String { catalog.courseShort(c) }

        func apply(_ task: StudyTask, day d: Int) {
            let ids = task.topicIds ?? (task.topicId.map { [$0] } ?? [])
            for id in ids {
                guard var t = topics[id] else { continue }
                switch task.kind {
                case .study, .recovery:
                    t.studyDone += task.minutes
                    if !t.studied && t.studyDone >= t.studyTotal - 5 {
                        t.studied = true
                        t.stability = Memory.initialTopicStability(confidence: 3)
                        t.last = d
                        t.studiedDay = d
                    }
                case .practice:
                    t.practiceDone += task.minutes
                case .review, .finalReview:
                    if t.studied {
                        t.stability = Memory.reviewed(stability: t.stability, elapsedDays: Double(d - (t.last ?? d)), grade: 3)
                        t.last = d
                        t.reviews += 1
                    }
                default:
                    break
                }
                topics[id] = t
            }
        }

        func projection(for e: ExamInfo, at d: Int) -> Projection {
            var wSum = 0.0, val = 0.0
            var unplanned = 0
            for id in e.scope {
                guard let t = topics[id] else { continue }
                let w = Double(t.studyTotal + t.practiceTotal)
                let pf = t.practiceTotal > 0 ? min(1, Double(t.practiceDone) / Double(t.practiceTotal)) : 1
                wSum += w
                val += w * t.r(d) * (0.8 + 0.2 * pf) * Memory.consolidation(reviews: t.reviews)
                unplanned += t.studyRemaining
            }
            return Projection(readiness: wSum > 0 ? val / wSum : 0, unplannedMinutes: unplanned)
        }

        /// Testo di un blocco di studio e se è l'ultimo dell'argomento.
        func studyText(_ t: SimTopic, minutes m: Int, kind: TaskKind) -> (detail: String, final: Bool) {
            let before = Double(t.studyDone) / Double(max(1, t.studyTotal))
            let after = min(1, Double(t.studyDone + m) / Double(max(1, t.studyTotal)))
            let final = t.studyDone + m >= t.studyTotal - 5
            let detail: String
            if let ref = t.notesRef {
                // primo studio sugli appunti completi, chiusura sulla guida con l'autoverifica
                let guide = "guida cap. \(t.number) e autoverifica"
                if before == 0 && final {
                    detail = "Appunti completi \(ref), poi \(guide)"
                } else if final {
                    detail = "Ultimo blocco: finisci gli appunti (\(ref)), poi \(guide) · \(Int(before * 100))% → 100%"
                } else {
                    detail = "Appunti completi \(ref) · avanzamento \(Int(before * 100))% → \(Int(after * 100))%"
                }
            } else if before == 0 && final {
                detail = t.place.map { "\($0) · argomento intero" } ?? "Cap. \(t.number) · capitolo intero"
            } else {
                detail = "\(t.place ?? "Cap. \(t.number)") · avanzamento \(Int(before * 100))% → \(Int(after * 100))%"
            }
            return (kind == .recovery ? "Da completare prima dell'esame · " + detail : detail, final)
        }
        func practiceText(_ t: SimTopic) -> String {
            let kindText = t.questions > 0 ? "esercizi del capitolo e domande di autoverifica a voce" : "esercizi e applicazione pratica"
            return "\(t.place ?? "Guida cap. \(t.number)") · \(kindText)"
        }
        func reviewPlace(_ t: SimTopic) -> String { t.place.map { "ripassa \($0)" } ?? "rileggi la guida (cap. \(t.number))" }

        /// Un'attività di oggi ancora da fare, con titolo e riferimenti presi dal materiale attuale:
        /// l'attività e i suoi minuti non cambiano.
        func refreshed(_ task: StudyTask) -> StudyTask {
            guard let id = task.topicId, let t = topics[id] else { return task }
            var new = task
            new.title = t.title
            switch task.kind {
            case .study, .recovery:
                if !t.studied { (new.detail, new.isFinalChunk) = studyText(t, minutes: task.minutes, kind: task.kind) }
            case .practice:
                new.detail = practiceText(t)
            case .review:
                // la ritenzione resta quella stimata quando il ripasso è stato messo in programma
                if let r = task.detail.range(of: "(?<= · )(rileggi la guida|ripassa ).*(?=, poi rispondi)", options: .regularExpression) {
                    new.detail.replaceSubrange(r, with: reviewPlace(t))
                }
            default:
                break
            }
            return new
        }

        for d in 0...horizon {
            let dayKey = Day.add(today, d)
            var tasks: [StudyTask] = []
            var cap = caps[d]
            var kept: [StudyTask] = []      // oggi, quando si rigenera: le attività di oggi già fatte
            let ahead = advanced[dayKey] ?? Advanced()      // di questo giorno, già portato avanti
            var counter = 0
            var used = Set<String>()

            for e in exams where e.offset == d {
                projections[e.exam.id] = projection(for: e, at: d)
            }

            if d == 0, let ex = existingToday, !regenerateToday {
                var same = ex
                for i in same.tasks.indices where !same.tasks[i].done {
                    same.tasks[i] = refreshed(same.tasks[i])
                    apply(same.tasks[i], day: 0)
                }
                same.capacity = caps[0] + same.advancedMinutes
                same.note = state.availability.notes[dayKey]
                days.append(same)
                continue
            }
            if d == 0, let ex = existingToday {
                tasks = keptToday
                for i in tasks.indices where !tasks[i].done {       // anticipate e ancora da fare
                    tasks[i] = refreshed(tasks[i])
                    apply(tasks[i], day: 0)
                }
                // il lavoro anticipato è in più: non toglie tempo né corsi a quello di oggi
                kept = tasks.filter { $0.advancedFrom == nil }
                cap = max(0, cap - kept.reduce(0) { $0 + $1.minutes })
                for t in kept where t.kind == .finalReview {
                    if let eid = t.examId { finalReviewed[eid, default: []].formUnion(t.topicIds ?? t.topicId.map { [$0] } ?? []) }
                }
                counter = 100
                used = Set(keptToday.map(\.id))     // i nuovi id non devono ripetere quelli delle attività tenute
            }

            func add(_ t: StudyTask) {
                tasks.append(t)
                apply(t, day: d)
                if t.kind != .exam { cap = max(0, cap - t.minutes) }
            }
            func newId(_ kind: TaskKind, _ ref: String) -> String {
                var id: String
                repeat {
                    counter += 1
                    id = "\(dayKey)|\(kind.rawValue)|\(ref)|\(counter)"
                } while used.contains(id)
                used.insert(id)
                return id
            }
            func studyTask(_ t: SimTopic, minutes m: Int, kind: TaskKind, examId: String?) -> StudyTask {
                let text = studyText(t, minutes: m, kind: kind)
                return StudyTask(id: newId(kind, t.id), day: dayKey, courseId: t.courseId, kind: kind, topicId: t.id,
                                 examId: examId, title: t.title, detail: text.detail, minutes: m, isFinalChunk: text.final)
            }

            // 1. Esami del giorno
            let todaysExams = exams.filter { $0.offset == d }
            for e in todaysExams {
                add(StudyTask(id: newId(.exam, e.exam.id), day: dayKey, courseId: e.exam.courseId, kind: .exam,
                              examId: e.exam.id, title: "\(meta(e.exam.courseId)) — \(e.exam.title)",
                              detail: e.exam.confirmed ? "In bocca al lupo!" : "Data da confermare", minutes: 0))
            }
            if !todaysExams.isEmpty { cap = max(0, caps[d] / 4 - kept.reduce(0) { $0 + $1.minutes }) }

            // 2. Finestra finale
            let windows = exams.filter { d >= $0.windowStart && d < $0.offset }
            if let fw = windows.first, cap > 0 {
                let eid = fw.exam.id
                let whole = cap + ahead.total
                var share = min(cap, (whole <= 120 ? whole : Int(Double(whole) * 0.75)) - ahead.recovery[eid, default: 0])
                let k = fw.offset - d
                let unfinished = fw.scope.compactMap { topics[$0] }.filter { $0.studyRemaining > 0 }.sorted { $0.order < $1.order }
                for t in unfinished where share >= 20 {
                    let m = min(t.studyRemaining, share)
                    add(studyTask(t, minutes: m, kind: .recovery, examId: eid))
                    share -= m
                }
                func alreadyDone(_ kind: TaskKind) -> Int { kept.filter { $0.kind == kind && $0.examId == eid }.count }
                if k == fw.exam.finalDays && share >= 60 && fw.exam.finalDays >= 2 && alreadyDone(.mock) == 0 {
                    let m = min(120, max(60, share / 2))
                    add(StudyTask(id: newId(.mock, eid), day: dayKey, courseId: fw.exam.courseId, kind: .mock, examId: eid,
                                  title: "Simulazione \(meta(fw.exam.courseId)) — \(fw.exam.title)",
                                  detail: "\(diagSize) domande a tempo su tutto il programma, in condizioni d'esame",
                                  minutes: m, questionCount: diagSize))
                    share -= m
                }
                var candidates = fw.scope.compactMap { topics[$0] }
                    .filter { $0.studied && !(finalReviewed[eid]?.contains($0.id) ?? false) }
                    .sorted { $0.r(fw.offset) < $1.r(fw.offset) }
                if k == 1 || fw.exam.finalDays == 1 {
                    // giorno prima: ripasso leggero di tutto ciò che resta, più un quiz breve
                    if !candidates.isEmpty && share >= 20 {
                        let m = min(share - (share >= 45 ? 15 : 0), max(20, candidates.count * 10))
                        let ids = candidates.map(\.id)
                        add(StudyTask(id: newId(.finalReview, eid), day: dayKey, courseId: fw.exam.courseId, kind: .finalReview,
                                      topicIds: ids, examId: eid, title: "Ripasso finale leggero \(meta(fw.exam.courseId))",
                                      detail: "Definizioni, formule e trabocchetti di \(ids.count) argomenti: niente di nuovo",
                                      minutes: m))
                        finalReviewed[eid, default: []].formUnion(ids)
                        share -= m
                    }
                    if share >= 10 && alreadyDone(.quiz) == 0 {
                        let m = min(share, 15)
                        add(StudyTask(id: newId(.quiz, eid), day: dayKey, courseId: fw.exam.courseId, kind: .quiz, examId: eid,
                                      title: "Quiz finale \(meta(fw.exam.courseId))", detail: "Domande più sbagliate finora",
                                      minutes: m, questionCount: quizSize))
                    }
                } else {
                    let daysLeft = max(1, k - 1)
                    let reviewed = alreadyDone(.finalReview)
                    let perDay = Int(ceil(Double(candidates.count + reviewed) / Double(daysLeft))) - reviewed
                    var n = 0
                    while n < perDay, !candidates.isEmpty, share >= 20 {
                        let t = candidates.removeFirst()
                        let m = min(share, t.finalReviewMinutes)
                        add(StudyTask(id: newId(.finalReview, t.id), day: dayKey, courseId: t.courseId, kind: .finalReview,
                                      topicId: t.id, examId: eid, title: t.title,
                                      detail: "Ripasso finale · ritenzione stimata all'esame \(Int(t.r(fw.offset) * 100))%",
                                      minutes: m))
                        finalReviewed[eid, default: []].insert(t.id)
                        share -= m
                        n += 1
                    }
                }
            }

            // 3. Ripassi dilazionati
            if cap > 0 {
                var budget = Int(Double(caps[d] + ahead.total) * 0.35) - ahead.review - kept.filter { $0.kind == .review }.reduce(0) { $0 + $1.minutes }
                func nearest(_ id: String) -> Int? { topicExams[id]?.filter { $0 > d }.min() }
                let due = topics.values.filter { t in
                    guard t.studied, t.last != d, nearest(t.id) != nil else { return false }
                    let threshold = t.focus ? min(0.95, target + 0.05) : target
                    return t.r(d) < threshold
                }.sorted { a, b in
                    let na = nearest(a.id) ?? 9999, nb = nearest(b.id) ?? 9999
                    return na != nb ? na < nb : a.r(d) < b.r(d)
                }
                for t in due {
                    let m = t.reviewMinutes
                    guard m <= budget, m <= cap else { continue }
                    let r = t.r(d)
                    add(StudyTask(id: newId(.review, t.id), day: dayKey, courseId: t.courseId, kind: .review, topicId: t.id,
                                  title: t.title,
                                  detail: (t.focus ? "Focus · " : "") + "Ritenzione stimata \(Int(r * 100))% · \(reviewPlace(t)), poi rispondi senza guardare",
                                  minutes: m))
                    budget -= m
                }
            }

            // 4. Quiz quotidiani e test di preparazione
            // Lo studio anticipato non toglie i quiz del giorno: si decide come se il suo tempo ci fosse ancora.
            let slack = max(0, min(hours[d], cap + ahead.study.values.reduce(0, +)) - cap)
            if cap + slack >= 15 {
                let isSunday = Day.weekdayIndex(dayKey) == 6
                var quizCourses: [String] = []
                var added = kept.filter { $0.kind.isQuizLike }.count
                let maxQuiz = cap + slack >= 90 ? 2 : 1
                for e in exams where e.offset > d {
                    guard added < maxQuiz else { break }
                    let c = e.exam.courseId
                    if quizCourses.contains(c) || tasks.contains(where: { $0.courseId == c && $0.kind.isQuizLike }) { continue }
                    let studiedWithQ = e.scope.compactMap { topics[$0] }.filter { $0.studied && $0.questions > 0 }
                    if studiedWithQ.isEmpty { continue }
                    quizCourses.append(c)
                    if windows.contains(where: { $0.exam.courseId == c }) { continue }
                    added += 1
                    if isSunday && state.prefs.weeklyDiagnostic && studiedWithQ.count >= 2 && cap + slack >= 30 {
                        add(StudyTask(id: newId(.diagnostic, c), day: dayKey, courseId: c, kind: .diagnostic, examId: e.exam.id,
                                      title: "Test di preparazione \(meta(c))",
                                      detail: "\(diagSize) domande su tutto ciò che hai studiato: misura la preparazione reale",
                                      minutes: 30, questionCount: diagSize))
                    } else {
                        let m = max(10, Int((Double(quizSize) * 1.5).rounded()))
                        add(StudyTask(id: newId(.quiz, c), day: dayKey, courseId: c, kind: .quiz, examId: e.exam.id,
                                      title: "Quiz \(meta(c))",
                                      detail: "\(quizSize) domande di richiamo attivo, prima quelle in scadenza",
                                      minutes: m, questionCount: quizSize))
                    }
                }
            }

            // 5. Studio nuovo ed esercizi (quote proporzionali all'urgenza, con crediti che si
            //    accumulano: un corso con poca urgenza riceve blocchi pieni a giorni alterni invece
            //    di frammenti quotidiani troppo brevi). Si riparte la giornata intera, compreso ciò che è
            //    stato anticipato, e poi lo si toglie: gli altri corsi tengono la loro parte.
            let moved = ahead.study.filter { eid, _ in streams.contains { $0.exam.exam.id == eid && $0.exam.offset > d } }
            let pool = cap + moved.values.reduce(0, +)
            if pool >= 30 && cap >= (moved.isEmpty ? 30 : 15) {
                func remaining(_ s: Stream) -> Int { s.topicIds.compactMap { topics[$0] }.reduce(0) { $0 + $1.remaining } }
                var cands: [(stream: Stream, rate: Double, rem: Int)] = []
                for s in streams where s.exam.offset > d {
                    let rem = remaining(s) + moved[s.exam.exam.id, default: 0]
                    guard rem > 0 else { continue }
                    let dl = s.exam.deadline
                    let rate: Double
                    if dl < d {
                        rate = 100 + Double(rem)
                    } else {
                        let avail = caps[d...min(dl, horizon)].reduce(0, +) + ahead.total
                        rate = Double(rem) / Double(max(60, avail))
                    }
                    cands.append((s, rate, rem))
                }
                cands.sort { $0.rate > $1.rate }
                var chosen: [(stream: Stream, rate: Double, rem: Int)] = []
                var courses = Set(tasks.filter { $0.kind == .recovery || $0.kind == .finalReview || $0.kind == .mock }.map(\.courseId))
                courses.formUnion(kept.filter { $0.kind == .study || $0.kind == .practice }.map(\.courseId))
                for c in cands {
                    let cid = c.stream.exam.exam.courseId
                    if !courses.contains(cid) && courses.count >= maxCourses { continue }
                    courses.insert(cid)
                    chosen.append(c)
                }
                let total = chosen.reduce(0) { $0 + $1.rate }
                for c in chosen { credits[c.stream.exam.exam.id, default: 0] += Double(pool) * c.rate / max(total, 0.0001) }
                var alloc: [String: Int] = [:]
                var left = pool
                for (i, c) in chosen.enumerated() {
                    guard left >= 30 else { break }
                    let eid = c.stream.exam.exam.id
                    let minBlock = min(45, c.rem)
                    let share = Double(pool) * c.rate / max(total, 0.0001)
                    // il flusso più urgente riceve sempre almeno la sua quota di oggi;
                    // gli altri ricevono i crediti accumulati quando bastano per un blocco pieno
                    let want = i == 0 ? max(share, credits[eid, default: 0], Double(minBlock)) : credits[eid, default: 0]
                    let a = chosen.count == 1 ? min(left, c.rem) : min(Int(want), left, c.rem)
                    if a < minBlock { continue }
                    alloc[eid] = a
                    left -= a
                }
                // tempo ancora libero: ai flussi più urgenti (in prestito sui crediti futuri)
                for c in chosen where left >= 30 {
                    let eid = c.stream.exam.exam.id
                    let room = c.rem - alloc[eid, default: 0]
                    guard room > 0 else { continue }
                    let g = min(room, left)
                    if alloc[eid] == nil && g < min(45, c.rem) { continue }
                    alloc[eid, default: 0] += g
                    left -= g
                }
                if !moved.isEmpty {
                    for (eid, m) in moved {
                        alloc[eid] = max(0, alloc[eid, default: 0] - m)
                        credits[eid, default: 0] -= Double(m)
                    }
                    var over = alloc.values.reduce(0, +) - cap
                    for c in chosen.reversed() where over > 0 {
                        let eid = c.stream.exam.exam.id
                        let cut = min(over, alloc[eid, default: 0])
                        alloc[eid, default: 0] -= cut
                        over -= cut
                    }
                }
                for c in chosen {
                    let eid = c.stream.exam.exam.id
                    guard var left = alloc[eid], left >= 15 else { continue }
                    var used = 0
                    for id in c.stream.topicIds {
                        guard left >= 15, let t0 = topics[id] else { continue }
                        if t0.studyRemaining > 0 {
                            var m = min(left, t0.studyRemaining)
                            if t0.studyRemaining - m < 20 { m = t0.studyRemaining }
                            if m < 25 && m < t0.studyRemaining { break }
                            add(studyTask(t0, minutes: m, kind: .study, examId: eid))
                            left -= m
                            used += m
                        }
                        guard let t1 = topics[id] else { continue }
                        // gli esercizi vengono dal giorno dopo lo studio (per ciò che è stato anticipato,
                        // dal giorno dopo quello in cui era previsto)
                        if t1.studied && t1.practiceRemaining > 0 && t1.studiedDay != d && !ahead.topics.contains(id) && left >= 15 {
                            var m = min(left, t1.practiceRemaining)
                            if t1.practiceRemaining - m < 15 { m = t1.practiceRemaining }
                            add(StudyTask(id: newId(.practice, id), day: dayKey, courseId: t1.courseId, kind: .practice, topicId: id,
                                          examId: eid, title: t1.title, detail: practiceText(t1), minutes: m))
                            left -= m
                            used += m
                        }
                    }
                    credits[eid, default: 0] -= Double(used)
                }
            }

            // 6. Tempo avanzato: fino a due ripassi mirati dei punti più deboli dell'esame più vicino
            var extra = 0
            while extra < 2, cap >= 30, let next = exams.first(where: { $0.offset > d }) {
                let reviewedToday = Set(tasks.compactMap(\.topicId))
                guard let weak = next.scope.compactMap({ topics[$0] }).filter({ $0.studied && !reviewedToday.contains($0.id) })
                    .min(by: { $0.r(d) < $1.r(d) }), weak.r(d) < 0.97 else { break }
                let m = min(cap, weak.reviewMinutes)
                add(StudyTask(id: newId(.review, weak.id), day: dayKey, courseId: weak.courseId, kind: .review, topicId: weak.id,
                              title: weak.title, detail: "Ripasso mirato · punto più debole per \(meta(next.exam.courseId)) (\(Int(weak.r(d) * 100))%)",
                              minutes: m))
                extra += 1
            }

            let order: [TaskKind: Int] = [.exam: 0, .mock: 1, .recovery: 2, .finalReview: 3, .review: 4, .study: 5, .practice: 6, .quiz: 7, .diagnostic: 8]
            if !(d == 0 && existingToday != nil) {
                tasks.sort { (order[$0.kind] ?? 9) < (order[$1.kind] ?? 9) }
            }
            var plan = DayPlan(day: dayKey, capacity: caps[d], tasks: tasks, frozen: d == 0,
                               note: state.availability.notes[dayKey])
            plan.capacity += plan.advancedMinutes
            days.append(plan)
        }
        return Result(days: days, projections: projections)
    }
}
