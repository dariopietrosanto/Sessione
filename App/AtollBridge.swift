import AppKit
import Foundation

/// Mostra il blocco di studio nel notch tramite Atoll (se installato e aperto): a sinistra un
/// riquadro col colore e la sigla della materia, a destra il conto alla rovescia; all'avvio Atoll
/// mostra per qualche secondo titolo e dettagli.
///
/// Atoll espone alle altre app un server JSON-RPC su WebSocket, solo locale (porta 9020): è la
/// stessa interfaccia del suo SDK AtollExtensionKit. Ogni aggiornamento apre una connessione,
/// manda le richieste e chiude; l'attività resta nel notch finché non viene tolta.
@MainActor
final class AtollBridge {
    static let shared = AtollBridge()

    static let atollBundleID = "com.Ebullioscopic.Atoll"
    static let activityID = "sessione-focus"
    static let endpoint = URL(string: "ws://127.0.0.1:9020")!
    static var ownBundleID: String { Bundle.main.bundleIdentifier ?? "it.sessione.app" }

    static var enabled: Bool { UserDefaults.standard.object(forKey: "atollEnabled") as? Bool ?? true }
    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: atollBundleID) != nil
            || FileManager.default.fileExists(atPath: "/Applications/Atoll.app")
    }
    static var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: atollBundleID).isEmpty }

    private var presented = false
    private var chain: Task<Void, Never>?

    struct Info {
        var title: String          // titolo dell'attività
        var courseShort: String    // NI, DS…
        var colorHex: String
        var detail: String         // "Studio · 50 min"
        var end: Date
        var paused: Bool
        var announce = false       // mostra di nuovo titolo e dettagli (cambio blocco/pausa)
    }

    /// Mostra o aggiorna l'attività. Restituisce (in `completion`) l'eventuale errore di Atoll.
    func show(_ info: Info, completion: ((String?) -> Void)? = nil) {
        guard Self.enabled, Self.isRunning else { completion?(Self.isRunning ? nil : "Atoll non è aperto"); return }
        let descriptor = Self.descriptor(info)
        enqueue { [weak self] in
            guard let self else { return }
            let auth = Self.request("atoll.requestAuthorization", ["bundleIdentifier": Self.ownBundleID])
            let first = self.presented ? "atoll.updateLiveActivity" : "atoll.presentLiveActivity"
            let second = self.presented ? "atoll.presentLiveActivity" : "atoll.updateLiveActivity"
            var replies = await Self.rpc([auth, Self.request(first, ["descriptor": descriptor])])
            var error = Self.errorMessage(replies.last ?? nil)
            if error != nil {
                // già presente (o non più presente): prova l'altra chiamata
                replies = await Self.rpc([Self.request(second, ["descriptor": descriptor])])
                error = Self.errorMessage(replies.last ?? nil)
            }
            self.presented = error == nil
            completion?(error)
        }
    }

    func hide() {
        guard Self.isRunning else { presented = false; return }
        enqueue { [weak self] in
            _ = await Self.rpc([Self.dismissRequest])
            self?.presented = false
        }
    }

    /// Alla chiusura dell'app: toglie l'attività aspettando al massimo un secondo.
    nonisolated static func hideBlocking() {
        let sem = DispatchSemaphore(value: 0)
        rpc([dismissRequest], timeout: 1) { _ in sem.signal() }
        _ = sem.wait(timeout: .now() + 1.2)
    }

    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let previous = chain
        chain = Task { @MainActor in
            await previous?.value
            await op()
        }
    }

    // MARK: - Descrittore dell'attività (formato "client" di Atoll: enum come {"type": …})

    static func descriptor(_ info: Info) -> [String: Any] {
        let color = rgba(info.colorHex)
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "HH:mm"
        let trailing: [String: Any] = info.paused
            ? ["type": "text", "text": "In pausa", "color": color]
            : ["type": "countdownText", "targetDate": info.end.timeIntervalSinceReferenceDate, "color": color]
        var icon: [String: Any] = ["type": "symbol", "name": "book.fill", "size": 15, "weight": "semibold"]
        if let png = badge(text: info.courseShort, colorHex: info.colorHex) {
            icon = ["type": "image", "data": png.base64EncodedString(), "size": [22, 22], "cornerRadius": 6]
        }
        let title = String("\(info.courseShort) · \(info.title)".prefix(70))
        let subtitle = info.paused ? "\(info.detail) · in pausa" : "\(info.detail) · fino alle \(f.string(from: info.end))"
        return [
            "id": activityID,
            "bundleIdentifier": ownBundleID,
            "priority": "high",
            "title": title,
            "subtitle": subtitle,
            "leadingIcon": icon,
            "trailingContent": trailing,
            "progress": 0,
            "accentColor": color,
            "allowsMusicCoexistence": true,
            "estimatedDuration": max(1, info.end.timeIntervalSinceNow),
            "metadata": ["course": info.courseShort],
            "centerTextStyle": "inheritUser",
            "sneakPeekConfig": ["enabled": true, "duration": 3.5, "style": "standard", "showOnUpdate": info.announce],
            "sneakPeekTitle": String(info.title.prefix(60)),
            "sneakPeekSubtitle": subtitle,
        ]
    }

    static func rgba(_ hex: String) -> [String: Any] {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        return ["red": Double((v >> 16) & 0xFF) / 255, "green": Double((v >> 8) & 0xFF) / 255,
                "blue": Double(v & 0xFF) / 255, "alpha": 1.0]
    }

    /// Riquadro arrotondato col colore della materia e la sigla in bianco (PNG, 66×66 px).
    static func badge(text: String, colorHex: String) -> Data? {
        let label = String(text.uppercased().prefix(3))
        let side = 66
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let c = rgba(colorHex)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        NSColor(srgbRed: c["red"] as! Double, green: c["green"] as! Double, blue: c["blue"] as! Double, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18).fill()
        let size: CGFloat = label.count <= 2 ? 34 : 25
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white, .kern: label.count <= 2 ? 0 : -0.8]
        let str = NSAttributedString(string: label, attributes: attrs)
        let s = str.size()
        str.draw(at: NSPoint(x: (CGFloat(side) - s.width) / 2, y: (CGFloat(side) - s.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - JSON-RPC su WebSocket

    nonisolated static var dismissRequest: [String: Any] {
        request("atoll.dismissLiveActivity", ["activityID": activityID, "bundleIdentifier": Bundle.main.bundleIdentifier ?? "it.sessione.app"])
    }

    nonisolated static func request(_ method: String, _ params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": UUID().uuidString, "method": method, "params": params]
    }

    nonisolated static func errorMessage(_ reply: [String: Any]?) -> String? {
        guard let reply else { return "Atoll non risponde" }
        if let e = reply["error"] as? [String: Any] { return e["message"] as? String ?? "errore" }
        return nil
    }

    static func rpc(_ requests: [[String: Any]]) async -> [[String: Any]?] {
        await withCheckedContinuation { cont in
            rpc(requests, timeout: 4) { cont.resume(returning: $0) }
        }
    }

    /// Manda le richieste una alla volta e raccoglie la risposta di ognuna (nil se non arriva).
    nonisolated static func rpc(_ requests: [[String: Any]], timeout: TimeInterval, completion: @escaping ([[String: Any]?]) -> Void) {
        let task = URLSession.shared.webSocketTask(with: endpoint)
        let lock = NSLock()
        var replies: [[String: Any]?] = []
        var finished = false
        func finish() {
            lock.lock()
            let already = finished
            finished = true
            var out = replies
            lock.unlock()
            guard !already else { return }
            while out.count < requests.count { out.append(nil) }
            task.cancel(with: .normalClosure, reason: nil)
            completion(out)
        }
        func receive(id: String, skipped: Int, then next: @escaping () -> Void) {
            task.receive { result in
                guard case .success(let message) = result else { finish(); return }
                var text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: break
                }
                let obj = text.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                if let obj, obj["id"] as? String == id {
                    lock.lock(); replies.append(obj); lock.unlock()
                    next()
                } else if skipped < 6 {
                    receive(id: id, skipped: skipped + 1, then: next)   // notifica (es. activityDidDismiss): salta
                } else {
                    finish()
                }
            }
        }
        func step(_ i: Int) {
            guard i < requests.count, let data = try? JSONSerialization.data(withJSONObject: requests[i]),
                  let text = String(data: data, encoding: .utf8), let id = requests[i]["id"] as? String else { finish(); return }
            task.send(.string(text)) { error in
                if error != nil { finish(); return }
                receive(id: id, skipped: 0) { step(i + 1) }
            }
        }
        task.resume()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish() }
        step(0)
    }
}
