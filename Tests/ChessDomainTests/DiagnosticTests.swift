import Foundation
import XCTest
@testable import ChessDomain

final class DiagnosticTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-24T12:00:00Z")!
    private let day = try! LocalDay("2026-11-24")

    func testEnsurePlanUsesRepeatedConfirmedMotif() throws {
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC")
        for index in 0..<3 {
            let (game, record) = try game(index)
            snapshot.gameLibrary.games[game.key] = game
            snapshot.analyses[game.key] = record
        }
        let plan = try snapshot.ensurePlan(at: now)
        XCTAssertTrue(plan.tasks.contains { $0.topic == TrainingTopic.fork.rawValue })
    }

    func testReplanKeepsPendingJournalRecordWhoseTaskWasReplaced() throws {
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC")
        let plan = try snapshot.ensurePlan(at: now)
        let task = try XCTUnwrap(plan.tasks.first)
        let entry = TrainingSession(day: day, activity: task.activity, status: .pending,
                                    note: "Synthetic draft", planTaskID: task.id)
        try snapshot.upsert(entry)
        try snapshot.replanDay(at: now)
        XCTAssertEqual(snapshot.sessions.first?.id, entry.id)
        XCTAssertEqual(snapshot.sessions.first?.note, entry.note)
        XCTAssertNil(snapshot.sessions.first?.planTaskID)
        XCTAssertNoThrow(try snapshot.validate())
    }

    func testRepeatedMotifInOneGameOnlySupportsReview() throws {
        let diagnosis = diagnose([try game(0, topics: [.fork, .fork, .fork])])
        XCTAssertTrue(diagnosis.priorities.isEmpty)
        XCTAssertEqual(diagnosis.reviewEvidence.count, 1)
        let profile = try PlayerProfile(timeZoneID: "UTC")
        let plan = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init(), diagnosis: diagnosis)
        let review = try XCTUnwrap(plan.tasks.first { $0.activity == .review })
        XCTAssertEqual(review.evidence.count, 1)
        XCTAssertEqual(review.evidence.first?.url?.host, "lichess.org")
        XCTAssertTrue(review.evidence.first?.summary.contains("Ход 1") == true)
        XCTAssertFalse(review.evidence.first?.summary.contains("поспешил") == true)
        XCTAssertFalse(plan.tasks.contains { $0.topic == TrainingTopic.fork.rawValue })
    }

    func testGameSampleLimitsAnalysisToLatestTwentyInThirtyDays() throws {
        let old = try (1...3).map { try game($0, age: 31) }
        XCTAssertEqual(diagnose(old).gameSampleCount, 0)
        let forkGames = try (1...3).map { try game($0, age: 15) }
        let filler = try (4...22).map { try game($0, topics: []) }
        let diagnosis = diagnose(forkGames + filler)
        XCTAssertEqual(diagnosis.gameSampleCount, 20)
        XCTAssertTrue(diagnosis.priorities.isEmpty)
    }

    func testGameSamplePrefersTenPlusZeroWhenFiveAreAvailable() throws {
        let otherRapid = try (1...3).map { try game($0, tenPlusZero: false) }
        let tenPlusZero = try (4...8).map { try game($0, topics: []) }
        let broader = diagnose(otherRapid + Array(tenPlusZero.prefix(4)))
        XCTAssertFalse(broader.isTenPlusZeroSample)
        XCTAssertEqual(broader.gameSampleCount, 7)
        XCTAssertEqual(broader.priorities.first?.topic, .fork)
        XCTAssertTrue(broader.priorities.first?.explanation.contains("более широкая выборка") == true)
        let preferred = diagnose(otherRapid + tenPlusZero)
        XCTAssertTrue(preferred.isTenPlusZeroSample)
        XCTAssertEqual(preferred.gameSampleCount, 5)
        XCTAssertTrue(preferred.priorities.isEmpty)
    }

    func testIncompleteAndStaleGameAnalysisCannotVote() throws {
        let good = try [game(0), game(1)]
        let (source, original) = try game(2)
        let mutations: [(inout AnalysisRecord) -> Void] = [
            { $0.status = .partial },
            { $0.status = .cancelled },
            { $0.analyzedDecisions = 1 },
            { $0.inputFingerprint = String(repeating: "0", count: 64) },
            { $0.settings.threads = 1 },
            { $0.ruleVersion += 1 },
            { $0.engineVersion = "Stockfish 190" }
        ]
        for mutate in mutations {
            var invalid = original
            mutate(&invalid)
            let result = diagnose(good + [(source, invalid)])
            XCTAssertEqual(result.gameSampleCount, 2)
            XCTAssertTrue(result.priorities.isEmpty)
        }
    }

    func testUnclassifiedAndOpponentObservationsAreExcludedFromPriorities() throws {
        let good = try [game(0), game(1)]
        let (source, original) = try game(2)
        let mutations: [(inout AnalysisObservation) -> Void] = [
            { $0.topic = nil },
            { $0.topic = nil; $0.confirmed = false },
            { $0.topic = .openingWhite },
            { $0.before = .mate(3) },
            { $0.fen = $0.fen.replacingOccurrences(of: " w ", with: " b ") }
        ]
        for mutate in mutations {
            var record = original
            mutate(&record.observations[0])
            let result = diagnose(good + [(source, record)])
            XCTAssertEqual(result.gameSampleCount, 3)
            XCTAssertTrue(result.priorities.isEmpty)
        }
    }

    func testExerciseNeedsThreeSessionsTwentyAttemptsAndBelowSeventyPercent() throws {
        let sessions = try [exercise(4, 6), exercise(4, 7), exercise(5, 7, date: "2026-11-11")]
        let result = diagnose(sessions: sessions)
        XCTAssertEqual(result.priorities.first?.topic, .hangingPiece)
        XCTAssertEqual(result.priorities.first?.evidence.count, 3)
        XCTAssertTrue(result.priorities.first?.explanation.contains("13 верных решений из 20") == true)
        XCTAssertTrue(diagnose(sessions: Array(sessions.dropLast())).priorities.isEmpty)

        var mixed = sessions
        mixed[0].activity = .lesson
        mixed[0].topic = "Незащищённая фигура"
        XCTAssertEqual(diagnose(sessions: mixed).priorities.first?.evidence.count, 3)

        let (first, second) = (sessions[0], sessions[1])
        let variants = try [
            exercise(5, 6),  // 19 attempts
            exercise(6, 7),  // 14 / 20 = 70%
            exercise(5, 7, date: "2026-11-10"),
            exercise(5, 7, date: "2026-11-25")
        ]
        for third in variants {
            XCTAssertTrue(diagnose(sessions: [first, second, third]).priorities.isEmpty)
        }
    }

    func testExerciseDoesNotPoolUnknownOrIncomparableResults() throws {
        let comparable = try [exercise(2, 8), exercise(3, 8)]
        let original = try exercise(1, 8)
        let mutations: [(inout TrainingSession) -> Void] = [
            { $0.exerciseSource = nil },
            { $0.exerciseSource = "Chess.com" },
            { $0.difficulty = " " },
            { $0.difficulty = "Harder" },
            { $0.activity = .storm },
            { $0.topic = TrainingTopic.fork.rawValue },
            { $0.result = .percentageOnly(15) },
            { $0.result = .score(1, total: 8) },
            { $0.status = .skipped },
            { $0.excluded = true },
            { $0.provenance.confirmed = false },
            { $0.id = comparable[0].id }
        ]
        for mutate in mutations {
            var third = original
            mutate(&third)
            XCTAssertTrue(diagnose(sessions: comparable + [third]).priorities.isEmpty)
        }
    }

    func testAdaptationPreservesPlayReviewAndVarietyWithinBudget() throws {
        let diagnosis = diagnose(try (0..<3).map { try game($0) })
        for budget in [120, 150, 180] {
            let profile = try PlayerProfile(budgetMinutes: budget, timeZoneID: "UTC")
            let base = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
            let adapted = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init(), diagnosis: diagnosis)
            let minutesIncreased = zip(base.tasks, adapted.tasks).reduce(0) { $0 + max(0, $1.1.minutes - $1.0.minutes) }
            XCTAssertEqual(minutesIncreased, 5)
            XCTAssertLessThanOrEqual(minutesIncreased, budget / 5)
            XCTAssertEqual(adapted.tasks.map(\.activity), base.tasks.map(\.activity))
            XCTAssertEqual(adapted.tasks.reduce(0) { $0 + $1.minutes }, base.tasks.reduce(0) { $0 + $1.minutes })
            for activity: Activity in [.game, .review] {
                XCTAssertEqual(base.tasks.first { $0.activity == activity }?.minutes,
                               adapted.tasks.first { $0.activity == activity }?.minutes)
            }
            let puzzles = try XCTUnwrap(adapted.tasks.first { $0.activity == .tactics })
            XCTAssertEqual(puzzles.topic, TrainingTopic.fork.rawValue)
            XCTAssertEqual(Set(puzzles.evidence.map(\.sourceID)).count, 3)
            XCTAssertTrue(puzzles.explanation.contains("3 разных партиях"))
            XCTAssertFalse(adapted.tasks.contains { $0.activity == .lesson && $0.topic == TrainingTopic.fork.rawValue })
        }
    }

    func testSavedPlanMovesPuzzleAssignmentOutOfPendingTheory() throws {
        let diagnosis = diagnose(try (0..<3).map { try game($0) })
        let profile = try PlayerProfile(timeZoneID: "UTC")
        var saved = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
        let adapted = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init(), diagnosis: diagnosis)
        let puzzles = try XCTUnwrap(saved.tasks.firstIndex { $0.activity == .tactics })
        let theory = try XCTUnwrap(saved.tasks.firstIndex { $0.activity == .lesson })
        let thematicPuzzles = try XCTUnwrap(adapted.tasks.first { $0.activity == .tactics })
        saved.tasks[theory].topic = thematicPuzzles.topic
        saved.tasks[theory].resourceID = thematicPuzzles.resourceID
        saved.tasks[theory].evidence = thematicPuzzles.evidence
        saved.ruleVersion = 3
        var snapshot = TrainingSnapshot()
        snapshot.profile = profile
        snapshot.plans = [saved]
        let draft = TrainingSession(day: day, activity: .lesson, topic: thematicPuzzles.topic, status: .pending,
                                    note: "Черновик упражнения", planTaskID: saved.tasks[theory].id)
        try snapshot.upsert(draft)
        let mixedDraft = TrainingSession(day: day, activity: .tactics, topic: TrainingTopic.calculation.rawValue,
                                         status: .pending, note: "Черновик смешанных задач", planTaskID: saved.tasks[puzzles].id)
        try snapshot.upsert(mixedDraft)

        let updated = try snapshot.ensurePlan(at: now)
        XCTAssertEqual(updated.tasks.map(\.id), saved.tasks.map(\.id))
        XCTAssertEqual(updated.tasks.map(\.minutes), saved.tasks.map(\.minutes))
        XCTAssertEqual(updated.tasks[puzzles].topic, thematicPuzzles.topic)
        XCTAssertEqual(updated.tasks[puzzles].resourceID, thematicPuzzles.resourceID)
        XCTAssertEqual(updated.tasks[puzzles].evidence, thematicPuzzles.evidence)
        XCTAssertEqual(TheorySubtopic.matching(updated.tasks[theory].topic), .opening)
        XCTAssertTrue(updated.tasks[theory].evidence.isEmpty)
        var detached = draft
        detached.planTaskID = nil
        var detachedMixed = mixedDraft
        detachedMixed.planTaskID = nil
        XCTAssertEqual(snapshot.sessions, [detached, detachedMixed])
        XCTAssertEqual(try snapshot.ensurePlan(at: now), updated)
    }

    func testDeletedGameRemovesFuturePriorityAndPreservesCompletedEvidence() throws {
        let fixtures = try (0..<3).map { try game($0) }
        var snapshot = TrainingSnapshot()
        let profile = try PlayerProfile(timeZoneID: "UTC")
        snapshot.profile = profile
        snapshot.gameLibrary.games = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.0.key, $0.0) })
        snapshot.analyses = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.0.key, $0.1) })
        var plan = try snapshot.ensurePlan(at: now)
        let puzzles = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .tactics })
        plan.tasks[puzzles].status = .completed
        let completed = plan.tasks[puzzles]
        let deleted = fixtures[0].0.key
        snapshot.gameLibrary.removeGame(deleted)
        snapshot.analyses.removeValue(forKey: deleted)
        let reopened = try BackupArchive.decode(BackupArchive.encode(snapshot))
        XCTAssertFalse(reopened.gameLibrary.permitsImport(deleted))

        let diagnosis = Diagnostics.makeSnapshot(day: day, at: now, games: snapshot.gameLibrary.games,
                                                  analyses: snapshot.analyses, sessions: [])
        let updated = try Planner.replan(plan, profile: profile, sessions: [], availability: .init(), diagnosis: diagnosis)
        XCTAssertEqual(updated.tasks.first { $0.id == completed.id }, completed)
        XCTAssertTrue(diagnosis.priorities.isEmpty)
        let unavailable = try XCTUnwrap(completed.evidence.first { $0.sourceID == deleted })
        XCTAssertFalse(unavailable.isSourceAvailable(in: snapshot))
        XCTAssertTrue(completed.evidence.filter { $0.sourceID != deleted }.allSatisfy { $0.isSourceAvailable(in: snapshot) })

        let future = try snapshot.ensurePlan(at: now.addingTimeInterval(86_400))
        XCTAssertFalse(future.tasks.contains { $0.topic == TrainingTopic.fork.rawValue })
    }

    func testCorrectedExerciseRecalculatesPendingWorkAndPreservesSavedSummary() throws {
        let profile = try PlayerProfile(timeZoneID: "UTC")
        var snapshot = TrainingSnapshot()
        snapshot.profile = profile
        snapshot.sessions = try [exercise(4, 6), exercise(4, 7), exercise(5, 7)]
        let plan = try snapshot.ensurePlan(at: now)
        let index = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .tactics })
        let evidence = plan.tasks[index].evidence
        XCTAssertEqual(evidence.count, 3)

        snapshot.sessions[2].result = .correct(7, attempted: 7)
        let updated = try Planner.replan(plan, profile: profile, sessions: snapshot.sessions, availability: .init())
        XCTAssertFalse(updated.tasks.contains { $0.topic == TrainingTopic.hangingPiece.rawValue })
        XCTAssertTrue(evidence.contains { $0.summary.contains("5 верно из 7") })

        snapshot.sessions[2].excluded = true
        var locked = plan
        locked.tasks[index].status = .completed
        let history = try Planner.replan(locked, profile: profile, sessions: snapshot.sessions, availability: .init())
        XCTAssertEqual(history.tasks.first { $0.id == locked.tasks[index].id }, locked.tasks[index])
        XCTAssertEqual(evidence.filter { !$0.isSourceAvailable(in: snapshot) }.count, 1)
    }

    func testOldTaskAndJournalDecodeWithoutEvidenceAndExerciseSource() throws {
        let old = """
        {"id":"1C126572-C0B9-4E72-9E68-F0A8A9EB05E9","activity":"lesson","topic":"fork","minutes":15,
         "status":"completed","resourceID":"fork-puzzles","instruction":"task","criterion":"finish","explanation":"history"}
        """
        let task = try JSONDecoder().decode(PlanTask.self, from: Data(old.utf8))
        XCTAssertEqual(task.explanation, "history")
        XCTAssertTrue(task.evidence.isEmpty)

        let original = try exercise(3, 7)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        legacy.removeValue(forKey: "exerciseSource")
        let session = try JSONDecoder().decode(TrainingSession.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(session.exerciseSource)
        XCTAssertEqual(session.result, original.result)
    }

    private func diagnose(_ fixtures: [(LibraryGame, AnalysisRecord)] = [], sessions: [TrainingSession] = []) -> Diagnosis {
        let games = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.0.key, $0.0) })
        let analyses = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.0.key, $0.1) })
        return Diagnostics.makeSnapshot(day: day, at: now, games: games, analyses: analyses, sessions: sessions)
    }

    private func exercise(_ correct: Int, _ total: Int, date: String = "2026-11-24") throws -> TrainingSession {
        try TrainingSession(day: LocalDay(date), activity: .tactics, topic: TrainingTopic.hangingPiece.rawValue,
                            result: .correct(correct, attempted: total), difficulty: "Normal", exerciseSource: "Lichess")
    }

    private func game(_ index: Int, age: Int = 0, tenPlusZero: Bool = true,
                      topics: [TrainingTopic?] = [.fork]) throws -> (LibraryGame, AnalysisRecord) {
        let connection = try GameConnection(provider: .lichess, username: "test")
        let game = LibraryGame(connection: connection, providerID: "test\(index)",
            endedAt: now.addingTimeInterval(Double(-age * 86_400 - index)), result: .whiteWin, variant: "standard",
            timeControl: tenPlusZero ? "600+0" : "900+10", baseSeconds: tenPlusZero ? 600 : 900,
            incrementSeconds: tenPlusZero ? 0 : 10, side: .white,
            pgn: "1. e4 e5 2. Nf3 Nc6 3. Bb5 1-0", url: URL(string: "https://lichess.org/test\(index)")!)
        var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
            engineVersion: "Stockfish 19", settings: .init(), totalDecisions: 3, updatedAt: now)
        record.status = .complete
        record.analyzedDecisions = 3
        record.observations = topics.enumerated().map { offset, topic in
            AnalysisObservation(gameKey: game.key, ply: 2 * offset + 1,
                fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 \(offset + 1)",
                fenAfter: "condition", before: .centipawns(100), after: .centipawns(-100),
                bestVariation: ["e2e4"], playedContinuation: ["e7e5"], confirmed: true, topic: topic,
                explanation: "Игрок поспешил.")
        }
        return (game, record)
    }
}
