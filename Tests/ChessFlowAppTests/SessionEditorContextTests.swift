import ChessDomain
import XCTest
@testable import ChessFlowApp

final class SessionEditorContextTests: XCTestCase {
    func testRetiredTopicsAreOnlyOfferedForTheOriginalSavedRecord() throws {
        let day = try LocalDay("2026-12-04")
        var snapshot = TrainingSnapshot()
        try snapshot.subtopics.add("Этюды", for: .tactics)
        let stored = TrainingSession(day: day, activity: .tactics, topic: "Этюды", result: .count(3))
        try snapshot.upsert(stored)
        let newContext = try XCTUnwrap(SessionEditorContext(request: .new, snapshot: snapshot))
        let savedContext = try XCTUnwrap(SessionEditorContext(request: .existing(stored.id), snapshot: snapshot))
        try snapshot.retireSubtopic("Этюды", for: .tactics)
        XCTAssertFalse(newContext.topics(for: .tactics, snapshot: snapshot).contains("Этюды"))
        XCTAssertTrue(savedContext.topics(for: .tactics, snapshot: snapshot).contains("Этюды"))
        XCTAssertEqual(savedContext.existingResult(for: .tactics, topic: "Этюды"), .count(3))
        XCTAssertNil(savedContext.existingResult(for: .tactics, topic: TrainingTopic.fork.rawValue))
        var staleDraft = stored
        staleDraft.id = UUID()
        XCTAssertThrowsError(try SessionEntryRules.validateManual(staleDraft, replacing: nil, in: snapshot))
        var pending = stored
        pending.status = .pending
        try snapshot.upsert(pending)
        let pendingContext = try XCTUnwrap(SessionEditorContext(request: .existing(pending.id), snapshot: snapshot))
        XCTAssertFalse(pendingContext.topics(for: .tactics, snapshot: snapshot).contains("Этюды"))
        var completed = pending
        completed.status = .completed
        XCTAssertThrowsError(try SessionEntryRules.validateManual(completed, replacing: pending, in: snapshot))
        var unchangedDraft = pending
        unchangedDraft.note = "История сохранена"
        XCTAssertNoThrow(try SessionEntryRules.validateManual(unchangedDraft, replacing: pending, in: snapshot))
    }

    func testFreshPlanResultsRequireNumbersInsteadOfPreservingSyntheticUnknownResult() throws {
        let day = try LocalDay("2026-12-04")
        var snapshot = TrainingSnapshot()
        let plan = try Planner.makePlan(day: day, profile: PlayerProfile(), sessions: [], availability: .init())
        snapshot.plans = [plan]
        for activity in [Activity.game, .tactics] {
            let task = try XCTUnwrap(plan.tasks.first { $0.activity == activity })
            let context = try XCTUnwrap(SessionEditorContext(request: .planResult(task.id), snapshot: snapshot))
            XCTAssertNotNil(context.session)
            XCTAssertNil(context.existingResult(for: activity))
            let kind = try XCTUnwrap(ResultKind.entryChoices(for: activity).first)
            XCTAssertThrowsError(try SessionEntryRules.result(activity: activity, status: .completed, kind: kind,
                                                            primary: "", secondary: "", existing: context.existingResult(for: activity),
                                                            preserveExisting: true))
            XCTAssertNoThrow(try SessionEntryRules.result(activity: activity, status: .completed, kind: kind,
                                                         primary: "1", secondary: "2", existing: context.existingResult(for: activity)))
        }
        let stored = TrainingSession(day: day, activity: .tactics, result: .unknown)
        try snapshot.upsert(stored)
        let savedContext = try XCTUnwrap(SessionEditorContext(request: .existing(stored.id), snapshot: snapshot))
        XCTAssertEqual(savedContext.existingResult(for: .tactics), .unknown)
        XCTAssertNil(savedContext.existingResult(for: .game))
    }

    func testExistingDraftRejectsConcurrentChangesToTheSameSession() throws {
        let day = try LocalDay("2026-11-27")
        let session = TrainingSession(day: day, activity: .game)
        var snapshot = TrainingSnapshot()
        try snapshot.upsert(session)
        let context = try XCTUnwrap(SessionEditorContext(request: .existing(session.id), snapshot: snapshot))

        try snapshot.upsert(TrainingSession(day: day, activity: .lesson))
        XCTAssertTrue(context.matches(snapshot))
        var changed = session
        changed.note = "Изменено в другом окне"
        try snapshot.upsert(changed)
        XCTAssertFalse(context.matches(snapshot))
    }

    func testNewResultCannotOverwriteAResultSavedForTheSamePlanTask() throws {
        let day = try LocalDay("2026-11-27")
        var snapshot = TrainingSnapshot()
        let plan = try Planner.makePlan(day: day, profile: PlayerProfile(), sessions: [], availability: .init())
        snapshot.plans = [plan]
        let task = try XCTUnwrap(plan.tasks.first { $0.activity == .game })
        let context = try XCTUnwrap(SessionEditorContext(request: .planResult(task.id), snapshot: snapshot))
        XCTAssertTrue(context.matches(snapshot))

        try snapshot.upsert(TrainingSession(day: day, activity: .game, status: .pending, planTaskID: task.id))
        XCTAssertFalse(context.matches(snapshot))
    }

    func testEditorLoadsCurrentRecordAndRejectsDeletedRecord() throws {
        let day = try LocalDay("2026-11-27")
        var snapshot = TrainingSnapshot()
        var session = TrainingSession(day: day, activity: .game, note: "Старая запись")
        try snapshot.upsert(session)
        let request = SessionEditorRequest.existing(session.id)
        session.note = "Последняя версия"
        try snapshot.upsert(session)

        XCTAssertEqual(SessionEditorContext(request: request, snapshot: snapshot)?.session, session)
        snapshot.sessions.removeAll()
        XCTAssertNil(SessionEditorContext(request: request, snapshot: snapshot))
    }
}
