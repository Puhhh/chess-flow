import XCTest
import ChessRules

final class PGNTests: XCTestCase {
    func testPresentationReplaysLegalMovesWithRussianNotation() throws {
        let position = try ChessPosition(fen: "2r1k2r/1p2npp1/pqn1p2p/3pP2P/8/N1P1PN2/PP1Q2P1/R3KR2 b Qk - 2 15")
        XCTAssertEqual(try position.displayLine(["e7f5", "g2g4"]), "15…Кf5 16.g4")
        XCTAssertThrowsError(try position.displayLine(["e7e8"]))
        let promotion = try ChessPosition(fen: "7k/P7/8/8/8/8/8/7K w - - 0 1")
        XCTAssertEqual(try promotion.displayLine(["a7a8q"]), "1.a8=Ф+")
        let castle = try ChessPosition(fen: "4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1")
        XCTAssertEqual(try castle.displayLine(["e1g1"]), "1.O-O")
    }

    func testLegalMainlineWithCommentsVariationsAndEnPassant() throws {
        let game = try PGNGame.parse("1. e4 {comment} a6 2.e5 (2. d4 d5) d5 3. exd6 $1 1-0")
        XCTAssertEqual(game.plies.map(\.uci), ["e2e4", "a7a6", "e4e5", "d7d5", "e5d6"])
        XCTAssertEqual(game.plies.last?.fenAfter, "rnbqkbnr/1pp1pppp/p2P4/8/8/8/PPPP1PPP/RNBQKBNR b KQkq - 0 3")
    }

    func testCastlingPromotionAndIllegalNotation() throws {
        let castle = try PGNGame.parse("1. e4 e5 2. Nf3 Nc6 3. Be2 Nf6 4. O-O 1/2-1/2")
        XCTAssertEqual(castle.plies.last?.uci, "e1g1")
        let promotion = try PGNGame.parse("""
        [SetUp "1"]
        [FEN "7k/P7/8/8/8/8/8/7K w - - 0 1"]

        1. a8=Q+ 1-0
        """)
        XCTAssertEqual(promotion.plies.last?.uci, "a7a8q")
        for source in ["1. e5 1-0", "1. e2e4 1-0", "1. e4+ 1-0", "1. e4 (e5 1-0", "1. e4 1-0 e5"] {
            XCTAssertThrowsError(try PGNGame.parse(source), source)
        }
    }
    func testFENRejectsCastlingThroughCheckAndPinnedEnPassant() throws {
        let castle = try ChessPosition(fen: "k4r2/8/8/8/8/8/8/4K2R w K - 0 1")
        XCTAssertFalse(castle.legalMoves.contains("e1g1"))
        let pinnedPawn = try ChessPosition(fen: "k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 2")
        XCTAssertThrowsError(try pinnedPawn.applying(uci: "e5d6"))
        XCTAssertEqual(pinnedPawn.piece(at: "e5")?.kind, .pawn)
    }

    func testHeaderCommentsAndCheckmateResultConsistency() throws {
        let game = try PGNGame.parse("""
        { Header comment }
        [Event "Synthetic"] ; comment on tags
        [Result "0-1"]

        1. f3 e5 2. g4 Qh4# 0-1
        """)
        XCTAssertEqual(game.tags["Event"], "Synthetic")
        XCTAssertEqual(game.plies.last?.san, "Qh4#")
        XCTAssertThrowsError(try PGNGame.parse("1. f3 e5 2. g4 Qh4# 1-0"))
    }
}
