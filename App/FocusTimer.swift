import AppKit
import Foundation
import UserNotifications

/// Cronometro di un'attività del piano. Copre **tutto** il tempo dell'attività (quello scritto
/// sulla scheda), diviso in blocchi di concentrazione con una pausa tra l'uno e l'altro:
/// 90 minuti con blocchi da 50 e pause da 10 diventano 50 · pausa 10 · 40.
/// Le pause non contano come studio. Se ci si ferma prima, il tempo fatto resta registrato
/// e la volta dopo si riparte dal tempo che manca.
@MainActor
final class FocusTimer: ObservableObject {
    enum Phase { case focus, rest }

    struct Segment: Equatable {
        var phase: Phase
        var seconds: TimeInterval
    }

    @Published private(set) var task: StudyTask?
    @Published private(set) var phase: Phase = .focus
    /// Tempo che manca alla fine del blocco (o della pausa) in corso.
    @Published private(set) var remaining: TimeInterval = 0
    /// Durata del blocco (o della pausa) in corso.
    @Published private(set) var total: TimeInterval = 0
    @Published private(set) var paused = false
    @Published private(set) var blockIndex = 0     // 1…blockCount
    @Published private(set) var blockCount = 0
    @Published var finishedTask: StudyTask?

    /// Minuti di studio cronometrati (attività, minuti): chiamata a fine blocco e allo stop.
    var onLog: ((StudyTask, Int) -> Void)?
    /// Chiamata a ogni inizio, pausa, ripresa, cambio di fase e fine (Full immersione, widget, notch).
    var onChange: (() -> Void)?
    private(set) var startedAt: Date?
    /// Vero per un attimo quando si passa da un blocco alla pausa o viceversa.
    private(set) var phaseJustChanged = false

    private var segments: [Segment] = []
    private var index = 0
    private var ticker: Timer?
    private var endDate: Date?
    private var accumulated: TimeInterval = 0
    private var lastTick: Date?

    var isRunning: Bool { task != nil }
    var progress: Double { total > 0 ? 1 - remaining / total : 0 }
    var endsAt: Date? { endDate }

    var remainingText: String { Self.clock(remaining) }

    /// Il numero da mostrare: durante lo studio, il tempo di studio che manca all'attività
    /// (parte dalla durata scritta sulla scheda); durante la pausa, quanto manca alla fine della pausa.
    var displayRemaining: TimeInterval { phase == .rest ? remaining : focusRemaining }
    var displayText: String { Self.clock(displayRemaining) }
    /// Istante in cui `displayRemaining` arriva a zero, per i conti alla rovescia di widget e notch.
    var displayEnd: Date { Date().addingTimeInterval(displayRemaining) }

    /// Studio che manca in questa sessione: il blocco in corso più quelli successivi (pause escluse).
    var focusRemaining: TimeInterval {
        let later = segments.dropFirst(index + 1).filter { $0.phase == .focus }.reduce(0) { $0 + $1.seconds }
        return later + (phase == .focus ? remaining : 0)
    }

    /// Studio previsto in questa sessione (pause escluse).
    var focusTotal: TimeInterval { segments.filter { $0.phase == .focus }.reduce(0) { $0 + $1.seconds } }

    /// La prossima fase, se c'è (per dire «poi pausa di 10 min»).
    var next: Segment? { index + 1 < segments.count ? segments[index + 1] : nil }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Divide `minutes` di studio in blocchi da `focus` minuti con pause da `rest`.
    /// Un avanzo sotto i 15 minuti si aggiunge all'ultimo blocco invece di farne uno minuscolo.
    static func plan(minutes: Int, focus: Int, rest: Int) -> [Segment] {
        let total = max(1, minutes), block = max(5, focus)
        if rest <= 0 { return [Segment(phase: .focus, seconds: TimeInterval(total * 60))] }   // senza pause: un blocco unico
        var blocks: [Int] = []
        var left = total
        while left > 0 {
            if left <= block || left - block < 15 {
                blocks.append(left)
                left = 0
            } else {
                blocks.append(block)
                left -= block
            }
        }
        var out: [Segment] = []
        for (i, b) in blocks.enumerated() {
            if i > 0 && rest > 0 { out.append(Segment(phase: .rest, seconds: TimeInterval(rest * 60))) }
            out.append(Segment(phase: .focus, seconds: TimeInterval(b * 60)))
        }
        return out
    }

    /// Descrizione breve dei blocchi: «50 min · pausa 10 · 40 min».
    static func describe(_ segments: [Segment]) -> String {
        segments.map { s in
            let m = Int((s.seconds / 60).rounded())
            return s.phase == .focus ? "\(m) min" : "pausa \(m)"
        }.joined(separator: " · ")
    }

    /// Avvia il cronometro per `minutes` di studio dell'attività.
    func start(_ task: StudyTask, minutes: Int, focus: Int, rest: Int) {
        start(task, segments: Self.plan(minutes: minutes, focus: focus, rest: rest))
    }

    func start(_ task: StudyTask, segments plan: [Segment]) {
        guard !plan.isEmpty else { return }
        stop(log: true)
        requestNotifications()
        self.task = task
        segments = plan
        blockCount = segments.filter { $0.phase == .focus }.count
        blockIndex = 0
        startedAt = Date()
        begin(0)
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        onChange?()
    }

    private func begin(_ i: Int) {
        index = i
        let s = segments[i]
        phase = s.phase
        if s.phase == .focus { blockIndex += 1 }
        total = s.seconds
        remaining = s.seconds
        endDate = Date().addingTimeInterval(s.seconds)
        paused = false
        lastTick = Date()
    }

    /// Titolo e riferimenti aggiornati dell'attività in corso (il materiale è cambiato): il tempo non cambia.
    func update(_ fresh: StudyTask) {
        if task?.id == fresh.id { task = fresh }
    }

    func togglePause() {
        guard isRunning else { return }
        if paused {
            endDate = Date().addingTimeInterval(remaining)
            lastTick = Date()
            paused = false
        } else {
            tick()
            paused = true
        }
        onChange?()
    }

    /// Salta la pausa e riparte subito col blocco successivo.
    func skipRest() {
        guard isRunning, phase == .rest else { return }
        advance(announce: false)
    }

    func stop(log: Bool = true) {
        let wasRunning = task != nil
        ticker?.invalidate()
        ticker = nil
        if log { flush() }
        accumulated = 0
        task = nil
        segments = []
        index = 0
        blockIndex = 0
        blockCount = 0
        phase = .focus
        endDate = nil
        startedAt = nil
        remaining = 0
        total = 0
        paused = false
        if wasRunning { onChange?() }
    }

    /// Registra i minuti interi accumulati e tiene da parte i secondi che avanzano.
    private func flush() {
        let minutes = Int(accumulated / 60)
        guard minutes > 0, let task else { return }
        accumulated -= Double(minutes * 60)
        onLog?(task, minutes)
    }

    private func tick() {
        guard let end = endDate, !paused else { return }
        let now = Date()
        if phase == .focus, let last = lastTick { accumulated += now.timeIntervalSince(last) }
        lastTick = now
        remaining = max(0, end.timeIntervalSince(now))
        if remaining <= 0 { advance(announce: true) }
    }

    /// Fine di un blocco o di una pausa: passa alla fase successiva, o chiude se era l'ultima.
    private func advance(announce: Bool) {
        if phase == .focus {
            accumulated = (accumulated / 60).rounded() * 60     // il blocco è finito: conta per intero
            flush()
        }
        guard index + 1 < segments.count else { complete(); return }
        begin(index + 1)
        phaseJustChanged = true
        onChange?()     // in pausa spegne Full immersione prima dell'avviso, che altrimenti verrebbe silenziato
        DispatchQueue.main.async { [weak self] in self?.phaseJustChanged = false }
        guard announce else { return }
        NSSound(named: "Glass")?.play()
        let minutes = Int((total / 60).rounded())
        if phase == .rest {
            let delay = FocusMode.enabled ? 2.5 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.notify(title: "Pausa di \(minutes) minuti", body: "Blocco \(self.blockIndex) di \(self.blockCount) fatto. Alzati, bevi, niente schermo.")
            }
        } else {
            notify(title: "Si riparte: blocco \(blockIndex) di \(blockCount)", body: "\(minutes) minuti" + (task.map { " · «\($0.title)»" } ?? ""))
        }
    }

    private func complete() {
        let t = task
        ticker?.invalidate()
        ticker = nil
        NSSound(named: "Glass")?.play()
        task = nil
        segments = []
        index = 0
        blockIndex = 0
        blockCount = 0
        phase = .focus
        accumulated = 0
        remaining = 0
        total = 0
        endDate = nil
        startedAt = nil
        onChange?()   // spegne Full immersione prima della notifica, che altrimenti verrebbe silenziata
        let body = t.map { "«\($0.title)»: segnala come fatta." } ?? ""
        DispatchQueue.main.asyncAfter(deadline: .now() + (FocusMode.enabled ? 2.5 : 0)) { [weak self] in
            self?.notify(title: "Tempo dell'attività completato", body: body)
        }
        finishedTask = t
    }

    private func requestNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
