import SwiftUI
import ChessDomain

struct JournalView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Activity?
    @State private var dayFilter = ""
    let editSession: (SessionEditorRequest) -> Void

    private var rows: [TrainingSession] {
        let day = dayFilter.isEmpty ? nil : try? LocalDay(dayFilter)
        if !dayFilter.isEmpty && day == nil { return [] }
        return model.snapshot?.history(day: day, activity: filter) ?? []
    }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Журнал").font(.largeTitle)
                Spacer()
            }
            HStack {
                Picker("Тип", selection: $filter) {
                    Text("Все").tag(nil as Activity?)
                    ForEach(Activity.journalCategories, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                TextField("Дата: ГГГГ-ММ-ДД, пусто — все", text: $dayFilter)
            }
            if rows.isEmpty {
                ContentUnavailableView("Записей нет", systemImage: "book.closed", description: Text("Добавьте занятие во вкладке «Сегодня» или измените фильтр."))
            } else {
                List(rows) { session in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            let category = session.journalCategory.title
                            let subtopic = subtopicTitle(for: session)
                            Text("\(session.day.value) · \(category)").font(.headline)
                            if !subtopic.isEmpty, subtopic != category { Text(subtopic) }
                            Text(session.status.title)
                            if session.result != .unknown, session.result != .completion {
                                Text(session.result.display)
                            }
                            if !session.note.isEmpty { Text(session.note).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button("Изменить") { editSession(.existing(session.id)) }
                        if session.status == .pending {
                            Button("Отметить пропуск") {
                                var skipped = session; skipped.status = .skipped
                                Task { _ = await model.saveSession(skipped) }
                            }
                        }
                    }.padding(.vertical, 6).disabled(model.busy)
                }
            }
        }
        .padding(24)
    }

    private func subtopicTitle(for session: TrainingSession) -> String {
        guard session.journalCategory.showsJournalSubtopic else { return "" }
        if Activity.scoreModes.contains(session.activity) { return session.activity.title }
        if session.journalCategory == .tactics {
            let topic = TrainingTopic.puzzleSubtopic(for: session.topic) ?? TrainingTopic.ratedPuzzles.rawValue
            return TrainingTopic.displayTitle(for: topic)
        }
        if session.journalCategory == .lesson { return TrainingSubtopics.title(session.topic, for: .lesson) }
        return TrainingTopic.displayTitle(for: session.topic)
    }
}

extension Activity {
    var showsJournalSubtopic: Bool { self != .game && self != .review }
}

extension SessionStatus {
    var title: String {
        switch self { case .pending: "Запланировано"; case .completed: "Выполнено"; case .skipped: "Пропущено" }
    }
}

struct SessionEditor: View {
    @Environment(AppModel.self) private var model
    let context: SessionEditorContext
    private var session: TrainingSession? { context.session }
    let close: () -> Void
    let saveSession: (TrainingSession) async throws -> Void
    @State private var day = ""
    @State private var activity: Activity = .tactics
    @State private var topic = ""
    @State private var replacingLegacyResult = false
    @State private var status: SessionStatus = .completed
    @State private var note = ""
    @State private var kind: ResultKind = .correct
    @State private var primary = ""
    @State private var secondary = ""
    @State private var error: String?
    @State private var saving = false

    private var existingResult: TrainingResult? {
        context.existingResult(for: activity, topic: topic)
    }

    private var visibleResultKinds: [ResultKind] {
        ResultKind.entryChoices(for: activity, topic: topic)
    }

    private var preservesLegacyResult: Bool {
        guard session?.status != .pending, !replacingLegacyResult, let existingResult else { return false }
        return !visibleResultKinds.contains(existingResult.inputFields.kind)
    }

    private func topics(for category: Activity) -> [String] {
        guard let snapshot = model.snapshot else { return [] }
        return context.topics(for: category, snapshot: snapshot)
    }

    private func selectedTopic(for category: Activity) -> String {
        let current = TrainingSubtopics.canonical(topic, for: category)
        return topics(for: category).first { TrainingSubtopics.key($0) == TrainingSubtopics.key(current) } ?? ""
    }

    private func selectActivity(_ next: Activity) {
        guard next != activity else { return }
        activity = next
        replacingLegacyResult = false
        topic = (next == .tactics || next == .lesson) ? (topics(for: next).first ?? "") : ""
        kind = ResultKind.entryChoices(for: next, topic: topic).first ?? .completion
        primary = ""
        secondary = ""
    }

    private func selectPuzzleTopic(_ value: String) {
        let next = Activity(rawValue: value).flatMap { Activity.scoreModes.contains($0) ? $0 : nil } ?? .tactics
        selectActivity(next)
        topic = next == .tactics ? value : ""
        replacingLegacyResult = true
        if !visibleResultKinds.contains(kind) {
            kind = visibleResultKinds.first ?? .completion
            primary = ""
            secondary = ""
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Form {
                TextField("Дата: ГГГГ-ММ-ДД", text: $day)
                Picker("Занятие", selection: Binding(get: { activity.journalCategory }, set: { next in
                    guard next != activity.journalCategory else { return }
                    topic = ""
                    selectActivity(next)
                })) {
                    ForEach(Activity.journalCategories, id: \.self) { Text($0.title).tag($0) }
                }
                if activity.journalCategory == .tactics {
                    Picker("Подтема", selection: Binding(
                        get: { Activity.scoreModes.contains(activity) ? activity.rawValue : selectedTopic(for: .tactics) },
                        set: selectPuzzleTopic)) {
                        Text("Выберите подтему").tag("").disabled(true)
                        ForEach(topics(for: .tactics), id: \.self) { value in
                            Text(TrainingSubtopics.title(value, for: .tactics)).tag(value)
                        }
                        ForEach(Activity.scoreModes, id: \.self) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                } else if activity == .lesson {
                    Picker("Подтема", selection: Binding(
                        get: { selectedTopic(for: .lesson) }, set: { topic = $0 })) {
                        Text("Выберите подтему").tag("").disabled(true)
                        ForEach(topics(for: .lesson), id: \.self) { value in
                            Text(TrainingSubtopics.title(value, for: .lesson)).tag(value)
                        }
                    }
                }
                Picker("Статус", selection: $status) {
                    ForEach(SessionEntryRules.statuses, id: \.self) { Text($0.title).tag($0) }
                }
                if status == .completed, !visibleResultKinds.isEmpty {
                    if preservesLegacyResult, let existingResult {
                        Text("Сохранённый результат: \(existingResult.display)")
                        Button("Изменить результат") { replacingLegacyResult = true }
                    } else {
                        Picker("Результат", selection: $kind) {
                            ForEach(visibleResultKinds) { Text($0.title).tag($0) }
                        }
                        resultFields
                    }
                }
                TextField("Заметка", text: $note, axis: .vertical)
            }.formStyle(.grouped).disabled(saving)
            if let error {
                Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Отмена", action: close).keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                Button("Сохранить") { save() }.keyboardShortcut(.defaultAction).disabled(model.busy || saving)
            }
        }
        .padding(12)
        .onAppear {
            day = session?.day.value ?? (try? model.snapshot?.localDay(at: Date()).value) ?? ""
            if let session {
                activity = session.activity == .lesson ? session.journalCategory : session.activity
                topic = session.topic; status = session.status == .pending ? .completed : session.status
                note = session.note
                let fields = session.result.inputFields
                kind = visibleResultKinds.contains(fields.kind) ? fields.kind : (visibleResultKinds.first ?? .completion)
                primary = fields.primary; secondary = fields.secondary
            }
            if context.existingResult(for: activity) == nil, activity == .tactics || activity == .lesson {
                let choices = topics(for: activity)
                let canonical = TrainingSubtopics.canonical(topic, for: activity)
                if !choices.contains(where: { TrainingSubtopics.key($0) == TrainingSubtopics.key(canonical) }) {
                    topic = choices.first ?? ""
                }
                kind = visibleResultKinds.first ?? .completion
            }
        }
        .onChange(of: status) { _, value in
            if value == .completed { replacingLegacyResult = true }
            if value == .completed, activity == .game, kind != .wins {
                kind = .wins
                primary = ""
                secondary = ""
            }
        }
    }

    @ViewBuilder private var resultFields: some View {
        switch kind {
        case .unknown, .completion:
            EmptyView()
        case .correct:
            TextField("Решено верно", text: $primary)
            TextField("Всего попыток", text: $secondary)
        case .score:
            TextField("Набрано очков", text: $primary)
            TextField("Всего партий", text: $secondary)
        case .wins:
            TextField("Побед", text: $primary)
            TextField("Всего игр", text: $secondary)
        case .count:
            TextField("Количество", text: $primary)
        case .percentageOnly:
            TextField("Процент", text: $primary)
        case .rawUnmapped:
            TextField("Исходный текст", text: $primary)
        }
    }

    private func save() {
        guard !saving, !model.busy else { return }
        do {
            let parsedDay = try LocalDay(day)
            var edited = session ?? TrainingSession(day: parsedDay, activity: activity)
            edited.day = parsedDay
            if status == .completed, (activity == .tactics || activity == .lesson), topics(for: activity).isEmpty {
                throw DomainError.invalid("Добавьте подтему в настройках или выберите другое занятие.")
            }
            if activity.showsJournalSubtopic {
                edited.topic = topic
            } else if session?.activity != activity {
                edited.topic = ""
            }
            let keepsLegacyPuzzleCategory = session?.activity == .lesson && session?.journalCategory == .tactics
                && activity == .tactics && session?.topic == topic
            if !keepsLegacyPuzzleCategory {
                edited.activity = activity
            }
            edited.status = status; edited.note = note
            edited.result = try SessionEntryRules.result(activity: activity, status: status, kind: kind,
                                                        primary: primary, secondary: secondary,
                                                        existing: existingResult, preserveExisting: preservesLegacyResult, topic: topic)
            edited.provenance.confirmed = edited.result.inputFields.kind != .rawUnmapped
            try edited.validate()
            saving = true
            error = nil
            Task {
                defer { saving = false }
                do {
                    try await saveSession(edited)
                    close()
                } catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }
}
