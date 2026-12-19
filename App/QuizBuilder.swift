import Foundation

enum QuizMode: String, Codable, Hashable {
    case daily, diagnostic, mock, topic, glossary, weak

    var title: String {
        switch self {
        case .daily: return "Quiz del giorno"
        case .diagnostic: return "Test di preparazione"
        case .mock: return "Simulazione d'esame"
        case .topic: return "Quiz sull'argomento"
        case .glossary: return "Lessico inglese–italiano"
        case .weak: return "Domande sbagliate"
        }
    }
}

struct QuizConfig: Identifiable, Hashable {
    var id = UUID()
    var courseId: String
    var mode: QuizMode
    var examId: String? = nil
    var topicId: String? = nil
    var size: Int = 10
    var taskId: String? = nil
    var taskDay: String? = nil
    var timed: Bool = false
}

struct QuizCard: Identifiable, Hashable {
    enum Kind: Hashable { case question, term }
    let id: String
    let kind: Kind
    let courseId: String
    let topicId: String?
    let label: String
    let prompt: String
    let answer: String
    let note: String?
}

/// Sceglie le domande: prima quelle in scadenza (ritenzione stimata più bassa), poi quelle nuove
/// degli argomenti studiati più di recente; i test di preparazione campionano in modo uniforme
/// tutti gli argomenti, le simulazioni tutto il programma.
@MainActor
struct QuizBuilder {
    let model: AppModel

    static func score(_ grade: Int) -> Double {
        switch grade {
        case 1: return 0
        case 2: return 0.5
        default: return 1
        }
    }

    func build(_ cfg: QuizConfig) -> [QuizCard] {
        guard let course = model.catalog.courses[cfg.courseId] else { return [] }
        let state = model.state
        let now = Date()
        var scope = Set(course.topics.map(\.id))
        if let eid = cfg.examId, let e = state.exams.first(where: { $0.id == eid }) {
            scope = Set(model.catalog.scope(of: e, state: state).map(\.id))
        }
        let studied = Set(scope.filter { state.progress($0).isStudied || state.progress($0).studyDone > 0 })
        let titles = Dictionary(uniqueKeysWithValues: course.topics.map { ($0.id, $0.title) })

        func card(_ q: QuestionContent) -> QuizCard {
            QuizCard(id: q.id, kind: .question, courseId: course.id, topicId: q.topicId,
                     label: "\(q.label) · \(titles[q.topicId] ?? "")", prompt: q.q, answer: q.a, note: nil)
        }
        func term(_ g: GlossaryTerm) -> QuizCard {
            QuizCard(id: g.id, kind: .term, courseId: course.id, topicId: nil, label: "Lessico",
                     prompt: "Che cosa significa **\(g.en)**? Traduci e spiega.", answer: "**\(g.it)**", note: g.note.isEmpty ? nil : g.note)
        }
        func r(_ id: String) -> Double? { state.cards[id].map { Memory.cardRetrievability($0, at: now) } }

        switch cfg.mode {
        case .topic:
            let qs = course.questions.filter { $0.topicId == cfg.topicId }
            return Array(qs.shuffled().prefix(max(cfg.size, qs.count)).map(card))

        case .glossary:
            let due = course.glossary.filter { (r($0.id) ?? 1) < 0.9 }.sorted { (r($0.id) ?? 1) < (r($1.id) ?? 1) }
            let fresh = course.glossary.filter { state.cards[$0.id] == nil }.shuffled()
            return Array((due + fresh).prefix(cfg.size).map(term))

        case .weak:
            let seen = course.questions.filter { state.cards[$0.id] != nil && scope.contains($0.topicId) }
            let sorted = seen.sorted {
                let a = state.cards[$0.id]!, b = state.cards[$1.id]!
                if a.lastGrade != b.lastGrade { return a.lastGrade < b.lastGrade }
                return (r($0.id) ?? 1) < (r($1.id) ?? 1)
            }
            return Array(sorted.prefix(cfg.size).map(card))

        case .mock:
            var pool = course.questions.filter { scope.contains($0.topicId) }.shuffled()
            pool = stratified(pool, size: cfg.size)
            return pool.map(card)

        case .diagnostic:
            let base = studied.count >= 2 ? studied : scope
            let pool = course.questions.filter { base.contains($0.topicId) }.shuffled()
            return stratified(pool, size: cfg.size).map(card)

        case .daily:
            let base = studied.isEmpty ? scope : studied
            let qs = course.questions.filter { base.contains($0.topicId) }
            let due = qs.filter { (r($0.id) ?? 1) < 0.9 }.sorted { (r($0.id) ?? 1) < (r($1.id) ?? 1) }
            let recentOrder: [String: String] = Dictionary(uniqueKeysWithValues: base.map {
                ($0, state.progress($0).lastReview ?? state.progress($0).studiedOn ?? "")
            })
            let fresh = qs.filter { state.cards[$0.id] == nil }.shuffled()
                .sorted { (recentOrder[$0.topicId] ?? "") > (recentOrder[$1.topicId] ?? "") }
            let rest = qs.filter { state.cards[$0.id] != nil && (r($0.id) ?? 1) >= 0.9 }.sorted { (r($0.id) ?? 1) < (r($1.id) ?? 1) }
            let nTerms = state.prefs.glossaryInQuiz ? max(1, cfg.size / 5) : 0
            var cards = Array((due + fresh + rest).prefix(cfg.size - nTerms).map(card))
            if nTerms > 0 {
                let gdue = course.glossary.filter { (r($0.id) ?? 1) < 0.9 }
                let gnew = course.glossary.filter { state.cards[$0.id] == nil }.shuffled()
                cards += (gdue + gnew).prefix(nTerms).map(term)
            }
            return cards
        }
    }

    /// Un giro sugli argomenti, una domanda per volta, finché non si raggiunge la dimensione.
    private func stratified(_ pool: [QuestionContent], size: Int) -> [QuestionContent] {
        var byTopic: [String: [QuestionContent]] = [:]
        for q in pool { byTopic[q.topicId, default: []].append(q) }
        var keys = byTopic.keys.shuffled()
        var out: [QuestionContent] = []
        while out.count < size && !keys.isEmpty {
            var next: [String] = []
            for k in keys where out.count < size {
                if var list = byTopic[k], !list.isEmpty {
                    out.append(list.removeFirst())
                    byTopic[k] = list
                    if !list.isEmpty { next.append(k) }
                }
            }
            keys = next
        }
        return out.shuffled()
    }
}
