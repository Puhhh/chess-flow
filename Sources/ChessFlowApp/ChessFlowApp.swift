import SwiftUI
import AppKit
import ChessDomain

@main
struct ChessFlowApp: App {
    @NSApplicationDelegateAdaptor(TrainerAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup("Chess Flow") {
            RootView(openTimerWindow: { appDelegate.timerWindow.show(model: model) },
                     editSession: { appDelegate.sessionEditor.show($0, model: model) },
                     openAnalysis: { appDelegate.analysisWindow.show($0, model: model) })
                .environment(model)
                .frame(minWidth: 900, minHeight: 620)
                .onChange(of: model.trainingTimer != nil) { _, active in
                    if active { appDelegate.timerWindow.show(model: model) }
                    else { appDelegate.timerWindow.hide() }
                }
        }
    }
}

@MainActor
final class TrainerAppDelegate: NSObject, NSApplicationDelegate {
    let timerWindow = TrainingTimerWindow()
    let sessionEditor = SessionEditorWindow()
    let analysisWindow = AnalysisDetailWindow()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
              let image = NSImage(contentsOf: url), image.isValid else { return }
        NSApplication.shared.applicationIconImage = image
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    let openTimerWindow: () -> Void
    let editSession: (SessionEditorRequest) -> Void
    let openAnalysis: (LibraryGame) -> Void
    var body: some View {
        @Bindable var model = model
        Group {
            if model.snapshot == nil {
                VStack(spacing: 16) {
                    Text("Chess Flow").font(.largeTitle)
                    if model.busy { ProgressView("Открытие журнала…") }
                    else { Button("Открыть хранилище повторно") { Task { await model.open() } } }
                }
            } else if model.snapshot?.profile == nil {
                SettingsView()
            } else {
                NavigationSplitView {
                    List {
                        NavigationLink("Сегодня") { TodayView(openTimerWindow: openTimerWindow, editSession: editSession) }
                        NavigationLink("Статистика") { StatisticsView() }
                        NavigationLink("Партии") { GameLibraryScreen(openAnalysis: openAnalysis) }
                        NavigationLink("Журнал") { JournalView(editSession: editSession) }
                        NavigationLink("Настройки") { SettingsView() }
                    }
                    .navigationTitle("Chess Flow")
                } detail: { TodayView(openTimerWindow: openTimerWindow, editSession: editSession) }
            }
        }
        .task { if model.snapshot == nil { await model.open() } }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("Понятно") { model.error = nil }
            } message: { Text(model.error ?? "") }
    }
}
