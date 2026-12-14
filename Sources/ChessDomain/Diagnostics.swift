import Foundation

public struct TrainingEvidence: Codable, Equatable, Sendable {
    public enum Source: Codable, Equatable, Sendable {
        case game(key: String, observationID: UUID, ply: Int, move: Int, url: URL)
        case exercise(sessionID: UUID)
    }

    public let source: Source
    public let day: LocalDay
    public let summary: String

    public var sourceID: String {
        switch source {
        case .game(let key, _, _, _, _): key
        case .exercise(let id): id.uuidString
        }
    }

    public var url: URL? {
        guard case .game(_, _, _, _, let url) = source else { return nil }
        return url
    }

    public func isSourceAvailable(in snapshot: TrainingSnapshot) -> Bool {
        switch source {
        case .game(let key, let observationID, _, _, let url):
            guard let game = snapshot.gameLibrary.games[key] else { return false }
            return game.url == url && (try? game.validate()) != nil &&
                snapshot.analyses[key]?.observations.contains { $0.id == observationID } == true
        case .exercise(let id):
            return snapshot.sessions.contains { $0.id == id && !$0.excluded && $0.status == .completed && $0.provenance.confirmed }
        }
    }
}

public struct Diagnosis: Equatable, Sendable {
    public struct Priority: Equatable, Sendable {
        public let topic: TrainingTopic
        public let explanation: String
        public let evidence: [TrainingEvidence]
    }

    public let gameSampleCount: Int
    public let isTenPlusZeroSample: Bool
    public let reviewEvidence: [TrainingEvidence]
    public let priorities: [Priority]

    var sampleDescription: String {
        let control = isTenPlusZeroSample ? "10+0" : "более широкая выборка стандартного рапида"
        return "\(gameSampleCount) завершённых партий с актуальным полным анализом за последние 30 дней (\(control))"
    }
}

public enum Diagnostics {
    public static let ruleVersion = 1
    private static let engineVersion = "Stockfish 19"

    private struct AnalyzedGame {
        let game: LibraryGame
        let day: LocalDay
        let observations: [AnalysisObservation]

        func evidence(for observation: AnalysisObservation) -> TrainingEvidence {
            let move = observation.fen.split(separator: " ").last.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
                ?? (observation.ply + 1) / 2
            let assessment = "\(observation.before.display) → \(observation.after.display)"
            let motif: String
            if let topic = Diagnostics.confirmedTopic(observation) {
                motif = "Подтверждённый признак: \(topic.title)."
            } else if observation.confirmed {
                motif = "Момент для самостоятельного разбора. Тематический признак не установлен."
            } else {
                motif = "Кандидат для самостоятельного разбора. Повторная проверка не подтвердила потерю."
            }
            return TrainingEvidence(source: .game(key: game.key, observationID: observation.id,
                ply: observation.ply, move: move, url: game.url), day: day,
                summary: "Ход \(move), \(game.side == .white ? "белые" : "чёрные"). Оценка с вашей стороны: \(assessment). \(motif)")
        }
    }

    private struct ExerciseGroup: Hashable {
        let source: String
        let mode: Activity
        let topic: TrainingTopic
        let difficulty: String
    }

    private struct ExerciseSample {
        let group: ExerciseGroup
        let attempts: Decimal
        let correct: Decimal
        let evidence: [TrainingEvidence]

        var description: String {
            "\(evidence.count) сопоставимых занятий за последние 14 дней: \(correct) верных решений из \(attempts). "
                + "Источник: \(group.source). Режим: \(group.mode.title). Сложность: \(group.difficulty). Порог приоритета: ниже 70%."
        }

        var tieBreaker: (String, String, String) { (group.source, group.mode.rawValue, group.difficulty) }
    }

    public static func makeSnapshot(day: LocalDay, at date: Date, games: [String: LibraryGame],
                                    analyses: [String: AnalysisRecord], sessions: [TrainingSession],
                                    timeZoneID: String = "UTC", settings: EngineSettings = .init()) -> Diagnosis {
        let sample = gameSample(at: date, timeZoneID: timeZoneID, games: games, analyses: analyses, settings: settings)
        var gameEvidence: [TrainingTopic: [TrainingEvidence]] = [:]
        let reviewEvidence = sample.games.compactMap { item -> TrainingEvidence? in
            var voted: Set<TrainingTopic> = []
            for observation in item.observations {
                if let topic = confirmedTopic(observation), voted.insert(topic).inserted {
                    gameEvidence[topic, default: []].append(item.evidence(for: observation))
                }
            }
            return (item.observations.first(where: \.confirmed) ?? item.observations.first).map { item.evidence(for: $0) }
        }
        let exercises = exerciseSamples(day: day, sessions: sessions)
        let lastPractice = latestPractice(day: day, sessions: sessions)
        let diagnosis = Diagnosis(gameSampleCount: sample.games.count, isTenPlusZeroSample: sample.isTenPlusZero,
                                  reviewEvidence: Array(reviewEvidence.prefix(5)), priorities: [])
        let priorities = TrainingTopic.allCases.compactMap { topic -> Diagnosis.Priority? in
            let gameVotes = gameEvidence[topic, default: []]
            var sections: [String] = []
            var evidence: [TrainingEvidence] = []
            if gameVotes.count >= 3 {
                sections.append("Признак «\(topic.title)» подтверждён в \(gameVotes.count) разных партиях. Основание: \(diagnosis.sampleDescription).")
                evidence += gameVotes
            }
            if let exercise = exercises[topic] {
                sections.append(exercise.description)
                evidence += exercise.evidence
            }
            guard !evidence.isEmpty else { return nil }
            return Diagnosis.Priority(topic: topic,
                explanation: sections.joined(separator: " ") + " Вывод ограничен этой выборкой и используется для выбора задания.",
                evidence: evidence)
        }.sorted { lhs, rhs in
            if lhs.evidence.count != rhs.evidence.count { return lhs.evidence.count > rhs.evidence.count }
            let left = lastPractice[lhs.topic.rawValue]
            let right = lastPractice[rhs.topic.rawValue]
            if left == right { return lhs.topic.rawValue < rhs.topic.rawValue }
            guard let left else { return true }
            guard let right else { return false }
            return left < right
        }
        return Diagnosis(gameSampleCount: diagnosis.gameSampleCount, isTenPlusZeroSample: diagnosis.isTenPlusZeroSample,
                         reviewEvidence: diagnosis.reviewEvidence, priorities: priorities)
    }

    static func latestPractice(day: LocalDay, sessions: [TrainingSession]) -> [String: LocalDay] {
        var latest: [String: LocalDay] = [:]
        for session in sessions where isPractice(session, by: day) {
            latest[session.topic] = max(latest[session.topic] ?? session.day, session.day)
        }
        return latest
    }

    private static func isPractice(_ session: TrainingSession, by day: LocalDay) -> Bool {
        session.status == .completed && !session.excluded && session.provenance.confirmed && session.day <= day
    }

    private static func confirmedTopic(_ observation: AnalysisObservation) -> TrainingTopic? {
        guard observation.confirmed, let loss = observation.lossCP, loss >= 150,
              observation.topic == .fork || observation.topic == .hangingPiece else { return nil }
        return observation.topic
    }

    private static func gameSample(at date: Date, timeZoneID: String, games: [String: LibraryGame],
                                   analyses: [String: AnalysisRecord], settings: EngineSettings)
        -> (games: [AnalyzedGame], isTenPlusZero: Bool) {
        let start = date.addingTimeInterval(-30 * 86_400)
        let ordered = games.values.filter { $0.isAnalysisEligible && $0.endedAt >= start && $0.endedAt <= date }
            .sorted { ($0.endedAt, $0.key) > ($1.endedAt, $1.key) }
        let analyzed = ordered.lazy.compactMap { game -> AnalyzedGame? in
            guard let record = analyses[game.key], record.gameKey == game.key,
                  record.status == .complete, record.totalDecisions > 0, record.engineVersion == engineVersion,
                  (try? game.validate()) != nil, (try? record.validate()) != nil,
                  record.isCurrent(for: game, settings: settings),
                  let day = try? LocalDay(date: game.endedAt, timeZoneID: timeZoneID) else { return nil }
            let side: Substring = game.side == .white ? "w" : "b"
            var seen: Set<Int> = []
            let observations = record.observations.sorted { $0.ply < $1.ply }.filter { observation in
                observation.fen.split(separator: " ").dropFirst().first == Optional(side) &&
                    seen.insert(observation.ply).inserted
            }
            return AnalyzedGame(game: game, day: day, observations: observations)
        }
        let recent = Array(analyzed.prefix(20))
        let tenPlusZero = recent.filter { $0.game.isTenPlusZero }
        return tenPlusZero.count >= 5 ? (tenPlusZero, true) : (recent, false)
    }

    private static func exerciseSamples(day: LocalDay, sessions: [TrainingSession]) -> [TrainingTopic: ExerciseSample] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = .withFullDate
        guard let end = formatter.date(from: day.value),
              let start = try? LocalDay(date: end.addingTimeInterval(-13 * 86_400), timeZoneID: "UTC") else { return [:] }
        let exerciseModes: Set<Activity> = [.tactics, .lesson, .repetition, .rushThreeMinutes, .rushSurvival, .storm, .streak]
        var groups: [ExerciseGroup: [TrainingSession]] = [:]
        var seen: Set<UUID> = []
        for session in sessions where session.day >= start && isPractice(session, by: day) {
            let mode = session.activity == .lesson ? session.journalCategory : session.activity
            guard exerciseModes.contains(session.activity),
                  let topic = TrainingTopic.knownPuzzleTopic(for: session.topic) ?? TrainingTopic(rawValue: session.topic),
                  topic != .ratedPuzzles,
                  let source = exerciseLabel(session.exerciseSource), let difficulty = exerciseLabel(session.difficulty),
                  case .correct = session.result, (try? session.validate()) != nil,
                  seen.insert(session.id).inserted else { continue }
            let group = ExerciseGroup(source: source, mode: mode, topic: topic, difficulty: difficulty)
            groups[group, default: []].append(session)
        }
        var samples: [TrainingTopic: ExerciseSample] = [:]
        for (group, sessions) in groups where sessions.count >= 3 {
            var attempts = Decimal.zero
            var correct = Decimal.zero
            var evidence: [TrainingEvidence] = []
            for session in sessions.sorted(by: { ($0.day, $0.id.uuidString) > ($1.day, $1.id.uuidString) }) {
                if case .correct(let solved, let total) = session.result {
                    attempts += Decimal(total)
                    correct += Decimal(solved)
                    evidence.append(TrainingEvidence(source: .exercise(sessionID: session.id),
                        day: session.day, summary: "\(group.mode.title) · \(group.topic.title) · \(solved) верно из \(total) попыток"))
                }
            }
            guard attempts >= 20, correct * 10 < attempts * 7 else { continue }
            let candidate = ExerciseSample(group: group, attempts: attempts, correct: correct, evidence: evidence)
            if let old = samples[group.topic] {
                if old.evidence.count > candidate.evidence.count { continue }
                if old.evidence.count == candidate.evidence.count && old.attempts > candidate.attempts { continue }
                if old.evidence.count == candidate.evidence.count && old.attempts == candidate.attempts &&
                    old.tieBreaker < candidate.tieBreaker { continue }
            }
            samples[group.topic] = candidate
        }
        return samples
    }

    private static func exerciseLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }
}
