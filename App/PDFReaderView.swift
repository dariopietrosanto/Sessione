import PDFKit
import SwiftUI

/// Documento da aprire (percorso completo) e capitolo a cui saltare.
struct PDFTarget: Codable, Hashable {
    var path: String
    var title: String
    var chapter: String?
    var page: Int? = nil                 // pagina a cui aprire (1 = prima), se non c'è un capitolo da cercare

    /// Il capitolo nella guida allo studio (ripassi, autoverifica, ultimo blocco).
    @MainActor
    static func forTopic(_ topicId: String, model: AppModel) -> PDFTarget? {
        guard let t = model.catalog.topics[topicId], let cid = model.catalog.topicCourse[topicId],
              let course = model.catalog.courses[cid] else { return nil }
        if t.kind == "project" { return nil }
        if let p = t.pdfPath {
            // materie create nell'app: PDF e pagina dell'argomento
            return PDFTarget(path: course.resolve(p), title: t.title, chapter: nil, page: t.page)
        }
        if let pdf = t.pdf, let first = course.pdfs.first {
            // PDF proprio dell'argomento, nella cartella dei documenti della materia
            let dir = (course.resolve(first.path) as NSString).deletingLastPathComponent
            return PDFTarget(path: (dir as NSString).appendingPathComponent(pdf), title: t.title, chapter: nil)
        }
        guard let study = course.pdfs.first else { return nil }
        return PDFTarget(path: course.resolve(study.path), title: t.title, chapter: t.pdfTitle.isEmpty ? t.title : t.pdfTitle)
    }

    /// Lo stesso argomento negli appunti completi (primo studio), se collegato.
    @MainActor
    static func notes(_ topicId: String, model: AppModel) -> PDFTarget? {
        guard let t = model.catalog.topics[topicId], let ref = t.notes?.first,
              let cid = model.catalog.topicCourse[topicId], let course = model.catalog.courses[cid],
              let path = course.notesPdf else { return nil }
        return PDFTarget(path: course.resolve(path), title: "\(t.title) — appunti completi", chapter: ref.title)
    }

    /// Il PDF giusto per un'attività: appunti completi per lo studio, guida per ultimo blocco e ripassi.
    @MainActor
    static func forTask(_ task: StudyTask, model: AppModel) -> PDFTarget? {
        guard let tid = task.topicId else { return nil }
        if (task.kind == .study || task.kind == .recovery) && !task.isFinalChunk, let n = notes(tid, model: model) {
            return n
        }
        return forTopic(tid, model: model)
    }
}

struct OpenPDFButton: View {
    @Environment(\.openWindow) private var openWindow
    let target: PDFTarget
    let label: String?
    var isNotes: Bool { target.title.hasSuffix("appunti completi") }
    var body: some View {
        Button {
            openWindow(id: "pdf", value: target)
        } label: {
            if let label { Label(label, systemImage: isNotes ? "book.pages" : "doc.text.magnifyingglass") } else { Image(systemName: isNotes ? "book.pages" : "doc.text.magnifyingglass") }
        }
        .help(isNotes ? "Apri negli appunti completi: \(target.chapter ?? target.title)"
              : target.page.map { "Apri a pagina \($0): \(target.title)" } ?? "Apri nella guida: \(target.title)")
    }
}

struct PDFReaderView: View {
    @EnvironmentObject var model: AppModel
    let target: PDFTarget
    @State private var document: PDFDocument?
    @State private var missing = false
    @State private var search = ""

    var url: URL {
        // finestre riaperte da una versione precedente: percorso relativo al vecchio repository
        target.path.hasPrefix("/") ? URL(fileURLWithPath: target.path)
                                   : URL(fileURLWithPath: model.state.prefs.repoPath).appendingPathComponent(target.path)
    }

    var body: some View {
        Group {
            if let document {
                PDFKitView(document: document, chapter: target.chapter, page: target.page, search: search)
            } else if missing {
                ContentUnavailableView("PDF non trovato", systemImage: "doc.questionmark",
                                       description: Text(url.path))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(target.title)
        .toolbar {
            ToolbarItem {
                TextField("Cerca", text: $search).frame(width: 180).onSubmit {}
            }
            ToolbarItem {
                Button { NSWorkspace.shared.open(url) } label: { Label("Apri in Anteprima", systemImage: "arrow.up.forward.app") }
            }
        }
        .task {
            if let d = PDFDocument(url: url) { document = d } else { missing = true }
        }
    }
}

struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument
    let chapter: String?
    var page: Int? = nil
    let search: String

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.document = document
        if let chapter, let dest = Self.destination(in: document, title: chapter) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { v.go(to: dest) }
        } else if let page, page > 1, let p = document.page(at: min(page, document.pageCount) - 1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { v.go(to: p) }
        }
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        guard search.count >= 3, search != context.coordinator.lastSearch else { return }
        context.coordinator.lastSearch = search
        if let sel = document.findString(search, withOptions: [.caseInsensitive]).first {
            v.setCurrentSelection(sel, animate: true)
            v.go(to: sel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var lastSearch = "" }

    static func normalize(_ s: String) -> String {
        s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Cerca il capitolo nel sommario (segnalibri) del PDF.
    static func destination(in doc: PDFDocument, title: String) -> PDFDestination? {
        let want = normalize(title)
        guard !want.isEmpty, let root = doc.outlineRoot else { return nil }
        // prima un segnalibro con lo stesso titolo (a parte il numero), poi uno che lo contiene
        var exact: PDFOutline?
        func visitExact(_ o: PDFOutline) {
            for i in 0..<o.numberOfChildren {
                guard exact == nil, let c = o.child(at: i) else { continue }
                if String(normalize(c.label ?? "").drop { $0.isNumber }) == want { exact = c; return }
                visitExact(c)
            }
        }
        visitExact(root)
        if let exact { return exact.destination }
        var best: PDFOutline?
        func visit(_ o: PDFOutline) {
            for i in 0..<o.numberOfChildren {
                guard let c = o.child(at: i) else { continue }
                let label = normalize(c.label ?? "")
                if best == nil, !label.isEmpty, label.contains(want) || want.contains(label) && label.count > 6 {
                    best = c
                }
                visit(c)
            }
        }
        visit(root)
        return best?.destination
    }
}
