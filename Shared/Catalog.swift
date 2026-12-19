import Foundation

/// Indici sui contenuti, più le durate effettive (stima o valore scelto dall'utente).
struct Catalog {
    let content: ContentBundle
    let courses: [String: CourseContent]
    let topics: [String: TopicContent]
    let topicCourse: [String: String]
    let questionsByTopic: [String: [QuestionContent]]
    let questions: [String: QuestionContent]
    let glossaryByCourse: [String: [GlossaryTerm]]
    let glossary: [String: GlossaryTerm]

    init(_ content: ContentBundle) {
        self.content = content
        var courses: [String: CourseContent] = [:]
        var topics: [String: TopicContent] = [:]
        var topicCourse: [String: String] = [:]
        var qbt: [String: [QuestionContent]] = [:]
        var qs: [String: QuestionContent] = [:]
        var gbc: [String: [GlossaryTerm]] = [:]
        var gl: [String: GlossaryTerm] = [:]
        for c in content.courses {
            courses[c.id] = c
            for t in c.topics {
                topics[t.id] = t
                topicCourse[t.id] = c.id
            }
            for q in c.questions {
                qbt[q.topicId, default: []].append(q)
                qs[q.id] = q
            }
            gbc[c.id] = c.glossary
            for g in c.glossary { gl[g.id] = g }
        }
        self.courses = courses
        self.topics = topics
        self.topicCourse = topicCourse
        self.questionsByTopic = qbt
        self.questions = qs
        self.glossaryByCourse = gbc
        self.glossary = gl
    }

    var orderedCourses: [CourseContent] { content.courses }

    func studyMinutes(_ t: TopicContent, _ p: TopicProgress) -> Int { max(10, p.studyOverride ?? t.studyMinutes) }
    func practiceMinutes(_ t: TopicContent, _ p: TopicProgress) -> Int { max(0, p.practiceOverride ?? t.practiceMinutes) }

    /// Argomenti del programma di un esame (esclusi quelli segnati come fuori programma), in ordine.
    func scope(of exam: Exam, state: AppState) -> [TopicContent] {
        guard let course = courses[exam.courseId] else { return [] }
        let ids = exam.topicIds.map(Set.init)
        return course.topics.filter { t in
            (ids == nil || ids!.contains(t.id)) && !state.progress(t.id).excluded
        }
    }

    func courseShort(_ id: String) -> String { courses[id]?.short ?? id.uppercased() }

    func meta() -> [String: CourseMeta] {
        var m: [String: CourseMeta] = [:]
        for c in content.courses {
            m[c.id] = CourseMeta(short: c.short, name: c.name, color: c.color, symbol: c.symbol)
        }
        return m
    }

    /// Cambia solo quando cambiano i dati che contano per il piano (argomenti, durate, collegamenti).
    var planSignature: String {
        let parts = content.courses.flatMap { c in
            c.topics.map { "\($0.id):\($0.studyMinutes):\($0.practiceMinutes):\($0.notesRef ?? "")" }
        }
        var h: UInt64 = 5381
        for b in parts.joined(separator: "|").utf8 { h = (h &* 33) &+ UInt64(b) }
        return String(h, radix: 16)
    }

    var signature: String {
        content.generatedAt + "|" + content.courses.map { "\($0.id):\($0.topics.count):\($0.questions.count)" }.joined(separator: ",")
    }
}
