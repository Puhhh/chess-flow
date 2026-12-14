import ChessDomain
@testable import ChessEngine
import ChessRules
import XCTest

final class ExplanationEvidenceTests: XCTestCase {
    func testSpecialMovesKeepRolesAndExactProvenance() throws {
        let examples: [(String, String, String, ChessSide, [String])] = [
            ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "1.O-O", "e1g1", .white, ["g1", "f1"]),
            ("r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 0 1", "1...O-O-O", "e8c8", .black, ["c8", "d8"]),
            ("7k/8/8/3pP3/8/8/8/7K w - d6 0 2", "2.exd6", "e5d6", .white, ["d6"]),
            ("7k/8/8/8/3Pp3/8/8/7K b - d3 0 2", "2...exd3", "e4d3", .black, ["d3"]),
            ("7k/P7/8/8/8/8/8/7K w - - 0 1", "1.a8=R+", "a7a8r", .white, ["a8"]),
            ("7k/8/8/8/8/8/p7/7K b - - 0 1", "1...a1=R+", "a2a1r", .black, ["a1"]),
        ]
        for (fen, san, uci, side, squares) in examples {
            let plies = try PGNGame.parse("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(san) 1-0").plies
            let observation = saved(plies[0], played: ["a1a1", "a1a8"], best: [uci])
            let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: side))
            XCTAssertTrue(replay.played.isTruncated)
            XCTAssertEqual(replay.played.steps.map(\.uci), [uci])
            let facts = ExplanationEngine.facts(in: replay)
            let first = try XCTUnwrap(facts.first)
            XCTAssertEqual(first.location.branch, .played)
            XCTAssertEqual(first.location.source, .game)
            XCTAssertEqual(first.location.rootFEN, plies[0].fenBefore)
            XCTAssertEqual(first.location.fen, plies[0].fenAfter)
            XCTAssertEqual(first.location.step, 1)
            XCTAssertEqual(first.location.moves, [uci])
            XCTAssertEqual(first.pieces.map(\.square), squares)
            XCTAssertTrue(first.pieces.allSatisfy { $0.piece.side == side })
            XCTAssertTrue(facts.contains { $0.location.branch == .stockfish && $0.location.source == .savedVariation })
            if case .capture(let capture) = first.effect {
                XCTAssertEqual(capture.square, side == .white ? "d5" : "d4")
                XCTAssertEqual(capture.piece.side, side.opposite)
            }
        }
    }

    func testDisagreeingAfterFENDoesNotAttributeFactsToGame() throws {
        let plies = try PGNGame.parse("1.e4 e5 1-0").plies
        var observation = saved(plies[0], played: ["e7e5"], best: ["d2d4"])
        observation.fenAfter = plies[1].fenAfter
        let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        XCTAssertNil(replay.verifiedAfter)
        XCTAssertTrue(replay.played.steps.isEmpty)
        XCTAssertEqual(replay.stockfish.steps.map(\.uci), ["d2d4"])
        XCTAssertFalse(ExplanationEngine.facts(in: replay).contains { $0.location.branch == .played })
    }

    func testGeometricDefenseDoesNotMakePinnedCaptureLegal() throws {
        let fen = "4r2k/8/8/8/3pR3/8/8/4K3 w - - 0 1"
        let position = try ChessPosition(fen: fen)
        XCTAssertTrue(position.geometricallyAttacks(from: "e4", to: "d4"))
        XCTAssertFalse(position.canLegallyCapture(from: "e4", to: "d4"))
        XCTAssertTrue(position.canLegallyCapture(from: "e4", to: "e8"))
        XCTAssertEqual(position.absolutePins(by: .black).map(\.target), ["e4"])
        XCTAssertEqual(position.materialBalance(for: .white), -1)
        XCTAssertEqual(position.materialBalance(for: .black), 1)
        let enPassant = try ChessPosition(fen: "7k/8/8/3pP3/8/8/8/7K w - d6 0 2")
        XCTAssertTrue(enPassant.canLegallyCapture(from: "e5", to: "d6"))
        XCTAssertFalse(enPassant.canLegallyCapture(from: "d5", to: "e4"))
    }

    func testNg4PressureAndHxg4AreVerifiedWithAShortOrDamagedPV() throws {
        let plies = try PGNGame.parse("1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0").plies
        var observation = saved(plies[10], played: ["f6g4"], best: ["h2h3", "e8g8"])
        observation.ply = 11
        observation.sameReplyEvidence = .init(reply: "f6g4", continuation: ["h3g4"], score: .centipawns(100))
        let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        let comparison = try XCTUnwrap(ExplanationEngine.compareReply(in: replay))
        let pressure = try XCTUnwrap(comparison.pressure)
        XCTAssertEqual(pressure.target.square, "f2")
        XCTAssertEqual(Set(pressure.playedAttackers.map(\.square)), ["g4", "c5"])
        XCTAssertEqual(Set(pressure.alternativeAttackers.map(\.square)), ["g4", "c5"])
        XCTAssertEqual(pressure.defense.uci, "h3g4")
        XCTAssertFalse(comparison.playedReply.position.legalMoves.contains("h3g4"))
        XCTAssertEqual(comparison.savedFacts.first?.location.source, .savedSameReply)
        XCTAssertEqual(comparison.savedFacts.first?.location.branch, .conditional)
        XCTAssertEqual(comparison.savedFacts.first?.location.moves, ["h2h3", "f6g4", "h3g4"])
        for defense in ["d1f3", "h1f1"] {
            let next = try comparison.playedReply.position.applying(uci: defense)
            XCTAssertTrue(next.canLegallyCapture(from: "g4", to: "f2"))
        }
        observation.sameReplyEvidence = .init(reply: "f6g4", continuation: ["h3g4", "a1a8"], score: .centipawns(100))
        observation.playedContinuation.append("e1e8")
        let damaged = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        XCTAssertTrue(damaged.played.isTruncated)
        XCTAssertNil(damaged.sameReply)
        XCTAssertEqual(ExplanationEngine.compareReply(in: damaged)?.pressure?.defense.uci, "h3g4")
        XCTAssertEqual(ExplanationEngine.compareReply(in: damaged)?.savedFacts.count, 0)
    }

    func testDiscoveredAndDoubleCheckRecordTheActualCheckingPieces() throws {
        let fen = "4k3/8/8/4B3/8/8/8/K3R3 w - - 0 1"
        let plies = try PGNGame.parse("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n1.Bb8+ 1-0").plies
        let observation = saved(plies[0], played: [], best: ["e5h2"])
        let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        let facts = ExplanationEngine.facts(in: replay)
        let check = try XCTUnwrap(facts.first { if case .discoveredCheck = $0.effect { true } else { false } })
        XCTAssertEqual(check.location.branch, .played)
        XCTAssertEqual(check.move.position.checkingSquares, ["e1"])
        // Construct a second case where the moving bishop itself also checks from g6.
        let double = try ChessPosition(fen: "4k3/8/8/8/4B3/8/8/K3R3 w - - 0 1")
        let step = try double.replayStep(uci: "e4b7")
        XCTAssertEqual(step.position.checkingSquares, ["e1"])
        let doubleRoot = try ChessPosition(fen: "4k3/8/8/8/4B3/8/8/K3R3 w - - 0 1")
        let doubleStep = try doubleRoot.replayStep(uci: "e4g6")
        XCTAssertEqual(Set(doubleStep.position.checkingSquares), ["e1", "g6"])
        XCTAssertTrue(doubleStep.position.checkForcesKingMove)
        XCTAssertGreaterThan(doubleStep.position.legalMoves.count, 1)
    }

    func testKingLineNeedsAWorkingContrast() throws {
        let plies = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "5r1k/8/8/8/8/5p2/6P1/6K1 w - - 0 1"]

        1.gxf3 1-0
        """).plies
        var observation = saved(plies[0], played: ["f8g8"], best: ["g1h2", "f8g8"])
        let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        let supported = try XCTUnwrap(ExplanationEngine.kingLine(in: replay))
        XCTAssertEqual(supported.shield.square, "g2")
        XCTAssertEqual(supported.king.square, "g1")
        XCTAssertEqual(supported.intrusion.uci, "f8g8")
        observation.playedContinuation = ["h8h7"]
        let noCheck = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        XCTAssertNil(ExplanationEngine.kingLine(in: noCheck))
    }

    func testForkCanBeDefendedWhenTheAttackerCanLegallyTakeBothCostlyTargets() throws {
        let position = try ChessPosition(fen: "7k/8/8/R3q3/1P6/8/7P/4RK2 w - - 0 1")
        XCTAssertTrue(Set(position.forkTargetsByPreviousMover(from: "e5")).isSuperset(of: ["a5", "e1"]))
        let reply = try position.applying(uci: "h2h3")
        XCTAssertTrue(reply.canLegallyCapture(from: "e5", to: "a5"))
        XCTAssertTrue(reply.canLegallyCapture(from: "e5", to: "e1"))
        let queenTakesRook = try reply.applying(uci: "e5a5")
        XCTAssertTrue(queenTakesRook.canLegallyCapture(from: "b4", to: "a5"))
        XCTAssertTrue(position.canDefuseFork(from: "e5", on: ["a5", "e1"]))
    }

    func testPositionalRoutesRequireTheSameReply() throws {
        let cases: [(String, String, [String], [String], ExplanationPositionalCause.Route.Kind)] = [
            ("7k/8/6p1/8/8/8/8/R6K w - - 0 1", "Rb1", ["h8g8"], ["a1a7", "h8g8", "a7a8"], .rookEntry),
            ("7k/8/5p2/4P3/8/8/8/6K1 w - - 0 1", "Kg2", ["h8h7"], ["e5f6", "h8h7", "f6f7"], .pawnBreak),
            ("8/8/4k3/8/4K3/8/P7/8 w - - 0 1", "Kf4", ["e6f6"], ["a2a3", "e6f6", "e4d5"], .kingTempo),
            ("r5k1/5ppp/8/8/8/8/1P3PPP/6K1 w - - 0 1", "b3", ["a8a1"], ["h2h3", "a8a1", "g1h2"], .prophylaxis)
        ]
        for (fen, san, played, best, kind) in cases {
            let plies = try positionPlies(fen, san: san)
            var observation = saved(plies[0], played: played, best: best)
            let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
            guard case .route(let fact) = ExplanationEngine.positionalContrast(in: replay, lines: try ExplanationComparison(replay: replay)) else {
                XCTFail("Missing checked positional route \(kind)")
                continue
            }
            XCTAssertEqual(fact.kind, kind)
            XCTAssertEqual(fact.effect.uci, best[2])
            observation.playedContinuation = []
            let noCounterfactual = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
            XCTAssertNil(ExplanationEngine.positionalContrast(in: noCounterfactual, lines: try ExplanationComparison(replay: noCounterfactual)))
        }
    }

    func testContradictoryHistoricalScoreKeepsTheBoardFactButDropsCausalTactic() throws {
        let plies = try positionPlies("r6k/8/8/8/8/8/8/R6K w - - 0 1", san: "Kg1")
        var observation = saved(plies[0], played: ["a8a1", "g1h2"], best: ["a1b1", "h8g7", "h1g2"])
        observation.after = .centipawns(200)
        let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
        let explanation = ExplanationEngine.explain(replay, confirmed: true)
        XCTAssertNil(explanation.tactic)
        XCTAssertTrue(explanation.facts.contains { $0.move.uci == "a8a1" })
    }

    func testDrawEvidenceUsesVerifiedHistoryAndDistinguishesTheHalfmoveClockFromStalemate() throws {
        let game = try PGNGame.parse("1.Nf3 Nf6 2.Ng1 Ng8 3.Nf3 Nf6 4.Ng1 Ng8 1/2-1/2")
        var observation = saved(game.plies[7], played: [], best: ["f6g4"])
        observation.ply = 8
        let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: game.plies, side: .black))
        let repeated = ExplanationEngine.facts(in: replay)
        XCTAssertTrue(repeated.contains {
            if case .repetition = $0.effect { return $0.location.branch == .played }
            return false
        })
        let missing = try XCTUnwrap(ExplanationReplay(observation: observation, plies: [], side: .black))
        XCTAssertFalse(ExplanationEngine.facts(in: missing).contains { if case .repetition = $0.effect { true } else { false } })

        let late = try PGNGame.parse("[SetUp \"1\"]\n[FEN \"7k/8/8/8/8/8/P7/R6K w - - 99 50\"]\n\n50.Rb1 1/2-1/2").plies
        observation = saved(late[0], played: [], best: ["a2a3"])
        let fifty = try XCTUnwrap(ExplanationReplay(observation: observation, plies: late, side: .white))
        XCTAssertTrue(ExplanationEngine.facts(in: fifty).contains {
            if case .fiftyMoveCount = $0.effect { return $0.move.uci == "a1b1" }
            return false
        })
        XCTAssertFalse(ExplanationEngine.facts(in: fifty).contains { if case .stalemate = $0.effect { true } else { false } })
    }

    func testTranspositionIgnoresClocksAndUnavailableEnPassantButKeepsRealMoveRights() throws {
        let first = try PGNGame.parse("1.e4 e5 2.d4 d5 1-0").plies
        let second = try PGNGame.parse("1.d4 d5 2.e4 e5 1-0").plies
        let a = try ChessPosition(fen: first[3].fenAfter)
        let b = try ChessPosition(fen: second[3].fenAfter)
        XCTAssertNotEqual(a.fen, b.fen)
        XCTAssertTrue(a.hasSameMoveRights(as: b))
        let enabled = try ChessPosition(fen: "7k/8/8/3pP3/8/8/8/7K w - d6 0 2")
        let disabled = try ChessPosition(fen: "7k/8/8/3pP3/8/8/8/7K w - - 0 2")
        XCTAssertFalse(enabled.hasSameMoveRights(as: disabled))
    }

    func testPositionalObservationsStayNeutralWithoutAWorkingMechanism() throws {
        let cases: [(String, String, String, String, String)] = [
            ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "a3", "e2e4", "e7e5", "center"),
            ("7k/8/8/8/3P4/5N2/8/7K w - - 0 1", "Kh2", "f3e5", "h8g7", "outpost"),
            ("7k/8/8/8/2P5/2n5/1P6/7K w - - 0 1", "bxc3", "h1h2", "h8g7", "doubled"),
            ("7k/8/8/8/8/8/P5PP/6K1 w - - 0 1", "h3", "a2a3", "h8g7", "shelter")
        ]
        for (fen, san, best, reply, group) in cases {
            let plies = try positionPlies(fen, san: san)
            let observation = saved(plies[0], played: [reply], best: [best, reply])
            let replay = try XCTUnwrap(ExplanationReplay(observation: observation, plies: plies, side: .white))
            XCTAssertNil(ExplanationEngine.explain(replay, confirmed: true).positionalContrast, group)
            XCTAssertNil(ExplanationEngine.explain(replay, confirmed: true).positionalContrast, group)
            XCTAssertNil(ExplanationEngine.explain(replay, confirmed: false).tactic, group)
        }
    }

    private func positionPlies(_ fen: String, san: String) throws -> [PGNPly] {
        try PGNGame.parse("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n1.\(san) 1-0").plies
    }

    private func saved(_ ply: PGNPly, played: [String], best: [String]) -> AnalysisObservation {
        AnalysisObservation(gameKey: "synthetic", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(188), after: .centipawns(-90), bestVariation: best,
            playedContinuation: played, confirmed: true, topic: nil, explanation: "")
    }
}
