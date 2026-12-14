import Foundation
import XCTest
import ChessDomain
import ChessGames

@MainActor
final class GameSyncTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_735_819_200)
    private let archive = "https://api.chess.com/pub/player/alice/games/2025/01"
    private let previous = "https://api.chess.com/pub/player/alice/games/2024/12"

    func testGamesForDayUseLocalMidnightAndIncludeOtherControlsAndVariants() throws {
        let connection = try GameConnection(provider: .lichess, username: "alice")
        let formatter = ISO8601DateFormatter()
        func game(_ id: String, at timestamp: String, variant: String = "standard") throws -> LibraryGame {
            LibraryGame(connection: connection, providerID: id, endedAt: try XCTUnwrap(formatter.date(from: timestamp)),
                        result: .whiteWin, variant: variant, timeControl: "180+0", baseSeconds: 180, incrementSeconds: 0,
                        side: .white, pgn: "", url: try XCTUnwrap(URL(string: "https://lichess.org/\(id)")), speed: "blitz")
        }
        let first = try game("Game0001", at: "2026-03-29T00:00:00Z")
        let last = try game("Game0002", at: "2026-03-29T22:59:59Z", variant: "chess960")
        let next = try game("Game0003", at: "2026-03-29T23:00:00Z")
        var library = GameLibrary()
        library.games = [first.key: first, last.key: last, next.key: next]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))

        XCTAssertEqual(library.gameDays(calendar: calendar),
                       [calendar.startOfDay(for: next.endedAt), calendar.startOfDay(for: first.endedAt)])
        XCTAssertEqual(library.games(on: first.endedAt, calendar: calendar), [last, first])
        XCTAssertEqual(library.games(on: next.endedAt, calendar: calendar), [next])
        XCTAssertEqual(library.games(on: first.endedAt.addingTimeInterval(-60), calendar: calendar), [])
    }

    func testChessComCacheAndConnectionGenerationKeepAttribution() async throws {
        let transport = StubTransport([
            response("{\"archives\":[\"\(archive)\"]}", headers: ["ETag": "test-index"]),
            response(chessPage(), headers: ["ETag": "test-month"]),
            response("", status: 304),
            response("", status: 304)
        ])
        var library = GameLibrary()
        try library.setUsername("Alice", for: .chessCom)
        try library.setUsername("AliceLichess", for: .lichess)
        let generation = library.connections[.chessCom]?.generation
        let otherConnection = library.connections[.lichess]
        let sync = GameSyncService(transport: transport)
        library = await sync.sync(provider: .chessCom, library: library, now: now)
        XCTAssertEqual(library.games.count, 1)
        XCTAssertEqual(library.games.values.first?.side, .white)
        XCTAssertEqual(library.games.values.first?.isTenPlusZero, true)
        XCTAssertEqual(library.connections[.chessCom]?.skipped[.timeControl], 1)
        XCTAssertEqual(library.connections[.chessCom]?.skipped[.variant], 1)
        XCTAssertEqual(library.connections[.chessCom]?.skipped[.unfinished], 1)
        XCTAssertEqual(library.connections[.chessCom]?.skipped[.participant], 1)
        XCTAssertEqual(library.connections[.lichess], otherConnection)
        let repeated = await sync.sync(provider: .chessCom, library: library, now: now)
        XCTAssertEqual(library.games, repeated.games)
        let requests = await transport.requests
        XCTAssertEqual(requests.suffix(2).map { $0.value(forHTTPHeaderField: "If-None-Match") }, ["test-index", "test-month"])
        try library.setUsername("Bob", for: .chessCom)
        XCTAssertNotEqual(library.connections[.chessCom]?.generation, generation)
        XCTAssertEqual(library.games.values.first?.connectionGeneration, generation)
    }

    func testChessComKeepsCompletedPageWithoutAdvancingFailedSync() async throws {
        let transport = StubTransport([
            response("{\"archives\":[\"\(previous)\",\"\(archive)\"]}"),
            response(chessPage()), response("", status: 404)
        ])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        library = await GameSyncService(transport: transport).sync(provider: .chessCom, library: library, now: now)
        XCTAssertEqual(library.games.count, 1)
        XCTAssertNil(library.connections[.chessCom]?.cursor)
        guard case .failure = library.connections[.chessCom]?.status else { return XCTFail("Failed page should be visible") }
    }

    func testRateLimitRetriesAreBoundedAndArchiveHostIsChecked() async throws {
        let transport = StubTransport([
            response("", status: 429, headers: ["Retry-After": "0"]),
            response("", status: 429),
            response("{\"archives\":[\"https://example.invalid/pub/player/alice/games/2025/01\"]}")
        ])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        let result = await GameSyncService(transport: transport, pause: { _ in }).sync(
            provider: .chessCom, library: library, now: now
        )
        let count = await transport.requests.count
        XCTAssertEqual(count, 3)
        XCTAssertEqual(result.games.count, 0)
        XCTAssertNil(result.connections[.chessCom]?.cursor)
    }

    func testLichessValidationAndInterruptedExport() async throws {
        let completed = lichessRow(id: "Game0001")
        let unfinished = lichessRow(id: "Game0002", status: "started")
        let transport = StubTransport([response(completed + "\n" + unfinished + "\n"),
                                       response(completed + "\n{broken")])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        let sync = GameSyncService(transport: transport)
        library = await sync.sync(provider: .lichess, library: library, now: now)
        XCTAssertEqual(library.games.values.first?.side, .black)
        XCTAssertEqual(library.connections[.lichess]?.skipped[.unfinished], 1)
        let interrupted = await sync.sync(provider: .lichess, library: library, now: now.addingTimeInterval(60))
        XCTAssertEqual(interrupted.games, library.games)
        XCTAssertEqual(interrupted.connections[.lichess]?.cursor, now)
        let requests = await transport.requests
        let query = try XCTUnwrap(URLComponents(url: XCTUnwrap(requests.first?.url), resolvingAgainstBaseURL: false)?.queryItems)
        for (key, value) in [("max", "100"), ("ongoing", "false"), ("finished", "true"),
                             ("since", "1733227200000"), ("until", "1735819200000")] {
            XCTAssertEqual(query.first { $0.name == key }?.value, value)
        }
    }

    func testChessComContinuesAFullWindowWithoutSkippingGames() async throws {
        let fullPage = "{\"games\":[" + (1...101).map { chessRow($0) }.joined(separator: ",") + "]}"
        let index = "{\"archives\":[\"\(archive)\"]}"
        let transport = StubTransport([response(index), response(fullPage), response(index), response(fullPage)])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        let service = GameSyncService(transport: transport)
        library = await service.sync(provider: .chessCom, library: library, now: now)
        XCTAssertEqual(library.games.count, 100)
        XCTAssertEqual(library.connections[.chessCom]?.status, .partial)
        XCTAssertNil(library.connections[.chessCom]?.cursor)
        library = await service.sync(provider: .chessCom, library: library, now: now.addingTimeInterval(60))
        XCTAssertEqual(library.games.count, 101)
        XCTAssertEqual(library.connections[.chessCom]?.cursor, now)
        XCTAssertNil(library.connections[.chessCom]?.pendingWindow)
    }

    func testLichessResumesAtBoundaryAndDeduplicatesOverlap() async throws {
        let newest = 1_735_818_000_000
        let rows = (0..<100).map { index in
            lichessRow(id: String(format: "Game%04d", index), createdAt: newest - index * 100)
        }
        let older = lichessRow(id: "Game0100", createdAt: newest - 10_000)
        let transport = StubTransport([
            response(rows.joined(separator: "\n") + "\n"),
            response(rows.last! + "\n" + older + "\n")
        ])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        let service = GameSyncService(transport: transport)
        library = await service.sync(provider: .lichess, library: library, now: now)
        XCTAssertEqual(library.games.count, 100)
        XCTAssertNil(library.connections[.lichess]?.cursor)
        library = await service.sync(provider: .lichess, library: library, now: now.addingTimeInterval(10))
        XCTAssertEqual(library.games.count, 101)
        XCTAssertEqual(library.connections[.lichess]?.cursor, now)
        let requests = await transport.requests
        let query = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "until" }?.value, String(newest - 9_900 + 1))
    }

    func testCancellationKeepsAlreadyPublishedMonth() async throws {
        let transport = CancellableTransport([
            response("{\"archives\":[\"\(previous)\",\"\(archive)\"]}"),
            response(chessPage())
        ])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        let service = GameSyncService(transport: transport)
        let task = Task { [library] in await service.sync(provider: .chessCom, library: library, now: now) }
        for await _ in transport.waiting { break }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.games.count, 1)
        XCTAssertEqual(result.connections[.chessCom]?.status, .cancelled)
        XCTAssertNil(result.connections[.chessCom]?.cursor)
    }

    func testLichessUncached304DoesNotAdvanceCursor() async throws {
        let transport = StubTransport([response("", status: 304)])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        library = await GameSyncService(transport: transport).sync(provider: .lichess, library: library, now: now)
        XCTAssertNil(library.connections[.lichess]?.cursor)
        guard case .failure = library.connections[.lichess]?.status else { return XCTFail("Expected a failed sync") }
    }

    func testDelayedRefreshUsesCursorOverlapInsteadOfSkippingDowntime() async throws {
        let transport = StubTransport([response("{\"archives\":[]}")])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        library.connections[.chessCom]?.cursor = now
        let result = await GameSyncService(transport: transport).sync(
            provider: .chessCom, library: library, now: now.addingTimeInterval(45 * 86_400)
        )
        XCTAssertEqual(result.connections[.chessCom]?.cursor, now.addingTimeInterval(28 * 86_400))
    }

    func testLichessCancellationRetainsPriorCompletedSync() async throws {
        let transport = CancellableTransport([response(lichessRow(id: "Game0001") + "\n")])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        let service = GameSyncService(transport: transport)
        library = await service.sync(provider: .lichess, library: library, now: now)
        let task = Task { [library] in
            await service.sync(provider: .lichess, library: library, now: now.addingTimeInterval(20))
        }
        for await _ in transport.waiting { break }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.games, library.games)
        XCTAssertEqual(result.connections[.lichess]?.status, .cancelled)
        XCTAssertEqual(result.connections[.lichess]?.cursor, now)
        XCTAssertEqual(result.connections[.lichess]?.lastSuccessfulSync, now)
    }

    func testChessComFreshCacheNeedsNoNetworkAndRevalidatesAfterExpiry() async throws {
        let headers = ["Last-Modified": "Thu, 02 Jan 2025 11:30:00 GMT", "Cache-Control": "max-age=60", "Age": "15"]
        let transport = StubTransport([
            response("{\"archives\":[\"\(archive)\"]}", headers: headers), response(chessPage(), headers: headers),
            response("", status: 304), response("", status: 304)
        ])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        let service = GameSyncService(transport: transport)
        library = await service.sync(provider: .chessCom, library: library, now: now)
        library = await service.sync(provider: .chessCom, library: library, now: now.addingTimeInterval(30))
        let cachedRequestCount = await transport.requests.count
        XCTAssertEqual(cachedRequestCount, 2)
        library = await service.sync(provider: .chessCom, library: library, now: now.addingTimeInterval(46))
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(requests.suffix(2).map { $0.value(forHTTPHeaderField: "If-Modified-Since") },
                       [headers["Last-Modified"], headers["Last-Modified"]])
        XCTAssertEqual(library.games.count, 1)
    }

    func testLichessRateLimitPersistsCooldownAcrossSyncActions() async throws {
        let transport = StubTransport([response("", status: 429, headers: ["Retry-After": "1"])])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        let service = GameSyncService(transport: transport)
        library = await service.sync(provider: .lichess, library: library, now: now)
        XCTAssertGreaterThanOrEqual(library.connections[.lichess]?.retryAfter ?? now, now.addingTimeInterval(60))
        let result = await service.sync(provider: .lichess, library: library, now: now.addingTimeInterval(59))
        XCTAssertEqual(result, library)
        let count = await transport.requests.count
        XCTAssertEqual(count, 1)
    }

    func testFullChessComArchiveKeepsAllPublishedFormatsAndOldMonths() async throws {
        let old = "https://api.chess.com/pub/player/alice/games/2018/02"
        let daily = chessRow(2, control: "daily", variant: "chess960")
            .replacingOccurrences(of: "/live/", with: "/daily/")
            .replacingOccurrences(of: "\"600\"", with: "\"1/259200\"")
        let recent = "{\"games\":[\(chessRow(2)),\(daily),\(chessRow(3, control: "blitz")),\(chessRow(4, result: "*"))]}"
        let older = "{\"games\":[\(chessRow(7).replacingOccurrences(of: "1735819100", with: "1518000000"))]}"
        let transport = StubTransport([response("{\"archives\":[\"\(old)\",\"\(archive)\"]}"),
                                       response(recent), response(older)])
        var library = GameLibrary()
        try library.setUsername("alice", for: .chessCom)
        let service = GameSyncService(transport: transport)
        library = await service.sync(provider: .chessCom, library: library, now: now, mode: .fullArchive)
        XCTAssertEqual(Set(library.games.keys), ["chessCom:2", "chessCom:daily-2", "chessCom:3", "chessCom:7"])
        XCTAssertEqual(library.games["chessCom:daily-2"]?.variant, "chess960")
        XCTAssertEqual(library.games["chessCom:daily-2"]?.timeControl, "1/259200")
        XCTAssertEqual(library.games["chessCom:daily-2"]?.pgn, "")
        XCTAssertEqual(library.games["chessCom:daily-2"]?.archivedPGN, "1. e4 e5 1-0")
        XCTAssertEqual(library.games["chessCom:3"]?.speed, "blitz")
        XCTAssertEqual(library.games["chessCom:3"]?.isAnalysisEligible, false)
        XCTAssertEqual(library.games["chessCom:2"]?.isAnalysisEligible, true)
        XCTAssertNil(library.games["chessCom:2"]?.archivedPGN)
        XCTAssertEqual(library.connections[.chessCom]?.fullArchiveCursor, now)
        XCTAssertNil(library.connections[.chessCom]?.cursor)
        XCTAssertNoThrow(try library.validate())
        let requests = await transport.requests
        XCTAssertEqual(requests.dropFirst().compactMap { $0.url?.absoluteString }, [archive, old])
    }

    func testFullLichessArchiveResumesAtPreviousPageAndKeepsRapidProfileRating() async throws {
        let newest = 1_735_817_000_000
        let first = (0..<100).map { n in
            lichessRow(id: String(format: "Game%04d", n), createdAt: newest - n * 100)
                .replacingOccurrences(of: "\"rapid\"", with: "\"blitz\"")
        }
        let old = lichessRow(id: "Game0100", status: "variantEnd", createdAt: 1_510_000_000_000)
            .replacingOccurrences(of: "\"standard\"", with: "\"atomic\"")
            .replacingOccurrences(of: "\"rapid\"", with: "\"correspondence\"")
            .replacingOccurrences(of: "\"clock\":{\"initial\":600,\"increment\":0}", with: "\"daysPerTurn\":3")
        let unknown = lichessRow(id: "Game0101", status: "unknownFinish", createdAt: 1_500_000_000_000)
        let profile = "{\"id\":\"alice\",\"perfs\":{\"rapid\":{\"rating\":1895},\"blitz\":{\"rating\":2050}}}"
        let transport = StubTransport([response(profile), response(first.joined(separator: "\n") + "\n"),
                                       response("", status: 429, headers: ["Retry-After": "1"]),
                                       response(first.last! + "\n" + old + "\n" + unknown + "\n")])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        let service = GameSyncService(transport: transport, pause: { _ in })
        library = await service.sync(provider: .lichess, library: library, now: now, mode: .fullArchive)
        XCTAssertEqual(library.games.count, 100)
        XCTAssertNotNil(library.connections[.lichess]?.pendingFullArchive)
        XCTAssertNil(library.connections[.lichess]?.fullArchiveCursor)
        XCTAssertEqual(library.providerRatings.map(\.value), [1895])
        let resumed = now.addingTimeInterval(61)
        library = await service.sync(provider: .lichess, library: library, now: resumed, mode: .fullArchive)
        XCTAssertEqual(library.games.count, 101)
        XCTAssertNil(library.connections[.lichess]?.pendingFullArchive)
        XCTAssertEqual(library.connections[.lichess]?.fullArchiveCursor, now)
        XCTAssertEqual(library.games["lichess:Game0100"]?.timeControl, "1/259200")
        XCTAssertEqual(library.games["lichess:Game0100"]?.speed, "correspondence")
        XCTAssertEqual(library.providerRatings.map(\.value), [1895])
        XCTAssertNoThrow(try library.validate())
        let requests = await transport.requests
        XCTAssertEqual(requests.first?.url?.path, "/api/user/alice")
        XCTAssertEqual(requests.filter { $0.url?.path == "/api/games/user/alice" }.count, 3)
        let export = try XCTUnwrap(requests.last?.url?.query)
        XCTAssertTrue(export.contains("until=\(newest - 9_900 + 1)"))
        XCTAssertFalse(export.contains("perfType"))
        XCTAssertFalse(export.contains("since"))
    }

    func testLichessProfileRatingSurvivesErrorsAndIsBoundToConnection() async throws {
        let profile = "{\"id\":\"alice\",\"perfs\":{\"rapid\":{\"rating\":1895}}}"
        let transport = StubTransport([response(profile), response("{\"id\":\"charlie\",\"perfs\":{\"rapid\":{\"rating\":15}}}")])
        var library = GameLibrary()
        try library.setUsername("alice", for: .lichess)
        let service = GameSyncService(transport: transport)
        library = await service.refreshLichessRapidRating(library: library, now: now)
        XCTAssertTrue(library.games.isEmpty)
        XCTAssertEqual(library.providerRatings.first?.value, 1895)
        let result = await service.refreshLichessRapidRating(library: library, now: now.addingTimeInterval(60))
        XCTAssertEqual(result.providerRatings, library.providerRatings)
        try library.setUsername("charlie", for: .lichess)
        XCTAssertTrue(library.providerRatings.isEmpty)
    }

    private func chessPage() -> String {
        """
        {"games":[\(chessRow(1)),\(chessRow(2, control: "blitz")),
        \(chessRow(3, variant: "chess960")),\(chessRow(4, result: "*")),\(chessRow(5, white: "Carl"))]}
        """
    }

    private func chessRow(_ id: Int, control: String = "rapid", variant: String = "chess",
                          result: String = "1-0", white: String = "Alice") -> String {
        """
        {"url":"https://www.chess.com/game/live/\(id)","end_time":1735819100,
        "time_class":"\(control)","rules":"\(variant)","time_control":"600","pgn":"1. e4 e5 \(result)",
        "white":{"username":"\(white)","result":"win","rating":1200},"black":{"username":"Bob","result":"resigned"}}
        """
    }

    private func lichessRow(id: String, status: String = "resign", createdAt: Int = 1_735_818_000_000) -> String {
        """
        {"id":"\(id)","createdAt":\(createdAt),"lastMoveAt":1735819000000,"variant":"standard","speed":"rapid",
        "status":"\(status)","winner":"white","pgn":"1. e4 e5 1-0",
        "players":{"white":{"user":{"id":"bob"}},"black":{"user":{"id":"alice"},"rating":1500}},
        "clock":{"initial":600,"increment":0}}
        """.replacingOccurrences(of: "\n", with: "")
    }

    private func response(_ body: String, status: Int = 200, headers: [String: String] = [:]) -> HTTPGameResponse {
        HTTPGameResponse(status: status, headers: headers, body: Data(body.utf8))
    }
}

private actor StubTransport: GameHTTPTransport {
    var requests: [URLRequest] = []
    var responses: [HTTPGameResponse]
    init(_ responses: [HTTPGameResponse]) { self.responses = responses }

    func fetch(_ request: URLRequest) async throws -> HTTPGameResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return responses.removeFirst()
    }
}


private actor CancellableTransport: GameHTTPTransport {
    nonisolated let waiting: AsyncStream<Void>
    private let connection: AsyncStream<Void>.Continuation
    private var responses: [HTTPGameResponse]

    init(_ responses: [HTTPGameResponse]) {
        (waiting, connection) = AsyncStream<Void>.makeStream()
        self.responses = responses
    }

    func fetch(_ request: URLRequest) async throws -> HTTPGameResponse {
        if !responses.isEmpty { return responses.removeFirst() }
        connection.yield(())
        try await Task.sleep(for: .seconds(2))
        throw URLError(.timedOut)
    }
}
