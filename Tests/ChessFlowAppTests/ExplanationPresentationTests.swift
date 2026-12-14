import ChessDomain
import ChessEngine
import ChessRules
import XCTest
@testable import ChessFlowApp

final class ExplanationPresentationTests: XCTestCase {
    func testConditionalCounterfactualIsNeutralAndMarksOnlyMatchingPosition() throws {
        let game = try PGNGame.parse("1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0")
        let ply = game.plies[10]
        var observation = AnalysisObservation(gameKey: "synthetic", ply: 11, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(188), after: .centipawns(-90), bestVariation: ["h2h3", "e8g8"],
            playedContinuation: ["f6g4"], confirmed: true, topic: nil, explanation: "")
        observation.sameReplyEvidence = .init(reply: "f6g4", continuation: ["h3g4"], score: .centipawns(600))
        let prepared = PreparedAnalysisReplay(input: .init(observation: observation, plies: game.plies, side: .white))
        let sections = prepared.sections()
        XCTAssertEqual(sections.count, 1)
        XCTAssertTrue(sections.allSatisfy { !$0.text.isEmpty })
        XCTAssertEqual(prepared.explanation.components(separatedBy: "hxg4").count, 2)
        XCTAssertTrue(prepared.explanation.contains("давление на f2"))
        XCTAssertFalse(prepared.explanation.contains("600"))
        XCTAssertFalse(prepared.explanation.contains("вынужден"))
        let highlight = try XCTUnwrap(sections.compactMap(\.highlight).first)
        let replay = try XCTUnwrap(prepared.replay)
        var cursor = AnalysisReplayCursor(replay)
        XCTAssertEqual(cursor.score, .centipawns(188))
        XCTAssertTrue(cursor.highlightedSquares(highlight).isEmpty)
        cursor.go(to: 1)
        XCTAssertEqual(cursor.score, .centipawns(-90))
        XCTAssertTrue(cursor.highlightedSquares(highlight).isEmpty)
        cursor.go(to: 2)
        XCTAssertEqual(cursor.highlightedSquares(highlight), ["f2", "g4", "c5"])
        cursor.select(.stockfish)
        cursor.go(to: 2)
        XCTAssertTrue(cursor.highlightedSquares(highlight).isEmpty)
        XCTAssertEqual(cursor.line.steps.map(\.uci), ["h2h3", "e8g8"])
        cursor.select(.played)
        cursor.go(to: 2)
        let wrongFEN = ExplanationLocation(branch: .played, rootFEN: replay.start.fen, step: 2,
            fen: ply.fenAfter, moves: highlight.location.moves, source: .rules)
        XCTAssertTrue(cursor.highlightedSquares(.init(location: wrongFEN, squares: ["f2"])).isEmpty)
        let conditional = try XCTUnwrap(prepared.report?.reply?.savedFacts.first)
        XCTAssertTrue(cursor.highlightedSquares(.init(location: conditional.location, squares: ["g4"])).isEmpty)
        cursor.select(.stockfish)
        cursor.show(.init(location: wrongFEN, squares: ["f2"]))
        cursor.show(.init(location: conditional.location, squares: ["g4"]))
        XCTAssertEqual(cursor.branch, .stockfish)
        XCTAssertEqual(cursor.step, 0)
        cursor.show(highlight)
        XCTAssertEqual(cursor.branch, .played)
        XCTAssertEqual(cursor.step, 2)
        XCTAssertEqual(cursor.highlightedSquares(highlight), ["f2", "g4", "c5"])
    }

    @MainActor
    func testAnalysisActionRequiresAnAvailableEngine() {
        let unavailable = AppModel(analysisExecutable: { throw EngineError.missing })
        let available = AppModel(analysisExecutable: { URL(fileURLWithPath: "/synthetic/stockfish") })
        XCTAssertFalse(unavailable.canStartAnalysis)
        XCTAssertTrue(available.canStartAnalysis)
    }

    func testBlackMaterialNamesBothMovesAndContradictoryScoreSuppressesIt() throws {
        let plies = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "r6k/8/8/8/8/8/8/R6K b - - 0 1"]

        1...Kg8 1-0
        """).plies
        let ply = plies[0]
        var observation = AnalysisObservation(gameKey: "synthetic", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(188), after: .centipawns(-90), bestVariation: ["a8b8", "h1g2", "h8g7"],
            playedContinuation: ["a1a8", "g8h7"], confirmed: true, topic: nil, explanation: "")
        let prepared = PreparedAnalysisReplay(input: .init(observation: observation, plies: plies, side: .black))
        let sections = prepared.sections()
        let comparison = try XCTUnwrap(sections.first)
        XCTAssertTrue(comparison.text.contains("соперник забирает ладью на a8"))
        XCTAssertTrue(comparison.text.contains("после 1…Лb8 вы сохраняете эту фигуру"))
        let highlight = try XCTUnwrap(comparison.highlight)
        var cursor = AnalysisReplayCursor(try XCTUnwrap(prepared.replay))
        cursor.select(.stockfish)
        cursor.show(highlight)
        XCTAssertEqual(cursor.branch, .played)
        XCTAssertEqual(cursor.step, 2)
        XCTAssertTrue(cursor.highlightedSquares(highlight).contains("a8"))
        observation.after = .centipawns(200)
        let unchanged = PreparedAnalysisReplay(input: .init(observation: observation, plies: plies, side: .black))
        XCTAssertTrue(unchanged.explanation.contains("снижение оценки не видно"))
        XCTAssertFalse(unchanged.explanation.contains("забирает ладью"))
    }
    func testVerifiedMateRanksAboveThePositionalExplanation() throws {
        let game = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "r5k1/5ppp/8/8/8/8/1P3PPP/6K1 w - - 0 1"]

        1.b3 1-0
        """)
        let ply = game.plies[0]
        let observation = AnalysisObservation(gameKey: "synthetic", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(100), after: .mate(-1), bestVariation: ["h2h3", "a8a1", "g1h2"],
            playedContinuation: ["a8a1"], confirmed: true, topic: nil, explanation: "")
        let prepared = PreparedAnalysisReplay(input: .init(observation: observation, plies: game.plies, side: .white))
        let sections = prepared.sections()
        XCTAssertTrue(prepared.explanation.contains("мат ходом 1…Лa1#"))
        XCTAssertTrue(prepared.explanation.contains("После 1.h3 на тот же шах можно ответить ходом 2.Крh2"))
        XCTAssertFalse(sections.contains { $0.text.contains("король может уйти") || $0.text.contains("%") })
        XCTAssertNotNil(sections.first?.highlight)
    }

    func testMaterialComparisonDoesNotIgnoreALaterCaptureAfterAQuietMove() throws {
        let plies = try PGNGame.parse("[SetUp \"1\"]\n[FEN \"r6k/8/8/8/8/8/8/R6K w - - 0 1\"]\n\n1.Kg1 1-0").plies
        let ply = try XCTUnwrap(plies.first)
        let observation = AnalysisObservation(gameKey: "synthetic", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(188), after: .centipawns(-90), bestVariation: ["a1b1", "h8g7", "h1g2", "g7g6", "b1b8", "a8b8"],
            playedContinuation: ["a8a1", "g1h2"], confirmed: true, topic: nil, explanation: "")
        let prepared = PreparedAnalysisReplay(input: .init(observation: observation, plies: plies, side: .white))
        let replay = try XCTUnwrap(prepared.replay)
        XCTAssertFalse(replay.stockfish.isTruncated)
        XCTAssertEqual(replay.stockfish.steps.last?.capture?.square, "b8")
        XCTAssertEqual(prepared.sections().count, 1)
        XCTAssertNil(prepared.sections().first?.title)
        XCTAssertTrue(prepared.explanation.contains("Сохранённые линии не показывают конкретной причины"))
        XCTAssertFalse(prepared.explanation.contains("забирает ладью"))
    }

    func testQueenLossFollowedByCounterplayIsReadFromEitherPlayersSide() throws {
        let cases: [(ChessSide, String, String, [String], [String], String, String, String, String)] = [
            (.white, "8/1k6/3Q4/8/4n1b1/2P5/5P2/6K1 w - - 0 18", "18.Qc6+",
             ["b7c6", "f2f3", "e4c3", "f3g4", "c3e2"], ["d6d5", "b7b6", "d5e4", "b6a5", "e4g4", "a5b5"],
             "c6", "g4", "e2", "18…Крxc6"),
            (.black, "6k1/5p2/2p5/4N1B1/8/3q4/1K6/8 b - - 0 18", "18...Qc3+",
             ["b2c3", "f7f6", "e5c6", "f6g5", "c6e7"], ["d3d4", "b2b3", "d4e5", "b3a4", "e5g5", "a4b4"],
             "c3", "g5", "e7", "19.Крxc3")
        ]
        for (side, fen, move, played, best, queen, bishop, check, capture) in cases {
            let prepared = try episode(fen: fen, move: move, side: side, played: played, best: best)
            let material = try XCTUnwrap(prepared.report?.materialEpisode)
            XCTAssertEqual(material.played.steps.count, 6)
            XCTAssertEqual(material.best.steps.count, 6)
            XCTAssertEqual(material.played.balance, -7)
            XCTAssertEqual(material.best.balance, 6)
            XCTAssertFalse(material.isComparable)
            XCTAssertNil(prepared.report?.tactic)
            let text = prepared.explanation
            XCTAssertTrue(text.contains("соперник забирает ферзя ходом \(capture)"), text)
            XCTAssertTrue(text.contains("Ответное взятие покрывает лишь часть потерь"), text)
            XCTAssertTrue(text.contains("на последний шах приходится отвечать"), text)
            XCTAssertTrue(text.contains("перевес сменился преимуществом соперника"), text)
            XCTAssertEqual(prepared.sections().filter { $0.title == nil }.count, 1)
            XCTAssertFalse(prepared.sections().contains { $0.title?.contains("Сравнение") == true })
            XCTAssertFalse(text.contains("ферзя и пешку"), text)
            XCTAssertFalse(text.contains("двойного нападения"), text)
            XCTAssertFalse(text.contains("К\(check)+"), text)
            XCTAssertLessThanOrEqual(text.split(whereSeparator: \.isWhitespace).count, 100, text)
            XCTAssertEqual(material.played.steps[1].capture?.square, queen)
            XCTAssertEqual(material.played.steps[4].capture?.square, bishop)
            XCTAssertEqual(material.played.steps.last?.destination, check)
            XCTAssertTrue(material.played.steps.last?.position.isInCheck == true)
            let highlight = try XCTUnwrap(prepared.sections().first?.highlight)
            var cursor = AnalysisReplayCursor(try XCTUnwrap(prepared.replay))
            cursor.show(highlight)
            XCTAssertEqual(cursor.step, 2)
            XCTAssertTrue(cursor.highlightedSquares(highlight).contains(queen))
        }
    }

    func testClosedExchangeKeepsPartialCompensationInExplanation() throws {
        let prepared = try episode(fen: "8/1k6/3Q4/8/6r1/8/5P2/7K w - - 0 18",
            move: "18.Qc6+", side: .white, played: ["b7c6", "f2f3", "c6d5", "f3g4", "d5e6"],
            best: ["d6d5", "b7b6", "d5e4", "b6a5", "h1h2", "a5b5"])
        let material = try XCTUnwrap(prepared.report?.materialEpisode)
        XCTAssertTrue(material.isComparable)
        XCTAssertEqual(material.played.balance, -4)
        XCTAssertEqual(material.best.balance, 0)
        XCTAssertTrue(prepared.explanation.contains("забирает ферзя на c6"), prepared.explanation)
        XCTAssertTrue(prepared.explanation.contains("сохраняете эту фигуру"), prepared.explanation)
        XCTAssertTrue(prepared.explanation.contains("Ответное взятие покрывает лишь часть потерь"), prepared.explanation)
    }

    func testEpisodeCountsIntermediateRecaptureAndKeepsMateAsCompensation() throws {
        let exchange = try episode(fen: "7k/8/8/8/8/7p/rr5R/R6K w - - 0 1", move: "1.Kg1", side: .white,
            played: ["h8g7", "g1f1", "g7f7", "f1g1", "f7g7"],
            best: ["a1a2", "h8h7", "h1g1", "b2a2", "h2h3", "h7g7"])
        let material = try XCTUnwrap(exchange.report?.materialEpisode)
        XCTAssertTrue(material.isComparable)
        XCTAssertEqual(material.played.balance, 0)
        XCTAssertEqual(material.best.balance, 1)
        XCTAssertTrue(exchange.explanation.contains("Лxh3+ забираете пешку на h3 и выигрываете материал"), exchange.explanation)

        let sacrifice = try episode(fen: "7k/4N2p/5K2/7Q/8/8/8/5R2 w - - 0 1", move: "1.Ke5", side: .white,
            played: ["h8g7", "e5e4"], best: ["h5h7", "h8h7", "f1h1"])
        XCTAssertTrue(sacrifice.explanation.contains("ставите мат"), sacrifice.explanation)
        XCTAssertTrue(sacrifice.explanation.contains("соперник забирает ферзя, но вы ставите мат"), sacrifice.explanation)
        XCTAssertFalse(sacrifice.explanation.contains("Причина ухудшения оценки не установлена"), sacrifice.explanation)

        let deflection = try episode(fen: "r6k/1b2N3/8/8/8/8/8/R5K1 w - - 0 1", move: "1.Kf2", side: .white,
            played: ["h8g7"], best: ["e7c8", "b7c8", "a1a8", "h8g7"])
        XCTAssertTrue(deflection.explanation.contains("Сохранённые линии не показывают конкретной причины"))
        XCTAssertFalse(deflection.explanation.contains("защитник"))
        XCTAssertNil(deflection.sections().first?.highlight)

        let initialCapture = try episode(fen: "7k/8/8/8/2Pp4/2n5/1P6/7K w - - 0 1", move: "1.bxc3",
            side: .white, played: ["d4c3"], best: ["h1h2", "h8g7"])
        XCTAssertTrue(initialCapture.explanation.contains("Сохранённые линии не показывают конкретной причины"))
    }

    private func episode(fen: String, move: String, side: ChessSide, played: [String], best: [String]) throws -> PreparedAnalysisReplay {
        let plies = try PGNGame.parse("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(move) 1-0").plies
        let ply = try XCTUnwrap(plies.first)
        let observation = AnalysisObservation(gameKey: "synthetic-episode", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(188), after: .centipawns(-90), bestVariation: best,
            playedContinuation: played, confirmed: true, topic: nil, explanation: "")
        return PreparedAnalysisReplay(input: .init(observation: observation, plies: plies, side: side))
    }
}
