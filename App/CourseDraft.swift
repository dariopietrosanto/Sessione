import Foundation

/// Una materia in modifica: creata a mano, costruita da Claude o già nella libreria.
struct CourseDraft {
    struct Topic: Identifiable, Hashable {
        var id: String
        var title: String
        var kind: String = "theory"
        var studyMinutes: Int = 60
        var practiceMinutes: Int = 0
        var pdfPath: String?
        var firstPage: Int?
        var lastPage: Int?
        var words: Int = 0
        var summary: String?
        var questions: [QuestionContent] = []
        /// L'argomento com'era nella libreria (per non perdere i campi che l'editor non mostra).
        var original: TopicContent?
    }

    var id: String
    var name: String
    var short: String
    var color: String
    var symbol: String
    var pdfs: [PDFRef] = []
    var topics: [Topic] = []
    var glossary: [GlossaryTerm] = []
    var warnings: [String] = []
    var original: CourseContent?

    static let kinds: [(String, String)] = [("theory", "Teoria"), ("exercises", "Esercizi"), ("lab", "Laboratorio"),
                                            ("project", "Progetto"), ("synthesis", "Sintesi")]
    static let palette = ["#F04A15", "#4F84FE", "#089868", "#C142BA", "#849644", "#A66CDC", "#BF5546", "#BD6F98"]
    static let symbols = ["book.closed", "function", "network", "lock.shield", "cpu", "atom", "chart.bar.xaxis",
                          "building.columns", "brain.head.profile", "globe.europe.africa", "hammer", "text.book.closed"]

    var totalStudy: Int { topics.reduce(0) { $0 + $1.studyMinutes } }
    var totalPractice: Int { topics.reduce(0) { $0 + $1.practiceMinutes } }
    var questionCount: Int { topics.reduce(0) { $0 + $1.questions.count } }

    // MARK: - Da e verso il formato della libreria

    static func empty(id: String, name: String, short: String, color: String, symbol: String) -> CourseDraft {
        CourseDraft(id: id, name: name, short: short, color: color, symbol: symbol)
    }

    init(id: String, name: String, short: String, color: String, symbol: String) {
        self.id = id
        self.name = name
        self.short = short
        self.color = color
        self.symbol = symbol
    }

    init(course c: CourseContent) {
        self.init(id: c.id, name: c.name, short: c.short, color: c.color, symbol: c.symbol)
        original = c
        pdfs = c.pdfs.map { PDFRef(title: $0.title, path: c.resolve($0.path)) }
        glossary = c.glossary
        let byTopic = Dictionary(grouping: c.questions, by: \.topicId)
        topics = c.topics.map { t in
            Topic(id: t.id, title: t.title, kind: t.kind, studyMinutes: t.studyMinutes, practiceMinutes: t.practiceMinutes,
                  pdfPath: t.pdfPath.map(c.resolve), firstPage: t.page, lastPage: nil, words: t.words, summary: nil,
                  questions: byTopic[t.id] ?? [], original: t)
        }
    }

    /// La materia restituita da Claude, controllata contro i PDF letti.
    init(claude obj: [String: Any], digests: [PDFDigest], id: String, name: String, short: String, color: String, symbol: String) {
        self.init(id: id, name: name, short: short, color: color, symbol: symbol)
        pdfs = digests.map { PDFRef(title: $0.title, path: $0.url.path) }
        func digest(_ file: String) -> PDFDigest? {
            let f = file.lowercased()
            return digests.first { $0.url.lastPathComponent.lowercased() == f || $0.textFile.lowercased() == f }
                ?? digests.first { f.contains($0.title.lowercased()) || $0.title.lowercased().contains(f) }
        }
        var used = Set<String>()
        for (i, t) in ((obj["topics"] as? [[String: Any]]) ?? []).enumerated() {
            let title = (t["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let kind = (t["kind"] as? String).flatMap { k in Self.kinds.contains { $0.0 == k } ? k : nil } ?? "theory"
            var topic = Topic(id: Self.uniqueId(id + "." + Self.slug(title), &used), title: title, kind: kind)
            if let file = t["file"] as? String, let d = digest(file) {
                let a = max(1, min(t["first_page"] as? Int ?? 1, d.pages))
                let b = max(a, min(t["last_page"] as? Int ?? a, d.pages))
                topic.pdfPath = d.url.path
                topic.firstPage = a
                topic.lastPage = b
                topic.words = d.words(from: a, to: b)
            } else {
                warnings.append("«\(title)»: Claude indica un documento che non c'è (\(t["file"] as? String ?? "?")).")
            }
            topic.studyMinutes = min(600, max(10, t["study_minutes"] as? Int ?? 60))
            topic.practiceMinutes = min(300, max(0, t["practice_minutes"] as? Int ?? 0))
            topic.summary = t["summary"] as? String
            let qs = (t["questions"] as? [[String: Any]]) ?? []
            topic.questions = qs.enumerated().compactMap { j, q in
                guard let text = q["q"] as? String, let a = q["a"] as? String, !text.isEmpty else { return nil }
                return QuestionContent(id: "\(topic.id)-q\(j + 1)-\(Self.hash(text))", topicId: topic.id, kind: "selfcheck",
                                       label: "Autoverifica", q: text, a: a)
            }
            _ = i
            topics.append(topic)
        }
        var seenTerms = Set<String>()
        glossary = ((obj["glossary"] as? [[String: Any]]) ?? []).compactMap { g in
            guard let term = (g["term"] as? String)?.trimmingCharacters(in: .whitespaces), !term.isEmpty,
                  let tr = g["translation"] as? String, !seenTerms.contains(term.lowercased()) else { return nil }
            seenTerms.insert(term.lowercased())
            return GlossaryTerm(id: "\(id)-g-\(Self.hash(term))", en: term, it: tr, note: g["note"] as? String ?? "")
        }
        warnings += (obj["warnings"] as? [String]) ?? []
    }

    /// Nel formato della libreria. Le domande e i campi degli argomenti già esistenti restano.
    func course() -> CourseContent {
        var used = Set<String>()
        let topicsOut: [TopicContent] = topics.enumerated().map { i, t in
            var tc = t.original ?? TopicContent(id: t.id, order: 0, number: 0, title: t.title, kind: t.kind, words: t.words,
                                                studyMinutes: t.studyMinutes, practiceMinutes: t.practiceMinutes, pdfTitle: "",
                                                questionCount: 0, pdf: nil)
            tc.id = Self.uniqueId(t.id, &used)
            tc.order = i + 1
            tc.number = i + 1
            tc.title = t.title
            tc.kind = t.kind
            tc.studyMinutes = t.studyMinutes
            tc.practiceMinutes = t.practiceMinutes
            tc.questionCount = t.questions.count
            if tc.words == 0 { tc.words = t.words }
            if let p = t.pdfPath {
                tc.pdfPath = p
                tc.page = t.firstPage
                let doc = pdfs.first { $0.path == p }?.title ?? (p as NSString).deletingPathExtension.components(separatedBy: "/").last ?? "PDF"
                if let a = t.firstPage {
                    let b = t.lastPage ?? a
                    tc.location = b > a ? "\(doc), pp. \(a)–\(b)" : "\(doc), p. \(a)"
                } else {
                    tc.location = doc
                }
            } else if t.original?.pdfPath != nil {
                tc.pdfPath = nil
                tc.page = nil
                tc.location = nil
            }
            return tc
        }
        let topicIds = Set(topicsOut.map(\.id))
        let questions = topics.flatMap(\.questions).filter { topicIds.contains($0.topicId) }
        let paths = pdfs.map(\.path) + topicsOut.compactMap(\.pdfPath)
        var c = original ?? CourseContent(id: id, name: name, short: short, color: color, symbol: symbol, pdfs: [], topics: [],
                                          questions: [], glossary: [], studyModified: nil)
        c.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.short = short.trimmingCharacters(in: .whitespacesAndNewlines)
        c.color = color
        c.symbol = symbol
        c.pdfs = pdfs
        c.topics = topicsOut
        c.questions = questions
        c.glossary = glossary
        if original == nil || c.baseDir == nil { c.baseDir = LibraryStore.commonDirectory(paths.filter { $0.hasPrefix("/") }) }
        return c
    }

    // MARK: - Identificatori

    static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let parts = folded.split { !$0.isLetter && !$0.isNumber }.prefix(5)
        let out = parts.joined(separator: "-")
        return out.isEmpty ? "argomento" : String(out.prefix(40))
    }

    static func uniqueId(_ base: String, _ used: inout Set<String>) -> String {
        var id = base
        var k = 2
        while used.contains(id) { id = "\(base)-\(k)"; k += 1 }
        used.insert(id)
        return id
    }

    /// Hash stabile (djb2) per gli id di domande e termini.
    static func hash(_ s: String) -> String {
        var h: UInt64 = 5381
        for b in s.utf8 { h = (h &* 33) &+ UInt64(b) }
        return String(h % 0xFFFFFFFF, radix: 16)
    }

    /// Sigla proposta dal nome: le iniziali delle parole importanti («Sistemi Distribuiti» → SD).
    static func suggestedShort(_ name: String) -> String {
        let skip: Set<String> = ["di", "e", "ed", "del", "dello", "della", "dell", "dei", "degli", "delle", "in", "nel", "nella", "con",
                                 "su", "il", "lo", "la", "l", "i", "gli", "le", "un", "una", "and", "of", "the", "for", "per", "a", "to", "on"]
        let words = name.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !skip.contains($0.lowercased()) }
        if words.count == 1 { return String(words[0].prefix(6)).capitalized }
        return String(words.prefix(4).compactMap(\.first)).uppercased()
    }
}
