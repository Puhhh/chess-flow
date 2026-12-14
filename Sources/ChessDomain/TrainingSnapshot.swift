import Foundation

public struct TrainingSnapshot: Codable, Equatable, Sendable {
    public var formatVersion = 1
    public var profile: PlayerProfile?
    public var sessions: [TrainingSession] = []
    public var plans: [DailyPlan] = []
    public var resourceAvailability = ResourceAvailability()
    public var workbookBatches: [WorkbookImportBatch] = []
    public var gameLibrary = GameLibrary()
    public var analyses: [String: AnalysisRecord] = [:]
    public var todaySections = TodaySections()
    public var subtopics = TrainingSubtopics()
    public init() {}
    private enum CodingKeys: String, CodingKey { case formatVersion, profile, sessions, plans, resourceAvailability, workbookBatches, gameLibrary, analyses, todaySections, subtopics }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        profile = try container.decodeIfPresent(PlayerProfile.self, forKey: .profile)
        sessions = try container.decode([TrainingSession].self, forKey: .sessions)
        plans = try container.decode([DailyPlan].self, forKey: .plans)
        resourceAvailability = try container.decodeIfPresent(ResourceAvailability.self, forKey: .resourceAvailability) ?? .init()
        workbookBatches = try container.decodeIfPresent([WorkbookImportBatch].self, forKey: .workbookBatches) ?? []
        gameLibrary = try container.decodeIfPresent(GameLibrary.self, forKey: .gameLibrary) ?? .init()
        analyses = try container.decodeIfPresent([String: AnalysisRecord].self, forKey: .analyses) ?? [:]
        todaySections = try container.decodeIfPresent(TodaySections.self, forKey: .todaySections) ?? .init()
        subtopics = try container.decodeIfPresent(TrainingSubtopics.self, forKey: .subtopics) ?? .init()
    }
    public mutating func configure(budgetMinutes: Int, timeZoneID: String, initialRating: Int, now: Date) throws {
        let ratings = profile?.ratings ?? [Rating(provider: .chessCom, value: initialRating, recordedAt: now, source: .user)]
        let updated = try PlayerProfile(budgetMinutes: budgetMinutes, timeZoneID: timeZoneID, ratings: ratings)
        profile = updated
    }
    public func localDay(at date: Date) throws -> LocalDay {
        guard let profile else { throw DomainError.invalid("Сначала настройте профиль.") }
        return try LocalDay(date: date, timeZoneID: profile.timeZoneID)
    }
    public func validate() throws {
        guard formatVersion == 1 else { throw DomainError.invalid("Версия данных не поддерживается.") }
        try profile?.validate()
        try subtopics.validate()
        try gameLibrary.validate()
        for (key, record) in analyses {
            guard key == record.gameKey, gameLibrary.games[key]?.isAnalysisEligible == true else {
                throw DomainError.invalid("Источник анализа отсутствует или его нельзя анализировать.")
            }
            try record.validate()
        }
        try sessions.forEach { try $0.validate() }
        try plans.forEach { try $0.validate() }
        let tasks = plans.flatMap(\.tasks).map(\.id)
        let taskIDs = Set(tasks)
        let sessionIDs = Set(sessions.map(\.id))
        guard Set(sessions.map(\.id)).count == sessions.count,
              Set(plans.map(\.id)).count == plans.count,
              Set(plans.map(\.day)).count == plans.count,
              taskIDs.count == tasks.count,
              sessions.allSatisfy({ $0.planTaskID.map { taskIDs.contains($0) } ?? true }),
              Set(workbookBatches.map(\.id)).count == workbookBatches.count,
              workbookBatches.allSatisfy({ batch in
                  batch.contentSHA256.count == 64 && batch.contentSHA256.allSatisfy(\.isHexDigit) &&
                  batch.importedAt.timeIntervalSince1970.isFinite &&
                  (batch.insertedSessionIDs + batch.replacedSessionIDs).allSatisfy { sessionIDs.contains($0) }
              }) else {
            throw DomainError.invalid("Повторяющиеся идентификаторы, дни или отсутствующие связи плана.")
        }
    }
}
