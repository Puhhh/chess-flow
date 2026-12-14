import XCTest
import ChessDomain
import ChessRules
@testable import ChessFlowApp

final class AnalysisReplayTests: XCTestCase {
    func testWhiteLinesStartTogetherAndUseDifferentFirstMoves() throws {
        let plies = try PGNGame.parse("1. e4 e5 2. Nf3 1-0").plies
        let observation = saved(plies[0], best: ["d2d4", "d7d5"], after: ["c7c5", "g1f3"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))

        XCTAssertEqual(replay.start.piece(at: "e2")?.kind, .pawn)
        XCTAssertEqual(replay.start.piece(at: "d2")?.kind, .pawn)
        XCTAssertEqual(replay.played.steps.map(\.notation), ["1.e4", "1…c5", "2.Кf3"])
        XCTAssertEqual(replay.stockfish.steps.map(\.notation), ["1.d4", "1…d5"])
        XCTAssertEqual(replay.played.steps.first?.position.piece(at: "e4")?.side, .white)
        XCTAssertEqual(replay.stockfish.steps.first?.position.piece(at: "d4")?.side, .white)
        XCTAssertEqual(replay.played.steps.dropFirst().first?.position.piece(at: "c5")?.side, .black)
    }

    func testBlackLinesFormatBlackMoveAndWhiteReply() throws {
        let plies = try PGNGame.parse("1. e4 e5 2. Nf3 1-0").plies
        let observation = saved(plies[1], number: 2, best: ["c7c5"], after: ["g1f3"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .black))

        XCTAssertEqual(replay.played.steps.map(\.notation), ["1…e5", "2.Кf3"])
        XCTAssertEqual(replay.stockfish.steps.map(\.notation), ["1…c5"])
        XCTAssertEqual(replay.start.piece(at: "e7")?.side, .black)
        XCTAssertEqual(replay.played.steps.first?.position.piece(at: "e5")?.side, .black)
    }

    func testReplayPositionsApplyCastlingEnPassantAndPromotion() throws {
        let castle = try PGNGame.parse("1.e4 e5 2.Nf3 Nc6 3.Be2 Nf6 4.O-O 1-0").plies
        let castleObservation = saved(castle[6], number: 7)
        let castled = try XCTUnwrap(AnalysisReplay(observation: castleObservation, plies: castle, side: .white))
        let castleStep = try XCTUnwrap(castled.played.steps.first)
        XCTAssertEqual(castleStep.notation, "4.O-O")
        XCTAssertEqual(castleStep.origin, "e1")
        XCTAssertEqual(castleStep.destination, "g1")
        XCTAssertEqual(castleStep.castlingRookMove?.origin, "h1")
        XCTAssertEqual(castleStep.castlingRookMove?.destination, "f1")
        XCTAssertEqual(castleStep.position.piece(at: "f1")?.kind, .rook)
        XCTAssertNil(castleStep.position.piece(at: "h1"))

        let passant = try PGNGame.parse("1.e4 a6 2.e5 d5 3.exd6 1-0").plies
        let passantObservation = saved(passant[4], number: 5)
        let captured = try XCTUnwrap(AnalysisReplay(observation: passantObservation, plies: passant, side: .white))
        let passantStep = try XCTUnwrap(captured.played.steps.first)
        XCTAssertEqual(passantStep.capture?.square, "d5")
        XCTAssertEqual(passantStep.capture?.piece.kind, .pawn)
        XCTAssertEqual(passantStep.position.piece(at: "d6")?.side, .white)
        XCTAssertNil(passantStep.position.piece(at: "d5"))

        let promotion = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "7k/P7/8/8/8/8/8/7K w - - 0 1"]

        1.a8=Q+ 1-0
        """).plies
        let promotionObservation = saved(promotion[0], best: ["a7a8n"])
        let promoted = try XCTUnwrap(AnalysisReplay(observation: promotionObservation, plies: promotion, side: .white))
        let promotionStep = try XCTUnwrap(promoted.played.steps.first)
        XCTAssertEqual(promotionStep.notation, "1.a8=Ф+")
        XCTAssertEqual(promotionStep.promotion, .queen)
        XCTAssertEqual(promotionStep.position.piece(at: "a8")?.kind, .queen)
        XCTAssertEqual(promoted.stockfish.steps.first?.position.piece(at: "a8")?.kind, .knight)
    }

    func testBrokenContinuationsKeepTheirLegalPrefix() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let observation = saved(plies[0], best: ["d2d4", "d7d4", "g1f3"], after: ["invalid"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))

        XCTAssertEqual(replay.stockfish.steps.map(\.notation), ["1.d4"])
        XCTAssertEqual(replay.played.steps.map(\.notation), ["1.e4"])
        XCTAssertTrue(replay.stockfish.isTruncated)
        XCTAssertTrue(replay.played.isTruncated)
    }

    func testMissingContinuationsKeepTheVerifiedPlayedMove() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let replay = try XCTUnwrap(AnalysisReplay(observation: saved(plies[0]), plies: plies, side: .white))

        XCTAssertEqual(replay.played.steps.map(\.notation), ["1.e4"])
        XCTAssertFalse(replay.played.isTruncated)
        XCTAssertTrue(replay.stockfish.steps.isEmpty)
    }

    func testMismatchedPGNLeavesOnlyStockfishLine() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        var observation = saved(plies[0], best: ["d2d4"], after: ["e7e5"])

        let otherGame = try PGNGame.parse("1.d4 d5 1-0").plies
        let mismatch = try XCTUnwrap(AnalysisReplay(observation: observation, plies: otherGame, side: .white))
        XCTAssertTrue(mismatch.played.steps.isEmpty)
        XCTAssertEqual(mismatch.stockfish.steps.map(\.notation), ["1.d4"])

        observation.fen = "invalid"
        XCTAssertNil(AnalysisReplay(observation: observation, plies: plies, side: .white))
    }

    func testOpponentTurnCannotBeReplayedAsPlayersDecision() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let observation = saved(plies[0], best: ["d2d4"], after: ["e7e5"])

        XCTAssertNil(AnalysisReplay(observation: observation, plies: plies, side: .black))
    }

    func testCursorResetsPositionAndLastMoveWhenSwitchingLines() throws {
        let plies = try PGNGame.parse("1.e4 e5 2.Nf3 1-0").plies
        let observation = saved(plies[0], best: ["d2d4", "d7d5"], after: ["c7c5", "g1f3"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        var cursor = AnalysisReplayCursor(replay)
        let otherCursor = AnalysisReplayCursor(replay)

        XCTAssertEqual(cursor.branch, .played)
        XCTAssertEqual(cursor.position.piece(at: "e2")?.kind, .pawn)
        XCTAssertNil(cursor.lastMove)
        cursor.go(to: -1)
        XCTAssertEqual(cursor.step, 0)
        cursor.go(to: 1)
        cursor.select(.played)
        XCTAssertEqual(cursor.step, 1)
        XCTAssertEqual(cursor.lastMove?.origin, "e2")
        XCTAssertEqual(cursor.lastMove?.destination, "e4")
        cursor.select(.stockfish)
        XCTAssertEqual(cursor.step, 0)
        XCTAssertEqual(cursor.position.piece(at: "d2")?.kind, .pawn)
        XCTAssertNil(cursor.lastMove)
        cursor.go(to: 3)
        XCTAssertEqual(cursor.step, 2)
        XCTAssertEqual(cursor.lastMove?.origin, "d7")
        XCTAssertEqual(cursor.lastMove?.destination, "d5")
        cursor.select(.played)
        XCTAssertEqual(cursor.step, 0)
        XCTAssertNil(cursor.lastMove)
        XCTAssertEqual(otherCursor.step, 0)
    }

    func testCursorFallsBackToStockfishWhenPlayedMoveCannotBeVerified() throws {
        let ply = try PGNGame.parse("1.e4 e5 1-0").plies[0]
        let observation = saved(ply, best: ["d2d4"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: [], side: .white))
        var cursor = AnalysisReplayCursor(replay)

        XCTAssertEqual(cursor.branch, .stockfish)
        cursor.go(to: 1)
        cursor.select(.played)
        XCTAssertEqual(cursor.step, 0)
        XCTAssertTrue(cursor.line.steps.isEmpty)
        XCTAssertEqual(cursor.position.piece(at: "d2")?.kind, .pawn)
    }

    func testCursorOnlyReportsSavedScoresForTheMatchingPosition() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let observation = saved(plies[0], best: ["d2d4"], after: ["e7e5"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        var cursor = AnalysisReplayCursor(replay)

        XCTAssertEqual(cursor.score, .centipawns(120))
        cursor.go(to: 1)
        XCTAssertEqual(cursor.score, .centipawns(-100))
        cursor.go(to: 2)
        XCTAssertNil(cursor.score)
        cursor.select(.stockfish)
        XCTAssertEqual(cursor.score, .centipawns(120))
        cursor.go(to: 1)
        XCTAssertNil(cursor.score)
    }

    func testIdenticalFirstMoveSharesTheVerifiedAfterScore() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let observation = saved(plies[1], number: 2, best: ["e7e5"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .black))
        var cursor = AnalysisReplayCursor(replay)

        cursor.select(.stockfish)
        cursor.go(to: 1)
        XCTAssertEqual(cursor.score, .centipawns(-100))

        let unverified = try XCTUnwrap(AnalysisReplay(observation: observation, plies: [], side: .black))
        cursor = AnalysisReplayCursor(unverified)
        cursor.go(to: 1)
        XCTAssertNil(cursor.score)
    }

    func testExplanationRequiresTwoDistinctVerifiedLinesAndConfirmedObservation() throws {
        let plies = try PGNGame.parse("1.e4 e5 2.Nf3 1-0").plies
        let different = saved(plies[0], best: ["d2d4", "d7d5"], after: ["e7e5", "g1f3"])
        let replay = try XCTUnwrap(AnalysisReplay(observation: different, plies: plies, side: .white))
        let lines = try MoveExplanationLines(replay: replay)
        XCTAssertEqual(lines.played.count, 3)
        XCTAssertEqual(lines.best.count, 2)
        XCTAssertEqual(lines.comparablePlies, 2)
        XCTAssertEqual(MoveExplanation.explain(replay, confirmed: false),
                       .evaluation("Повторный анализ Stockfish не подтвердил значимого ухудшения после вашего хода."))

        var wrongFEN = different
        wrongFEN.fenAfter = plies[1].fenAfter
        let scenarios: [(AnalysisObservation, MoveExplanationLines.Issue)] = [
            (wrongFEN, .playedMoveUnverified), (saved(plies[0], best: []), .missing),
            (saved(plies[0], best: ["e2e4"]), .identicalMove),
            (saved(plies[0], best: ["d2d4", "invalid"]), .damaged),
            (saved(plies[0], best: ["d2d4"], after: ["invalid"]), .damaged)
        ]
        for (observation, issue) in scenarios {
            let invalid = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
            XCTAssertEqual(MoveExplanation.explain(invalid, confirmed: true), .limitation(issue.rawValue))
        }
        let missingPGN = try XCTUnwrap(AnalysisReplay(observation: different, plies: [], side: .white))
        XCTAssertEqual(MoveExplanation.explain(missingPGN, confirmed: true),
                       .limitation(MoveExplanationLines.Issue.playedMoveUnverified.rawValue))
    }

    func testExplanationUsesResolvedCaptureAfterEightPlies() throws {
        let plies = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "r6k/8/8/8/8/8/8/R6K w - - 0 1"]

        1.Kg1 1-0
        """).plies
        let cycle = ["h8g8", "g1h1", "g8h8", "h1g1"]
        let played = cycle + cycle + ["a8a1", "g1h2"]
        let best = ["h1g2", "h8g7", "g2h1", "g7h8", "h1g1", "h8g8", "g1h1", "g8h8",
                    "a1b1", "h8g7", "h1g2"]
        var observation = saved(plies[0], best: best, after: played)
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        XCTAssertEqual(try MoveExplanationLines(replay: replay).comparablePlies, 11)
        XCTAssertTrue(MoveExplanation.explain(replay, confirmed: true).text.contains("5…Лxa1+"))

        XCTAssertEqual(try MoveExplanationLines(replay: replay).materialHorizons, 11...11)
        var withQuietSuffix = observation
        withQuietSuffix.playedContinuation += ["h8g7", "h2h3"]
        withQuietSuffix.bestVariation += ["g7h6", "g2h2"]
        let extended = try XCTUnwrap(AnalysisReplay(observation: withQuietSuffix, plies: plies, side: .white))
        XCTAssertEqual(extended.played.steps.count, 13)
        XCTAssertEqual(extended.stockfish.steps.count, 13)
        XCTAssertEqual(try MoveExplanationLines(replay: extended).materialHorizons, 11...13)
        XCTAssertTrue(MoveExplanation.explain(extended, confirmed: true).text.contains("5…Лxa1+"))

        observation.playedContinuation.removeLast()
        let unresolved = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        guard case .evaluation = MoveExplanation.explain(unresolved, confirmed: true) else {
            return XCTFail("A line ending on a check cannot establish a settled exchange")
        }

        observation.playedContinuation = Array(repeating: cycle, count: 10).flatMap { $0 }
        observation.bestVariation = Array(repeating: ["h1g2", "h8g7", "g2h1", "g7h8"], count: 10).flatMap { $0 }
        let longer = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        XCTAssertEqual(longer.played.steps.count, 41)
        XCTAssertEqual(longer.stockfish.steps.count, 40)
        let limited = try MoveExplanationLines(replay: longer)
        XCTAssertEqual(limited.played.count, 32)
        XCTAssertEqual(limited.best.count, 32)
    }

    func testPreparationIgnoresLateResultsAcrossSelectionAndReselection() throws {
        let plies = try PGNGame.parse("1.e4 e5 2.Nf3 1-0").plies
        let first = AnalysisReplayInput(observation: saved(plies[0], best: ["d2d4"]), plies: plies, side: .white)
        let second = AnalysisReplayInput(observation: saved(plies[2], number: 3), plies: plies, side: .white)
        let firstResult = PreparedAnalysisReplay(input: first)
        let secondResult = PreparedAnalysisReplay(input: second)
        var state = AnalysisReplayPreparation()
        let initial = state.begin(first)
        let replacement = state.begin(second)
        state.publish(firstResult, generation: initial)
        XCTAssertNil(state.result(for: second))
        state.publish(secondResult, generation: replacement)
        XCTAssertEqual(state.result(for: second)?.replay?.start.fen, plies[2].fenBefore)
        XCTAssertNil(state.result(for: first))

        let reopened = state.begin(first)
        state.publish(secondResult, generation: replacement)
        state.publish(firstResult, generation: initial)
        XCTAssertNil(state.result(for: first))
        state.publish(firstResult, generation: reopened)
        XCTAssertEqual(state.result(for: first)?.replay?.start.fen, plies[0].fenBefore)
    }

    func testCancelledPreparationNeverPublishesItsResult() async throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        let input = AnalysisReplayInput(observation: saved(plies[0], best: ["d2d4"]), plies: plies, side: .white)
        let published = await Task.detached {
            var state = AnalysisReplayPreparation()
            let generation = state.begin(input)
            let result = PreparedAnalysisReplay(input: input)
            withUnsafeCurrentTask { $0?.cancel() }
            state.publish(result, generation: generation)
            return state.result(for: input) != nil
        }.value
        XCTAssertFalse(published)
    }

    private func saved(_ ply: PGNPly, number: Int = 1, best: [String] = [],
                       after: [String] = []) -> AnalysisObservation {
        AnalysisObservation(gameKey: "test", ply: number, fen: ply.fenBefore, fenAfter: ply.fenAfter,
                            before: .centipawns(120), after: .centipawns(-100), bestVariation: best,
                            playedContinuation: after, confirmed: true, topic: nil, explanation: "")
    }
}
