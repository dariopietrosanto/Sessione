import SwiftUI

/// Pannello laterale "Chiedi a Claude".
struct ChatPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ClaudeChat
    @FocusState private var focused: Bool

    /// Esempi di richieste, presi dagli esami e dalle materie di chi usa l'app.
    var suggestions: [(String, String)] {
        var s: [(String, String)] = [
            ("sun.max", "Cosa devo fare oggi, e perché?"),
            ("arrow.uturn.backward", "Ieri non ho seguito il piano: come recupero?"),
        ]
        let next = model.state.activeExams.filter { $0.day >= model.today }.min { $0.day < $1.day }
        let course = next.flatMap { model.catalog.courses[$0.courseId] }
        if let c = course {
            s.append(("calendar.badge.clock", "L'esame di \(c.name) è stato spostato di una settimana"))
        }
        s.append(("moon.zzz", "Domani e dopodomani non posso studiare"))
        if let c = course, c.topics.count >= 3 {
            s.append(("checkmark.seal", "Di \(c.name) ho già studiato bene i primi tre argomenti"))
        }
        s.append(("gauge.with.dots.needle.67percent", "Sono pronto per il prossimo esame?"))
        let last = model.state.topics.filter { $0.value.studiedOn != nil && model.catalog.topics[$0.key] != nil }
            .max { ($0.value.studiedOn ?? "", $0.key) < ($1.value.studiedOn ?? "", $1.key) }
        if let id = last?.key, let t = model.catalog.topics[id] {
            s.append(("questionmark.bubble", "Interrogami su «\(t.title)», una domanda alla volta"))
        }
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if chat.items.isEmpty {
                empty
            } else {
                messages
            }
            composer
        }
        .background(Color.page)
        .onAppear { focused = true }
    }

    var header: some View {
        HStack(spacing: 10) {
            ClaudeMark(size: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text("Claude").font(.headline)
                Text("vede e modifica il tuo piano").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Nuova conversazione", systemImage: "square.and.pencil") { chat.reset() }
                    .disabled(chat.items.isEmpty)
                SettingsLink { Label("Impostazioni di Claude…", systemImage: "gearshape") }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Button { model.chatOpen = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Chiudi (⌘J)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    var empty: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Chiedimi qualcosa sul piano o sulle materie, oppure dimmi cosa è cambiato: aggiorno io esami, orari e piano.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(suggestions, id: \.1) { s in
                        Button {
                            chat.send(s.1)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: s.0).foregroundStyle(.tint).frame(width: 18)
                                Text(s.1).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .font(.callout)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
    }

    var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(chat.items) { item in
                        ChatRow(item: item).id(item.id)
                    }
                    if chat.running {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(chat.status ?? "Claude sta scrivendo…").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.leading, 4)
                        .id("typing")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(14)
            }
            .onChange(of: chat.items) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: chat.running) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    var composer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Scrivi a Claude…", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { chat.send() }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(focused ? 0.18 : 0.08)))
                if chat.running {
                    Button { chat.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.borderless)
                    .help("Interrompi")
                } else {
                    Button { chat.send() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.borderless)
                    .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .help("Invia (↩)")
                }
            }
            .padding(12)
        }
    }
}

struct ChatRow: View {
    let item: ChatItem

    var body: some View {
        switch item.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(item.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        case .assistant:
            ChatMarkdown(text: item.text)
                .padding(.trailing, 12)
        case .tool:
            HStack(alignment: .top, spacing: 7) {
                Group {
                    if !item.toolDone {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: item.toolFailed ? "exclamationmark.triangle.fill" : ClaudeChat.mutatingTools.contains(ClaudeChat.shortName(item.toolName ?? "")) ? "checkmark.circle.fill" : "eye")
                            .foregroundStyle(item.toolFailed ? Color.orange : ClaudeChat.mutatingTools.contains(ClaudeChat.shortName(item.toolName ?? "")) ? Color.green : Color.secondary)
                    }
                }
                .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.text).font(.caption.weight(.medium))
                    if let d = item.toolDetail {
                        Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .error:
            Label {
                Text(.init(item.text)).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            }
            .padding(10)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

/// Markdown a blocchi (paragrafi, elenchi, titoli, codice) per le risposte di Claude.
struct ChatMarkdown: View {
    let text: String

    enum Block: Hashable {
        case paragraph(String)
        case bullet(String, Int)
        case numbered(String, String)
        case heading(String)
        case code(String)
        case rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .paragraph(let s):
                    Text(MarkdownText.attributed(s)).fixedSize(horizontal: false, vertical: true)
                case .heading(let s):
                    Text(MarkdownText.attributed(s)).font(.headline).padding(.top, 4)
                case .bullet(let s, let level):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(level > 0 ? "◦" : "•").foregroundStyle(.secondary)
                        Text(MarkdownText.attributed(s)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(level) * 14)
                case .numbered(let n, let s):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(n).foregroundStyle(.secondary).monospacedDigit()
                        Text(MarkdownText.attributed(s)).fixedSize(horizontal: false, vertical: true)
                    }
                case .code(let s):
                    Text(s)
                        .font(.system(.callout, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                case .rule:
                    Divider()
                }
            }
        }
        .textSelection(.enabled)
    }

    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var code: [String]? = nil
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] }
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if line.isEmpty { flush(); continue }
            if line == "---" || line == "***" { flush(); out.append(.rule); continue }
            if line.hasPrefix("#") {
                flush()
                out.append(.heading(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
                continue
            }
            let indent = raw.prefix { $0 == " " }.count / 2
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush()
                out.append(.bullet(String(line.dropFirst(2)), min(2, indent)))
                continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line[line.index(after: dot)...].hasPrefix(" ") {
                flush()
                out.append(.numbered(String(line[...dot]), String(line[line.index(dot, offsetBy: 2)...])))
                continue
            }
            if line.hasPrefix("|") {
                flush()
                out.append(.code(line))
                continue
            }
            para.append(line)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flush()
        return out
    }
}

/// Piccolo simbolo per Claude (stella a raggi, generica).
struct ClaudeMark: View {
    var size: CGFloat = 22
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(hex: "#D97757"), Color(hex: "#C15F3C")], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "sparkle")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}
