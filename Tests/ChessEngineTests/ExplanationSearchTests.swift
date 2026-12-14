import ChessDomain
@testable import ChessEngine
import ChessRules
import Foundation
import XCTest

final class ExplanationSearchTests: XCTestCase, @unchecked Sendable {
    private let start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    private let profile = ExplanationSearchProfile(settings: .init(), engineFingerprint: "fixture-engine")

    func testLatestExactIterationSurvivesIncompleteIllegalAndBoundOutput() throws {
        let position = try ChessPosition(fen: start)
        let request = try ExplanationSearchRequest(position: position, mode: .free, ranks: 2, profile: profile)
        var parser = RankedUCIIterations()
        for line in [
            "info depth 5 multipv 1 score cp 15 nodes 40 pv e2e4 e7e5",
            "info depth 5 multipv 2 score cp 10 nodes 40 pv d2d4 d7d5",
            "info depth 6 multipv 1 score cp 18 pv e2e4",
            "info depth 6 multipv 1 score cp 19 pv d2d4",
            "info depth 6 multipv 2 score cp 12 pv d2d4",
            "info depth 7 multipv 1 score cp 25 lowerbound pv e2e4",
            "info depth 7 multipv 2 score cp 12 pv d2d4",
            "info depth 7 multipv 1 score cp 25 pv e2e4",
            "info depth 8 multipv 2 score cp 12 pv d2d4",
            "info depth 8 multipv 1 score mate 0 pv e2e4",
            "info depth 8 multipv 2 score cp 12 pv d2d4",
            "info depth 8 multipv 1 score cp 20 pv e2e4 h8h1",
            "info depth 8 multipv 2 score cp 12 pv d2d4",
            "info string depth 12 multipv 1 score cp 999 pv e2e4",
            "info depth 12 multipv 2 score cp 999 pv d2d4",
            "info depth 8 multipv 1 score cp 20 pv e2e4",
            "info depth 8 multipv 2 score cp nope pv d2d4",
            "info depth 9999 multipv 1 score cp 20 pv e2e4",
            "info depth 9999 multipv 2 score cp 19 pv d2d4",
            "info depth 9 multipv 1 score cp 20 pv e2e4",
            "info depth 9 multipv 2 score cp 19 pv d2d4 bad",
        ] { parser.receive(line, request: request) }
        XCTAssertEqual(parser.latest?.depth, 5)
        XCTAssertEqual(parser.latest?.nodes, 40)
        XCTAssertEqual(parser.latest?.ranks.map(\.score), [.centipawns(15), .centipawns(10)])
        XCTAssertThrowsError(try ExplanationSearchRequest(position: position, mode: .restricted(["e2e4", "e2e4"]), ranks: 2, profile: profile))
        XCTAssertThrowsError(try ExplanationSearchRequest(position: position, mode: .restricted(["e2e5"]), ranks: 1, profile: profile))
    }

    func testRepeatedSecondRankDoesNotCompleteThreeRankIteration() throws {
        let position = try ChessPosition(fen: start)
        let request = try ExplanationSearchRequest(position: position, mode: .free, ranks: 3, profile: profile)
        var parser = RankedUCIIterations()
        for line in [
            "info depth 5 multipv 1 score cp 15 pv e2e4",
            "info depth 5 multipv 2 score cp 10 pv d2d4",
            "info depth 5 multipv 2 score cp 20 pv c2c4",
            "info depth 5 multipv 3 score cp 12 pv g1f3"
        ] { parser.receive(line, request: request) }
        XCTAssertNil(parser.latest)
        for line in [
            "info depth 5 multipv 1 score cp 15 pv e2e4",
            "info depth 5 multipv 2 score cp 10 pv d2d4",
            "info depth 5 multipv 3 score cp 9 pv g1f3"
        ] { parser.receive(line, request: request) }
        XCTAssertEqual(parser.latest?.ranks.count, 3)
    }

    func testControlledProcessReturnsCompleteRanksEvenWhenLaterLegalBestmoveDiffers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("controlled")
        try """
        #!/bin/sh
        ranks=1
        while IFS= read -r command; do
            case "$command" in
                uci) printf 'id name Controlled\\nuciok\\n' ;;
                isready) printf 'readyok\\n' ;;
                'setoption name MultiPV value 1') ranks=1 ;;
                'setoption name MultiPV value 2') ranks=2 ;;
                'go nodes 60000 movetime 500 searchmoves e2e4 d2d4')
                    test "$ranks" = 2 || exit 1
                    printf 'info depth 8 multipv 1 score cp 215 nodes 60003 pv d2d4 d7d5\\n'
                    printf 'info depth 8 multipv 2 score cp -17 nodes 60003 pv e2e4 e7e5\\n'
                    printf 'info depth 9 multipv 1 score cp 190 pv e2e4\\nbestmove e2e4\\n' ;;
                'go nodes 60000 movetime 500')
                    printf '%17000s' x ;;
                'go nodes 5000 movetime 200')
                    test "$ranks" = 1 || exit 1
                    printf 'info depth 7 multipv 1 score cp 31 pv e2e4\\nbestmove e2e4\\n' ;;
            esac
        done
        """.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let position = try ChessPosition(fen: start)
        let request = try ExplanationSearchRequest(position: position, mode: .restricted(["e2e4", "d2d4"]), ranks: 2, profile: profile)
        let engine = UCIEngine(executableURL: executable, expectedSHA256: nil)
        _ = try await engine.start(settings: .init())
        let answer = try await engine.search(request, deadline: .now + .seconds(2))
        XCTAssertEqual(answer?.depth, 8)
        XCTAssertEqual(answer?.ranks.map { $0.moves.first }, ["d2d4", "e2e4"])
        XCTAssertEqual(answer?.nodes, 60_003)
        let legacy = try await engine.evaluate(fen: start, nodes: 5_000, milliseconds: 200)
        XCTAssertEqual(legacy.score, .centipawns(31))
        let stalemate = try ChessPosition(fen: "7k/5K2/6Q1/8/8/8/8/8 b - - 0 1")
        let terminal = try await engine.search(.init(position: stalemate, mode: .free, ranks: 1, profile: profile),
                                               deadline: .now + .seconds(1))
        XCTAssertEqual(terminal?.terminal, .stalemate)
        let excessive = try ExplanationSearchRequest(position: position, mode: .free, ranks: 1, profile: profile)
        do {
            _ = try await engine.search(excessive, deadline: .now + .seconds(2))
            XCTFail("Oversized line was accepted")
        } catch { XCTAssertEqual(error as? EngineError, .outputLimit) }

        await engine.stop()
    }

    func testPairedResultsRequireSameRootPerspectiveProfileDepthAndMode() throws {
        let root = try ChessPosition(fen: start)
        let played = try root.applying(uci: "e2e4")
        let best = try root.applying(uci: "d2d4")
        func result(_ position: ChessPosition, mode: ExplanationSearchRequest.Mode, cp: Int, depth: Int = 8) throws -> ExplanationSearchResult {
            let request = try ExplanationSearchRequest(position: position, mode: mode, ranks: 1, profile: profile)
            return ExplanationSearchResult(request: request, depth: depth,
                ranks: [.init(score: .centipawns(cp), moves: ["e7e5"])], nodes: 1_000, terminal: nil)
        }
        let actual = try result(played, mode: .free, cp: 80)
        let alternative = try result(best, mode: .free, cp: -100)
        let white = try XCTUnwrap(ExplanationScoreComparison.pair(actual, alternative, side: .white))
        XCTAssertEqual(white.played, .centipawns(-80))
        XCTAssertTrue(white.confirmsDeterioration)
        let black = try XCTUnwrap(ExplanationScoreComparison.pair(actual, alternative, side: .black))
        XCTAssertEqual(black.played, .centipawns(80))
        XCTAssertFalse(black.confirmsDeterioration)
        XCTAssertNil(ExplanationScoreComparison.pair(actual, try result(best, mode: .free, cp: -100, depth: 9), side: .white))
        let targeted = try result(best, mode: .restricted(["e7e5"]), cp: -100)
        XCTAssertNil(ExplanationScoreComparison.pair(actual, targeted, side: .white))
        XCTAssertEqual(ExplanationScoreComparison.pair(try result(played, mode: .restricted(["e7e5"]), cp: 80),
                                                       targeted, side: .white)?.scope, .sameReply("e7e5"))
    }

    func testAbsoluteDeadlineIncludesTheHandshake() async throws {
        let client = UCIEngine(executableURL: URL(fileURLWithPath: "/bin/cat"), expectedSHA256: nil)
        let start = ContinuousClock.now
        do {
            _ = try await client.start(settings: .init(), deadline: start + .milliseconds(50))
            XCTFail("A process without a handshake reached the search stage")
        } catch { XCTAssertEqual(error as? EngineError, .timeout) }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }

    func testBundledStockfishAnswersBoundedBc4Comparison() async throws {
        let executable = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw XCTSkip("Stockfish not staged") }
        let game = try PGNGame.parse("1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0")
        let position = try ChessPosition(fen: game.plies[10].fenBefore)
        let profile = ExplanationSearchProfile(settings: .init(), engineFingerprint: EngineDistribution.signedSHA256)
        let rootRequest = try ExplanationSearchRequest(position: position,
            mode: .restricted(["f1c4", "h2h3"]), ranks: 2, profile: profile)
        let alternative = try position.applying(uci: "h2h3")
        let replyRequest = try ExplanationSearchRequest(position: alternative,
            mode: .restricted(["f6g4"]), ranks: 1, profile: profile)
        let client = UCIEngine(executableURL: executable, expectedSHA256: EngineDistribution.signedSHA256)
        let deadline = ContinuousClock.now + .seconds(6)
        var settings = EngineSettings()
        settings.threads = 1
        settings.hashMiB = profile.hashMiB
        _ = try await client.start(settings: settings, deadline: deadline)
        let rootResult = try await client.search(rootRequest, deadline: deadline)
        let replyResult = try await client.search(replyRequest, deadline: deadline)
        await client.stop()
        let root = try XCTUnwrap(rootResult)
        let reply = try XCTUnwrap(replyResult)
        XCTAssertTrue(root.validated())
        XCTAssertTrue(reply.validated())
        XCTAssertEqual(Set(root.ranks.compactMap { $0.moves.first }), ["h2h3", "f1c4"])
        XCTAssertEqual(reply.ranks.first?.moves.first, "f6g4")
    }
}
