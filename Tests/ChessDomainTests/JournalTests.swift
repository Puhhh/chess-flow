import XCTest
@testable import ChessDomain

final class JournalTests: XCTestCase {
    func testResultInputDistinguishesBlankZeroAndPercentageWithoutAttempts() throws {
        XCTAssertEqual(try TrainingResult.input(kind: .unknown, primary: "", secondary: ""), .unknown)
        XCTAssertEqual(try TrainingResult.input(kind: .count, primary: "0", secondary: ""), .count(0))
        XCTAssertEqual(try TrainingResult.input(kind: .score, primary: "1,5", secondary: "5"), .score(1.5, total: 5))
        XCTAssertEqual(try TrainingResult.input(kind: .percentageOnly, primary: "30", secondary: ""), .percentageOnly(30))
        XCTAssertThrowsError(try TrainingResult.input(kind: .correct, primary: "", secondary: "10"))
    }

    func testWinsAreWholeNumbersAndRemainDistinctFromGamePointsInBackups() throws {
        XCTAssertEqual(ResultKind.usualChoices(for: .game), [.wins, .completion, .unknown])
        let wins = try TrainingResult.input(kind: .wins, primary: "0", secondary: "5")
        XCTAssertEqual(wins, .wins(0, total: 5))
        XCTAssertThrowsError(try TrainingResult.input(kind: .wins, primary: "1,5", secondary: "5"))
        XCTAssertThrowsError(try TrainingResult.input(kind: .wins, primary: "6", secondary: "5"))
        var snapshot = TrainingSnapshot()
        let day = try LocalDay("2026-11-25")
        snapshot.sessions = [TrainingSession(day: day, activity: .game, result: wins),
                             TrainingSession(day: day, activity: .game, result: .score(1.5, total: 5))]
        XCTAssertEqual(try BackupArchive.decode(BackupArchive.encode(snapshot)).sessions, snapshot.sessions)
    }

    func testStatisticsUsePlayerSideAndKeepJournalResultsSeparateFromTheArchive() throws {
        var snapshot = TrainingSnapshot()
        let day = try LocalDay("2026-11-25")
        snapshot.sessions = [
            TrainingSession(day: day, activity: .game, actualMinutes: 20, result: .wins(2, total: 3)),
            TrainingSession(day: day, activity: .game, result: .score(1.5, total: 5)),
            TrainingSession(day: day, activity: .tactics, status: .skipped, actualMinutes: 10),
            TrainingSession(day: day, activity: .lesson, actualMinutes: 15)
        ]
        let connection = try GameConnection(provider: .lichess, username: "alice")
        for (index, result) in [GameResult.blackWin, .whiteWin, .draw].enumerated() {
            let id = "Game000\(index)"
            let game = LibraryGame(connection: connection, providerID: id, endedAt: Date(),
                                   result: result, variant: "standard", timeControl: "600+0",
                                   baseSeconds: 600, incrementSeconds: 0, side: .black, pgn: "",
                                   url: try XCTUnwrap(URL(string: "https://lichess.org/\(id)")), speed: "rapid")
            try game.validate()
            snapshot.gameLibrary.games[game.key] = game
        }

        let stats = TrainingStatistics(snapshot: snapshot)
        XCTAssertEqual(stats.journalWins, 2)
        XCTAssertEqual(stats.journalGames, 3)
        let games = try XCTUnwrap(stats.archive[.lichess])
        XCTAssertEqual(games.wins, 1)
        XCTAssertEqual(games.draws, 1)
        XCTAssertEqual(games.losses, 1)
        XCTAssertEqual(games.winRate, Decimal(1) / 3)
    }

    func testStatisticsFilterOffersOnlyDaysWithDataInProfileTimeZone() throws {
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "Europe/Moscow")
        let gameDay = try LocalDay("2026-11-25")
        let trainingDay = try LocalDay("2026-11-26")
        let emptyDay = try LocalDay("2026-11-24")
        snapshot.sessions = [
            TrainingSession(day: trainingDay, activity: .tactics, result: .correct(3, attempted: 4)),
            TrainingSession(day: trainingDay, activity: .storm, result: .count(12)),
            TrainingSession(day: emptyDay, activity: .tactics, status: .skipped),
            TrainingSession(day: emptyDay, activity: .review, status: .pending)
        ]
        let connection = try GameConnection(provider: .lichess, username: "alice")
        let endedAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-24T21:00:00Z"))
        let game = LibraryGame(connection: connection, providerID: "Game0001", endedAt: endedAt,
                               result: .draw, variant: "standard", timeControl: "600+0",
                               baseSeconds: 600, incrementSeconds: 0, side: .black, pgn: "",
                               url: try XCTUnwrap(URL(string: "https://lichess.org/Game0001")), speed: "rapid")
        snapshot.gameLibrary.games[game.key] = game

        let all = TrainingStatistics(snapshot: snapshot)
        XCTAssertEqual(all.availableDays, [trainingDay, gameDay])
        let games = TrainingStatistics(snapshot: snapshot, day: gameDay)
        XCTAssertEqual(games.availableDays, all.availableDays)
        XCTAssertEqual(games.archive[.lichess]?.draws, 1)
        XCTAssertTrue(games.puzzles.isEmpty)
        XCTAssertTrue(games.modes.isEmpty)
        let training = TrainingStatistics(snapshot: snapshot, day: trainingDay)
        XCTAssertTrue(training.archive.isEmpty)
        XCTAssertEqual(training.puzzles[TrainingTopic.ratedPuzzles.rawValue]?.solved, 3)
        XCTAssertEqual(training.modes[.storm]?.best, 12)
    }

    func testPuzzleStatisticsUseStoredSubtopicsAndKnownAttempts() throws {
        let day = try LocalDay("2026-11-25")
        var snapshot = TrainingSnapshot()
        snapshot.sessions = [
            TrainingSession(day: day, activity: .tactics, topic: "вилка", result: .correct(3, attempted: 4)),
            TrainingSession(day: day, activity: .tactics, topic: TrainingTopic.fork.rawValue, result: .percentageOnly(80)),
            TrainingSession(day: day, activity: .tactics, topic: "Задачи", result: .count(2)),
            TrainingSession(day: day, activity: .lesson, topic: "Пешечный эндшпиль", result: .correct(2, attempted: 3)),
            TrainingSession(day: day, activity: .tactics, topic: "Lichess", result: .completion),
            TrainingSession(day: day, activity: .tactics, result: .correct(1, attempted: 2)),
            TrainingSession(day: day, activity: .tactics, topic: "Без подтемы", result: .correct(2, attempted: 3)),
            TrainingSession(day: day, activity: .lesson, result: .completion),
            TrainingSession(day: day, activity: .tactics, topic: TrainingTopic.fork.rawValue, status: .skipped)
        ]
        let profile = try PlayerProfile()
        let plan = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
        let task = try XCTUnwrap(plan.tasks.first { $0.activity == .tactics })
        snapshot.profile = profile
        snapshot.plans = [plan]
        let completed = TrainingSession(day: day, activity: .tactics, topic: TrainingTopic.ratedPuzzles.rawValue,
                                        planTaskID: task.id)
        try snapshot.upsert(completed)
        let stats = TrainingStatistics(snapshot: snapshot)
        XCTAssertEqual(TrainingTopic.puzzleSubtopics.first, .ratedPuzzles)
        let fork = try XCTUnwrap(stats.puzzles[TrainingTopic.fork.rawValue])
        XCTAssertEqual(fork.sessions, 2)
        XCTAssertEqual(fork.solved, 3)
        XCTAssertEqual(fork.attempted, 4)
        XCTAssertEqual(fork.accuracy, Decimal(3) / Decimal(4))
        XCTAssertNil(stats.puzzles[""])
        XCTAssertEqual(stats.puzzles[TrainingTopic.pawnEndgame.rawValue]?.solved, 2)
        let rated = try XCTUnwrap(stats.puzzles[TrainingTopic.ratedPuzzles.rawValue])
        XCTAssertEqual(rated.sessions, 5)
        XCTAssertEqual(rated.accuracy, Decimal(3) / Decimal(5))
        XCTAssertEqual(snapshot.sessions.last?.topic, TrainingTopic.ratedPuzzles.rawValue)
        XCTAssertEqual(snapshot.plans[0].tasks.first { $0.id == task.id }?.status, .completed)
    }

    func testTrainingModeScoresAreSeparateAndUnknownResultsAreNotZeroScores() throws {
        var snapshot = TrainingSnapshot()
        let day = try LocalDay("2026-11-25")
        for mode in Activity.scoreModes {
            snapshot.sessions.append(TrainingSession(day: day, activity: mode, result: .count(8)))
            snapshot.sessions.append(TrainingSession(day: day, activity: mode, status: .pending, result: .count(50)))
        }
        snapshot.sessions.append(TrainingSession(day: day, activity: .streak, result: .count(2)))
        snapshot.sessions.append(TrainingSession(day: day, activity: .streak))
        let stats = TrainingStatistics(snapshot: snapshot)
        XCTAssertEqual(stats.modes.count, 4)
        XCTAssertEqual(stats.modes[.rushSurvival]?.average, 8)
        XCTAssertEqual(stats.modes[.streak]?.average, 5)
        XCTAssertEqual(stats.modes[.streak]?.best, 8)
        XCTAssertEqual(stats.modes[.streak]?.sessions, 3)
        XCTAssertEqual(stats.modes[.streak]?.recordedScores, 2)
    }

    func testStudyStatisticsCountRecordedCompletionsSeparatelyFromUnknownResults() throws {
        let day = try LocalDay("2026-11-25")
        var snapshot = TrainingSnapshot()
        snapshot.sessions = [TrainingResult.completion, .count(3), .unknown, .percentageOnly(50), .rawUnmapped("?")].map {
            TrainingSession(day: day, activity: .tactics, topic: "Этюды", result: $0)
        }
        snapshot.sessions.append(TrainingSession(day: day, activity: .tactics, topic: "Этюды",
                                                 status: .skipped, result: .completion))
        let totals = try XCTUnwrap(TrainingStatistics(snapshot: snapshot).puzzles["Этюды"])
        XCTAssertEqual(totals.recordedCompletions, 1)
        XCTAssertEqual(totals.recordedCount, 3)
        XCTAssertNil(totals.accuracy)
    }
    func testCreateEditAndSkipKeepActualTimeAndSeparateModes() throws {
        var snapshot = TrainingSnapshot()
        let day = try LocalDay("2026-11-24")
        let modes: [Activity] = [.rushThreeMinutes, .rushSurvival, .storm, .streak]
        for mode in modes {
            try snapshot.upsert(TrainingSession(day: day, activity: mode, actualMinutes: 7, result: .count(24)))
        }
        XCTAssertEqual(Set(snapshot.sessions.map(\.activity)), Set(modes))
        var session = snapshot.sessions[1]
        let id = session.id
        session.actualMinutes = 13; session.result = .count(25)
        try snapshot.upsert(session)
        XCTAssertEqual(snapshot.sessions.count, 4)
        XCTAssertEqual(snapshot.sessions.first { $0.id == id }?.actualMinutes, 13)
        session.status = .skipped
        try snapshot.upsert(session)
        XCTAssertEqual(snapshot.sessions.first { $0.id == id }?.status, .skipped)
        XCTAssertEqual(snapshot.sessions.first { $0.id == id }?.actualMinutes, 13)
        XCTAssertNil(session.planTaskID)
    }

    func testInvalidEditLeavesJournalUnchanged() throws {
        var snapshot = TrainingSnapshot()
        var session = TrainingSession(day: try LocalDay("2026-11-24"), activity: .tactics, result: .correct(8, attempted: 14))
        try snapshot.upsert(session)
        let before = snapshot
        session.result = .correct(15, attempted: 14)
        XCTAssertThrowsError(try snapshot.upsert(session))
        XCTAssertEqual(snapshot, before)
        session.result = .completion; session.actualMinutes = -1
        XCTAssertThrowsError(try snapshot.upsert(session))
        XCTAssertEqual(snapshot, before)
    }

    func testHistoryFiltersByDayAndExactModeWithNewestFirst() throws {
        var snapshot = TrainingSnapshot()
        let older = try LocalDay("2026-11-23"), today = try LocalDay("2026-11-24")
        try snapshot.upsert(TrainingSession(day: older, activity: .rushSurvival, result: .count(0)))
        try snapshot.upsert(TrainingSession(day: today, activity: .rushThreeMinutes, result: .unknown))
        try snapshot.upsert(TrainingSession(day: today, activity: .rushSurvival, result: .percentageOnly(30)))
        XCTAssertEqual(snapshot.history().map(\.day), [today, today, older])
        XCTAssertEqual(snapshot.history(day: today, activity: .rushSurvival).map(\.result), [.percentageOnly(30)])
        XCTAssertEqual(snapshot.history(activity: .rushSurvival).count, 2)
    }

    func testJournalGroupsLegacyPuzzleLessonsAndModesUnderPuzzles() throws {
        let day = try LocalDay("2026-11-26")
        var snapshot = TrainingSnapshot()
        let misplaced = TrainingSession(day: day, activity: .lesson, topic: "Незащищённая фигура",
                                        actualMinutes: 20, result: .correct(14, attempted: 24))
        let rush = TrainingSession(day: day, activity: .rushThreeMinutes, result: .count(24))
        let theory = TrainingSession(day: day, activity: .lesson, topic: "Партии классиков",
                                     result: .correct(1, attempted: 2))
        snapshot.sessions = [misplaced, rush, theory]
        let saved = try BackupArchive.decode(BackupArchive.encode(snapshot))

        XCTAssertEqual(Set(saved.history(activity: .tactics).map(\.id)), Set([misplaced.id, rush.id]))
        XCTAssertEqual(saved.history(activity: .lesson), [theory])
        XCTAssertEqual(saved.history(activity: .rushThreeMinutes), [rush])
        XCTAssertEqual(saved.sessions, snapshot.sessions)
        let statistics = TrainingStatistics(snapshot: saved)
        XCTAssertEqual(statistics.puzzles[TrainingTopic.hangingPiece.rawValue]?.solved, 14)
        XCTAssertEqual(statistics.modes[.rushThreeMinutes]?.best, 24)
        XCTAssertEqual(TheorySubtopic.matching(theory.topic), .classicGames)
        XCTAssertEqual(TheorySubtopic.matching("Тренировка дебюта за чёрных"), .opening)
        XCTAssertEqual(TheorySubtopic.matching("Лекции"), .lecture)
        XCTAssertNil(TheorySubtopic.matching(TrainingTopic.gamePlans.rawValue))
    }

    func testJournalHidesRetiredActivitiesWithoutDiscardingSavedSessions() throws {
        let day = try LocalDay("2026-11-26")
        let game = TrainingSession(day: day, activity: .game, actualMinutes: nil)
        let review = TrainingSession(day: day, activity: .review, actualMinutes: 0)
        let repetition = TrainingSession(day: day, activity: .repetition, actualMinutes: 5)
        let other = TrainingSession(day: day, activity: .other, topic: "Исходный столбец XLSX")
        var snapshot = TrainingSnapshot()
        snapshot.sessions = [game, review, repetition, other]
        let restored = try BackupArchive.decode(BackupArchive.encode(snapshot))

        XCTAssertEqual(Set(restored.history().map(\.id)), Set([game.id, review.id]))
        XCTAssertTrue(restored.history(day: day, activity: .repetition).isEmpty)
        XCTAssertTrue(restored.history(day: day, activity: .other).isEmpty)
        XCTAssertEqual(restored.sessions, snapshot.sessions)
    }
}
