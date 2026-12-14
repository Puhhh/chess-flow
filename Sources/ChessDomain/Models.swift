import Foundation

public enum DomainError: Error, LocalizedError, Equatable {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

public enum Provider: String, Codable, Sendable, CaseIterable {
    case chessCom, lichess
}
public enum RatingSource: String, Codable, Sendable { case user, provider }
public struct Rating: Codable, Equatable, Sendable {
    public var provider: Provider
    public var value: Int
    public var recordedAt: Date
    public var source: RatingSource
    public var control: String = "rapid"
    public init(provider: Provider, value: Int, recordedAt: Date, source: RatingSource) {
        self.provider = provider; self.value = value; self.recordedAt = recordedAt; self.source = source
    }
}

public enum RapidTimeControl: String, CaseIterable, Sendable {
    case tenZero = "10+0"
    case tenFive = "10+5"
    case fifteenTen = "15+10"
    case twentyZero = "20+0"
    case thirtyZero = "30+0"

    fileprivate var clock: (base: Int, increment: Int) {
        switch self {
        case .tenZero: (600, 0)
        case .tenFive: (600, 5)
        case .fifteenTen: (900, 10)
        case .twentyZero: (1_200, 0)
        case .thirtyZero: (1_800, 0)
        }
    }
}

public struct PlayerProfile: Codable, Equatable, Sendable {
    public static let defaultBudgetMinutes = 120

    public var budgetMinutes: Int
    public var timeZoneID: String
    public var ratings: [Rating]
    public let baseSeconds: Int
    public let incrementSeconds: Int
    public var timeControl: RapidTimeControl { supportedTimeControl ?? .tenZero }

    private var supportedTimeControl: RapidTimeControl? {
        RapidTimeControl.allCases.first { $0.clock.base == baseSeconds && $0.clock.increment == incrementSeconds }
    }

    public init(budgetMinutes: Int = Self.defaultBudgetMinutes, timeZoneID: String = TimeZone.current.identifier,
                ratings: [Rating] = [], timeControl: RapidTimeControl = .tenZero) throws {
        self.budgetMinutes = budgetMinutes; self.timeZoneID = timeZoneID; self.ratings = ratings
        (baseSeconds, incrementSeconds) = timeControl.clock
        try validate()
    }
    public func validate() throws {
        guard (120...180).contains(budgetMinutes), TimeZone(identifier: timeZoneID) != nil,
              supportedTimeControl != nil,
              ratings.allSatisfy({ $0.value >= 0 && $0.recordedAt.timeIntervalSince1970.isFinite && $0.control == "rapid" })
        else { throw DomainError.invalid("Проверьте бюджет 120–180 минут, часовой пояс, контроль времени и данные рейтинга.") }
    }
}

/// A Gregorian calendar day, deliberately independent of UTC instants.
public struct LocalDay: Codable, Hashable, Sendable, Comparable {
    public let value: String
    public init(_ value: String) throws {
        let formatter = Self.formatter(timeZone: TimeZone(secondsFromGMT: 0)!)
        guard value.count == 10, let date = formatter.date(from: value), formatter.string(from: date) == value
        else { throw DomainError.invalid("Некорректная календарная дата.") }
        self.value = value
    }
    public init(date: Date, timeZoneID: String) throws {
        guard let zone = TimeZone(identifier: timeZoneID), date.timeIntervalSince1970.isFinite
        else { throw DomainError.invalid("Некорректный часовой пояс или дата.") }
        value = Self.formatter(timeZone: zone).string(from: date)
    }
    private static func formatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone; formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        return formatter
    }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
    public func validate() throws { _ = try Self(value) }
}

public enum TrainingResult: Codable, Equatable, Sendable {
    case unknown, completion
    case count(Int)
    case score(Double, total: Int)
    case wins(Int, total: Int)
    case correct(Int, attempted: Int)
    case percentageOnly(Double)
    case rawUnmapped(String)

    public func validate() throws {
        let valid: Bool
        switch self {
        case .unknown, .completion: valid = true
        case .count(let count): valid = count >= 0
        case .score(let score, let total): valid = score.isFinite && total > 0 && score >= 0 && score <= Double(total)
        case .wins(let wins, let total): valid = total > 0 && (0...total).contains(wins)
        case .correct(let correct, let attempted): valid = attempted > 0 && correct >= 0 && correct <= attempted
        case .percentageOnly(let percent): valid = percent.isFinite && (0...100).contains(percent)
        case .rawUnmapped(let text): valid = text.count <= 10_000
        }
        guard valid else { throw DomainError.invalid("Некорректный результат: проверьте числитель и знаменатель.") }
    }
    public var fraction: Double? {
        switch self {
        case .score(let score, let total) where total > 0: return score / Double(total)
        case .wins(let wins, let total) where total > 0: return Double(wins) / Double(total)
        case .correct(let correct, let attempted) where attempted > 0: return Double(correct) / Double(attempted)
        case .percentageOnly(let value): return value / 100
        default: return nil
        }
    }
    public var attempts: Int? {
        if case .correct(_, let attempted) = self { return attempted }; return nil
    }
    public var display: String {
        switch self {
        case .unknown: return "Неизвестно"
        case .completion: return "Выполнено"
        case .count(let count): return "Счёт: \(count)"
        case .score(let value, let total): return "Доля очков: \(value) / \(total) (\(percentText))"
        case .wins(let wins, let total): return "Побед / игр: \(wins) / \(total) (\(percentText))"
        case .correct(let value, let total): return "Точность: \(value) / \(total) (\(percentText))"
        case .percentageOnly(let value): return "\(value)% — число попыток неизвестно"
        case .rawUnmapped(let text): return "Не подтверждено: \(text)"
        }
    }
    private var percentText: String { fraction.map { String(format: "%.1f%%", $0 * 100) } ?? "—" }
}

public enum Activity: String, Codable, Sendable, CaseIterable {
    case tactics, game, review, lesson, repetition, rushThreeMinutes, rushSurvival, storm, streak, other
    public static let scoreModes: [Self] = [.rushThreeMinutes, .rushSurvival, .storm, .streak]
    public static let journalCategories: [Self] = [.tactics, .game, .review, .lesson]

    public var journalCategory: Self { Self.scoreModes.contains(self) ? .tactics : self }

    public func journalCategory(forTopic topic: String) -> Self {
        if self == .lesson, TrainingTopic.knownPuzzleTopic(for: topic) != nil { return .tactics }
        return journalCategory
    }

    public var title: String {
        switch self {
        case .tactics: "Задачи"
        case .game: "Игра"
        case .review: "Анализ партий"
        case .lesson: "Теория"
        case .repetition: "Повторение"
        case .rushThreeMinutes: "Rush 3 min"
        case .rushSurvival: "Rush survival"
        case .storm: "Storm"
        case .streak: "Streak"
        case .other: "Другое"
        }
    }
}
public enum SessionStatus: String, Codable, Sendable, CaseIterable { case pending, completed, skipped }
public struct Provenance: Codable, Equatable, Sendable {
    public var source: String
    public var fingerprint: String?
    public var sheet: String?
    public var coordinate: String?
    public var rawValue: String?
    public var formula: String?
    public var cachedValue: String?
    public var cellType: String?
    public var cellStyle: String?
    public var cachedValueType: String?
    public var confirmed: Bool
    public init(source: String = "manual", fingerprint: String? = nil, sheet: String? = nil,
                coordinate: String? = nil, rawValue: String? = nil, formula: String? = nil,
                cachedValue: String? = nil, confirmed: Bool = true, cellType: String? = nil,
                cellStyle: String? = nil, cachedValueType: String? = nil) {
        self.source = source; self.fingerprint = fingerprint; self.sheet = sheet; self.coordinate = coordinate
        self.rawValue = rawValue; self.formula = formula; self.cachedValue = cachedValue; self.confirmed = confirmed
        self.cellType = cellType; self.cellStyle = cellStyle; self.cachedValueType = cachedValueType
    }
}
public struct TrainingSession: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var day: LocalDay
    public var activity: Activity
    public var topic: String
    public var status: SessionStatus
    public var actualMinutes: Int?
    public var result: TrainingResult
    public var note: String
    public var provenance: Provenance
    public var planTaskID: UUID?
    public var excluded: Bool
    public var difficulty: String?
    public var exerciseSource: String?

    public var journalCategory: Activity { activity.journalCategory(forTopic: topic) }

    public init(id: UUID = UUID(), day: LocalDay, activity: Activity, topic: String = "",
                status: SessionStatus = .completed, actualMinutes: Int? = nil,
                result: TrainingResult = .unknown, note: String = "", provenance: Provenance = Provenance(),
                planTaskID: UUID? = nil, excluded: Bool = false, difficulty: String? = nil, exerciseSource: String? = nil) {
        self.id = id; self.day = day; self.activity = activity; self.topic = topic; self.status = status
        self.actualMinutes = actualMinutes; self.result = result; self.note = note; self.provenance = provenance
        self.planTaskID = planTaskID; self.excluded = excluded; self.difficulty = difficulty
        self.exerciseSource = exerciseSource
    }
    public func validate() throws {
        try day.validate(); try result.validate()
        guard actualMinutes.map({ $0 >= 0 }) ?? true, topic.count <= 10_000, note.count <= 10_000 else {
            throw DomainError.invalid("Время не может быть отрицательным; текст ограничен 10000 символами.")
        }
        guard (exerciseSource?.count ?? 0) <= 100, (difficulty?.count ?? 0) <= 100 else {
            throw DomainError.invalid("Источник упражнений и сложность ограничены 100 символами.")
        }
    }
}

public struct PlanTask: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var activity: Activity
    public var topic: String
    public var minutes: Int
    public var status: SessionStatus = .pending
    public var actualMinutes: Int?
    public var resourceID: String
    public var instruction: String
    public var criterion: String
    public var explanation: String
    public internal(set) var evidence: [TrainingEvidence]

    public init(id: UUID = UUID(), activity: Activity, topic: String, minutes: Int,
                status: SessionStatus = .pending, actualMinutes: Int? = nil, resourceID: String,
                instruction: String, criterion: String, explanation: String, evidence: [TrainingEvidence] = []) {
        self.id = id; self.activity = activity; self.topic = topic; self.minutes = minutes
        self.status = status; self.actualMinutes = actualMinutes; self.resourceID = resourceID
        self.instruction = instruction; self.criterion = criterion; self.explanation = explanation
        self.evidence = evidence
    }

    private enum CodingKeys: String, CodingKey {
        case id, activity, topic, minutes, status, actualMinutes, resourceID, instruction, criterion, explanation, evidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        activity = try container.decode(Activity.self, forKey: .activity)
        topic = try container.decode(String.self, forKey: .topic)
        minutes = try container.decode(Int.self, forKey: .minutes)
        status = try container.decode(SessionStatus.self, forKey: .status)
        actualMinutes = try container.decodeIfPresent(Int.self, forKey: .actualMinutes)
        resourceID = try container.decode(String.self, forKey: .resourceID)
        instruction = try container.decode(String.self, forKey: .instruction)
        criterion = try container.decode(String.self, forKey: .criterion)
        explanation = try container.decode(String.self, forKey: .explanation)
        evidence = try container.decodeIfPresent([TrainingEvidence].self, forKey: .evidence) ?? []
    }
}
public struct DailyPlan: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var day: LocalDay
    public var budgetMinutes: Int
    public var ruleVersion: Int = 1
    public var tasks: [PlanTask]

    public var completedMinutes: Int {
        tasks.reduce(0) { total, task in
            guard task.status == .completed else { return total }
            let (sum, overflow) = total.addingReportingOverflow(task.actualMinutes ?? task.minutes)
            return overflow ? .max : sum
        }
    }

    public var remainingMinutes: Int {
        let budget = max(0, budgetMinutes)
        return budget - min(budget, completedMinutes)
    }

    public init(day: LocalDay, budgetMinutes: Int, tasks: [PlanTask] = []) {
        self.day = day; self.budgetMinutes = budgetMinutes; self.tasks = tasks
    }
    public func validate() throws {
        try day.validate()
        // Recording actual time can exceed the original budget before the next replan.
        let pendingMinutes = tasks.lazy.filter { $0.status == .pending }.reduce(0.0) { $0 + Double($1.minutes) }
        guard (120...180).contains(budgetMinutes), tasks.allSatisfy({
            $0.minutes > 0 && ($0.actualMinutes.map { $0 >= 0 } ?? true)
        }), Set(tasks.map(\.id)).count == tasks.count,
        pendingMinutes <= Double(budgetMinutes) else {
            throw DomainError.invalid("Некорректный бюджет или задания плана.")
        }
    }
}
