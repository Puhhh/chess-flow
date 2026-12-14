import Foundation
import XCTest
@testable import ChessDomain

final class TrainingSubtopicsTests: XCTestCase {
    func testRetirementSurvivesReopeningWithoutResurrectingHistoricalTopics() throws {
        let day = try LocalDay("2026-12-04")
        var snapshot = TrainingSnapshot()
        try snapshot.subtopics.add("Стратегия", for: .lesson)
        try snapshot.subtopics.add("Этюды", for: .tactics)
        snapshot.sessions = [TrainingSession(day: day, activity: .lesson, topic: "Стратегия"),
                             TrainingSession(day: day, activity: .tactics, topic: "Этюды", result: .count(3)),
                             TrainingSession(day: day, activity: .tactics, topic: "Вилка", result: .correct(2, attempted: 3))]
        let sessions = snapshot.sessions
        try snapshot.retireSubtopic("стратегия", for: .lesson)
        try snapshot.retireSubtopic("Этюды", for: .tactics)
        try snapshot.retireSubtopic("Вилка", for: .tactics)
        let reopened = try BackupArchive.decode(BackupArchive.encode(snapshot))
        XCTAssertEqual(reopened.sessions, sessions)
        XCTAssertFalse(reopened.subtopics(for: .lesson).contains("Стратегия"))
        XCTAssertFalse(reopened.subtopics(for: .tactics).contains("Этюды"))
        XCTAssertFalse(reopened.subtopics(for: .tactics).contains(TrainingTopic.fork.rawValue))
        let stats = TrainingStatistics(snapshot: reopened)
        XCTAssertEqual(stats.theory["Стратегия"], 1)
        XCTAssertEqual(stats.puzzles["Этюды"]?.recordedCount, 3)
        XCTAssertEqual(stats.puzzles[TrainingTopic.fork.rawValue]?.solved, 2)
        XCTAssertNoThrow(try SessionEntryRules.validateManual(sessions[0], replacing: sessions[0], in: reopened))
        var newSession = sessions[0]
        newSession.id = UUID()
        XCTAssertThrowsError(try SessionEntryRules.validateManual(newSession, replacing: nil, in: reopened))
        var restored = reopened
        try restored.subtopics.add("Вилка", for: .tactics)
        try restored.subtopics.add("Стратегия", for: .lesson)
        XCTAssertTrue(restored.subtopics(for: .tactics).contains(TrainingTopic.fork.rawValue))
        XCTAssertTrue(restored.subtopics(for: .lesson).contains("Стратегия"))
    }

    func testRestoringBuiltInTopicsStillValidatesTheEnteredName() throws {
        var catalog = TrainingSubtopics()
        try catalog.retire(TrainingTopic.ratedPuzzles.rawValue, for: .tactics)
        let before = catalog
        for value in ["", " ", "Без подтемы", "Тактика", String(repeating: "a", count: 101)] {
            XCTAssertThrowsError(try catalog.add(value, for: .tactics))
            XCTAssertEqual(catalog, before)
        }
        try catalog.add("На рейтинг", for: .tactics)
        XCTAssertFalse(catalog.isRetired(TrainingTopic.ratedPuzzles.rawValue, for: .tactics))
    }

    func testCatalogsWithoutRetirementFieldsLoadAndMalformedMarkersAreRejected() throws {
        var snapshot = TrainingSnapshot()
        try snapshot.subtopics.add("Стратегия", for: .lesson)
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: BackupArchive.encode(snapshot)) as? [String: Any])
        var catalog = try XCTUnwrap(archive["subtopics"] as? [String: Any])
        catalog.removeValue(forKey: "retiredPuzzles")
        catalog.removeValue(forKey: "retiredTheory")
        archive["subtopics"] = catalog
        XCTAssertEqual(try BackupArchive.decode(JSONSerialization.data(withJSONObject: archive)), snapshot)
        catalog["retiredTheory"] = ["Стратегия"]
        archive["subtopics"] = catalog
        XCTAssertThrowsError(try BackupArchive.decode(JSONSerialization.data(withJSONObject: archive)))
    }

    func testOpeningStatisticsKeepWhiteBlackAndUnspecifiedSidesSeparate() throws {
        let day = try LocalDay("2026-12-04")
        var snapshot = TrainingSnapshot()
        snapshot.sessions = ["openingWhite", "Дебют за белых", "Тренировка дебюта за чёрных", "openingBlack", "Дебют", "opening"].map {
            TrainingSession(day: day, activity: .lesson, topic: $0)
        }
        XCTAssertEqual(TrainingStatistics(snapshot: snapshot).theory,
                       [TrainingTopic.openingWhite.rawValue: 2, TrainingTopic.openingBlack.rawValue: 2, TheorySubtopic.opening.rawValue: 2])
        XCTAssertTrue(snapshot.subtopics(for: .lesson).contains(TrainingTopic.openingWhite.rawValue))
        XCTAssertTrue(snapshot.subtopics(for: .lesson).contains(TrainingTopic.openingBlack.rawValue))
    }

    func testResultRulesFollowTopicAndRejectIncompatibleNewResults() throws {
        var snapshot = TrainingSnapshot()
        let day = try LocalDay("2026-12-04")
        for topic in ["На рейтинг", "Эндшпиль", "Вилка", "Незащищённая фигура", "Мат", "Связка", "Завлечение", "Отвлечение"] {
            XCTAssertEqual(ResultKind.entryChoices(for: .tactics, topic: topic), [.correct])
            XCTAssertThrowsError(try SessionEntryRules.result(activity: .tactics, status: .completed, kind: .count,
                                                            primary: "2", secondary: "", topic: topic))
        }
        for topic in ["Этюды", " этюда ", "ЭТЮД"] {
            XCTAssertEqual(ResultKind.entryChoices(for: .tactics, topic: topic), [.count])
            XCTAssertEqual(try SessionEntryRules.result(activity: .tactics, status: .completed, kind: .count,
                                                       primary: "2", secondary: "", topic: topic), .count(2))
            XCTAssertThrowsError(try SessionEntryRules.result(activity: .tactics, status: .completed, kind: .correct,
                                                            primary: "1", secondary: "2", topic: topic))
        }
        for mode in Activity.scoreModes { XCTAssertEqual(ResultKind.entryChoices(for: mode), [.count]) }
        XCTAssertEqual(ResultKind.entryChoices(for: .game), [.wins])
        XCTAssertThrowsError(try SessionEntryRules.result(activity: .game, status: .completed, kind: .completion, primary: "", secondary: ""))
        try snapshot.subtopics.add("Этюды", for: .tactics)
        let legacy = TrainingSession(day: day, activity: .tactics, topic: "Этюды", result: .correct(1, attempted: 2))
        snapshot.sessions = [legacy]
        XCTAssertNoThrow(try SessionEntryRules.validateManual(legacy, replacing: legacy, in: snapshot))
        var changed = legacy
        changed.result = .correct(2, attempted: 3)
        XCTAssertThrowsError(try SessionEntryRules.validateManual(changed, replacing: legacy, in: snapshot))
        changed.result = .count(3)
        XCTAssertNoThrow(try SessionEntryRules.validateManual(changed, replacing: legacy, in: snapshot))
        changed.topic = TrainingTopic.fork.rawValue
        XCTAssertThrowsError(try SessionEntryRules.validateManual(changed, replacing: legacy, in: snapshot))
        changed.result = .correct(1, attempted: 3)
        XCTAssertNoThrow(try SessionEntryRules.validateManual(changed, replacing: legacy, in: snapshot))
    }

    func testGamePlansRemainOnlyInHistoricalTopics() throws {
        let day = try LocalDay("2026-12-04")
        var snapshot = TrainingSnapshot()
        snapshot.sessions = [TrainingSession(day: day, activity: .lesson, topic: TrainingTopic.gamePlans.rawValue)]
        XCTAssertFalse(snapshot.subtopics(for: .lesson).contains(TrainingTopic.gamePlans.rawValue))
        XCTAssertTrue(snapshot.subtopics(for: .lesson, includingRetired: true).contains(TrainingTopic.gamePlans.rawValue))
        XCTAssertEqual(TrainingStatistics(snapshot: snapshot).theory[TrainingTopic.gamePlans.rawValue], 1)
    }

    func testCustomTopicsRoundTripAndLegacyBackupsDefaultToEmptyCatalog() throws {
        var snapshot = TrainingSnapshot()
        try snapshot.subtopics.add("  Стратегия  ", for: .lesson)
        try snapshot.subtopics.add("Этюды", for: .tactics)
        let day = try LocalDay("2026-12-04")
        snapshot.sessions = [TrainingSession(day: day, activity: .lesson, topic: "Стратегия")]
        let restored = try BackupArchive.decode(BackupArchive.encode(snapshot))
        XCTAssertEqual(restored, snapshot)
        XCTAssertEqual(restored.subtopics.theory, ["Стратегия"])
        XCTAssertTrue(restored.subtopics(for: .lesson).contains("Стратегия"))
        XCTAssertTrue(restored.subtopics(for: .tactics).contains("Этюды"))
        XCTAssertEqual(restored.history(activity: .lesson).count, 1)

        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: BackupArchive.encode(snapshot)) as? [String: Any])
        archive.removeValue(forKey: "subtopics")
        let legacy = try BackupArchive.decode(JSONSerialization.data(withJSONObject: archive))
        XCTAssertEqual(legacy.subtopics, TrainingSubtopics())
        XCTAssertEqual(legacy.sessions, snapshot.sessions)
        XCTAssertTrue(legacy.subtopics(for: .lesson).contains("Стратегия"))
    }

    func testInvalidNamesAreRejectedAtomicallyAndBuiltInAliasesStayReserved() throws {
        var catalog = TrainingSubtopics()
        try catalog.add("Ёлочная стратегия", for: .lesson)
        let before = catalog
        for value in [" ", "Строка\nДва", String(repeating: "a", count: 101), "елочная СТРАТЕГИЯ", "Вилка", "openingWhite", "Лекции", "Rush 3 min"] {
            XCTAssertThrowsError(try catalog.add(value, for: .lesson), value)
            XCTAssertEqual(catalog, before)
        }
        XCTAssertThrowsError(try catalog.add("Без подтемы", for: .tactics))
        XCTAssertThrowsError(try catalog.add("Название", for: .game))
        var puzzles = TrainingSubtopics()
        for index in 0..<200 { try puzzles.add("Тема \(index)", for: .tactics) }
        XCTAssertThrowsError(try puzzles.add("Лишняя тема", for: .tactics))
    }

    func testInvalidRestoredCatalogIsRejectedRatherThanIgnored() throws {
        let snapshot = TrainingSnapshot()
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: BackupArchive.encode(snapshot)) as? [String: Any])
        for catalog: [String: Any] in [
            ["puzzles": ["Мат", "мат"], "theory": []],
            ["puzzles": [], "theory": ["Вилка"]],
            ["puzzles": "invalid", "theory": []]
        ] {
            archive["subtopics"] = catalog
            XCTAssertThrowsError(try BackupArchive.decode(JSONSerialization.data(withJSONObject: archive)))
        }
    }

    func testTheoryAndReviewStatisticsIncludeTheirOwnDatesAndCustomTopics() throws {
        let theoryDay = try LocalDay("2026-12-03")
        let reviewDay = try LocalDay("2026-12-04")
        var snapshot = TrainingSnapshot()
        try snapshot.subtopics.add("Стратегия", for: .lesson)
        try snapshot.subtopics.add("Этюды", for: .tactics)
        snapshot.sessions = [
            TrainingSession(day: theoryDay, activity: .lesson, topic: "стратегия", result: .completion),
            TrainingSession(day: theoryDay, activity: .lesson, topic: "Стратегия"),
            TrainingSession(day: theoryDay, activity: .lesson, topic: "Дебют за чёрных"),
            TrainingSession(day: theoryDay, activity: .lesson, topic: "Стратегия", status: .skipped),
            TrainingSession(day: reviewDay, activity: .review),
            TrainingSession(day: reviewDay, activity: .review, status: .pending),
            TrainingSession(day: reviewDay, activity: .lesson, topic: "Вилка", result: .correct(2, attempted: 3)),
            TrainingSession(day: reviewDay, activity: .tactics, topic: "этюды", result: .count(2))
        ]
        let all = TrainingStatistics(snapshot: snapshot)
        XCTAssertEqual(all.availableDays, [reviewDay, theoryDay])
        XCTAssertEqual(all.reviews, 1)
        XCTAssertEqual(all.theory, ["Стратегия": 2, TrainingTopic.openingBlack.rawValue: 1])
        XCTAssertEqual(all.puzzles[TrainingTopic.fork.rawValue]?.solved, 2)
        XCTAssertEqual(all.puzzles["Этюды"]?.recordedCount, 2)
        let theory = TrainingStatistics(snapshot: snapshot, day: theoryDay)
        XCTAssertEqual(theory.availableDays, all.availableDays)
        XCTAssertEqual(theory.theory, all.theory)
        XCTAssertEqual(theory.reviews, 0)
        XCTAssertTrue(theory.puzzles.isEmpty)
        let reviews = TrainingStatistics(snapshot: snapshot, day: reviewDay)
        XCTAssertEqual(reviews.reviews, 1)
        XCTAssertTrue(reviews.theory.isEmpty)
    }

    func testEntryRulesRequireMeasuredPuzzleResultsAndKeepLegacyDataEditable() throws {
        XCTAssertEqual(SessionEntryRules.statuses, [.completed, .skipped])
        XCTAssertEqual(ResultKind.entryChoices(for: .game).first, .wins)
        XCTAssertEqual(ResultKind.entryChoices(for: .tactics).first, .correct)
        for activity in Activity.journalCategories + Activity.scoreModes {
            XCTAssertFalse(ResultKind.entryChoices(for: activity).contains(.unknown))
        }
        for activity in [.tactics] + Activity.scoreModes {
            XCTAssertFalse(ResultKind.entryChoices(for: activity).contains(.completion))
            XCTAssertThrowsError(try SessionEntryRules.result(activity: activity, status: .completed,
                                                            kind: .completion, primary: "", secondary: ""))
        }
        for activity in [Activity.lesson, .review] {
            XCTAssertTrue(ResultKind.entryChoices(for: activity).isEmpty)
            XCTAssertEqual(try SessionEntryRules.result(activity: activity, status: .completed,
                                                       kind: .unknown, primary: "", secondary: ""), .completion)
            XCTAssertEqual(try SessionEntryRules.result(activity: activity, status: .completed,
                                                       kind: .unknown, primary: "", secondary: "", existing: .count(3)), .count(3))
        }
        XCTAssertThrowsError(try SessionEntryRules.result(activity: .game, status: .pending, kind: .wins, primary: "1", secondary: "2"))
        XCTAssertThrowsError(try SessionEntryRules.result(activity: .game, status: .completed, kind: .wins, primary: "", secondary: ""))
        XCTAssertEqual(try SessionEntryRules.result(activity: .game, status: .completed, kind: .wins,
                                                   primary: "1", secondary: "2"), .wins(1, total: 2))
        XCTAssertEqual(try SessionEntryRules.result(activity: .tactics, status: .skipped, kind: .correct,
                                                   primary: "", secondary: ""), .unknown)
        XCTAssertEqual(try SessionEntryRules.result(activity: .tactics, status: .completed, kind: .correct,
                                                   primary: "", secondary: "", existing: .unknown, preserveExisting: true), .unknown)
        XCTAssertFalse(ResultKind.entryChoices(for: .game).contains(.score))
    }
}
