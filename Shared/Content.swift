import Foundation

// Le materie: un pacchetto (questo formato, in JSON) contiene una o più materie con i loro argomenti,
// le domande di autoverifica, il glossario e i PDF. L'app unisce i pacchetti della libreria (Library.swift)
// in content.json, nel contenitore condiviso.

struct ContentBundle: Codable {
    var version: Int
    var generatedAt: String
    /// Cartella a cui si riferiscono i percorsi relativi dei PDF (se manca: la cartella del pacchetto).
    var repo: String?
    var courses: [CourseContent]
    var warnings: [String]?
    /// Nome del pacchetto, mostrato nelle impostazioni.
    var name: String? = nil
    /// File da cui il pacchetto è stato generato: se uno diventa più recente, il comando di
    /// aggiornamento della fonte collegata lo rigenera.
    var sources: [String]? = nil
    /// Indicazioni per Claude su come sono organizzati i materiali (metodo di studio, file da leggere).
    var assistantNotes: String? = nil

    static let empty = ContentBundle(version: 1, generatedAt: "", repo: nil, courses: [], warnings: [])
}

struct CourseContent: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var short: String
    var color: String
    var symbol: String
    var pdfs: [PDFRef]
    var topics: [TopicContent]
    var questions: [QuestionContent]
    var glossary: [GlossaryTerm]
    var studyModified: String?
    var notesPdf: String? = nil          // appunti completi (main.pdf rinominato)
    var baseDir: String? = nil           // cartella dei percorsi relativi (impostata dalla libreria)

    /// Percorso completo di un documento della materia.
    func resolve(_ path: String) -> String {
        if path.hasPrefix("/") { return path }
        if path.hasPrefix("~") { return (path as NSString).expandingTildeInPath }
        guard let base = baseDir, !base.isEmpty else { return path }
        return (base as NSString).appendingPathComponent(path)
    }
}

/// Parte degli appunti completi collegata a un argomento della guida.
struct NoteRef: Codable, Hashable {
    var file: String
    var chapter: Int?
    var title: String                    // segnalibro del PDF (capitolo o prima sezione)
    var chapterTitle: String
    var sections: [String]?
}

struct PDFRef: Codable, Hashable {
    var title: String
    var path: String
}

struct TopicContent: Codable, Identifiable, Hashable {
    var id: String
    var order: Int
    var number: Int
    var title: String
    var kind: String          // theory | exercises | synthesis | lab | project
    var words: Int
    var studyMinutes: Int
    var practiceMinutes: Int
    var pdfTitle: String
    var questionCount: Int
    var pdf: String?
    var notes: [NoteRef]? = nil          // dove studiarlo negli appunti completi
    var notesRef: String? = nil          // "cap. 3–4", "cap. 2 (in parte)"
    var guideMinutes: Int? = nil         // stima dalla sola guida (prima del collegamento)
    var notesWords: Int? = nil
    var location: String? = nil          // dove si studia, in parole: «Dispense, pp. 12–30»
    var pdfPath: String? = nil           // PDF dell'argomento (percorso come in `pdfs`), da aprire a `page`
    var page: Int? = nil                 // prima pagina dell'argomento nel PDF (1 = prima)

    var kindLabel: String {
        switch kind {
        case "exercises": return "Esercizi d'esame"
        case "synthesis": return "Sintesi"
        case "lab": return "Laboratorio"
        case "project": return "Progetto"
        default: return "Teoria"
        }
    }
}

struct QuestionContent: Codable, Identifiable, Hashable {
    var id: String
    var topicId: String
    var kind: String          // selfcheck | oral
    var label: String
    var q: String
    var a: String
}

struct GlossaryTerm: Codable, Identifiable, Hashable {
    var id: String
    var en: String
    var it: String
    var note: String
}
