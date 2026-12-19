import Foundation

/// Una fonte di materie della libreria: un pacchetto (file JSON nel formato di `ContentBundle`).
/// - importato: il contenuto è copiato nell'archivio dell'app;
/// - collegato: un file su disco che l'app rilegge quando cambia, per esempio generato da uno script
///   a partire dai propri appunti. Il comando di aggiornamento è facoltativo e lo imposta solo
///   l'utente, mai il pacchetto: l'app lo esegue quando uno dei file d'origine è più recente.
struct LibrarySource: Codable, Identifiable {
    enum Kind: String, Codable { case imported, linked }

    var id: String
    var name: String
    var kind: Kind
    /// Collegato: il file del pacchetto. Importato: il file da cui è stato importato (informativo).
    var path: String?
    /// Comando di shell (zsh) che rigenera il pacchetto collegato.
    var updateCommand: String?
    /// Importato: il contenuto. Collegato: l'ultima versione letta, che resta in uso se il file
    /// sparisce o non è valido, così il piano non perde materie.
    var bundle: ContentBundle
    var addedAt: Date
    /// Data di modifica del file collegato all'ultima lettura.
    var fileModified: Date?

    var isLinked: Bool { kind == .linked }
}

struct Library: Codable {
    var version: Int = 1
    var sources: [LibrarySource] = []

    var isEmpty: Bool { sources.allSatisfy { $0.bundle.courses.isEmpty } }
}

/// Libreria delle materie in `library.json`; l'unione delle fonti va in `content.json`, l'unico file
/// che leggono app, widget e server MCP.
enum LibraryStore {
    static var url: URL { SharedPaths.container.appendingPathComponent("library.json") }

    /// Dove l'app propone di salvare i pacchetti generati dagli script.
    static var packsDirectory: URL {
        let dir = SharedPaths.supportDirectory.appendingPathComponent("Pacchetti", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load() -> Library? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? StateIO.decoder.decode(Library.self, from: d)
    }

    static func save(_ lib: Library) {
        guard let d = try? StateIO.encoder.encode(lib) else { return }
        try? d.write(to: url, options: .atomic)
    }

    /// Legge un pacchetto. nil se il file non c'è o non è nel formato di Sessione.
    static func readPack(at url: URL) -> ContentBundle? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ContentBundle.self, from: d)
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    // MARK: - Unione delle fonti

    /// Unisce le fonti nell'ordine della libreria. Se due fonti hanno una materia con lo stesso id,
    /// vale quella aggiunta per ultima.
    static func merged(_ lib: Library) -> ContentBundle {
        var seen = Set<String>()
        var warnings: [String] = []
        var picked: [Int: [CourseContent]] = [:]
        for (i, s) in lib.sources.enumerated().reversed() {
            let base = s.bundle.repo ?? s.path.map { ($0 as NSString).deletingLastPathComponent }
            var courses: [CourseContent] = []
            for var c in s.bundle.courses {
                if seen.contains(c.id) {
                    warnings.append("«\(c.name)» di «\(s.name)» non è usata: c'è una materia con lo stesso codice in una fonte aggiunta dopo.")
                    continue
                }
                seen.insert(c.id)
                if c.baseDir == nil { c.baseDir = base }
                courses.append(c)
            }
            picked[i] = courses
        }
        let courses = lib.sources.indices.flatMap { picked[$0] ?? [] }
        warnings = lib.sources.flatMap { $0.bundle.warnings ?? [] } + warnings
        let notes = lib.sources.compactMap(\.bundle.assistantNotes).filter { !$0.isEmpty }
        return ContentBundle(version: 1, generatedAt: stamp(), repo: nil, courses: courses, warnings: warnings,
                             name: nil, sources: nil, assistantNotes: notes.isEmpty ? nil : notes.joined(separator: "\n\n"))
    }

    /// Riscrive content.json dalla libreria.
    static func rebuild(_ lib: Library) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let d = try? enc.encode(merged(lib)) else { return }
        try? d.write(to: SharedPaths.contentURL, options: .atomic)
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    // MARK: - Fonti collegate

    /// Rilegge i pacchetti collegati modificati su disco. true se qualcosa è cambiato.
    /// Un file che non si legge, o che non ha più nessuna materia, lascia in uso l'ultima versione buona.
    static func refreshLinked(_ lib: inout Library) -> Bool {
        var changed = false
        for i in lib.sources.indices where lib.sources[i].isLinked {
            guard let path = lib.sources[i].path, let m = modificationDate(path), m != lib.sources[i].fileModified else { continue }
            guard let b = readPack(at: URL(fileURLWithPath: path)) else { continue }
            if b.courses.isEmpty && !lib.sources[i].bundle.courses.isEmpty { continue }
            lib.sources[i].bundle = b
            lib.sources[i].fileModified = m
            if let n = b.name, !n.isEmpty { lib.sources[i].name = n }
            changed = true
        }
        return changed
    }

    /// Fonti collegate da rigenerare: hanno un comando e un file d'origine più recente del pacchetto
    /// (o il pacchetto non c'è, o non dice da quali file viene).
    static func staleSources(_ lib: Library) -> [LibrarySource] {
        lib.sources.filter { s in
            guard s.isLinked, let cmd = s.updateCommand, !cmd.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            guard let path = s.path, let packDate = modificationDate(path) else { return true }
            guard let sources = s.bundle.sources else { return true }
            let base = s.bundle.repo ?? (path as NSString).deletingLastPathComponent
            return sources.contains { src in
                let full = src.hasPrefix("/") ? src : (base as NSString).appendingPathComponent(src)
                return (modificationDate(full) ?? .distantPast) > packDate.addingTimeInterval(60)
            }
        }
    }

    // MARK: - Aggiunta, rimozione, esportazione

    /// Aggiunge un pacchetto. Se lo stesso file è già nella libreria, la fonte viene sostituita
    /// (tenendo il suo comando di aggiornamento).
    @discardableResult
    static func add(_ bundle: ContentBundle, from url: URL, linked: Bool, to lib: inout Library) -> LibrarySource {
        var command: String?
        if let i = lib.sources.firstIndex(where: { $0.path == url.path }) {
            command = lib.sources[i].updateCommand
            lib.sources.remove(at: i)
        }
        let name = bundle.name.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        var b = bundle
        if !linked, b.repo == nil { b.repo = url.deletingLastPathComponent().path }
        let s = LibrarySource(id: UUID().uuidString, name: name, kind: linked ? .linked : .imported, path: url.path,
                              updateCommand: linked ? command : nil, bundle: b, addedAt: Date(),
                              fileModified: linked ? modificationDate(url.path) : nil)
        lib.sources.append(s)
        return s
    }

    /// Pacchetto da condividere con le materie scelte: i percorsi dei PDF restano relativi, così chi lo
    /// riceve mette i PDF nella stessa struttura di cartelle accanto al file.
    static func exportBundle(courses: [CourseContent], name: String) -> ContentBundle {
        let cs = courses.map { c -> CourseContent in
            var c = c
            // percorsi completi (materie create nell'app) resi relativi alla cartella comune dei documenti
            let abs = (c.pdfs.map(\.path) + c.topics.compactMap(\.pdfPath) + [c.notesPdf].compactMap { $0 }).filter { $0.hasPrefix("/") }
            if let common = commonDirectory(abs) {
                func rel(_ p: String) -> String { p.hasPrefix(common + "/") ? String(p.dropFirst(common.count + 1)) : p }
                c.pdfs = c.pdfs.map { PDFRef(title: $0.title, path: rel($0.path)) }
                c.topics = c.topics.map { var t = $0; t.pdfPath = t.pdfPath.map(rel); return t }
                c.notesPdf = c.notesPdf.map(rel)
            }
            c.baseDir = nil
            return c
        }
        return ContentBundle(version: 1, generatedAt: stamp(), repo: nil, courses: cs, warnings: nil,
                             name: name, sources: nil, assistantNotes: nil)
    }

    /// Cartella che contiene tutti i percorsi (nil se non ce n'è nessuno).
    static func commonDirectory(_ paths: [String]) -> String? {
        let dirs = paths.map { ($0 as NSString).deletingLastPathComponent.split(separator: "/").map(String.init) }
        guard var common = dirs.first else { return nil }
        for d in dirs.dropFirst() {
            var n = 0
            while n < min(common.count, d.count), common[n] == d[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        return "/" + common.joined(separator: "/")
    }

    static func write(_ bundle: ContentBundle, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try enc.encode(bundle).write(to: url, options: .atomic)
    }

    // MARK: - Migrazione dalle versioni che leggevano un solo repository

    /// Prima apertura con la libreria: le materie di una versione precedente (un solo content.json)
    /// diventano una fonte importata, così materie, piano e progressi restano quelli di prima.
    static func migrateIfNeeded() -> Library {
        if let lib = load() { return lib }
        var lib = Library()
        if let old = readPack(at: SharedPaths.contentURL), !old.courses.isEmpty {
            lib.sources.append(LibrarySource(id: UUID().uuidString, name: old.name ?? "Materie", kind: .imported, path: nil,
                                             updateCommand: nil, bundle: old, addedAt: Date(), fileModified: nil))
        }
        save(lib)
        rebuild(lib)
        return lib
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
