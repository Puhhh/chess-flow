import AppKit
import SwiftUI

struct TrainingTimerSetup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isDurationFocused: Bool
    @State private var duration = ""

    private var minutes: Int? {
        guard let value = Int(duration.trimmingCharacters(in: .whitespacesAndNewlines)),
              TrainingTimer.allowedMinutes.contains(value) else { return nil }
        return value
    }

    var body: some View {
        let range = TrainingTimer.allowedMinutes
        VStack(alignment: .leading, spacing: 16) {
            Text("Таймер").font(.headline)
            TextField("Минуты", text: $duration, prompt: Text("От \(range.lowerBound) до \(range.upperBound) минут"))
                .focused($isDurationFocused)
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Запустить") {
                    guard let minutes else { return }
                    model.startTrainingTimer(minutes: minutes)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(minutes == nil || model.trainingTimer != nil)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { isDurationFocused = true }
    }
}

@MainActor
final class TrainingTimerWindow {
    private var panel: NSPanel?

    func show(model: AppModel) {
        guard model.trainingTimer != nil else { return }
        if let panel {
            panel.orderFrontRegardless()
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 70),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.title = "Таймер"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentViewController = NSHostingController(rootView:
            TrainingTimerWindowContent(hide: { [weak self] in self?.hide() }).environment(model))
        if let screen = NSApp.keyWindow?.screen ?? NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - panel.frame.width - 16, y: frame.maxY - 16))
        } else {
            panel.center()
        }
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }
}

private struct TrainingTimerWindowContent: View {
    @Environment(AppModel.self) private var model
    let hide: () -> Void

    var body: some View {
        Group {
            if let timer = model.trainingTimer { TrainingTimerControls(timer: timer) }
        }
        .padding(14)
        .frame(width: 460, height: 70)
        .onChange(of: model.trainingTimer == nil) { _, inactive in
            if inactive { hide() }
        }
    }
}

struct TrainingTimerControls: View {
    @Environment(AppModel.self) private var model
    let timer: TrainingTimer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = ContinuousClock.now
            let remaining = timer.seconds(at: now)
            HStack(spacing: 12) {
                Label("Таймер", systemImage: "timer")
                Text(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))))
                    .font(.title2.monospacedDigit())
                    .accessibilityLabel("Осталось \(remaining) секунд")
                if remaining == 0 { Text("Время вышло").foregroundStyle(.secondary) }
                Spacer()
                if remaining > 0 {
                    Button(timer.isRunning(at: now) ? "Пауза" : "Продолжить") {
                        model.toggleTrainingTimer()
                    }
                }
                Button(remaining == 0 ? "Закрыть" : "Сбросить") { model.resetTrainingTimer() }
            }
        }
    }
}
