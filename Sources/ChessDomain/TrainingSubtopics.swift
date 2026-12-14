import Foundation

/// Custom names are immutable local labels, never resource IDs or URLs.
public struct TrainingSubtopics: Codable, Equatable, Sendable {
    public private(set) var puzzles: [String] = []
    public private(set) var theory: [String] = []
    public private(set) var retiredPuzzles: [String] = []
    public private(set) var retiredTheory: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case puzzles, theory, retiredPuzzles, retiredTheory }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        puzzles = try values.decode([String].self, forKey: .puzzles)
        theory = try values.decode([String].self, forKey: .theory)
        retiredPuzzles = try values.decodeIfPresent([String].self, forKey: .retiredPuzzles) ?? []
        retiredTheory = try values.decodeIfPresent([String].self, forKey: .retiredTheory) ?? []
    }

    public static func standard(for activity: Activity) -> [String] {
        if activity == .lesson {
            return [TheorySubtopic.lecture.rawValue, TheorySubtopic.opening.rawValue,
                    TrainingTopic.openingWhite.rawValue, TrainingTopic.openingBlack.rawValue,
                    TheorySubtopic.classicGames.rawValue]
        }
        return TrainingTopic.puzzleSubtopics.map(\.rawValue)
    }

    public static func isStudies(_ value: String) -> Bool {
        ["этюд", "этюды", "этюда"].contains(key(value))
    }

    public static func isGamePlans(_ value: String) -> Bool {
        [TrainingTopic.gamePlans.rawValue, TrainingTopic.gamePlans.title].contains { key($0) == key(value) }
    }

    public func isRetired(_ value: String, for activity: Activity) -> Bool {
        if activity == .lesson, Self.isGamePlans(value) { return true }
        let marker = Self.key(Self.canonical(value, for: activity))
        return (activity == .lesson ? retiredTheory : retiredPuzzles).contains(marker)
    }

    public mutating func retire(_ value: String, for activity: Activity) throws {
        guard activity == .tactics || activity == .lesson else { throw DomainError.invalid("У этого занятия нет подтем.") }
        var candidate = self
        let marker = Self.key(Self.canonical(value, for: activity))
        if activity == .lesson {
            candidate.theory.removeAll { Self.key(Self.canonical($0, for: activity)) == marker }
            if !candidate.retiredTheory.contains(marker) { candidate.retiredTheory.append(marker) }
        } else {
            candidate.puzzles.removeAll { Self.key(Self.canonical($0, for: activity)) == marker }
            if !candidate.retiredPuzzles.contains(marker) { candidate.retiredPuzzles.append(marker) }
        }
        try candidate.validate()
        self = candidate
    }

    public static func key(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    public static func canonical(_ value: String, for activity: Activity) -> String {
        if activity == .lesson {
            return TheorySubtopic.openingSide(for: value)?.rawValue ?? TheorySubtopic.matching(value)?.rawValue ?? value
        }
        return TrainingTopic.puzzleSubtopic(for: value) ?? TrainingTopic.ratedPuzzles.rawValue
    }

    public static func title(_ value: String, for activity: Activity) -> String {
        if activity == .lesson {
            return TheorySubtopic.openingSide(for: value)?.title ?? TheorySubtopic.matching(value)?.title ?? TrainingTopic.displayTitle(for: value)
        }
        return TrainingTopic.displayTitle(for: value)
    }

    public func values(for activity: Activity) -> [String] {
        activity == .lesson ? theory : puzzles
    }

    public mutating func add(_ name: String, for activity: Activity) throws {
        guard activity == .tactics || activity == .lesson else {
            throw DomainError.invalid("Подтемы доступны для задач и теории.")
        }
        var candidate = self
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 100,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              (activity != .tactics || TrainingTopic.puzzleSubtopic(for: value) != nil) else {
            throw DomainError.invalid("Введите название подтемы от 1 до 100 символов без переносов строк.")
        }
        let marker = Self.key(Self.canonical(value, for: activity))
        let restoring = isRetired(value, for: activity) && !(activity == .lesson && Self.isGamePlans(value))
        if restoring {
            if activity == .lesson { candidate.retiredTheory.removeAll { $0 == marker } }
            else { candidate.retiredPuzzles.removeAll { $0 == marker } }
        }
        let standard = Self.standard(for: activity).contains { Self.key($0) == marker }
        if !restoring || !standard {
            if activity == .lesson { candidate.theory.append(value) }
            else { candidate.puzzles.append(value) }
        }
        try candidate.validate()
        self = candidate
    }

    public func validate() throws {
        for markers in [retiredPuzzles, retiredTheory] {
            guard markers.count <= 2000, Set(markers).count == markers.count,
                  markers.allSatisfy({ !$0.isEmpty && $0.count <= 10_000 && $0 == Self.key($0)
                      && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }) else {
                throw DomainError.invalid("Повреждён список удалённых подтем.")
            }
        }
        for (activity, names) in [(Activity.tactics, puzzles), (.lesson, theory)] {
            guard names.count <= 200 else { throw DomainError.invalid("Можно добавить не более 200 подтем для одного занятия.") }
            var seen = Set<String>()
            for name in names {
                guard !name.isEmpty, name.count <= 100,
                      name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                      seen.insert(Self.key(name)).inserted else {
                    throw DomainError.invalid("Название подтемы должно быть уникальным и содержать от 1 до 100 символов без переносов строк.")
                }
                let reserved = TrainingTopic.allCases.flatMap { [$0.rawValue, $0.title] }
                    + TheorySubtopic.allCases.flatMap { [$0.rawValue, $0.title] }
                    + Activity.allCases.flatMap { [$0.rawValue, $0.title] }
                guard !reserved.contains(where: { Self.key($0) == Self.key(name) }),
                      TheorySubtopic.matching(name) == nil,
                      TrainingTopic.knownPuzzleTopic(for: name) == nil,
                      (activity != .tactics || TrainingTopic.puzzleSubtopic(for: name) != nil) else {
                    throw DomainError.invalid("Это название уже используется встроенной подтемой или занятием.")
                }
            }
        }
    }
}

extension TrainingSnapshot {
    public mutating func retireSubtopic(_ value: String, for activity: Activity) throws {
        let marker = TrainingSubtopics.key(TrainingSubtopics.canonical(value, for: activity))
        guard subtopics(for: activity).contains(where: { TrainingSubtopics.key($0) == marker }) else {
            throw DomainError.invalid("Подтема уже удалена или недоступна.")
        }
        try subtopics.retire(value, for: activity)
    }

    public func subtopics(for activity: Activity, includingRetired: Bool = false) -> [String] {
        guard activity == .tactics || activity == .lesson else { return [] }
        let standard = TrainingSubtopics.standard(for: activity)
        let recorded = sessions.filter { $0.journalCategory == activity && !Activity.scoreModes.contains($0.activity) }
            .map { TrainingSubtopics.canonical($0.topic, for: activity) }
        var seen = Set<String>()
        return (standard + subtopics.values(for: activity) + recorded).filter {
            (includingRetired || !subtopics.isRetired($0, for: activity)) && seen.insert(TrainingSubtopics.key($0)).inserted
        }
    }
}
