import Foundation
import XCTest
@testable import ChessDomain

final class PlannerTests: XCTestCase {
    func testGamePlansIsNotAFallbackAndOldPendingTaskIsReplacedWithoutChangingHistory() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC")
        let day = try snapshot.localDay(at: now)
        var plan = try Planner.makePlan(day: day, profile: snapshot.profile!, sessions: [], availability: .init())
        let lesson = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .lesson })
        plan.tasks[lesson].topic = TrainingTopic.gamePlans.rawValue
        plan.tasks[lesson].resourceID = "plans-board"
        snapshot.plans = [plan]
        let completed = TrainingSession(day: day, activity: .lesson, topic: TrainingTopic.gamePlans.rawValue, result: .completion)
        let draft = TrainingSession(day: day, activity: .lesson, topic: TrainingTopic.gamePlans.rawValue, status: .pending,
                                    planTaskID: plan.tasks[lesson].id)
        snapshot.sessions = [completed, draft]
        let updated = try snapshot.ensurePlan(at: now)
        XCTAssertFalse(TrainingSubtopics.isGamePlans(updated.tasks[lesson].topic))
        XCTAssertEqual(snapshot.sessions.first { $0.id == completed.id }, completed)
        XCTAssertNil(snapshot.sessions.first { $0.id == draft.id }?.planTaskID)
        XCTAssertEqual(snapshot.sessions.first { $0.id == draft.id }?.topic, TrainingTopic.gamePlans.rawValue)

        var unavailable = ResourceAvailability()
        unavailable.disabledIDs = Set(ResourceCatalog.resources.filter { $0.goal == .openingWhite || $0.goal == .openingBlack }.map(\.id))
        XCTAssertThrowsError(try Planner.makePlan(day: day, profile: snapshot.profile!, sessions: [], availability: unavailable))
    }

    func testRemainingBudgetUsesActualOrPlannedMinutesOfCompletedTasks() throws {
        let profile = try PlayerProfile()
        let day = try LocalDay("2026-11-24")
        var plan = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
        XCTAssertEqual(plan.remainingMinutes, plan.budgetMinutes)

        plan.tasks[0].status = .completed
        plan.tasks[0].actualMinutes = 10
        plan.tasks[1].status = .completed
        plan.tasks[2].status = .skipped
        let plannedMinutes = plan.tasks[1].minutes
        XCTAssertEqual(plan.completedMinutes, 10 + plannedMinutes)
        XCTAssertEqual(plan.remainingMinutes, plan.budgetMinutes - 10 - plannedMinutes)

        plan.tasks[0].actualMinutes = 0
        XCTAssertEqual(plan.remainingMinutes, plan.budgetMinutes - plannedMinutes)

        var snapshot = TrainingSnapshot()
        snapshot.profile = profile
        snapshot.plans = [plan]
        let task = plan.tasks[0]
        try snapshot.upsert(TrainingSession(day: day, activity: task.activity, topic: task.topic,
                                           actualMinutes: plan.budgetMinutes + 1, planTaskID: task.id))
        XCTAssertEqual(snapshot.plans[0].remainingMinutes, 0)
        XCTAssertEqual(snapshot.plans[0].tasks[0].actualMinutes, plan.budgetMinutes + 1)
        XCTAssertEqual(snapshot.plans[0].tasks.dropFirst(), plan.tasks.dropFirst())
    }

    func testSavedDuplicateLessonIsRepairedWithoutReplacingTasks() throws {
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var plan = try snapshot.ensurePlan(at: date)
        let tactics = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .tactics })
        let lesson = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .lesson })
        XCTAssertNotEqual(plan.tasks[tactics].topic, plan.tasks[lesson].topic)
        plan.tasks[tactics].status = .completed
        plan.tasks[lesson].topic = TrainingTopic.calculation.rawValue
        plan.tasks[lesson].resourceID = "calculation-mix"
        snapshot.plans = [plan]
        let draft = TrainingSession(day: plan.day, activity: .lesson, status: .pending, planTaskID: plan.tasks[lesson].id)
        try snapshot.upsert(draft)
        let repaired = try snapshot.ensurePlan(at: date)
        XCTAssertEqual(repaired.tasks[tactics], plan.tasks[tactics])
        XCTAssertEqual(repaired.tasks[lesson].id, plan.tasks[lesson].id)
        XCTAssertEqual(repaired.tasks[lesson].minutes, plan.tasks[lesson].minutes)
        XCTAssertNotEqual(repaired.tasks[lesson].topic, plan.tasks[tactics].topic)
        XCTAssertNotEqual(repaired.tasks[lesson].resourceID, "calculation-mix")
        XCTAssertEqual(snapshot.sessions, [draft])
        XCTAssertEqual(try snapshot.ensurePlan(at: date), repaired)
    }

    func testGameDefaultsToChessComAndRefreshesSavedPendingTask() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC")
        var plan = try snapshot.ensurePlan(at: date)
        let index = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .game })
        XCTAssertEqual(plan.tasks[index].resourceID, "game-chesscom")
        snapshot.profile = try JSONDecoder().decode(PlayerProfile.self, from: Data(
            #"{"budgetMinutes":120,"timeZoneID":"UTC","ratings":[],"baseSeconds":900,"incrementSeconds":10}"#.utf8))
        let changedControl = try snapshot.ensurePlan(at: date)
        XCTAssertEqual(changedControl.tasks[index].id, plan.tasks[index].id)
        XCTAssertEqual(changedControl.tasks[index].resourceID, "game-chesscom")
        XCTAssertTrue(changedControl.tasks[index].instruction.contains("15+10"))
        plan.tasks[index].resourceID = "game-lichess"
        snapshot.plans = [plan]
        let updated = try snapshot.ensurePlan(at: date)
        XCTAssertEqual(updated.tasks[index].id, plan.tasks[index].id)
        XCTAssertEqual(updated.tasks[index].resourceID, "game-chesscom")
        snapshot.resourceAvailability.disabledIDs.insert("game-chesscom")
        let fallback = try snapshot.ensurePlan(at: date)
        XCTAssertEqual(fallback.tasks[index].resourceID, "game-lichess")
        XCTAssertTrue(fallback.tasks[index].instruction.contains("15+10"))
        snapshot.plans[0].tasks[index].status = .completed
        let completed = snapshot.plans[0].tasks[index]
        snapshot.resourceAvailability.disabledIDs.removeAll()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC", timeControl: .tenFive)
        let finished = try snapshot.ensurePlan(at: date)
        XCTAssertEqual(finished.tasks[index], completed)
    }

    func testBudgetsPreserveGameReviewAndDeterminism() throws {
        let day = try LocalDay("2026-11-24")
        let settings: [(minutes: Int, control: RapidTimeControl, title: String)] = [
            (120, .tenZero, "10+0"), (127, .tenFive, "10+5"), (150, .fifteenTen, "15+10"),
            (165, .twentyZero, "20+0"), (180, .thirtyZero, "30+0")
        ]
        for (budget, control, title) in settings {
            let profile = try PlayerProfile(budgetMinutes: budget, timeControl: control)
            let first = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
            let second = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
            XCTAssertEqual(first, second)
            XCTAssertEqual(first.tasks.map(\.minutes).reduce(0, +), budget)
            XCTAssertEqual(first.tasks.map(\.activity), [.tactics, .game, .review, .lesson])
            XCTAssertTrue(first.tasks.contains { $0.activity == .game && $0.instruction.contains(title) })
            XCTAssertTrue(first.tasks.contains { $0.activity == .review })
            XCTAssertTrue(first.tasks.allSatisfy { !$0.explanation.isEmpty && !$0.instruction.isEmpty && !$0.criterion.isEmpty })
            try first.validate()
        }
    }

    func testSavedPlanRetiresPendingRepetitionWithoutLosingJournalEntry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = TrainingSnapshot()
        snapshot.profile = try PlayerProfile(timeZoneID: "UTC")
        let day = try snapshot.localDay(at: now)
        let resource = try ResourceCatalog.select(goal: .repetition, availability: .init())
        let repetition = PlanTask(activity: .repetition, topic: "repetition", minutes: 10,
                                  resourceID: resource.id, instruction: resource.instruction,
                                  criterion: resource.criterion, explanation: "Базовая программа.")
        var plan = try snapshot.ensurePlan(at: now)
        plan.tasks.removeAll { $0.activity == .repetition }
        let lesson = try XCTUnwrap(plan.tasks.firstIndex { $0.activity == .lesson })
        plan.tasks[lesson].minutes = 15
        plan.tasks.append(repetition)
        plan.ruleVersion = 2
        snapshot.plans = [plan]
        let draft = TrainingSession(day: day, activity: .repetition, status: .pending,
                                    note: "Черновик", planTaskID: repetition.id)
        try snapshot.upsert(draft)
        var restored = try BackupArchive.decode(BackupArchive.encode(snapshot))

        let updated = try restored.ensurePlan(at: now)
        XCTAssertEqual(updated.id, plan.id)
        XCTAssertEqual(Array(updated.tasks.prefix(lesson)), Array(plan.tasks.prefix(lesson)))
        XCTAssertEqual(updated.tasks[lesson].id, plan.tasks[lesson].id)
        XCTAssertEqual(updated.tasks[lesson].minutes, 25)
        XCTAssertFalse(updated.tasks.contains { $0.activity == .repetition })
        var detached = draft
        detached.planTaskID = nil
        XCTAssertEqual(restored.sessions, [detached])
        XCTAssertEqual(try restored.ensurePlan(at: now), updated)
        try restored.validate()
    }
    func testResourceAccessUnknownPremiumDisabledAndReplacement() throws {
        var availability = ResourceAvailability()
        let first = try ResourceCatalog.select(goal: .tactics, availability: availability)
        XCTAssertNotEqual(first.access, .premium)
        availability.disabledIDs.insert(first.id)
        let replacement = try ResourceCatalog.select(goal: .tactics, availability: availability)
        XCTAssertNotEqual(first.id, replacement.id)
        XCTAssertEqual(first.goal, replacement.goal)
        XCTAssertTrue(URLPolicy.browser(replacement.url))
        XCTAssertFalse(URLPolicy.browser(URL(string: "http://lichess.org/training")!))
        XCTAssertFalse(URLPolicy.browser(URL(string: "https://lichess.org.evil.test/")!))
        XCTAssertFalse(URLPolicy.browser(URL(string: "https://user:password@lichess.org/")!))
        XCTAssertFalse(URLPolicy.browser(URL(string: "https://lichess.org:8443/")!))
    }
    func testRotationUsesOldestConfirmedPracticeAndNoFutureData() throws {
        let day = try LocalDay("2026-11-24")
        var sessions: [TrainingSession] = []
        sessions.append(TrainingSession(day: try LocalDay("2026-11-02"), activity: .lesson,
                                        topic: "Тренировка дебюта за чёрных", result: .completion))
        sessions.append(TrainingSession(day: try LocalDay("2026-11-25"), activity: .lesson,
                                        topic: TrainingTopic.openingWhite.rawValue, result: .completion))
        let plan = try Planner.makePlan(day: day, profile: PlayerProfile(), sessions: sessions, availability: .init())
        XCTAssertEqual(plan.tasks.first { $0.activity == .lesson }?.topic, TrainingTopic.openingWhite.rawValue)
    }
    func testReplanKeepsCompletedSkippedAndActualOverrunDoesNotAddDebt() throws {
        let day = try LocalDay("2026-11-24")
        let profile = try PlayerProfile()
        var plan = try Planner.makePlan(day: day, profile: profile, sessions: [], availability: .init())
        plan.tasks[0].status = .completed; plan.tasks[0].actualMinutes = 100
        plan.tasks[1].status = .skipped
        let original = Array(plan.tasks.prefix(2))
        let replanned = try Planner.replan(plan, profile: profile, sessions: [], availability: .init())
        XCTAssertEqual(Array(replanned.tasks.prefix(2)), original)
        XCTAssertEqual(replanned.tasks.filter { $0.status == .pending }.count, 0)
        let newDay = try Planner.makePlan(day: LocalDay("2026-12-01"), profile: profile, sessions: [], availability: .init())
        XCTAssertEqual(newDay.tasks.map(\.minutes).reduce(0,+), 120)
    }
    func testSnapshotReusesSavedPlanAcrossRestartAndTimezoneSettingsChange() throws {
        var snapshot = TrainingSnapshot()
        let instant = Date(timeIntervalSince1970: 1_700_000_000)
        try snapshot.configure(budgetMinutes: 150, timeZoneID: "Europe/Moscow", initialRating: 1458, now: instant)
        let first = try snapshot.ensurePlan(at: instant)
        let encoded = try BackupArchive.encode(snapshot)
        var restored = try BackupArchive.decode(encoded)
        let second = try restored.ensurePlan(at: instant)
        XCTAssertEqual(first, second)
        XCTAssertEqual(restored.plans.count, 1)
        try restored.configure(budgetMinutes: 180, timeZoneID: "UTC", initialRating: 100, now: instant)
        _ = try restored.ensurePlan(at: instant.addingTimeInterval(86_400))
        XCTAssertEqual(restored.plans.count, 1)
    }
    func testShorterActualTimeReplanPreservesExplanationAndDoesNotRepeatCompletedActivity() throws {
        let profile = try PlayerProfile()
        var plan = try Planner.makePlan(day: LocalDay("2026-11-24"), profile: profile, sessions: [], availability: .init())
        plan.tasks[0].status = .completed; plan.tasks[0].actualMinutes = 5
        let original = plan.tasks[0]
        let result = try Planner.replan(plan, profile: profile, sessions: [], availability: .init())
        XCTAssertEqual(result.tasks[0], original)
        XCTAssertEqual(result.tasks.filter { $0.activity == .tactics }.count, 1)
        XCTAssertLessThanOrEqual(result.tasks.filter { $0.status == .pending }.map(\.minutes).reduce(0,+), 115)
        try result.validate()
    }
}
