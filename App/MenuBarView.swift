import SwiftUI

struct MenuBarLabel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    var body: some View {
        if timer.isRunning {
            Label(timer.displayText, systemImage: timer.phase == .rest ? "cup.and.saucer" : "timer")
        } else {
            Label(percent(model.todayPlan?.progress ?? 0), systemImage: "graduationcap")
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var timer: FocusTimer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let plan = model.todayPlan
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(Day.long(model.today)).font(.headline)
                Spacer()
                Text(percent(plan?.progress ?? 0)).font(.headline.monospacedDigit())
            }
            ProgressBar(value: plan?.progress ?? 0, height: 8)
            if let t = timer.task {
                HStack {
                    Image(systemName: FocusMode.enabled ? "moon.fill" : "timer")
                    Text(timer.phase == .rest ? "Pausa" : t.title).lineLimit(1)
                    Spacer()
                    Text(timer.displayText).monospacedDigit()
                    Button { timer.togglePause() } label: { Image(systemName: timer.paused ? "play.fill" : "pause.fill") }.buttonStyle(.borderless)
                    Button { timer.stop() } label: { Image(systemName: "stop.fill") }.buttonStyle(.borderless)
                }
                .font(.callout)
            }
            Divider()
            if let plan {
                ForEach(plan.tasks.filter { $0.kind != .exam }) { t in
                    HStack(spacing: 8) {
                        Button {
                            model.setTask(t, done: !t.done)
                        } label: {
                            Image(systemName: t.done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(t.done ? Color.green : model.state.color(t.courseId))
                        }
                        .buttonStyle(.borderless)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(t.title).lineLimit(1).strikethrough(t.done)
                            Text("\(model.state.short(t.courseId)) · \(t.kind.label)").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(t.minutes)′").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if !t.done && !t.kind.isQuizLike && !timer.isRunning {
                            Button { model.startTimer(t) } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    .font(.callout)
                }
            }
            Divider()
            HStack {
                ForEach(model.state.activeExams.prefix(4)) { e in
                    VStack(spacing: 2) {
                        Text("\(Day.offset(from: model.today, to: e.day))").font(.headline.monospacedDigit())
                        Text(model.state.short(e.courseId)).font(.caption2).foregroundStyle(model.state.color(e.courseId))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            HStack {
                Button("Apri Sessione") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                Spacer()
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                    model.chatOpen = true
                } label: { Label("Chiedi a Claude", systemImage: "sparkles") }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
