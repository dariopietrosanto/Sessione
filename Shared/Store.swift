import Foundation
import SwiftUI

/// File condivisi tra app e widget.
///
/// Build firmata con un team (build.sh con Config/Signing.local): il contenitore del gruppo di app
/// indicato in Info.plist (`SessioneAppGroup`). Build non firmata: ~/Library/Application Support/Sessione,
/// che il widget raggiunge con un'eccezione della sandbox (Config/SessioneWidget.entitlements).
enum SharedPaths {
    static let appGroup: String? = {
        let g = (Bundle.main.object(forInfoDictionaryKey: "SessioneAppGroup") as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return g.isEmpty || g.hasPrefix("$(") ? nil : g
    }()

    /// La cartella home vera, anche dentro la sandbox del widget.
    static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// ~/Library/Application Support/Sessione (pacchetti, cartelle di lavoro; i dati, se non c'è un gruppo).
    static var supportDirectory: URL {
        let url = realHome.appendingPathComponent("Library/Application Support/Sessione", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var container: URL {
        // Dati separati, per provare l'app senza toccare i propri: SESSIONE_DATA_DIR=/una/cartella
        if let dir = ProcessInfo.processInfo.environment["SESSIONE_DATA_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        if let appGroup, let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            return url
        }
        return supportDirectory
    }

    static var stateURL: URL { container.appendingPathComponent("state.json") }
    static var contentURL: URL { container.appendingPathComponent("content.json") }
}

enum StateIO {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func load() -> AppState? {
        var result: AppState?
        let coordinator = NSFileCoordinator()
        var error: NSError?
        coordinator.coordinate(readingItemAt: SharedPaths.stateURL, options: [], error: &error) { url in
            if let data = try? Data(contentsOf: url) {
                result = try? decoder.decode(AppState.self, from: data)
            }
        }
        return result
    }

    static func save(_ state: AppState) {
        guard let data = try? encoder.encode(state) else { return }
        let coordinator = NSFileCoordinator()
        var error: NSError?
        coordinator.coordinate(writingItemAt: SharedPaths.stateURL, options: .forReplacing, error: &error) { url in
            try? data.write(to: url, options: .atomic)
        }
    }

    static var modificationDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: SharedPaths.stateURL.path))?[.modificationDate] as? Date
    }
}

// MARK: - Colori

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255
        let b = Double(v & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

extension AppState {
    func color(_ courseId: String) -> Color {
        Color(hex: courseMeta[courseId]?.color ?? "#888888")
    }

    func short(_ courseId: String) -> String {
        courseMeta[courseId]?.short ?? courseId.uppercased()
    }

    func symbol(_ courseId: String) -> String {
        courseMeta[courseId]?.symbol ?? "book"
    }
}
