import SwiftUI

struct SessioneApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Sessione", id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(model.timer)
                .environmentObject(model.chat)
                .frame(minWidth: 1000, minHeight: 680)
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { model.handle(url: $0) }
        }
        .defaultSize(width: 1280, height: 840)
        .handlesExternalEvents(matching: ["sessione"])
        .commands {
            CommandGroup(after: .sidebar) {
                Button(model.chatOpen ? "Nascondi Claude" : "Chiedi a Claude") { model.chatOpen.toggle() }
                    .keyboardShortcut("j", modifiers: [.command])
            }
            CommandGroup(after: .newItem) {
                Button("Ripianifica oggi") { model.replan(force: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Aggiorna le materie collegate") { model.updateSources(force: true) }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(!model.hasUpdatableSources)
            }
        }

        WindowGroup("Guida", id: "pdf", for: PDFTarget.self) { $target in
            if let target {
                PDFReaderView(target: target)
                    .environmentObject(model)
                    .frame(minWidth: 700, minHeight: 600)
            }
        }
        .defaultSize(width: 900, height: 1000)
        .handlesExternalEvents(matching: [])

        Settings {
            SettingsView()
                .environmentObject(model)
                .frame(width: 780, height: 600)
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(model)
                .environmentObject(model.timer)
                .environmentObject(model.chat)
        } label: {
            MenuBarLabel()
                .environmentObject(model)
                .environmentObject(model.timer)
        }
        .menuBarExtraStyle(.window)
    }
}

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case today, plan, courses, review, readiness

    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "Oggi"
        case .plan: return "Piano"
        case .courses: return "Materie"
        case .review: return "Ripasso e quiz"
        case .readiness: return "Preparazione"
        }
    }
    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .plan: return "calendar"
        case .courses: return "books.vertical"
        case .review: return "rectangle.stack"
        case .readiness: return "gauge.with.dots.needle.67percent"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    @State private var selection: SidebarItem? = .today
    @State private var selectedCourse: String = ""
    @State private var quiz: QuizConfig?
    @State private var completion: StudyTask?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    ForEach(SidebarItem.allCases) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                Section("Esami") {
                    ForEach(model.state.activeExams.filter { $0.day >= model.today }) { e in
                        ExamSidebarRow(exam: e)
                            .contentShape(Rectangle())
                            .onTapGesture { selection = .readiness }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 210, ideal: 232)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
            Group {
                if model.catalog.orderedCourses.isEmpty {
                    WelcomeView()
                } else {
                    switch selection ?? .today {
                    case .today: TodayView(quiz: $quiz, completion: $completion, selection: $selection)
                    case .plan: PlanView()
                    case .courses: CoursesView(selectedCourse: $selectedCourse, quiz: $quiz)
                    case .review: ReviewView(quiz: $quiz)
                    case .readiness: ReadinessView(quiz: $quiz)
                    }
                }
            }
            .toolbar {
                ToolbarItemGroup {
                    if model.refreshing { ProgressView().controlSize(.small) }
                    Menu {
                        Button("Ripianifica oggi", systemImage: "wand.and.stars") { model.replan(force: true) }
                        if model.hasUpdatableSources {
                            Button("Aggiorna le materie collegate", systemImage: "arrow.down.doc") { model.updateSources(force: true) }
                        }
                        Divider()
                        SettingsLink { Label("Impostazioni…", systemImage: "gearshape") }
                    } label: {
                        Label("Azioni", systemImage: "ellipsis.circle")
                    }
                    .help("Ripianifica, aggiorna le materie, impostazioni")
                    Button { model.chatOpen.toggle() } label: {
                        Label("Chiedi a Claude", systemImage: "sparkles")
                    }
                    .help("Chiedi a Claude (⌘J): domande sulle materie, cambi di date e orari, piano non rispettato")
                }
            }
            .inspector(isPresented: $model.chatOpen) {
                ChatPanel()
                    .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
            }
        }
        .sheet(item: $quiz) { cfg in
            QuizSessionView(config: cfg)
                .environmentObject(model)
                .frame(width: 820, height: 640)
        }
        .sheet(item: $completion) { task in
            CompletionSheet(task: task).environmentObject(model)
        }
        .onChange(of: timer.finishedTask) { _, t in
            guard let t else { return }
            timer.finishedTask = nil
            // chiedi la valutazione solo se l'attività non è già stata segnata come fatta;
            // usa la versione attuale nel piano (l'id può essere cambiato in una riprogrammazione)
            let current = model.state.dayPlan(t.day)?.tasks.first { $0.id == t.id && !$0.done }
                ?? model.state.dayPlan(t.day)?.tasks.first { $0.timerKey == t.timerKey && !$0.done }
            if let current { completion = current }
        }
        .onChange(of: model.pendingQuiz) { _, q in
            if let q { quiz = q; model.pendingQuiz = nil }
        }
        .overlay(alignment: .bottom) {
            if let b = model.banner {
                HStack(alignment: .top) {
                    Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                    Text(b).font(.callout).lineLimit(6)
                    Spacer()
                    Button { model.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding()
                .frame(maxWidth: 720)
            }
        }
    }
}

struct ExamSidebarRow: View {
    @EnvironmentObject var model: AppModel
    let exam: Exam
    var body: some View {
        let r = model.readiness(exam.id)
        HStack(spacing: 8) {
            Ring(value: r?.now ?? 0, tint: model.state.color(exam.courseId), lineWidth: 3.5, secondary: r?.projected)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(model.state.short(exam.courseId)) · \(Day.dayMonth(exam.day))\(exam.confirmed ? "" : "?")")
                    .font(.callout.weight(.medium))
                Text(exam.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("\(Day.offset(from: model.today, to: exam.day)) g")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

struct SidebarFooter: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    var body: some View {
        let streak = model.state.streak()
        VStack(alignment: .leading, spacing: 8) {
            if let t = timer.task {
                HStack(spacing: 8) {
                    Image(systemName: "moon.fill").foregroundStyle(model.state.color(t.courseId))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t.title).font(.caption.weight(.medium)).lineLimit(1)
                        Text(timer.paused ? "In pausa" : timer.phase == .rest ? "Pausa tra i blocchi" : timer.blockCount > 1 ? "Blocco \(timer.blockIndex) di \(timer.blockCount)" : "Concentrazione").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(timer.displayText).font(.callout.monospacedDigit().weight(.semibold))
                }
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }
            Button { model.chatOpen.toggle() } label: {
                HStack(spacing: 8) {
                    ClaudeMark(size: 20)
                    Text("Chiedi a Claude").font(.callout.weight(.medium))
                    Spacer()
                    Text("⌘J").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(model.chatOpen ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack {
                Image(systemName: "flame.fill").foregroundStyle(streak > 0 ? .orange : .secondary)
                Text(streak == 1 ? "1 giorno di fila" : "\(streak) giorni di fila").font(.caption)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}
