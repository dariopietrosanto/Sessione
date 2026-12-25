import Foundation

// MARK: - Giorni come chiavi "yyyy-MM-dd" (fuso orario locale)

enum Day {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "it_IT")
        c.firstWeekday = 2
        c.timeZone = .current
        return c
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func key(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ key: String) -> Date { formatter.date(from: key) ?? calendar.startOfDay(for: Date()) }
    static var today: String { key(Date()) }

    static func add(_ key: String, _ days: Int) -> String {
        Day.key(calendar.date(byAdding: .day, value: days, to: date(key)) ?? date(key))
    }

    /// Giorni da `from` a `to` (positivo se `to` è dopo).
    static func offset(from: String, to: String) -> Int {
        calendar.dateComponents([.day], from: date(from), to: date(to)).day ?? 0
    }

    /// 0 = lunedì … 6 = domenica
    static func weekdayIndex(_ key: String) -> Int {
        let w = calendar.component(.weekday, from: date(key)) // 1 = domenica
        return (w + 5) % 7
    }

    static func long(_ key: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "EEEE d MMMM"
        return f.string(from: date(key)).capitalizedFirst
    }

    static func short(_ key: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "EEE d MMM"
        return f.string(from: date(key)).capitalizedFirst
    }

    static func dayMonth(_ key: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM"
        return f.string(from: date(key))
    }

    static func relative(_ key: String, from today: String = Day.today) -> String {
        let n = offset(from: today, to: key)
        switch n {
        case 0: return "oggi"
        case 1: return "domani"
        case -1: return "ieri"
        case let x where x > 1: return "tra \(x) giorni"
        default: return "\(-n) giorni fa"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

func formatMinutes(_ m: Int) -> String {
    if m <= 0 { return "0 min" }
    let h = m / 60, r = m % 60
    if h == 0 { return "\(r) min" }
    if r == 0 { return "\(h) h" }
    return "\(h) h \(r)"
}

// MARK: - Esami

struct Exam: Codable, Identifiable, Hashable {
    var id: String
    var courseId: String
    var title: String
    var day: String
    var active: Bool
    var confirmed: Bool
    var topicIds: [String]?     // nil = tutto il programma del corso
    var finalDays: Int
    var target: Double
    var done: Bool = false
    var grade: String?
}

// MARK: - Stato di ogni argomento

struct TopicProgress: Codable, Hashable {
    var studyDone: Int = 0            // minuti di primo studio completati
    var studiedOn: String?            // giorno in cui il primo studio è stato completato
    var practiceDone: Int = 0
    var stability: Double = 0         // stabilità della memoria (giorni)
    var lastReview: String?
    var reviews: Int = 0
    var confidence: Int = 0           // 1…5 (0 = non indicata)
    var focus: Bool = false
    var excluded: Bool = false        // non ancora spiegato / fuori programma
    var studyOverride: Int?
    var practiceOverride: Int?
    var note: String = ""

    var isStudied: Bool { studiedOn != nil }
}

// MARK: - Schede (domande e termini) con ripetizione dilazionata

struct CardState: Codable, Hashable {
    var stability: Double
    var last: Date
    var reps: Int
    var lapses: Int
    var lastGrade: Int
}

// MARK: - Piano

enum TaskKind: String, Codable, CaseIterable {
    case study, practice, review, quiz, diagnostic, mock, finalReview, recovery, exam

    var label: String {
        switch self {
        case .study: return "Studio"
        case .practice: return "Esercizi"
        case .review: return "Ripasso"
        case .quiz: return "Quiz"
        case .diagnostic: return "Test di preparazione"
        case .mock: return "Simulazione d'esame"
        case .finalReview: return "Ripasso finale"
        case .recovery: return "Recupero"
        case .exam: return "Esame"
        }
    }

    var symbol: String {
        switch self {
        case .study: return "book"
        case .practice: return "pencil.and.list.clipboard"
        case .review: return "arrow.triangle.2.circlepath"
        case .quiz: return "questionmark.bubble"
        case .diagnostic: return "gauge.with.dots.needle.67percent"
        case .mock: return "stopwatch"
        case .finalReview: return "flag.checkered"
        case .recovery: return "exclamationmark.arrow.circlepath"
        case .exam: return "graduationcap.fill"
        }
    }

    var isQuizLike: Bool { self == .quiz || self == .diagnostic || self == .mock }
}

struct StudyTask: Codable, Identifiable, Hashable {
    var id: String
    var day: String
    var courseId: String
    var kind: TaskKind
    var topicId: String?
    var topicIds: [String]? = nil
    var examId: String?
    var title: String
    var detail: String
    var minutes: Int
    var isFinalChunk: Bool = false
    var questionCount: Int? = nil
    var done: Bool = false
    var doneAt: Date? = nil
    var grade: Int? = nil
    var undo: [String: TopicProgress]? = nil
    var advancedFrom: String? = nil          // giorno da cui è stata anticipata a oggi
}

struct DayPlan: Codable, Hashable, Identifiable {
    var day: String
    var capacity: Int
    var tasks: [StudyTask]
    var frozen: Bool = false
    var note: String? = nil

    var id: String { day }
    var plannedMinutes: Int { tasks.filter { $0.kind != .exam }.reduce(0) { $0 + $1.minutes } }
    var doneMinutes: Int { tasks.filter { $0.done && $0.kind != .exam }.reduce(0) { $0 + $1.minutes } }
    var progress: Double {
        let p = plannedMinutes
        return p == 0 ? 0 : Double(doneMinutes) / Double(p)
    }
    var workTasks: [StudyTask] { tasks.filter { $0.kind != .exam } }
    /// Minuti anticipati a questo giorno da quelli dopo.
    var advancedMinutes: Int { tasks.filter { $0.advancedFrom != nil }.reduce(0) { $0 + $1.minutes } }
}

// MARK: - Risultati e preparazione

struct QuizRecord: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: Date
    var courseId: String
    var examId: String?
    var mode: String          // daily | diagnostic | mock | topic | glossary | free
    var total: Int
    var score: Double         // 0…1
    var coverage: Double?     // per i test di preparazione: copertura del programma
}

struct ReadinessSnapshot: Codable, Hashable, Identifiable {
    var examId: String
    var now: Double
    var projected: Double
    var coverage: Double
    var memory: Double
    var quiz: Double?
    var practice: Double
    var remainingMinutes: Int
    var unplannedMinutes: Int
    var status: ReadinessStatus

    var id: String { examId }
}

enum ReadinessStatus: String, Codable {
    case onTrack, atRisk, behind, done

    var label: String {
        switch self {
        case .onTrack: return "In linea"
        case .atRisk: return "Attenzione"
        case .behind: return "In ritardo"
        case .done: return "Sostenuto"
        }
    }
}

struct HistoryPoint: Codable, Hashable {
    var day: String
    var now: Double
    var projected: Double
}

struct FocusPoint: Codable, Hashable, Identifiable {
    var id = UUID()
    var courseId: String
    var text: String
    var done: Bool = false
}

struct CourseMeta: Codable, Hashable {
    var short: String
    var name: String
    var color: String
    var symbol: String
}

/// Blocco di concentrazione in corso, scritto dall'app perché il widget mostri il conto alla rovescia.
struct FocusSession: Codable, Hashable {
    var taskId: String
    var day: String
    var title: String
    var courseId: String
    var start: Date
    var end: Date
    var paused: Bool = false
    var rest: Bool? = nil            // è la pausa tra due blocchi
    var block: Int? = nil            // blocco in corso (1…blocks)
    var blocks: Int? = nil

    func isActive(at date: Date = Date()) -> Bool { paused || end > date }
}

extension StudyTask {
    /// Chiave stabile per il tempo cronometrato: non cambia se il piano di oggi viene rigenerato.
    var timerKey: String { "\(day)|\(kind.rawValue)|\(topicId ?? id)" }
}

extension AppState {
    /// Minuti già cronometrati su questa attività: quelli registrati per lo stesso argomento oggi,
    /// meno quelli «spesi» dai blocchi dello stesso argomento già segnati come fatti o che vengono prima.
    func timed(_ task: StudyTask) -> Int {
        let total = taskTimed?[task.timerKey] ?? 0
        guard total > 0 else { return 0 }
        let same = dayPlan(task.day)?.tasks.filter { $0.timerKey == task.timerKey } ?? []
        let at = same.firstIndex { $0.id == task.id } ?? 0
        let spent = same.enumerated().filter { i, t in t.id != task.id && (t.done || i < at) }.reduce(0) { $0 + $1.element.minutes }
        return max(0, total - spent)
    }
}

/// Link che il widget usa per comandare l'app (schema registrato nell'Info.plist dell'app).
enum SessioneURL {
    static let scheme = "sessione"
    static func start(taskId: String, day: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "focus"
        c.queryItems = [URLQueryItem(name: "task", value: taskId), URLQueryItem(name: "day", value: day)]
        return c.url!
    }
    static let stop = URL(string: "sessione://stop")!
    static let open = URL(string: "sessione://today")!
}

// MARK: - Disponibilità e preferenze

struct Availability: Codable, Hashable {
    var weekday: [Int]                       // minuti, 0 = lunedì … 6 = domenica
    var overrides: [String: Int]             // giorno -> minuti
    var notes: [String: String]              // giorno -> motivo

    func minutes(on day: String) -> Int {
        if let o = overrides[day] { return max(0, o) }
        return weekday[Day.weekdayIndex(day)]
    }
}

struct Preferences: Codable, Hashable {
    var repoPath: String                     // solo per i dati delle prime versioni (un unico repository)
    var quizSize: Int = 10
    var diagnosticSize: Int = 20
    var retentionTarget: Double = 0.85
    var maxCoursesPerDay: Int = 3
    var focusMinutes: Int = 50
    var breakMinutes: Int = 10
    var glossaryInQuiz: Bool = true
    var weeklyDiagnostic: Bool = true
}

// MARK: - Stato complessivo (condiviso tra app e widget)

struct AppState: Codable {
    var version: Int = 1
    var createdAt: Date = Date()
    var exams: [Exam]
    var availability: Availability
    var prefs: Preferences
    var topics: [String: TopicProgress] = [:]
    var cards: [String: CardState] = [:]
    var plan: [DayPlan] = []
    var planGeneratedAt: Date?
    var quizzes: [QuizRecord] = []
    var readiness: [ReadinessSnapshot] = []
    var history: [String: [HistoryPoint]] = [:]
    var focusPoints: [FocusPoint] = []
    var courseMeta: [String: CourseMeta] = [:]
    var timerLog: [String: Int] = [:]        // giorno -> minuti cronometrati
    var contentSignature: String?
    var focusSession: FocusSession?          // blocco di concentrazione in corso (per il widget)
    var taskTimed: [String: Int]?            // minuti cronometrati per attività (chiave: StudyTask.timerKey)
    var knownTopics: [String]?               // argomenti già visti nel materiale (per riconoscere quelli nuovi)
    var newTopics: [String: [String]]?       // esame con un programma scelto a mano -> argomenti nuovi da decidere

    func dayPlan(_ day: String) -> DayPlan? { plan.first { $0.day == day } }

    func progress(_ topicId: String) -> TopicProgress { topics[topicId] ?? TopicProgress() }

    var activeExams: [Exam] {
        exams.filter { $0.active && !$0.done }.sorted { $0.day < $1.day }
    }

    /// Giorni consecutivi (fino a ieri o oggi) con almeno un'attività completata.
    func streak(today: String = Day.today) -> Int {
        let doneDays = Set(plan.filter { $0.tasks.contains { $0.done } }.map(\.day))
        var n = 0
        var d = doneDays.contains(today) ? today : Day.add(today, -1)
        while doneDays.contains(d) {
            n += 1
            d = Day.add(d, -1)
        }
        return n
    }
}

extension AppState {
    /// Stato iniziale: nessun esame (si aggiungono dopo le materie) e una disponibilità media,
    /// modificabile in Impostazioni → Disponibilità.
    static func makeDefault() -> AppState {
        let availability = Availability(weekday: [180, 180, 180, 180, 180, 240, 120], overrides: [:], notes: [:])
        return AppState(exams: [], availability: availability, prefs: Preferences(repoPath: ""))
    }
}
