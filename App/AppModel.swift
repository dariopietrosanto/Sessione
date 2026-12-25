import AppKit
import SwiftUI
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published var state: AppState
    @Published private(set) var content: ContentBundle
    @Published private(set) var library: Library
    @Published private(set) var catalog: Catalog
    @Published var refreshing = false
    @Published var banner: String?
    @Published var chatOpen = false
    @Published var pendingQuiz: QuizConfig?
    /// I comandi rapidi per il Non disturbare sono installati.
    @Published var focusReady = false
    let timer = FocusTimer()
    lazy var chat = ClaudeChat(model: self)

    private var lastWrite: Date?
    private var lastDay = Day.today
    private var poll: Timer?
    /// Data di modifica del content.json nel contenitore all'ultimo controllo.
    private var contentStamp: Date?
    /// Ultimo aggiornamento non riuscito di una fonte collegata (per non riprovare a ogni attivazione).
    private var lastFailedUpdate: [String: Date] = [:]

    init() {
        let saved = StateIO.load()
        var library = LibraryStore.migrateIfNeeded()
        if LibraryStore.refreshLinked(&library) {
            LibraryStore.save(library)
            LibraryStore.rebuild(library)
        }
        self.library = library
        let content = AppModel.loadContent()
        self.content = content
        self.catalog = Catalog(content)
        self.state = saved ?? AppState.makeDefault()
        state.courseMeta = catalog.meta()
        timer.onLog = { [weak self] task, minutes in self?.logTimer(task, minutes) }
        timer.onChange = { [weak self] in self?.timerChanged() }
        state.focusSession = nil
        replanIfContentChanged()
        startWatching()
        AtollBridge.shared.hide()          // toglie un'eventuale attività rimasta da una chiusura anomala
        refreshFocusReady()
        updateSources(silent: true)
    }

    var today: String { Day.today }
    var todayPlan: DayPlan? { state.dayPlan(today) }

    // MARK: - Contenuti

    static func loadContent() -> ContentBundle { ContentStore.load() }

    private func applyContent(_ c: ContentBundle) {
        let oldTopics = Set(catalog.topics.keys)
        content = c
        catalog = Catalog(c)
        state.courseMeta = catalog.meta()
        let added = catalog.orderedCourses.flatMap { course in
            course.topics.filter { !oldTopics.contains($0.id) }.map { "\(course.short): \($0.title)" }
        }
        if !oldTopics.isEmpty && !added.isEmpty {
            banner = "Nuovi argomenti: " + added.joined(separator: " · ") + "."
        }
        replanIfContentChanged()
    }

    /// Ricalcola il piano con i contenuti attuali; la giornata di oggi cambia solo se non è ancora iniziata.
    private func replanIfContentChanged() {
        state.replanAfterContentChange(catalog: catalog, today: today)
        if let t = timer.task, let fresh = state.dayPlan(t.day)?.tasks.first(where: { $0.id == t.id }), fresh.title != t.title {
            timer.update(fresh)
            state.focusSession?.title = fresh.title
        }
        save()
    }

    /// Argomenti nuovi da aggiungere (o no) al programma scelto a mano di un esame.
    func decideNewTopics(_ exam: Exam, add: Bool) {
        state.decideNewTopics(examId: exam.id, add: add, catalog: catalog)
        replan()
    }

    // MARK: - Libreria delle materie

    /// Salva la libreria, riscrive content.json e ricarica le materie (e il piano, se serve).
    private func commitLibrary(_ lib: Library) {
        library = lib
        LibraryStore.save(lib)
        LibraryStore.rebuild(lib)
        contentStamp = LibraryStore.modificationDate(SharedPaths.contentURL.path)
        applyContent(AppModel.loadContent())
    }

    /// C'è almeno una fonte collegata con un comando che la rigenera.
    var hasUpdatableSources: Bool {
        library.sources.contains { $0.isLinked && !($0.updateCommand ?? "").isEmpty }
    }

    /// Importa (copia nell'archivio) o collega un pacchetto di materie.
    func addPack(at url: URL, linked: Bool) {
        guard let bundle = LibraryStore.readPack(at: url) else {
            banner = "«\(url.lastPathComponent)» non è un pacchetto di materie di Sessione."
            return
        }
        guard !bundle.courses.isEmpty else {
            banner = "Il pacchetto «\(url.lastPathComponent)» non contiene materie."
            return
        }
        let hadCourses = !catalog.orderedCourses.isEmpty
        var lib = library
        let source = LibraryStore.add(bundle, from: url, linked: linked, to: &lib)
        commitLibrary(lib)
        let names = bundle.courses.map(\.name).joined(separator: ", ")
        banner = (linked ? "Collegato" : "Importato") + " «\(source.name)»: \(names)."
            + (hadCourses ? "" : " Ora aggiungi le date degli esami in Impostazioni → Esami, oppure dille a Claude.")
    }

    /// Toglie una fonte: le sue materie escono dal piano. Esami e progressi restano salvati e
    /// tornano se la fonte viene aggiunta di nuovo.
    func removeSource(_ id: String) {
        var lib = library
        lib.sources.removeAll { $0.id == id }
        commitLibrary(lib)
    }

    func setUpdateCommand(_ id: String, _ command: String) {
        guard let i = library.sources.firstIndex(where: { $0.id == id }) else { return }
        var lib = library
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        lib.sources[i].updateCommand = c.isEmpty ? nil : c
        library = lib
        LibraryStore.save(lib)
    }

    /// Codice nuovo per una materia, dalla sigla («SD» → «sd», poi «sd-2» se c'è già).
    func newCourseId(short: String) -> String {
        var used = Set(catalog.courses.keys).union(library.sources.flatMap { $0.bundle.courses.map(\.id) })
        return CourseDraft.uniqueId(CourseDraft.slug(short.isEmpty ? "materia" : short), &used)
    }

    /// La fonte importata che contiene una materia (quelle collegate si modificano nel loro file).
    func editableSource(for courseId: String) -> LibrarySource? {
        guard let s = library.sources.last(where: { $0.bundle.courses.contains { $0.id == courseId } }), !s.isLinked else { return nil }
        return s
    }

    /// Salva una materia creata o modificata nell'app: nuova = una fonte importata a sé.
    func saveCourse(_ course: CourseContent, sourceId: String?) {
        var lib = library
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let now = f.string(from: Date())
        let isNew: Bool
        if let sid = sourceId, let i = lib.sources.firstIndex(where: { $0.id == sid }) {
            if let j = lib.sources[i].bundle.courses.firstIndex(where: { $0.id == course.id }) {
                lib.sources[i].bundle.courses[j] = course
            } else {
                lib.sources[i].bundle.courses.append(course)
            }
            lib.sources[i].bundle.generatedAt = now
            if lib.sources[i].bundle.courses.count == 1 { lib.sources[i].name = course.name }
            isNew = false
        } else {
            let bundle = ContentBundle(version: 1, generatedAt: now, repo: nil, courses: [course], warnings: nil, name: course.name)
            lib.sources.append(LibrarySource(id: UUID().uuidString, name: course.name, kind: .imported, path: nil, updateCommand: nil,
                                             bundle: bundle, addedAt: Date(), fileModified: nil))
            isNew = true
        }
        let hadExam = state.exams.contains { $0.courseId == course.id }
        commitLibrary(lib)
        banner = isNew || !hadExam
            ? "«\(course.name)» è nella libreria: \(course.topics.count) argomenti, \(formatMinutes(course.topics.reduce(0) { $0 + $1.studyMinutes })) di studio. Ora aggiungi la data dell'esame in Impostazioni → Esami, oppure dilla a Claude."
            : "«\(course.name)» aggiornata."
    }

    func exportCourses(_ ids: Set<String>, name: String, to url: URL) throws {
        let courses = catalog.orderedCourses.filter { ids.contains($0.id) }
        try LibraryStore.write(LibraryStore.exportBundle(courses: courses, name: name), to: url)
    }

    /// Cartelle dei materiali delle materie che esistono su questo Mac (Claude le può leggere).
    var materialDirs: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for c in catalog.orderedCourses {
            guard let d = c.baseDir, !d.isEmpty, !seen.contains(d), FileManager.default.fileExists(atPath: d) else { continue }
            seen.insert(d)
            out.append(d)
        }
        return out
    }

    /// Rilegge i pacchetti collegati cambiati su disco e rigenera quelli con file d'origine più recenti.
    func checkSources() {
        var lib = library
        if LibraryStore.refreshLinked(&lib) { commitLibrary(lib) }
        updateSources(silent: true)
    }

    /// Esegue il comando delle fonti collegate: quelle con file d'origine più recenti del pacchetto,
    /// oppure tutte con `force`. Poi rilegge i pacchetti.
    func updateSources(force: Bool = false, only: String? = nil, silent: Bool = false) {
        guard !refreshing else { return }
        let now = Date()
        let candidates = (force ? library.sources.filter { $0.isLinked && !($0.updateCommand ?? "").isEmpty }
                                : LibraryStore.staleSources(library))
            .filter { only == nil || $0.id == only }
        let targets = candidates.filter { force || (lastFailedUpdate[$0.id].map { now.timeIntervalSince($0) > 600 } ?? true) }
        guard !targets.isEmpty else {
            if force { banner = "Nessuna materia collegata a un comando di aggiornamento." }
            return
        }
        refreshing = true
        let jobs = targets.map { ($0.id, $0.name, $0.updateCommand ?? "") }
        Task.detached {
            var results: [(id: String, name: String, ok: Bool, log: String)] = []
            for (id, name, command) in jobs {
                let (ok, log) = AppModel.runShell(command)
                results.append((id, name, ok, log))
            }
            let finished = results
            await MainActor.run {
                self.refreshing = false
                for r in finished where !r.ok { self.lastFailedUpdate[r.id] = Date() }
                var lib = self.library
                if LibraryStore.refreshLinked(&lib) { self.commitLibrary(lib) }
                let failed = finished.filter { !$0.ok }
                if !failed.isEmpty {
                    self.banner = failed.map { "Aggiornamento di «\($0.name)» non riuscito: \($0.log)" }.joined(separator: "\n")
                } else if !silent {
                    self.banner = "Materie aggiornate: " + finished.map { "«\($0.name)»" }.joined(separator: ", ") + "."
                }
            }
        }
    }

    /// Esegue un comando di aggiornamento scritto dall'utente nelle impostazioni.
    nonisolated static func runShell(_ command: String) -> (Bool, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", command]
        var env = ProcessInfo.processInfo.environment
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let log = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (p.terminationStatus == 0, log)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Persistenza e sincronizzazione col widget

    func save() {
        StateIO.save(state)
        lastWrite = StateIO.modificationDate
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func startWatching() {
        poll = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncFromDisk() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncFromDisk(); self?.checkSources(); self?.refreshFocusReady() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state.focusSession != nil else { return }
                self.timer.stop()
                AtollBridge.hideBlocking()
                FocusMode.turnOffNow()
                self.state.focusSession = nil
                StateIO.save(self.state)
            }
        }
    }

    // MARK: - Blocchi di concentrazione: Full immersione e widget

    private var timerChangePending = false

    private func timerChanged() {
        guard !timerChangePending else { return }
        timerChangePending = true
        // Raggruppa stop+start ravvicinati (cambio di attività) in un solo aggiornamento.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.timerChangePending = false
            if let t = self.timer.task {
                let end = self.timer.displayEnd
                let rest = self.timer.phase == .rest
                self.state.focusSession = FocusSession(taskId: t.id, day: t.day, title: t.title, courseId: t.courseId,
                                                       start: self.timer.startedAt ?? Date(), end: end, paused: self.timer.paused,
                                                       rest: rest, block: self.timer.blockIndex, blocks: self.timer.blockCount)
                FocusMode.set(!rest)        // in pausa le notifiche tornano
                AtollBridge.shared.show(self.atollInfo(for: t, end: end, paused: self.timer.paused))
            } else {
                self.state.focusSession = nil
                FocusMode.set(false)
                AtollBridge.shared.hide()
            }
            self.save()
        }
    }

    func atollInfo(for t: StudyTask, end: Date, paused: Bool) -> AtollBridge.Info {
        let minutes = Int((timer.total / 60).rounded())
        let rest = timer.phase == .rest
        let left = formatMinutes(Int((timer.focusRemaining / 60).rounded(.up)))
        let pause = timer.next.map { _ in " · pausa tra \(minutes) min" } ?? ""
        let detail = rest ? "Pausa di \(minutes) min, poi restano \(left)"
                          : "\(t.kind.label) · \(left)\(timer.phaseJustChanged || timer.blockIndex > 1 ? " rimasti" : "")\(pause)"
        return AtollBridge.Info(title: rest ? "Pausa" : t.title, courseShort: state.short(t.courseId),
                                colorHex: state.courseMeta[t.courseId]?.color ?? "#888888",
                                detail: detail, end: end, paused: paused, announce: timer.phaseJustChanged)
    }

    // MARK: - Cronometro dell'attività

    /// Minuti di studio che mancano per un'attività: quelli della scheda meno quelli già cronometrati.
    /// Se è già tutta fatta, un blocco in più.
    func timerMinutes(for task: StudyTask) -> Int {
        let left = task.minutes - state.timed(task)
        return left >= 5 ? left : min(max(task.minutes, 10), state.prefs.focusMinutes)
    }

    /// Come verrà diviso il tempo: «50 min · pausa 10 · 40 min» (nil se è un blocco solo).
    func timerPlanText(for task: StudyTask) -> String? {
        let plan = FocusTimer.plan(minutes: timerMinutes(for: task), focus: state.prefs.focusMinutes, rest: state.prefs.breakMinutes)
        return plan.count > 1 ? FocusTimer.describe(plan) : nil
    }

    func startTimer(_ task: StudyTask) {
        timer.start(task, minutes: timerMinutes(for: task), focus: state.prefs.focusMinutes, rest: state.prefs.breakMinutes)
    }

    func refreshFocusReady() {
        Task { @MainActor in self.focusReady = await FocusMode.refresh() }
    }

    /// Link dal widget: sessione://focus?task=…&day=… avvia il blocco (o il quiz), sessione://stop lo ferma.
    func handle(url: URL) {
        guard url.scheme == SessioneURL.scheme else { return }
        switch url.host {
        case "focus":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let id = items.first { $0.name == "task" }?.value
            let day = items.first { $0.name == "day" }?.value ?? today
            guard let task = state.dayPlan(day)?.tasks.first(where: { $0.id == id }), !task.done else { return }
            if task.kind.isQuizLike {
                pendingQuiz = task.quizConfig()
            } else if timer.task?.id != task.id {
                startTimer(task)
            }
        case "stop":
            timer.stop()
        default:
            break
        }
    }

    /// Ricarica lo stato se il widget l'ha modificato, e ripianifica al cambio di giorno.
    func syncFromDisk(force: Bool = false) {
        // Pacchetti collegati riscritti da fuori (per esempio da uno script sui propri appunti).
        var lib = library
        if LibraryStore.refreshLinked(&lib) { commitLibrary(lib) }
        // Contenuti rigenerati da fuori (estrattore lanciato da Claude o dal server MCP):
        // ricaricali prima di ripianificare, altrimenti il piano verrebbe ricalcolato e
        // salvato con il catalogo vecchio, senza gli argomenti nuovi.
        let contentDate = (try? FileManager.default.attributesOfItem(atPath: SharedPaths.contentURL.path))?[.modificationDate] as? Date
        if let d = contentDate, d != contentStamp {
            contentStamp = d
            let fresh = AppModel.loadContent()
            if fresh.generatedAt != content.generatedAt { applyContent(fresh) }
        }
        if let m = StateIO.modificationDate, let w = lastWrite, force ? m > w : m > w.addingTimeInterval(0.5), let s = StateIO.load() {
            state = s
            state.courseMeta = catalog.meta()
            lastWrite = m
            replan()
            return
        }
        if Day.today != lastDay {
            lastDay = Day.today
            replan()
        }
    }

    // MARK: - Pianificazione

    /// Ricalcola il piano da oggi in poi (vedi `AppState.replan`).
    func replan(force: Bool = false) {
        state.replan(catalog: catalog, today: today, force: force)
        save()
    }

    func readiness(_ examId: String) -> ReadinessSnapshot? { state.snapshot(examId) }

    func breakdown(_ exam: Exam) -> ReadinessBreakdown {
        ReadinessEngine.evaluate(exam: exam, at: today, catalog: catalog, state: state)
    }

    // MARK: - Attività

    func setTask(_ task: StudyTask, done: Bool, grade: Int? = nil, confidence: Int? = nil) {
        if done {
            // «Fatto» chiude anche il cronometro dell'attività (il tempo fatto resta registrato)
            if let running = timer.task, running.id == task.id || running.timerKey == task.timerKey {
                timer.stop()
            }
        }
        state.setTask(task.id, day: task.day, done: done, grade: grade, confidence: confidence)
        replan()
    }

    /// Porta a oggi del lavoro dei prossimi giorni: quel giorno avrà altrettanto tempo in meno.
    func advance(_ offer: AdvanceOffer) {
        state.advance(offer, today: today)
        replan()
    }

    /// Rimette al suo giorno un'attività anticipata.
    func putBack(_ task: StudyTask) {
        if timer.task?.id == task.id { timer.stop() }
        state.putBack(task.id, today: today)
        replan()
    }

    /// «domani», oppure «dom 27 dic».
    func dayName(_ day: String) -> String {
        Day.offset(from: today, to: day) == 1 ? "domani" : Day.short(day).lowercased()
    }

    /// L'attività è ancora da fare nel piano (per non chiedere di nuovo la valutazione).
    func isPending(_ task: StudyTask) -> Bool {
        state.dayPlan(task.day)?.tasks.contains { ($0.id == task.id || $0.timerKey == task.timerKey) && !$0.done } ?? false
    }

    func logTimer(_ task: StudyTask, _ minutes: Int) {
        guard minutes > 0 else { return }
        state.timerLog[today, default: 0] += minutes
        var timed = (state.taskTimed ?? [:]).filter { $0.key >= Day.add(today, -2) }   // le chiavi iniziano col giorno
        timed[task.timerKey, default: 0] += minutes
        state.taskTimed = timed
        save()
    }

    // MARK: - Argomenti

    func updateTopic(_ id: String, replanAfter: Bool = true, _ change: (inout TopicProgress) -> Void) {
        var p = state.progress(id)
        change(&p)
        state.topics[id] = p
        if replanAfter { replan() } else { save() }
    }

    /// Segna un argomento come già studiato (prima di usare l'app), con la chiarezza percepita.
    func markStudied(_ id: String, confidence: Int, daysAgo: Int = 3) {
        state.markStudied(id, catalog: catalog, today: today, confidence: confidence, daysAgo: daysAgo)
        replan()
    }

    func resetTopic(_ id: String) {
        state.resetTopic(id)
        replan()
    }

    func topicRetention(_ id: String) -> Double? {
        let p = state.progress(id)
        guard p.isStudied, let last = p.lastReview ?? p.studiedOn else { return nil }
        return Memory.retrievability(stability: max(0.3, p.stability), elapsedDays: Double(Day.offset(from: last, to: today)))
    }

    func nextReviewDay(_ id: String) -> String? {
        let p = state.progress(id)
        guard p.isStudied, let last = p.lastReview ?? p.studiedOn else { return nil }
        let target = p.focus ? min(0.95, state.prefs.retentionTarget + 0.05) : state.prefs.retentionTarget
        let days = Int(Memory.interval(stability: max(0.3, p.stability), target: target).rounded(.down))
        return Day.add(last, max(1, days))
    }

    func nextExam(course: String) -> Exam? {
        state.activeExams.first { $0.courseId == course && $0.day >= today }
    }

    func course(_ id: String) -> CourseContent? { catalog.courses[id] }

    // MARK: - Esami e impostazioni

    func updateExam(_ exam: Exam) {
        if let i = state.exams.firstIndex(where: { $0.id == exam.id }) {
            if state.exams[i].topicIds != exam.topicIds { state.newTopics?[exam.id] = nil }   // programma appena scelto
            state.exams[i] = exam
        } else { state.exams.append(exam) }
        replan()
    }

    func deleteExam(_ id: String) {
        state.exams.removeAll { $0.id == id }
        state.newTopics?[id] = nil
        replan()
    }

    // MARK: - Quiz

    func cardRetention(_ id: String) -> Double? {
        state.cards[id].map { Memory.cardRetrievability($0, at: Date()) }
    }

    func dueCount(course: String) -> Int {
        guard let c = catalog.courses[course] else { return 0 }
        let now = Date()
        let qs = c.questions.filter { state.cards[$0.id].map { Memory.cardRetrievability($0, at: now) < 0.9 } ?? false }
        let gs = c.glossary.filter { state.cards[$0.id].map { Memory.cardRetrievability($0, at: now) < 0.9 } ?? false }
        return qs.count + gs.count
    }

    func buildQuiz(_ cfg: QuizConfig) -> [QuizCard] {
        QuizBuilder(model: self).build(cfg)
    }

    func finishQuiz(_ cfg: QuizConfig, answers: [(QuizCard, Int)]) -> [String] {
        guard !answers.isEmpty else { return [] }
        let score = answers.map { QuizBuilder.score($0.1) }.reduce(0, +) / Double(answers.count)
        var coverage: Double?
        if cfg.mode == .diagnostic || cfg.mode == .mock, let eid = cfg.examId, let e = state.exams.first(where: { $0.id == eid }) {
            coverage = breakdown(e).coverage
        }
        state.quizzes.append(QuizRecord(date: Date(), courseId: cfg.courseId, examId: cfg.examId, mode: cfg.mode.rawValue,
                                        total: answers.count, score: score, coverage: coverage))
        // Effetto sugli argomenti: rispondere è richiamo attivo, quindi conta come ripasso leggero;
        // un argomento con risposte molto scarse diventa "focus".
        var byTopic: [String: [Int]] = [:]
        for (card, g) in answers { if let t = card.topicId { byTopic[t, default: []].append(g) } }
        var weak: [String] = []
        for (tid, grades) in byTopic where grades.count >= 2 {
            let mean = Double(grades.reduce(0, +)) / Double(grades.count)
            var p = state.progress(tid)
            if p.isStudied && mean >= 2.5 && (p.lastReview ?? "") < today {
                let elapsed = Double(Day.offset(from: p.lastReview ?? p.studiedOn ?? today, to: today))
                p.stability = Memory.reviewed(stability: max(0.5, p.stability), elapsedDays: elapsed, grade: 2)
                p.lastReview = today
            }
            if mean < 2.0 && grades.count >= 3 {
                p.focus = true
                weak.append(tid)
            }
            state.topics[tid] = p
        }
        if let tid = cfg.taskId, let day = cfg.taskDay {
            state.setTask(tid, day: day, done: true)
        }
        replan()
        return weak
    }
}
