import Foundation

extension TrainingSnapshot {
    public mutating func upsert(_ session: TrainingSession) throws {
        try session.validate()
        var candidate = self
        if let index = candidate.sessions.firstIndex(where: { $0.id == session.id }) { candidate.sessions[index] = session }
        else { candidate.sessions.append(session) }
        if let taskID = session.planTaskID {
            for planIndex in candidate.plans.indices {
                if let taskIndex = candidate.plans[planIndex].tasks.firstIndex(where: { $0.id == taskID }) {
                    candidate.plans[planIndex].tasks[taskIndex].status = session.status
                    candidate.plans[planIndex].tasks[taskIndex].actualMinutes = session.actualMinutes
                }
            }
        }
        try candidate.validate()
        self = candidate
    }
    public func history(day: LocalDay? = nil, activity: Activity? = nil) -> [TrainingSession] {
        sessions.filter { session in
            guard day == nil || session.day == day else { return false }
            let category = session.journalCategory
            guard Activity.journalCategories.contains(category) else { return false }
            guard let activity else { return true }
            return Activity.scoreModes.contains(activity) ? session.activity == activity : category == activity
        }
            .sorted { $0.day == $1.day ? $0.id.uuidString < $1.id.uuidString : $0.day > $1.day }
    }
}

public enum ResultKind: String, CaseIterable, Identifiable {
    case unknown, completion, count, score, wins, correct, percentageOnly, rawUnmapped
    public var id: Self { self }
    public static func entryChoices(for activity: Activity, topic: String = "") -> [Self] {
        switch activity {
        case .game: [.wins]
        case .tactics: TrainingSubtopics.isStudies(topic) ? [.count] : [.correct]
        case .rushThreeMinutes, .rushSurvival, .storm, .streak: [.count]
        default: []
        }
    }

    public static func usualChoices(for activity: Activity) -> [Self] {
        let measured: [Self]
        switch activity {
        case .game: measured = [.wins]
        case .tactics: measured = [.correct]
        case .rushThreeMinutes, .rushSurvival, .storm, .streak: measured = [.count]
        case .lesson, .review, .repetition, .other: measured = []
        }
        return measured + [.completion, .unknown]
    }

    public var title: String {
        switch self {
        case .unknown: "Неизвестно"
        case .completion: "Только факт выполнения"
        case .count: "Количество"
        case .score: "Очки (старая запись)"
        case .wins: "Побед / игр"
        case .correct: "Верно / попыток"
        case .percentageOnly: "Процент без знаменателя"
        case .rawUnmapped: "Исходный неподтверждённый текст"
        }
    }
}

public enum SessionEntryRules {
    public static let statuses: [SessionStatus] = [.completed, .skipped]

    public static func result(activity: Activity, status: SessionStatus, kind: ResultKind,
                              primary: String, secondary: String, existing: TrainingResult? = nil,
                              preserveExisting: Bool = false, topic: String = "") throws -> TrainingResult {
        guard statuses.contains(status) else { throw DomainError.invalid("Выберите «Выполнено» или «Пропущено».") }
        if status == .skipped { return existing ?? .unknown }
        let choices = ResultKind.entryChoices(for: activity, topic: topic)
        if choices.isEmpty { return existing ?? .completion }
        if preserveExisting, let existing { return existing }
        guard choices.contains(kind) else { throw DomainError.invalid("Выберите результат занятия.") }
        return try TrainingResult.input(kind: kind, primary: primary, secondary: secondary)
    }

    public static func validateManual(_ session: TrainingSession, replacing previous: TrainingSession?, in snapshot: TrainingSnapshot) throws {
        // Pending drafts remain valid for internal workflows; the entry form only offers terminal statuses.
        guard session.status == .completed else { return }
        let category = session.journalCategory
        let sameTopic = previous?.id == session.id && previous?.activity == session.activity
            && previous.map { TrainingSubtopics.key(TrainingSubtopics.canonical($0.topic, for: category)) }
                == TrainingSubtopics.key(TrainingSubtopics.canonical(session.topic, for: category))
        if (category == .tactics && !Activity.scoreModes.contains(session.activity)) || category == .lesson {
            let topic = TrainingSubtopics.key(TrainingSubtopics.canonical(session.topic, for: category))
            let historicalTopic = sameTopic && previous?.status != .pending
            guard historicalTopic || snapshot.subtopics(for: category).contains(where: { TrainingSubtopics.key($0) == topic }) else {
                throw DomainError.invalid("Подтема удалена или недоступна. Выберите другую подтему.")
            }
        }
        if sameTopic, previous?.status == .completed, previous?.result == session.result { return }
        let mode = session.activity == .lesson ? category : session.activity
        let choices = ResultKind.entryChoices(for: mode, topic: session.topic)
        if choices.isEmpty {
            guard session.result == .completion || session.result == .unknown else {
                throw DomainError.invalid("Для этого занятия достаточно статуса.")
            }
        } else if !choices.contains(session.result.inputFields.kind) {
            throw DomainError.invalid("Результат не соответствует выбранному занятию и подтеме.")
        }
    }
}
extension TrainingResult {
    public static func input(kind: ResultKind, primary: String, secondary: String) throws -> Self {
        let missing = DomainError.invalid("Введите числовой результат; пустое значение не означает ноль.")
        let number = primary.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let totalText = secondary.trimmingCharacters(in: .whitespaces)
        let result: Self
        switch kind {
        case .unknown: result = .unknown
        case .completion: result = .completion
        case .count:
            guard let value = Int(number) else { throw missing }; result = .count(value)
        case .score:
            guard let value = Double(number), let total = Int(totalText) else { throw missing }
            result = .score(value, total: total)
        case .wins:
            guard let wins = Int(number), let total = Int(totalText) else {
                throw DomainError.invalid("Введите целое число побед и целое число игр.")
            }
            result = .wins(wins, total: total)
        case .correct:
            guard let value = Int(number), let total = Int(totalText) else { throw missing }
            result = .correct(value, attempted: total)
        case .percentageOnly:
            guard let value = Double(number) else { throw missing }; result = .percentageOnly(value)
        case .rawUnmapped: result = .rawUnmapped(primary)
        }
        try result.validate()
        return result
    }
    public var inputFields: (kind: ResultKind, primary: String, secondary: String) {
        switch self {
        case .unknown: (.unknown, "", "")
        case .completion: (.completion, "", "")
        case .count(let count): (.count, String(count), "")
        case .score(let score, let total): (.score, String(score), String(total))
        case .wins(let wins, let total): (.wins, String(wins), String(total))
        case .correct(let correct, let total): (.correct, String(correct), String(total))
        case .percentageOnly(let percent): (.percentageOnly, String(percent), "")
        case .rawUnmapped(let text): (.rawUnmapped, text, "")
        }
    }
}
