import Foundation

/// Stima della preparazione: la frazione attesa del programma che sapresti in un dato giorno.
/// Ogni argomento pesa quanto il suo carico di lavoro; il suo contributo è la probabilità di
/// ricordarlo (modello della memoria), corretta dagli esercizi fatti e, quando ci sono, dalle
/// risposte reali ai quiz sulle sue domande.
struct ReadinessBreakdown: Hashable {
    var value: Double
    var coverage: Double
    var memory: Double
    var practice: Double
    var quizMastery: Double?
    var remainingMinutes: Int
    var weakest: [String]
}

enum ReadinessEngine {
    static func evaluate(exam: Exam, at day: String, catalog: Catalog, state: AppState, useCards: Bool = true) -> ReadinessBreakdown {
        let scope = catalog.scope(of: exam, state: state)
        let date = Day.date(day).addingTimeInterval(12 * 3600)
        var wSum = 0.0, cov = 0.0, mem = 0.0, val = 0.0
        var prac = 0.0, pracW = 0.0, quizNum = 0.0, quizDen = 0.0
        var remaining = 0
        var perTopic: [(String, Double)] = []
        for t in scope {
            let p = state.progress(t.id)
            let sm = catalog.studyMinutes(t, p)
            let pm = catalog.practiceMinutes(t, p)
            let w = Double(sm + pm)
            wSum += w
            let frac = p.isStudied ? 1.0 : min(1, Double(p.studyDone) / Double(max(1, sm)))
            cov += w * frac
            var r: Double
            if p.isStudied, let last = p.lastReview ?? p.studiedOn {
                r = Memory.retrievability(stability: max(0.3, p.stability), elapsedDays: Double(Day.offset(from: last, to: day)))
            } else {
                r = frac * 0.4
            }
            mem += w * r
            let pf = pm > 0 ? min(1, Double(p.practiceDone) / Double(pm)) : 1
            if pm > 0 {
                prac += Double(pm) * pf
                pracW += Double(pm)
            }
            var k = r * (0.8 + 0.2 * pf) * (p.isStudied ? Memory.consolidation(reviews: p.reviews) : 1)
            if useCards, let qs = catalog.questionsByTopic[t.id], !qs.isEmpty {
                let seen = qs.compactMap { state.cards[$0.id] }
                if !seen.isEmpty {
                    let cr = seen.map { Memory.cardRetrievability($0, at: date) }.reduce(0, +) / Double(seen.count)
                    let wq = 0.5 * Double(seen.count) / Double(qs.count)
                    k = (1 - wq) * k + wq * cr
                    quizNum += w * cr
                    quizDen += w
                }
            }
            val += w * k
            perTopic.append((t.id, k))
            remaining += (p.isStudied ? 0 : max(0, sm - p.studyDone)) + max(0, pm - p.practiceDone)
        }
        guard wSum > 0 else {
            return ReadinessBreakdown(value: 0, coverage: 0, memory: 0, practice: 0, quizMastery: nil, remainingMinutes: 0, weakest: [])
        }
        let weakest = perTopic.sorted { $0.1 < $1.1 }.prefix(5).map(\.0)
        return ReadinessBreakdown(
            value: val / wSum, coverage: cov / wSum, memory: mem / wSum,
            practice: pracW > 0 ? prac / pracW : 1,
            quizMastery: quizDen > 0 ? quizNum / quizDen : nil,
            remainingMinutes: remaining, weakest: weakest)
    }

    /// Media pesata (più peso ai recenti) dei quiz degli ultimi 21 giorni per un corso.
    static func recentQuizScore(course: String, state: AppState, now: Date = Date()) -> Double? {
        let recent = state.quizzes.filter { $0.courseId == course && now.timeIntervalSince($0.date) < 21 * 86_400 && $0.mode != "glossary" }
        guard !recent.isEmpty else { return nil }
        var num = 0.0, den = 0.0
        for q in recent {
            let age = now.timeIntervalSince(q.date) / 86_400
            let w = exp(-age / 7) * Double(max(1, q.total))
            num += w * q.score
            den += w
        }
        return den > 0 ? num / den : nil
    }

    static func status(projected: Double, target: Double, unplanned: Int) -> ReadinessStatus {
        if unplanned > 30 { return .behind }
        if projected >= target { return .onTrack }
        if projected >= target - 0.1 { return .atRisk }
        return .behind
    }
}
