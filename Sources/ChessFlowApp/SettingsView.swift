import SwiftUI
import ChessDomain

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var zone = TimeZone.current.identifier
    @State private var timeControl: RapidTimeControl = .tenZero
    @State private var importingWorkbook = false
    @State private var chessComUsername = ""
    @State private var lichessUsername = ""
    @State private var todaySections = TodaySections()
    @State private var puzzleSubtopic = ""
    @State private var theorySubtopic = ""

    private static let standardZones = Set(TimeZone.knownTimeZoneIdentifiers).union(["UTC"])

    private var zones: [String] {
        Self.standardZones.union([zone, TimeZone.current.identifier]).sorted()
    }

    var body: some View {
        Form {
            Text(model.snapshot?.profile == nil ? "Первоначальная настройка" : "Профиль")
                .font(.title2)
            Picker("Основной контроль (рапид)", selection: $timeControl) {
                ForEach(RapidTimeControl.allCases, id: \.self) { control in
                    Text(control.rawValue).tag(control)
                }
            }
            .pickerStyle(.menu)
            Picker("Часовой пояс", selection: $zone) {
                ForEach(zones, id: \.self) { identifier in
                    Text(identifier.replacingOccurrences(of: "_", with: " ")).tag(identifier)
                }
            }
            .pickerStyle(.menu)
            Section("Показывать на экране «Сегодня»") {
                Toggle("Задачи", isOn: $todaySections.tactics)
                Toggle("Игра", isOn: $todaySections.game)
                Toggle("Анализ партий", isOn: $todaySections.review)
                Toggle("Теория", isOn: $todaySections.lesson)
            }
            Button("Сохранить настройки") {
                let selectedSections = todaySections
                Task { await model.configure(zone: zone, timeControl: timeControl, todaySections: selectedSections) }
            }
            .disabled(model.busy)
            if todaySections.tactics { subtopicSettings("Подтемы задач", activity: .tactics, name: $puzzleSubtopic) }
            if todaySections.lesson { subtopicSettings("Подтемы теории", activity: .lesson, name: $theorySubtopic) }
            if model.snapshot?.profile != nil { Section { BackupView() } }
            if model.snapshot?.profile != nil {
                Section("Публичные завершённые партии") {
                    TextField("Ник chess.com", text: $chessComUsername)
                    Button("Сохранить ник chess.com") { Task { await model.setUsername(chessComUsername, for: .chessCom) } }
                        .disabled(model.busy || model.activeProvider == .chessCom)
                    TextField("Ник lichess", text: $lichessUsername)
                    Button("Сохранить ник lichess") { Task { await model.setUsername(lichessUsername, for: .lichess) } }
                        .disabled(model.busy || model.activeProvider == .lichess)
                    Text("Пароли не нужны. Каждую площадку можно подключить отдельно; пустой ник отключает будущую загрузку, сохраняя библиотеку.")
                }
                if model.snapshot?.workbookBatches.isEmpty == true {
                    Section("Перенос истории") {
                        Button("Импорт XLSX…") { importingWorkbook = true }.disabled(model.busy)
                        Text("Книга читается без изменения. Перенос возможен только после предпросмотра и подтверждения.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            todaySections = model.snapshot?.todaySections ?? .init()
            if let profile = model.snapshot?.profile {
                zone = profile.timeZoneID
                timeControl = profile.timeControl
            }
            chessComUsername = model.snapshot?.gameLibrary.connections[.chessCom]?.username ?? ""
            lichessUsername = model.snapshot?.gameLibrary.connections[.lichess]?.username ?? ""
        }
        .onChange(of: model.snapshot?.profile?.timeZoneID) { _, identifier in if let identifier { zone = identifier } }
        .onChange(of: model.snapshot?.profile?.timeControl) { _, control in if let control { timeControl = control } }
        .onChange(of: model.snapshot?.todaySections) { _, sections in
            if let sections { todaySections = sections }
        }
        .onChange(of: model.snapshot?.gameLibrary.connections[.chessCom]?.username) { _, name in chessComUsername = name ?? "" }
        .onChange(of: model.snapshot?.gameLibrary.connections[.lichess]?.username) { _, name in lichessUsername = name ?? "" }
        .sheet(isPresented: $importingWorkbook) {
            WorkbookImportView(load: { url in try await model.previewWorkbook(url) },
                               apply: { preview, confirmation in try await model.applyWorkbook(preview, confirmation) })
        }
    }

    private func subtopicSettings(_ title: String, activity: Activity, name: Binding<String>) -> some View {
        Section(title) {
            let topics = model.snapshot?.subtopics(for: activity) ?? []
            ForEach(topics, id: \.self) { topic in
                HStack {
                    Text(TrainingSubtopics.title(topic, for: activity))
                    Spacer()
                    Button("Удалить") {
                        Task {
                            do { try await model.retireSubtopic(topic, for: activity) }
                            catch { model.error = error.localizedDescription }
                        }
                    }.disabled(model.busy)
                }
            }
            HStack {
                TextField("Новая подтема", text: name)
                Button("Добавить") {
                    let entered = name.wrappedValue
                    Task {
                        do {
                            try await model.addSubtopic(entered, for: activity)
                            if name.wrappedValue == entered { name.wrappedValue = "" }
                        } catch { model.error = error.localizedDescription }
                    }
                }
                .disabled(model.busy || model.snapshot == nil || name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
