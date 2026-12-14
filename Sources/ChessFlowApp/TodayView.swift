import SwiftUI
import ChessDomain

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var settingTimer = false
    let openTimerWindow: () -> Void
    let editSession: (SessionEditorRequest) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let day = try? model.snapshot?.localDay(at: context.date)
            let plan = model.snapshot?.plans.first { $0.day == day }
            let sections = model.snapshot?.todaySections ?? .init()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Сегодня").font(.largeTitle)
                            Text(day?.value ?? "—").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Добавить") { editSession(.new) }.disabled(model.busy)
                        Button(model.trainingTimer == nil ? "Таймер" : "Окно таймера") {
                            if model.trainingTimer == nil { settingTimer = true }
                            else { openTimerWindow() }
                        }
                        if model.snapshot?.resourceAvailability.disabledIDs.isEmpty == false {
                            Button("Восстановить доступность ресурсов") {
                                Task { await model.restoreResourceAvailability() }
                            }.disabled(model.busy)
                        }
                        Button("Обновить оставшиеся") { Task { await model.replanToday(at: context.date) } }
                            .disabled(model.busy)
                    }
                    if let timer = model.trainingTimer {
                        TrainingTimerControls(timer: timer)
                            .padding(14)
                            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let plan {
                        let pendingTasks = plan.tasks.filter { $0.status == .pending && sections.includes($0.activity) }
                        if pendingTasks.isEmpty {
                            Text(sections.isEmpty
                                 ? "Выберите занятия для экрана «Сегодня» в настройках."
                                 : "В выбранных разделах больше нет запланированных занятий.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(pendingTasks) { task in
                            VStack(alignment: .leading, spacing: 9) {
                                Text(task.activity.title).font(.title3.bold())
                                if (task.activity == .lesson || task.activity == .tactics),
                                   model.snapshot?.subtopics.isRetired(task.topic, for: task.activity) != true {
                                    let topic = task.activity == .tactics && task.topic == TrainingTopic.calculation.rawValue
                                        ? "Смешанные задачи" : TrainingTopic.displayTitle(for: task.topic)
                                    if !topic.isEmpty, topic != task.activity.title {
                                        Text(topic).font(.headline)
                                    }
                                }
                                ViewThatFits(in: .horizontal) {
                                    HStack {
                                        resourceLinks(for: task)
                                        taskActions(for: task, day: plan.day)
                                    }
                                    VStack(alignment: .leading, spacing: 8) {
                                        resourceLinks(for: task)
                                        taskActions(for: task, day: plan.day)
                                    }
                                }.disabled(model.busy)
                            }
                            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                        }
                    } else {
                        Text("План ещё не сохранён.")
                        Button("Создать план") { Task { await model.ensureToday(at: context.date) } }.disabled(model.busy)
                    }
                }.padding(28)
            }
            .task(id: day) { await model.ensureToday(at: context.date) }
        }
        .sheet(isPresented: $settingTimer) {
            TrainingTimerSetup()
        }
    }

    private func resourceLinks(for task: PlanTask) -> some View {
        HStack {
            if task.activity == .game {
                resourceButton("Играть на Chess.com", id: "game-chesscom")
                resourceButton("Играть на Lichess", id: "game-lichess")
            } else {
                resourceButton("Открыть задание", id: task.resourceID)
            }
        }
    }

    private func resourceButton(_ title: String, id: String) -> some View {
        Button(title) {
            do { openURL(try ResourceCatalog.browserURL(id: id)) }
            catch { model.error = error.localizedDescription }
        }
        .disabled(model.snapshot?.resourceAvailability.disabledIDs.contains(id) ?? false)
    }

    private func taskActions(for task: PlanTask, day: LocalDay) -> some View {
        HStack {
            Button("Результат") { editSession(.planResult(task.id)) }
            Button("Пропустить") {
                let session = TrainingSession(day: day, activity: task.activity,
                    topic: task.topic, status: .skipped, planTaskID: task.id)
                Task { _ = await model.saveSession(session) }
            }
        }
    }
}
