import Foundation
import XCTest
import ChessDomain
import ChessRules
@testable import ChessEngine

final class EngineTests: XCTestCase, @unchecked Sendable {
    func testScoresKeepMateSeparateAndPerspectiveFlipsBothKinds() throws {
        XCTAssertEqual(EngineScore.centipawns(150).flipped, .centipawns(-150))
        XCTAssertEqual(EngineScore.mate(3).flipped, .mate(-3))
        XCTAssertNil(EngineScore.mate(3).loss(to: .centipawns(150)))
        XCTAssertNil(EngineScore.centipawns(200).loss(to: .mate(-1)))
        XCTAssertEqual(EngineScore.centipawns(50).loss(to: .centipawns(-150)), 200)
        let info = try XCTUnwrap(UCIInfo.parse("info depth 18 score mate -3 nodes 42 pv e2e4 e7e5"))
        XCTAssertEqual(info.score, .mate(-3))
        XCTAssertEqual(info.pv, ["e2e4", "e7e5"])
        XCTAssertNil(UCIInfo.parse("info score cp 99999999 pv e2e4"))
        XCTAssertNil(UCIInfo.parse("info score cp 20 lowerbound pv e2e4"))
    }
    func testMissingEngineAndHandshakeWatchdogAreBounded() async throws {
        let missing = UCIEngine(executableURL: URL(fileURLWithPath: "/no-such-engine"), expectedSHA256: nil)
        do { _ = try await missing.start(settings: .init()); XCTFail("Missing engine accepted") } catch { }
        let echo = UCIEngine(executableURL: URL(fileURLWithPath: "/bin/cat"), expectedSHA256: nil, handshakeMilliseconds: 100)
        do { _ = try await echo.start(settings: .init()); XCTFail("Hanging handshake accepted") }
        catch { XCTAssertEqual(error as? EngineError, .timeout) }
        await echo.stop()
    }
    func testPinnedRealEngineHandshakeAndPosition() async throws {
        let url = ProcessInfo.processInfo.environment["CHESS_TRAINER_TEST_ENGINE"]
            .map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("Run python3 scripts/prepare-engine.py first") }
        let engine = UCIEngine(executableURL: url, expectedSHA256: EngineDistribution.signedSHA256)
        let version = try await engine.start(settings: .init())
        XCTAssertTrue(version.hasPrefix("Stockfish 19"))
        let evaluation = try await engine.evaluate(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", nodes: 5_000, milliseconds: 200)
        XCTAssertFalse(evaluation.pv.isEmpty)
        try evaluation.score.validate()
        let mate = try await engine.evaluate(fen: "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1", nodes: 5_000, milliseconds: 200)
        XCTAssertEqual(mate.score, .checkmate(winning: false))
        XCTAssertEqual(mate.score.flipped, .checkmate(winning: true))
        XCTAssertNil(mate.score.loss(to: .centipawns(0)))
        await engine.stop()
    }

    func testReplayEvaluationUsesPlayerPerspectiveWithBundledEngine() async throws {
        let url = ProcessInfo.processInfo.environment["CHESS_TRAINER_TEST_ENGINE"]
            .map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("Run python3 scripts/prepare-engine.py first") }
        let position = try ChessPosition(fen: "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1")
        let queue = AnalysisQueue()
        let white = try await queue.evaluateReplay(position: position, side: .white, executableURL: url)
        let black = try await queue.evaluateReplay(position: position, side: .black, executableURL: url)

        XCTAssertEqual(white, .checkmate(winning: true))
        XCTAssertEqual(black, .checkmate(winning: false))

        let continuation = try ChessPosition(fen: "r3k2r/2pbqppp/1pn1p3/3n4/p2P4/P2BPNP1/1PQN1PP1/R3K2R b KQkq - 1 13")
        let score = try await queue.evaluateReplay(position: continuation, side: .black, executableURL: url)
        try score.validate()
    }

    func testBatchCancelsAnInFlightReplayEvaluation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("waiting-engine")
        try """
        #!/bin/sh
        IFS= read -r command
        if [ "$command" = uci ]; then
            : > "$0.started"
        fi
        while IFS= read -r command; do
            :
        done
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let marker = executable.appendingPathExtension("started").path
        let position = try ChessPosition(fen: "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1")
        let queue = AnalysisQueue()

        let preview = Task {
            try await queue.evaluateReplay(position: position, side: .white, executableURL: executable, expectedSHA256: nil)
        }
        defer { preview.cancel() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker) {
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try Data(contentsOf: URL(fileURLWithPath: marker))
        _ = try await queue.run(games: [], existing: [:], executableURL: executable, expectedSHA256: nil)
        do {
            _ = try await preview.value
            XCTFail("Cancelled evaluation returned a score")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }
}
