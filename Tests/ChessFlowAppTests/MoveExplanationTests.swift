import XCTest
import ChessDomain
import ChessEngine
import ChessPersistence
import ChessRules
@testable import ChessFlowApp

final class MoveExplanationTests: XCTestCase {
    func testNamesLostRookAndComparedMoveForBothSides() throws {
        let white = try explain(fen: "r6k/8/8/8/8/8/8/R6K w - - 0 1", move: "Kg1",
                                played: ["a8a1", "g1h2"], best: ["a1b1", "h8g7", "h1g2"])
        XCTAssertTrue(white.contains("ладью на a1 ходом 1…Лxa1+"), white)
        XCTAssertTrue(white.contains("после 1.Лb1 вы сохраняете"), white)

        let black = try explain(fen: "r6k/8/8/8/8/8/8/R6K b - - 0 1", move: "Kg8",
                                played: ["a1a8", "g8h7"], best: ["a8b8", "h1g2", "h8g7"])
        XCTAssertTrue(black.contains("ладью на a8 ходом 2.Лxa8+"), black)
        XCTAssertTrue(black.contains("после 1…Лb8 вы сохраняете"), black)
    }

    func testNamesMaterialOpportunityWithoutCallingEqualOrBetterPositionABlunder() throws {
        let fen = "r6k/8/8/8/8/8/8/R6K w - - 0 1"
        for (value, context) in [(0, "примерно равной"), (45, "остаётся преимущество")] {
            let text = try explain(fen: fen, move: "Rb1", played: ["h8g7"],
                                   best: ["a1a8", "h8h7"], after: .centipawns(value))
            XCTAssertTrue(text.contains("1.Лxa8+"), text)
            XCTAssertTrue(text.contains("ладью на a8"), text)
            XCTAssertTrue(text.contains(context), text)
        }
    }

    func testExchangeAndShorterLineDoNotClaimMaterialLoss() throws {
        let fen = "rr5k/8/8/8/8/8/8/R6K w - - 0 1"
        let exchange = try explain(fen: fen, move: "Rb1", played: ["h8g7", "h1g2"],
                                   best: ["a1a8", "b8a8", "h1g2"])
        XCTAssertTrue(exchange.contains("Сохранённые линии не показывают конкретной причины."), exchange)
        let short = try explain(fen: fen, move: "Rb1", played: ["h8g7"],
                                best: ["a1a8", "b8a8", "h1g2"])
        XCTAssertTrue(exchange.contains("ответные взятия сводят выигрыш материала на нет"), exchange)
        XCTAssertFalse(short.contains("выигрыш материала"), short)
        let unanswered = try explain(fen: fen, move: "Rb1", played: ["h8g7"],
                                     best: ["a1a8"])
        XCTAssertEqual(unanswered, short)
    }

    func testNamesTheLaterGainWhenAnEarlierCaptureWasExchanged() throws {
        let text = try explain(fen: "7k/8/8/8/8/7p/rr5R/R6K w - - 0 1", move: "Kg1",
                               played: ["h8g7", "g1f1", "g7f7", "f1g1", "f7g7"],
                               best: ["a1a2", "h8h7", "h1g1", "b2a2", "h2h3", "h7g7"])
        XCTAssertTrue(text.contains("ходом 3.Лxh3+ забираете пешку на h3"), text)
    }

    func testNamesTheLaterGainWhenEqualCapturesWereOnDifferentSquares() throws {
        let text = try explain(fen: "7k/8/8/1p6/6KP/8/rr5R/R7 w - - 0 1", move: "Kf5",
                               played: ["h8g7", "f5f4", "g7h7", "f4f5", "h7g7"],
                               best: ["g4f4", "a2a1", "h2b2", "h8h7", "b2b5", "h7g7"])
        XCTAssertTrue(text.contains("ходом 3.Лxb5 забираете пешку на b5"), text)
    }

    func testShowsMateOnlyWhenBoardAndComparableLineSupportIt() throws {
        let game = try PGNGame.parse("1.f3 e5 2.g4 Qh4# 0-1")
        let allowedMate = try explain(game, ply: 3, played: ["d8h4"], best: ["g2g3", "d8e7"],
                                      after: .mate(-1), side: .white)
        XCTAssertTrue(allowedMate.contains("соперник ставит мат ходом 2…Фh4#"), allowedMate)
        let missed = try PGNGame.parse("1.f3 e5 2.g4 Qe7 1-0")
        let missedMate = try explain(missed, ply: 4, played: [], best: ["d8h4"],
                                     after: .centipawns(100), side: .black)
        XCTAssertTrue(missedMate.contains("вы ставите мат ходом 2…Фh4#"), missedMate)
    }

    func testImmediateMateChecksTheSameReplyWhenRecommendationEndsEarly() throws {
        let game = try PGNGame.parse("1.f3 e5 2.g4 Qh4# 0-1")
        let avoided = try explain(game, ply: 3, played: ["d8h4"], best: ["g2g3"],
                                  after: .mate(-1), side: .white)
        XCTAssertTrue(avoided.contains("В показанной линии после 2.g4 соперник ставит мат ходом 2…Фh4#"), avoided)
        XCTAssertTrue(avoided.contains("После 2.g3 тот же ход соперника не даёт шаха."), avoided)

        let stillMate = try explain(fen: "r5k1/5ppp/8/8/8/8/1P3PPP/6K1 w - - 0 1", move: "b3",
                                    played: ["a8a1"], best: ["b2b4"], after: .mate(-1))
        XCTAssertTrue(stillMate.contains("По повторной оценке Stockfish у соперника есть мат."), stillMate)
        XCTAssertFalse(stillMate.contains("Лa1"), stillMate)
    }

    func testPromotionContrastChecksImmediateRecaptureForEitherSide() throws {
        let white = try explain(fen: "7k/5P2/8/8/8/8/8/7K w - - 0 1", move: "Kg2",
                                played: ["h8g7", "g2f3"], best: ["f7f8q", "h8h7"])
        XCTAssertTrue(white.contains("Если после 1.Крg2 соперник сыграет 1…Крg7"), white)
        XCTAssertTrue(white.contains("сразу взять ферзя на f8"), white)
        XCTAssertTrue(white.contains("При немедленном 1.f8=Ф+ такого взятия нет."), white)

        let black = try explain(fen: "7k/8/8/8/8/8/5p2/7K b - - 0 1", move: "Kg7",
                                played: ["h1g2", "g7f6"], best: ["f2f1q", "h1h2"])
        XCTAssertTrue(black.contains("сразу взять ферзя на f1"), black)
        XCTAssertTrue(black.contains("f1=Ф+ такого взятия нет."), black)

        let noRecapture = try explain(fen: "7k/5P2/8/8/8/8/8/7K w - - 0 1", move: "Kg2",
                                      played: ["h8h7", "g2f3"], best: ["f7f8q", "h8h7"])
        XCTAssertTrue(noRecapture.contains("Сохранённые линии не показывают конкретной причины"), noRecapture)
    }

    func testOpenedLineRequiresTheSameReplyAndNoImmediateRecapture() throws {
        let fen = "7k/8/8/8/q7/8/B7/R6K w - - 0 1"
        let contrast = try explain(fen: fen, move: "Kh2", played: ["h8g7"],
                                   best: ["a2b3", "h8g7", "a1a4", "g7f6"])
        XCTAssertTrue(contrast.contains("После 1.Сb3 ладья на a1 получает открытую линию."), contrast)
        XCTAssertTrue(contrast.contains("Если соперник отвечает 1…Крg7, можно взять ферзя на a4"), contrast)
        XCTAssertTrue(contrast.contains("после 1.Крh2 линия всё ещё перекрыта."), contrast)
        let differentReply = try explain(fen: fen, move: "Kh2", played: ["h8h7"],
                                         best: ["a2b3", "h8g7", "a1a4", "g7f6"])
        let recaptured = try explain(fen: "7k/8/8/8/qr6/8/B7/R6K w - - 0 1", move: "Kh2",
                                     played: ["h8g7"], best: ["a2b3", "h8g7", "a1a4", "b4a4"])
        for decline in [differentReply, recaptured] {
            XCTAssertTrue(decline.contains("Сохранённые линии не показывают конкретной причины"), decline)
            XCTAssertFalse(decline.contains("можно взять ферзя"), decline)
        }
    }

    func testScoresAloneDescribeOutcomeForEitherSide() throws {
        let game = try PGNGame.parse("1.e4 e5 1-0")
        let variants: [(ChessSide, Int, [String], [String])] = [
            (.white, 1, ["e7e5"], ["d2d4", "d7d5"]),
            (.black, 2, ["g1f3"], ["c7c5", "g1f3"])
        ]
        let outcomes = [
            (250, 50, "ваш перевес уменьшился, но сохранился"),
            (200, 0, "ваш перевес исчез, и позиция стала примерно равной"),
            (200, -300, "ваш перевес сменился преимуществом соперника"),
            (0, -200, "соперник получил перевес"),
            (-50, -250, "перевес соперника увеличился"),
        ]
        for (side, ply, played, best) in variants {
            for (before, after, outcome) in outcomes {
                let text = try explain(game, ply: ply, played: played, best: best, after: .centipawns(after),
                                       side: side, before: .centipawns(before))
                XCTAssertTrue(text.contains(outcome), text)
                XCTAssertTrue(text.contains("Сохранённые линии не показывают конкретной причины."), text)
            }
        }
    }

    func testMateEstimatesAreAttributedToStockfishWithoutInventingACombination() throws {
        let game = try PGNGame.parse("1.e4 e5 1-0")
        let played = ["e7e5"]
        let best = ["d2d4", "d7d5"]
        let opponentMate = try explain(game, ply: 1, played: played, best: best, after: .mate(-2), side: .white)
        XCTAssertTrue(opponentMate.contains("По повторной оценке Stockfish у соперника есть мат."), opponentMate)
        let missedMate = try explain(game, ply: 1, played: played, best: best, after: .centipawns(100), side: .white,
                                     before: .mate(4))
        XCTAssertTrue(missedMate.contains("До вашего хода Stockfish видел мат в вашу пользу."), missedMate)
    }

    func testExplainsCheckingForkBeforeEitherTargetIsCaptured() throws {
        let fen = "k7/4n3/8/8/3K3R/8/P7/8 w - - 0 1"
        let text = try explain(fen: fen, move: "a3", played: ["e7f5"], best: ["h4h5"])
        XCTAssertTrue(text.contains("1…Кf5+"), text)
        XCTAssertTrue(text.contains("конь атакует короля на d4 и ладью на h4"), text)
        XCTAssertTrue(text.contains("После 1.Лh5 в альтернативной ветке этот ответ уже не атакует обе фигуры"), text)
    }

    func testExplainsForkThatTheAlternativeMakesIllegal() throws {
        let fen = "k7/4n3/8/8/3K3R/8/P7/4R3 w - - 0 1"
        let text = try explain(fen: fen, move: "a3", played: ["e7f5"], best: ["e1e7"])
        XCTAssertTrue(text.contains("После 1.Лxe7 в альтернативной ветке этот ответ невозможен"), text)
    }

    func testSameForkAndDefensibleOrPinnedAttackerDoNotExplainTheMove() throws {
        let scenarios = [
            ("k7/4n3/8/8/3K3R/8/P7/8 w - - 0 1", "a2a4"),
            ("k7/4n3/8/8/3K3R/8/P7/8 w - - 0 1", "h4h6"),
            ("k7/4n3/8/8/3K2BR/8/P7/8 w - - 0 1", "h4h5"),
            ("5k2/4n3/8/5P2/3K3R/8/P7/5R2 w - - 0 1", "h4h5")
        ]
        for (fen, best) in scenarios {
            let text = try explain(fen: fen, move: "a3", played: ["e7f5"], best: [best])
            XCTAssertTrue(text.contains("Сохранённые линии не показывают конкретной причины."), text)
        }
    }

    func testMaterialExplanationTakesPriorityOverFork() throws {
        let text = try explain(fen: "k7/4n3/8/8/3K3R/8/P7/8 w - - 0 1", move: "a3",
                               played: ["e7f5", "d4c5", "f5h4", "c5d5"],
                               best: ["h4h5", "e7f5", "d4c5", "f5g3", "c5d5"])
        XCTAssertTrue(text.contains("забирает ладью на h4 ходом 2…Кxh4"), text)
    }

    func testSupplementalEvidenceIsLabeledAndLeavesMainLineUnchanged() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "r3kb1r/1bqn1p2/ppp1p2p/8/1P1Pp3/P1NBB3/2PQ1PP1/R3R1K1 w kq - 0 17"]

        17.Bxe4 1-0
        """
        let plies = try PGNGame.parse(pgn).plies
        let ply = try XCTUnwrap(plies.first)
        var observation = AnalysisObservation(gameKey: "synthetic", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
                                              before: .centipawns(302), after: .centipawns(117),
                                              bestVariation: ["c3e4", "c6c5"], playedContinuation: ["f8d6", "e4f3"],
                                              confirmed: true, topic: nil, explanation: "")
        let old = try JSONDecoder().decode(AnalysisObservation.self, from: JSONEncoder().encode(observation))
        XCTAssertNil(old.sameReplyEvidence)
        observation.sameReplyEvidence = SameReplyEvidence(reply: "f8d6", continuation: ["e4d6", "c7d6", "e3f4"],
                                                         score: .centipawns(368))
        let saved = try JSONDecoder().decode(AnalysisObservation.self, from: JSONEncoder().encode(observation))
        let input = AnalysisReplayInput(observation: saved, plies: plies, side: .white)
        let prepared = PreparedAnalysisReplay(input: input)
        XCTAssertEqual(prepared.report?.reply?.savedFacts.first?.move.uci, "e4d6")
        XCTAssertFalse(prepared.explanation.contains("Кxd6"), prepared.explanation)
        var cursor = AnalysisReplayCursor(try XCTUnwrap(prepared.replay))
        cursor.select(.stockfish)
        XCTAssertEqual(cursor.line.steps.map(\.uci), ["c3e4", "c6c5"])
        cursor.go(to: 1)
        cursor.select(.played)
        XCTAssertEqual(cursor.step, 0)

        observation.sameReplyEvidence = SameReplyEvidence(reply: "f8d6", continuation: ["e4d6", "c7d6", "e3h8"],
                                                         score: .centipawns(368))
        XCTAssertNil(AnalysisReplay(observation: observation, plies: plies, side: .white)?.sameReply)
        let invalid = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        let invalidCursor = AnalysisReplayCursor(invalid)
        XCTAssertEqual(invalidCursor.branch, .played)

    }

    func testExplainsSharedNg4PressureAndConcreteDefenseWithoutPredictingNxf2() throws {
        let game = try PGNGame.parse("1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0")
        for tail in [[], ["e1e8"]] {
            let text = try explain(game, ply: 11, played: ["f6g4"] + tail, best: ["h2h3", "e8g8"],
                                   after: .centipawns(-90), side: .white, expectTruncated: !tail.isEmpty)
            XCTAssertTrue(text.contains("давление на f2"), text)
            XCTAssertTrue(text.contains("конь на g4"), text)
            XCTAssertTrue(text.contains("слон на c5"), text)
            XCTAssertTrue(text.contains("hxg4"), text)
            XCTAssertFalse(text.contains("Кxf2"), text)
            XCTAssertFalse(text.contains("вынужден"), text)
        }
    }

    func testRookMoveOrderExplainsPressureOnPinnedBishop() throws {
        let text = try explain(fen: "r2qkb1r/ppp3pp/2n1bp2/3p2Bn/3P4/3B1N2/PPP2PPP/RN1Q1RK1 w kq - 0 9",
                               move: "Bh4", played: ["f8e7", "f1e1", "d8d7"],
                               best: ["f1e1", "d8d6", "d3f5", "c6d8"], after: .centipawns(2))
        XCTAssertTrue(text.contains("связывает слона на e6 с королём на e8"), text)
        XCTAssertTrue(text.contains("Сf5"), text)
        XCTAssertTrue(text.contains("уже не создаёт эту связку"), text)
    }

    func testBishopCheckForcesKingDepartureAndAnotherCheck() throws {
        let text = try explain(fen: "r2qkb1r/ppp3n1/2n2p2/8/2pP2b1/3B1NPp/PP1N1P1B/R2Q1RK1 w kq - 0 17",
                               move: "Bxc4", played: ["d8d7", "f1e1", "f8e7"],
                               best: ["d3g6", "e8e7", "d1e2", "g4e6", "f1e1"], after: .centipawns(3))
        XCTAssertTrue(text.contains("17.Сg6+ вынуждает соперника ходить королём"), text)
        XCTAssertTrue(text.contains("18.Фe2+"), text)
        XCTAssertTrue(text.contains("сохраняя короля на e8"), text)
    }

    func testCheckWithBlockingOrCapturingReplyDoesNotForceKingMove() throws {
        for fen in [
            "4k3/8/3b4/8/8/8/8/K3R3 b - - 0 1",
            "4k3/r3R3/8/8/8/8/8/7K b - - 0 1",
            "4k3/8/8/8/8/8/8/K7 b - - 0 1"
        ] {
            XCTAssertFalse(try ChessPosition(fen: fen).checkForcesKingMove, fen)
        }
    }

    func testCheckBeforeKnightAttackPinsTheBlockingPiece() throws {
        let fen = "r3kb1r/ppp3n1/2nq1p2/8/2BP2b1/5NPp/PP1N1P1B/R2Q1RK1 w kq - 1 18"
        let played = ["d6e7", "f1e1", "e8c8"]
        let text = try explain(fen: fen, move: "Ne4", played: played,
                               best: ["f1e1", "c6e7", "d2e4", "d6b6"], after: .centipawns(-117))
        XCTAssertTrue(text.contains("18.Лe1+ сначала даёт шах"), text)
        XCTAssertTrue(text.contains("нападает на ферзя на d6"), text)
        XCTAssertTrue(text.contains("коня на e7 в связке с королём на e8"), text)
        XCTAssertTrue(text.contains("ферзь сразу уходит ходом 18…Фe7"), text)
        let differentAttack = try explain(fen: fen, move: "Ne4", played: played,
            best: ["f1e1", "c6e7", "c4b5"], after: .centipawns(-117))
        XCTAssertFalse(differentAttack.contains("сначала даёт шах"), differentAttack)
    }

    func testCaptureOutsideMainLineCannotReplaceAnExplanationOfTheDecision() throws {
        let plies = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "r2qkb1r/ppp3pp/2n1bp2/3p2Bn/3P4/3B1N2/PPP2PPP/RN1Q1RK1 w kq - 0 9"]

        9.Bh4 1-0
        """).plies
        let ply = try XCTUnwrap(plies.first)
        var observation = AnalysisObservation(gameKey: "synthetic", ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
            before: .centipawns(242), after: .centipawns(2),
            bestVariation: ["f1e1", "d8d6"], playedContinuation: ["f8e7", "f1e1", "d8d7"],
            confirmed: true, topic: nil, explanation: "")
        observation.sameReplyEvidence = SameReplyEvidence(reply: "f8e7",
            continuation: ["e1e6", "f6g5", "f3g5", "h5f4"], score: .centipawns(272))
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: plies, side: .white))
        let text = MoveExplanation.explain(replay, confirmed: true).text
        XCTAssertTrue(text.contains("Сохранённые линии не показывают конкретной причины"), text)
        XCTAssertFalse(text.contains("Лxe6"), text)
        XCTAssertEqual(ExplanationEngine.compareReply(in: replay)?.savedFacts.first?.move.uci, "e1e6")
        XCTAssertFalse(replay.stockfish.steps.contains { $0.uci == "e1e6" })

    }

    func testAbsolutePinRequiresOneBlockerAndACompatibleSlider() throws {
        let pinned = try ChessPosition(fen: "4k3/8/4b3/8/8/8/8/K3R3 w - - 0 1")
        let pin = try XCTUnwrap(pinned.absolutePins(by: .white).first)
        XCTAssertEqual(pin.attacker, "e1")
        XCTAssertEqual(pin.target, "e6")
        XCTAssertEqual(pin.king, "e8")
        for fen in [
            "4k3/4p3/4b3/8/8/8/8/K3R3 w - - 0 1",
            "4k3/8/4b3/8/8/8/8/K3B3 w - - 0 1",
            "k3q3/8/4b3/8/8/8/8/K3R3 w - - 0 1"
        ] {
            XCTAssertTrue(try ChessPosition(fen: fen).absolutePins(by: .white).isEmpty, fen)
        }
    }

    @MainActor
    func testReopenedSavedAnalysisCanPrepareExplanationAndBoardWithoutEngine() async throws {
        let pgn = """
        [SetUp "1"]
        [FEN "r6k/8/8/8/8/8/8/R6K w - - 0 1"]

        1.Kg1 0-1
        """
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let game = LibraryGame(connection: account, providerID: "synthetic", endedAt: date, result: .blackWin,
                               variant: "standard", timeControl: "600+0", baseSeconds: 600, incrementSeconds: 0,
                               side: .white, pgn: pgn, url: try XCTUnwrap(URL(string: "https://lichess.org/synthetic")))
        let plies = try PGNGame.parse(game.pgn).plies
        let move = try XCTUnwrap(plies.first)
        var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
                                    engineVersion: "Stockfish 19", settings: .init(), totalDecisions: 1, updatedAt: date)
        record.status = .complete
        record.analyzedDecisions = 1
        record.observations = [
            AnalysisObservation(gameKey: game.key, ply: 1, fen: move.fenBefore, fenAfter: move.fenAfter,
                                before: .centipawns(0), after: .centipawns(-500),
                                bestVariation: ["a1b1", "h8g7", "h1g2"], playedContinuation: ["a8a1", "g1h2"],
                                confirmed: true, topic: .hangingPiece, explanation: "Старый текст наблюдения")
        ]
        var snapshot = TrainingSnapshot()
        snapshot.gameLibrary.games[game.key] = game
        snapshot.analyses[game.key] = record
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        try await LocalStore(url: url).save(snapshot)

        let oldCache = directory.appendingPathComponent("explanation-cache.json")
        let oldBytes = Data("Legacy derived file".utf8)
        try oldBytes.write(to: oldCache)
        var engineRequests = 0
        let model = AppModel(storeURL: url, analysisExecutable: {
            engineRequests += 1
            throw EngineError.missing
        })
        await model.open()
        let loaded = try XCTUnwrap(model.snapshot)
        let savedGame = try XCTUnwrap(loaded.gameLibrary.games[game.key])
        let savedRecord = try XCTUnwrap(loaded.analyses[game.key])
        let saved = try XCTUnwrap(savedRecord.observations.first)
        let input = AnalysisReplayInput(observation: saved, plies: try PGNGame.parse(savedGame.pgn).plies, side: .white)
        let prepared = await PreparedAnalysisReplay.prepare(input)
        XCTAssertTrue(prepared.explanation.contains("ладью на a1"), prepared.explanation)
        let replay = try XCTUnwrap(prepared.replay)
        XCTAssertEqual(replay.played.steps.first?.uci, "h1g1")
        XCTAssertEqual(replay.stockfish.steps.first?.uci, "a1b1")
        XCTAssertEqual(savedRecord, record)
        XCTAssertTrue(savedRecord.isCurrent(for: savedGame))
        XCTAssertEqual(engineRequests, 0)
        XCTAssertEqual(try Data(contentsOf: oldCache), oldBytes)
    }

    private func explain(fen: String, move: String, played: [String], best: [String],
                         after: EngineScore = .centipawns(-200)) throws -> String {
        let side: ChessSide = fen.contains(" w ") ? .white : .black
        let game = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "\(fen)"]

        \(side == .white ? "1." : "1...")\(move) 1-0
        """)
        return try explain(game, ply: 1, played: played, best: best, after: after, side: side)
    }

    private func explain(_ game: PGNGame, ply: Int, played: [String], best: [String],
                         after: EngineScore, side: ChessSide, before: EngineScore = .centipawns(200),
                         expectTruncated: Bool = false) throws -> String {
        let move = try XCTUnwrap(game.plies.dropFirst(ply - 1).first)
        let observation = AnalysisObservation(gameKey: "test", ply: ply, fen: move.fenBefore, fenAfter: move.fenAfter,
                                              before: before, after: after, bestVariation: best,
                                              playedContinuation: played, confirmed: true, topic: nil, explanation: "")
        let replay = try XCTUnwrap(AnalysisReplay(observation: observation, plies: game.plies, side: side))
        XCTAssertEqual(replay.played.isTruncated, expectTruncated)
        XCTAssertFalse(replay.stockfish.isTruncated)
        return MoveExplanation.explain(replay, confirmed: observation.confirmed).text
    }
}
