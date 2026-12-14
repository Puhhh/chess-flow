import Foundation
import XCTest
import ChessDomain
import ChessRules
@testable import ChessEngine

final class AnalysisTests: XCTestCase, @unchecked Sendable {
    func testArchivedVariantIsRejectedBeforeEngineLaunch() async throws {
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let game = LibraryGame(connection: account, providerID: "abcd1234", endedAt: .now,
            result: .whiteWin, variant: "atomic", timeControl: "180+2", baseSeconds: 180,
            incrementSeconds: 2, side: .white, pgn: "", url: URL(string: "https://lichess.org/abcd1234")!,
            speed: "blitz")
        XCTAssertNoThrow(try game.validate())
        XCTAssertFalse(game.isAnalysisEligible)
        let result = try await AnalysisQueue().run(games: [game], existing: [:], executableURL: URL(fileURLWithPath: "/no-engine"))
        XCTAssertEqual(result.first?.status, .failed)
        XCTAssertTrue(result.first?.errorMessage?.contains("стандартного рапида") == true)
    }

    func testPinnedPieceDoesNotGetCreditForAnotherPiecesCapture() throws {
        let pinned = "3k1r2/8/2n5/5R2/8/5Q2/8/3R3K b - - 0 1"
        XCTAssertNil(try MotifClassifier.classify(afterFEN: pinned, continuation: ["c6d4", "f3g2", "f8f5"],
            playerSide: .white, confirmedLossCP: 500))
    }

    func testQueueCapsWorkAndCancellationStopsNextGameWithPartialStatus() async throws {
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        func game(_ id: String, pgn: String, side: GameSide = .white) -> LibraryGame {
            LibraryGame(connection: account, providerID: id, endedAt: .now, result: .whiteWin,
                variant: "standard", timeControl: "600+0", baseSeconds: 600, incrementSeconds: 0,
                side: side, pgn: pgn, url: URL(string: "https://lichess.org/\(id)")!)
        }
        let queue = AnalysisQueue()
        let ongoing = (0..<105).map { game("game\($0)", pgn: "1. e4 *") }
        let rejected = try await queue.run(games: ongoing, existing: [:], executableURL: URL(fileURLWithPath: "/no-engine"))
        XCTAssertEqual(rejected.count, 100)
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("Prepare engine for cancellation integration") }
        var settings = EngineSettings(); settings.hashMiB = 16; settings.threads = 1
        let cancelled = try await queue.run(games: [game("one", pgn: "1. e4 e5 2. Nf3 1-0"),
                                                   game("two", pgn: "1. e4 e5 2. Nf3 1-0")],
            existing: [:], executableURL: url, settings: settings,
            progress: { record in if record.analyzedDecisions == 1 { await queue.cancel() } },
            checkpoint: { record in
                XCTAssertEqual(record.status, .cancelled)
                XCTAssertEqual(record.analyzedDecisions, 1)
            })
        XCTAssertEqual(cancelled.count, 1)
        XCTAssertEqual(cancelled.first?.status, .cancelled)
        XCTAssertEqual(cancelled.first?.analyzedDecisions, 1)
    }

    func testRealAnalysisCountsOnlyPlayerDecisionsForBothSides() async throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("Prepare engine for analysis integration") }
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let sides: [GameSide] = [.white, .black]
        var settings = EngineSettings(); settings.hashMiB = 16; settings.threads = 1
        settings.primaryNodes = 5_000; settings.primaryMilliseconds = 100
        settings.confirmNodes = 10_000; settings.confirmMilliseconds = 100
        for side in sides {
            let game = LibraryGame(connection: account, providerID: "synthetic", endedAt: .now, result: .whiteWin,
                variant: "standard", timeControl: "600+0", baseSeconds: 600, incrementSeconds: 0,
                side: side, pgn: "1. e4 e5 2. Nf3 1-0", url: URL(string: "https://lichess.org/synthetic")!)
            let result = try await AnalysisQueue().run(games: [game], existing: [:], executableURL: url, settings: settings,
                checkpoint: { record in XCTAssertEqual(record.status, .complete) })
            XCTAssertEqual(result.first?.status, .complete)
            XCTAssertEqual(result.first?.analyzedDecisions, side == .white ? 2 : 1)
            XCTAssertEqual(result.first?.totalDecisions, side == .white ? 2 : 1)
            XCTAssertTrue(result.first?.observations.allSatisfy { $0.ply % 2 == (side == .white ? 1 : 0) } ?? false)
        }
    }

    func testCompletedGamesDoNotBlockOlderPendingGame() async throws {
        let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: engine.path) else {
            throw XCTSkip("Prepare engine for analysis integration")
        }
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let now = Date()
        func game(_ number: Int) -> LibraryGame {
            LibraryGame(connection: account, providerID: "game\(number)", endedAt: now.addingTimeInterval(-Double(number)),
                result: .whiteWin, variant: "standard", timeControl: "600+0", baseSeconds: 600,
                incrementSeconds: 0, side: .white, pgn: "1. e4 1-0",
                url: URL(string: "https://lichess.org/game\(number)")!)
        }
        let completed = (0..<100).map(game)
        let pending = game(100)
        let settings = EngineSettings()
        let existing = Dictionary(uniqueKeysWithValues: completed.map { game in
            var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
                engineVersion: "Stockfish 19", settings: settings, totalDecisions: 1)
            record.status = .complete
            record.analyzedDecisions = 1
            return (game.key, record)
        })

        let queue = AnalysisQueue()
        let results = try await queue.run(games: completed + [pending], existing: existing, executableURL: engine)
        XCTAssertEqual(results.map(\.gameKey), [pending.key])
        XCTAssertEqual(results.first?.status, .complete)
        XCTAssertEqual(results.first?.analyzedDecisions, 1)
    }

    func testNarrowMotifsNeedLegalContinuationAndConfirmedMaterialLoss() throws {
        let hanging = "7k/8/8/8/1q1R4/8/8/7K b - - 0 1"
        XCTAssertEqual(try MotifClassifier.classify(afterFEN: hanging, continuation: ["b4d4", "h1h2", "d4d2", "h2h3"],
            playerSide: .white, confirmedLossCP: 300), .hangingPiece)
        XCTAssertNil(try MotifClassifier.classify(afterFEN: hanging, continuation: ["b4d4", "h1h2", "d4d2", "h2h3"],
            playerSide: .black, confirmedLossCP: 300))
        let fork = "7k/8/2n5/5R2/8/5Q2/8/7K b - - 0 1"
        XCTAssertEqual(try MotifClassifier.classify(afterFEN: fork, continuation: ["c6d4", "f3g2", "d4f5", "h1h2"],
            playerSide: .white, confirmedLossCP: 300), .fork)
        XCTAssertNil(try MotifClassifier.classify(afterFEN: fork, continuation: ["c6d4", "f3g2", "d4f5"],
            playerSide: .white, confirmedLossCP: 149))
        XCTAssertNil(try MotifClassifier.classify(afterFEN: hanging, continuation: ["b4b5"],
            playerSide: .white, confirmedLossCP: 500))
        let defended = "7k/8/8/8/1q1R4/4B3/8/7K b - - 0 1"
        XCTAssertNil(try MotifClassifier.classify(afterFEN: defended, continuation: ["b4d4", "e3d4", "h8g8"],
            playerSide: .white, confirmedLossCP: 300))
    }

    func testExistingRecordIsSkippedWithoutLaunchingEngineOrWritingEvidence() async throws {
        let engine = URL(fileURLWithPath: "/no-engine")
        let pgn = """
        [SetUp "1"]
        [FEN "r3kb1r/1bqn1p2/ppp1p2p/8/1P1Pp3/P1NBB3/2PQ1PP1/R3R1K1 w kq - 0 17"]

        17.Bxe4 1-0
        """
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let game = LibraryGame(connection: account, providerID: "synthetic", endedAt: .now, result: .whiteWin,
                               variant: "standard", timeControl: "600+0", baseSeconds: 600, incrementSeconds: 0,
                               side: .white, pgn: pgn, url: URL(string: "https://lichess.org/synthetic")!)
        let ply = try XCTUnwrap(PGNGame.parse(pgn).plies.first)
        var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
                                    engineVersion: "Stockfish 19", settings: .init(), totalDecisions: 1)
        record.status = .complete
        record.analyzedDecisions = 1
        let original = AnalysisObservation(gameKey: game.key, ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
                                           before: .centipawns(302), after: .centipawns(117),
                                           bestVariation: ["c3e4", "c6c5"], playedContinuation: ["f8d6", "e4f3"],
                                           confirmed: true, topic: nil, explanation: "")
        record.observations = [original]
        let queue = AnalysisQueue()
        let results = try await queue.run(games: [game], existing: [game.key: record], executableURL: engine,
                                         progress: { _ in XCTFail("Existing decisions were analyzed again") })
        XCTAssertTrue(results.isEmpty)
        XCTAssertNil(record.observations.first?.sameReplyEvidence)
    }

    func testSavedExplanationsDoNotBlockOlderUnanalyzedGames() async throws {
        let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/engine-stage/stockfish")
        guard FileManager.default.isExecutableFile(atPath: engine.path) else {
            throw XCTSkip("Prepare engine for analysis queue integration")
        }
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let pgn = "1.e4 e5 1-0"
        let ply = try XCTUnwrap(PGNGame.parse(pgn).plies.first)
        let now = Date()
        func game(_ number: Int) -> LibraryGame {
            LibraryGame(connection: account, providerID: "game\(number)", endedAt: now.addingTimeInterval(Double(-number)),
                        result: .whiteWin, variant: "standard", timeControl: "600+0", baseSeconds: 600,
                        incrementSeconds: 0, side: .white, pgn: pgn, url: URL(string: "https://lichess.org/game\(number)")!)
        }
        let legacy = (0..<100).map(game)
        let pending = game(100)
        let existing = Dictionary(uniqueKeysWithValues: legacy.map { game in
            var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
                                        engineVersion: "Stockfish 19", settings: .init(), totalDecisions: 1)
            record.status = .complete
            record.analyzedDecisions = 1
            record.observations = [AnalysisObservation(gameKey: game.key, ply: 1, fen: ply.fenBefore, fenAfter: ply.fenAfter,
                before: .centipawns(300), after: .centipawns(50), bestVariation: ["d2d4", "d7d5"],
                playedContinuation: ["e7e5"], confirmed: true, topic: nil, explanation: "")]
            return (game.key, record)
        })
        XCTAssertTrue(legacy.allSatisfy { existing[$0.key]?.needsSameReplyPreparation(for: $0) == true })
        let queue = AnalysisQueue()
        let result = try await queue.run(games: legacy + [pending], existing: existing, executableURL: engine,
            checkpoint: { _ in await queue.cancel() })
        XCTAssertEqual(result.map(\.gameKey), [pending.key])
        XCTAssertEqual(result.first?.status, .complete)
    }

    func testQueueRejectsOngoingBeforeEngineAndKeepsFailureIncomplete() async throws {
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let game = LibraryGame(connection: account, providerID: "abcd1234", endedAt: .now,
            result: .whiteWin, variant: "standard", timeControl: "600+0", baseSeconds: 600,
            incrementSeconds: 0, side: .white, pgn: "1. e4 *", url: URL(string: "https://lichess.org/abcd1234")!)
        let queue = AnalysisQueue()
        let result = try await queue.run(games: [game], existing: [:], executableURL: URL(fileURLWithPath: "/no-engine"))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.status, .failed)
        XCTAssertTrue(result.first?.errorMessage?.contains("заверш") == true)
        XCTAssertEqual(result.first?.analyzedDecisions, 0)
    }

    func testRecordProvenanceInvalidatesChangedInputAndSettings() throws {
        let account = try GameConnection(provider: .lichess, username: "synthetic")
        let game = LibraryGame(connection: account, providerID: "abcd1234", endedAt: .now,
            result: .whiteWin, variant: "standard", timeControl: "600+0", baseSeconds: 600,
            incrementSeconds: 0, side: .white, pgn: "1. e4 1-0", url: URL(string: "https://lichess.org/abcd1234")!)
        let record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
            engineVersion: "Stockfish 19", settings: .init(), totalDecisions: 1)
        XCTAssertTrue(record.isCurrent(for: game))
        var settings = EngineSettings(); settings.threads = 1
        XCTAssertFalse(record.isCurrent(for: game, settings: settings))
        var unsupported = record; unsupported.ruleVersion = 99
        XCTAssertFalse(unsupported.isCurrent(for: game))
    }
}
