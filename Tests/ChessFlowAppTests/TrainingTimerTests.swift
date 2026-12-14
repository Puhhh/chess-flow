import XCTest
import ChessDomain
@testable import ChessFlowApp

final class TrainingTimerTests: XCTestCase {
    func testTimerPausesAndResumesWithoutCountingPausedTime() throws {
        let start = ContinuousClock.now
        var timer = try XCTUnwrap(TrainingTimer(minutes: 1))
        timer.resume(at: start)
        timer.pause(at: start + .seconds(19))
        XCTAssertEqual(timer.seconds(at: start + .seconds(100)), 41)
        timer.resume(at: start + .seconds(100))
        XCTAssertEqual(timer.seconds(at: start + .seconds(140)), 1)
        XCTAssertEqual(timer.seconds(at: start + .seconds(141)), 0)
        XCTAssertFalse(timer.isRunning(at: start + .seconds(141)))
        timer.resume(at: start + .seconds(142))
        XCTAssertEqual(timer.seconds(at: start + .seconds(145)), 0)
    }

    func testTimerRoundsUpAndRejectsInvalidDurations() throws {
        XCTAssertNil(TrainingTimer(minutes: 0))
        XCTAssertNil(TrainingTimer(minutes: Int.max))
        let start = ContinuousClock.now
        var timer = try XCTUnwrap(TrainingTimer(minutes: 25))
        timer.resume(at: start)
        XCTAssertEqual(timer.seconds(at: start + .milliseconds(1)), 1500)
        XCTAssertEqual(timer.seconds(at: start + .milliseconds(1_499_999)), 1)
        XCTAssertEqual(timer.seconds(at: start + .seconds(1800)), 0)
    }

    @MainActor
    func testTimerStartsWithoutPlanAndDoesNotReplaceActiveCountdown() {
        let model = AppModel()
        let start = ContinuousClock.now
        model.startTrainingTimer(minutes: 7, at: start)
        model.startTrainingTimer(minutes: 15, at: start)
        XCTAssertEqual(model.trainingTimer?.seconds(at: start), 420)
        model.resetTrainingTimer()
        XCTAssertNil(model.trainingTimer)
        XCTAssertNil(model.snapshot)
    }

    @MainActor
    func testCompletionPlaysSoundOnceAfterResumingWithoutAnyTimerView() async throws {
        var signals = 0
        let model = AppModel(playTimerSound: { signals += 1 })
        let deadline = ContinuousClock.now
        let pauseTime = deadline - .seconds(1)
        model.startTrainingTimer(minutes: 7, at: deadline - .seconds(420))
        model.toggleTrainingTimer(at: pauseTime)

        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(signals, 0)

        model.toggleTrainingTimer(at: pauseTime)
        let timeout = ContinuousClock.now + .seconds(1)
        while signals == 0, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(signals, 1)
        XCTAssertEqual(model.trainingTimer?.seconds(at: .now), 0)

        model.toggleTrainingTimer()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(signals, 1)
    }

    @MainActor
    func testResetCancelsPendingSoundAndNewTimerRings() async throws {
        var signals = 0
        let model = AppModel(playTimerSound: { signals += 1 })
        model.startTrainingTimer(minutes: 7, at: .now - .seconds(420))
        model.resetTrainingTimer()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(signals, 0)
        XCTAssertNil(model.trainingTimer)

        model.startTrainingTimer(minutes: 7, at: .now - .seconds(420))
        let timeout = ContinuousClock.now + .seconds(1)
        while signals == 0, ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(signals, 1)
    }

    @MainActor
    func testReplacingThePlanDoesNotStopTheTimer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(storeURL: directory.appendingPathComponent("journal.store"))
        await model.open()
        await model.configure(zone: "UTC", timeControl: .tenZero)
        await model.ensureToday(at: .now)
        var snapshot = try XCTUnwrap(model.snapshot)
        XCTAssertFalse(snapshot.plans.isEmpty)
        let start = ContinuousClock.now
        model.startTrainingTimer(minutes: 7, at: start)

        snapshot.plans.removeAll()
        try await model.persist(snapshot)

        XCTAssertEqual(model.trainingTimer?.seconds(at: start), 420)
        XCTAssertEqual(model.snapshot, snapshot)
        model.resetTrainingTimer()
    }
}
