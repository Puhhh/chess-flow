import Foundation
import XCTest
import ChessDomain
import ChessGames
import ChessPersistence
@testable import ChessFlowApp

final class SyncIntegrationTests: XCTestCase {
    @MainActor
    func testDeletingTopicPreservesStoredHistoryAndRejectsStaleNewEntries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let model = AppModel(storeURL: url)
        await model.open()
        await model.configure(zone: "UTC", timeControl: .tenZero)
        try await model.addSubtopic("Этюды", for: .tactics)
        let study = TrainingSession(day: try LocalDay("2026-12-04"), activity: .tactics, topic: "Этюды", result: .count(4))
        try await model.persistSession(study)
        try await model.retireSubtopic("Этюды", for: .tactics)
        var staleNewEntry = study
        staleNewEntry.id = UUID()
        do { try await model.persistSession(staleNewEntry); XCTFail("Retired topic accepted") }
        catch { }
        var sections = TodaySections()
        sections.tactics = false
        sections.lesson = false
        await model.configure(zone: "UTC", timeControl: .tenZero, todaySections: sections)
        let reopened = AppModel(storeURL: url)
        await reopened.open()
        let current = try XCTUnwrap(reopened.snapshot)
        XCTAssertFalse(current.subtopics(for: .tactics).contains("Этюды"))
        XCTAssertEqual(current.history(), [study])
        XCTAssertEqual(TrainingStatistics(snapshot: current).puzzles["Этюды"]?.recordedCount, 4)
        XCTAssertEqual(current.todaySections, sections)
    }

    @MainActor
    func testAddingSubtopicsPersistsWithoutReplacingPlansOrSettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let model = AppModel(storeURL: url)
        await model.open()
        await model.configure(zone: "UTC", timeControl: .tenZero)
        await model.ensureToday(at: Date())
        let plans = model.snapshot?.plans
        try await model.addSubtopic("Стратегия", for: .lesson)
        try await model.addSubtopic("Этюды", for: .tactics)
        XCTAssertEqual(model.snapshot?.plans, plans)
        let before = model.snapshot
        do { try await model.addSubtopic("стратегия", for: .lesson); XCTFail("Duplicate accepted") }
        catch { }
        XCTAssertEqual(model.snapshot, before)
        await model.configure(zone: "UTC", timeControl: .fifteenTen)
        let configuredPlans = model.snapshot?.plans
        let reopened = AppModel(storeURL: url)
        await reopened.open()
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.snapshot?.subtopics.theory, ["Стратегия"])
        XCTAssertEqual(reopened.snapshot?.subtopics.puzzles, ["Этюды"])
        XCTAssertEqual(reopened.snapshot?.plans, configuredPlans)
    }

    @MainActor
    func testTodaySectionsSurviveSettingsUpdatesAndStoreReopening() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let model = AppModel(storeURL: url)
        await model.open()
        await model.configure(zone: "UTC", timeControl: .tenZero)
        var sections = TodaySections()
        sections.game = false
        sections.lesson = false
        await model.configure(zone: "UTC", timeControl: .tenZero, todaySections: sections)
        XCTAssertEqual(model.snapshot?.todaySections, sections)
        XCTAssertNil(model.error)
        await model.configure(zone: "UTC", timeControl: .fifteenTen)
        XCTAssertEqual(model.snapshot?.todaySections, sections)

        let reopened = AppModel(storeURL: url)
        await reopened.open()
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.snapshot?.todaySections, sections)
        XCTAssertEqual(reopened.snapshot?.profile?.timeControl, .fifteenTen)
    }

    @MainActor
    func testArchiveImportCompletesTodaysGameTaskOnlyForMatchingNewGame() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let now = Date()
        let zone = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: now).hour == 0
            ? "Etc/GMT+12" : "UTC"
        let playedAt = now.addingTimeInterval(-60)
        let transport = ChessArchiveTransport(now: now)
        let model = AppModel(storeURL: url, gameSyncService: GameSyncService(transport: transport))
        await model.open()
        await model.configure(zone: zone, timeControl: .tenZero)
        await model.setUsername("synthetic", for: .chessCom)
        await model.ensureToday(at: now)
        let day = try XCTUnwrap(model.snapshot?.localDay(at: now))
        let task = try XCTUnwrap(model.snapshot?.plans.first?.tasks.first { $0.activity == .game })
        let older = transport.game(id: 1, date: playedAt.addingTimeInterval(-86_400))
        let otherClock = transport.game(id: 2, date: playedAt, clock: "900+10")
        await transport.setGames([older, otherClock])
        model.synchronize(.chessCom, fullArchive: true)
        try await waitUntil { model.activeProvider == nil }
        XCTAssertEqual(model.snapshot?.gameLibrary.games.count, 2)
        XCTAssertTrue(model.snapshot?.sessions.isEmpty == true)
        XCTAssertEqual(model.snapshot?.plans.first?.tasks.first { $0.id == task.id }?.status, .pending)

        let matching = transport.game(id: 3, date: playedAt)
        await transport.setGames([older, otherClock, matching, transport.game(id: 4, date: playedAt)])
        for _ in 0..<2 {
            model.synchronize(.chessCom, fullArchive: true)
            try await waitUntil { model.activeProvider == nil }
        }

        let persisted = try await LocalStore(url: url).load()
        XCTAssertEqual(persisted.gameLibrary.games.count, 4)
        XCTAssertEqual(persisted.plans.first?.tasks.first { $0.id == task.id }?.status, .completed)
        XCTAssertEqual(persisted.sessions.count, 1)
        let session = try XCTUnwrap(persisted.sessions.first)
        XCTAssertEqual(session.day, day)
        XCTAssertEqual(session.planTaskID, task.id)
        XCTAssertEqual(session.result, .completion)
        XCTAssertNil(session.actualMinutes)

        var draft = session
        draft.status = .pending
        draft.note = "Черновик тренировки"
        try await model.persistSession(draft)
        await transport.setGames([older, otherClock, matching])
        model.synchronize(.chessCom, fullArchive: true)
        try await waitUntil { model.activeProvider == nil }
        XCTAssertEqual(model.snapshot?.sessions, [draft])

        await transport.setGames([matching, transport.game(id: 5, date: playedAt)])
        model.synchronize(.chessCom, fullArchive: true)
        try await waitUntil { model.activeProvider == nil }
        draft.status = .completed
        XCTAssertEqual(model.snapshot?.sessions, [draft])
        XCTAssertNil(model.error)
    }

    @MainActor
    func testProfileControlsPersistAndUpdatePendingGameInstruction() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let model = AppModel(storeURL: url)
        let now = Date()
        await model.open()
        await model.configure(zone: "UTC", timeControl: .tenZero)
        await model.ensureToday(at: now)
        let before = try XCTUnwrap(model.snapshot?.plans.last?.tasks.first { $0.activity == .game })
        var legacy = try XCTUnwrap(model.snapshot)
        legacy.profile?.budgetMinutes = 127
        try await model.persist(legacy)
        await model.configure(zone: "UTC", timeControl: .fifteenTen)
        let reopened = try await LocalStore(url: url).load()
        XCTAssertEqual(reopened.profile?.budgetMinutes, 127)
        XCTAssertEqual(reopened.profile?.timeControl, .fifteenTen)
        XCTAssertTrue(reopened.profile?.ratings.isEmpty == true)
        let game = try XCTUnwrap(reopened.plans.last?.tasks.first { $0.activity == .game })
        XCTAssertEqual(game.id, before.id)
        XCTAssertTrue(game.instruction.contains("15+10"))
    }

    @MainActor
    func testFailedAndCancelledRefreshKeepOfflinePlanAndSavedGames() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let transport = ScriptedTransport()
        let model = AppModel(storeURL: url, gameSyncService: GameSyncService(transport: transport, pause: { _ in }))
        await model.open()
        await model.configure(zone: "UTC", timeControl: .tenZero)
        await model.setUsername("synthetic", for: .lichess)
        var snapshot = try XCTUnwrap(model.snapshot)
        let account = try XCTUnwrap(snapshot.gameLibrary.connections[.lichess])
        let date = Date()
        let game = LibraryGame(connection: account, providerID: "synthetic", endedAt: date.addingTimeInterval(-60),
            result: .whiteWin, variant: "standard", timeControl: "600+0", baseSeconds: 600,
            incrementSeconds: 0, side: .white, pgn: "1. e4 1-0", url: URL(string: "https://lichess.org/synthetic")!)
        snapshot.gameLibrary.games[game.key] = game
        try await model.persist(snapshot)

        model.synchronize(.lichess)
        try await waitUntil { model.activeProvider == nil }
        if case .failure = model.snapshot?.gameLibrary.connections[.lichess]?.status {} else {
            XCTFail("Expected provider failure")
        }
        await model.ensureToday(at: date)
        XCTAssertEqual(model.snapshot?.plans.first?.budgetMinutes, 120)
        XCTAssertEqual(model.snapshot?.gameLibrary.games[game.key], game)

        await transport.waitForCancellation()
        model.synchronize(.lichess)
        model.cancelSynchronization()
        try await waitUntil { model.activeProvider == nil }
        let reopened = try LocalStore(url: url)
        let persisted = try await reopened.load()
        XCTAssertEqual(persisted.gameLibrary.connections[.lichess]?.status, .cancelled)
        XCTAssertEqual(persisted.gameLibrary.games[game.key], game)
        XCTAssertEqual(persisted.plans, model.snapshot?.plans)
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate())
    }
}

private actor ChessArchiveTransport: GameHTTPTransport {
    private let month: String
    private var games: [String] = []

    init(now: Date) {
        let date = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: now)
        month = String(format: "%04d/%02d", date.year ?? 0, date.month ?? 0)
    }

    func setGames(_ games: [String]) { self.games = games }

    nonisolated func game(id: Int, date: Date, clock: String = "600") -> String {
        """
        {"url":"https://www.chess.com/game/live/\(id)","end_time":\(Int(date.timeIntervalSince1970)),
        "time_class":"rapid","rules":"chess","time_control":"\(clock)","pgn":"1. e4 e5 1-0",
        "white":{"username":"synthetic","result":"win"},"black":{"username":"Bob","result":"resigned"}}
        """
    }

    func fetch(_ request: URLRequest) async throws -> HTTPGameResponse {
        let root = "https://api.chess.com/pub/player/synthetic/games"
        let body: String
        switch request.url?.absoluteString {
        case root + "/archives": body = "{\"archives\":[\"\(root)/\(month)\"]}"
        case root + "/" + month: body = "{\"games\":[\(games.joined(separator: ","))]}"
        default: throw URLError(.unsupportedURL)
        }
        return HTTPGameResponse(status: 200, body: Data(body.utf8))
    }
}

private actor ScriptedTransport: GameHTTPTransport {
    private var waiting = false
    func waitForCancellation() { waiting = true }
    func fetch(_ request: URLRequest) async throws -> HTTPGameResponse {
        if waiting { try await Task.sleep(for: .seconds(30)) }
        throw URLError(.notConnectedToInternet)
    }
}
