import AppKit
import Foundation

/// Accende e spegne la modalità Full immersione / Non disturbare all'inizio e alla fine di ogni
/// blocco di studio. macOS non offre un'API pubblica per farlo: si usano due Comandi Rapidi creati
/// dall'utente (azione «Imposta full immersione»), avviati con /usr/bin/shortcuts.
@MainActor
enum FocusMode {
    static var defaults: UserDefaults { .standard }
    /// Attiva se l'utente non l'ha spenta e i due comandi rapidi esistono.
    static var enabled: Bool { wanted && ready }
    static var wanted: Bool { defaults.object(forKey: "focusModeEnabled") as? Bool ?? true }
    /// I due comandi rapidi sono installati (aggiornato da `refresh`).
    private(set) static var ready = false

    @discardableResult
    static func refresh() async -> Bool {
        let installed = await installedShortcuts()
        ready = installed.contains(onName) && installed.contains(offName)
        return ready
    }

    /// Apre i due comandi rapidi già pronti inclusi nell'app: Comandi Rapidi chiede «Aggiungi» per ciascuno.
    static func installBundledShortcuts() {
        for name in ["Sessione Focus On", "Sessione Focus Off"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "shortcut") { NSWorkspace.shared.open(url) }
        }
    }
    static var onName: String { nonEmpty(defaults.string(forKey: "focusOnShortcut")) ?? "Sessione Focus On" }
    static var offName: String { nonEmpty(defaults.string(forKey: "focusOffShortcut")) ?? "Sessione Focus Off" }

    private(set) static var isOn = false

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return s
    }

    /// Accende o spegne (solo se l'opzione è attiva). `completion` arriva quando il comando è finito.
    static func set(_ on: Bool, completion: (() -> Void)? = nil) {
        guard enabled, on != isOn else { completion?(); return }
        isOn = on
        run(on ? onName : offName) { _ in completion?() }
    }

    /// Spegnimento sincrono, per quando l'app si chiude con un blocco in corso.
    static func turnOffNow() {
        guard enabled, isOn else { return }
        isOn = false
        let name = offName
        queue.sync {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", name]
            try? p.run()
            let deadline = Date().addingTimeInterval(4)
            while p.isRunning && Date() < deadline { usleep(100_000) }
        }
    }

    /// I comandi vanno in coda (mai un «Off» che supera un «On»).
    nonisolated private static let queue = DispatchQueue(label: "it.sessione.focus")

    static func run(_ name: String, completion: ((Bool) -> Void)? = nil) {
        queue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", name]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            var ok = false
            do {
                try p.run()
                // «shortcuts run» può metterci qualche secondo: se resta appeso non deve bloccare la coda
                let deadline = Date().addingTimeInterval(20)
                while p.isRunning && Date() < deadline { usleep(100_000) }
                if p.isRunning { p.terminate() } else { ok = p.terminationStatus == 0 }
            } catch {}
            let result = ok
            DispatchQueue.main.async { completion?(result) }
        }
    }

    /// Nomi dei Comandi Rapidi installati (per mostrare se la configurazione è pronta).
    static func installedShortcuts() async -> Set<String> {
        await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["list"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let names = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            return Set(names)
        }.value
    }

    static func openShortcutsApp() {
        if let url = URL(string: "shortcuts://create-shortcut") { NSWorkspace.shared.open(url) }
    }
}
