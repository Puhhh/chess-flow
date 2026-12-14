import ChessDomain
import ChessRules
import Foundation
import XCTest
@testable import ChessFlowApp

/// Fixed, synthetic input corpus. Run with CHESS_COACH_BENCHMARK=1 to emit observations
/// and per-position wall times. Labels describe permissible claims independently of the text.
final class ExplanationBenchmarkTests: XCTestCase {
    private struct Fixture {
        let id: String
        let group: String
        let pgn: String
        let ply: Int
        let played: [String]
        let best: [String]
        let allowed: String
        let forbidden: String
        var after: EngineScore = .centipawns(-90)

        init(_ id: String, _ group: String, _ pgn: String, ply: Int = 1,
             played: [String], best: [String], allowed: String, forbidden: String,
             after: EngineScore = .centipawns(-90)) {
            self.id = id
            self.group = group
            self.pgn = pgn
            self.ply = ply
            self.played = played
            self.best = best
            self.allowed = allowed
            self.forbidden = forbidden
            self.after = after
        }
    }

    private static let rook = "r6k/8/8/8/8/8/8/R6K"
    private static let fork = "k7/4n3/8/8/3K3R/8/P7/8 w - - 0 1"
    private static func game(_ fen: String, _ move: String, result: String = "1-0") -> String {
        "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(move) \(result)"
    }

    private static let fixtures: [Fixture] = [
        .init("dev-rook-white", "material", game(rook + " w - - 0 1", "1.Kg1"),
              played: ["a8a1", "g1h2"], best: ["a1b1", "h8g7", "h1g2"],
              allowed: "Rxa1+ takes the rook in the played line", forbidden: "forced win"),
        .init("control-rook-black", "material", game(rook + " b - - 0 1", "1...Kg8"),
              played: ["a1a8", "g8h7"], best: ["a8b8", "h1g2", "h8g7"],
              allowed: "Rxa8+ takes Black's rook in the played line", forbidden: "White loses the rook"),
        .init("control-exchange", "material", game("rr5k/8/8/8/8/8/8/R6K w - - 0 1", "1.Rb1"),
              played: ["h8g7", "h1g2"], best: ["a1a8", "b8a8", "h1g2"],
              allowed: "the rooks are exchanged", forbidden: "net material gain"),
        .init("control-truncated-exchange", "material", game("rr5k/8/8/8/8/8/8/R6K w - - 0 1", "1.Rb1"),
              played: ["h8g7"], best: ["a1a8"],
              allowed: "Rxa8+ takes a rook; recapture exists", forbidden: "net material gain"),
        .init("dev-checking-fork", "fork", game(fork, "1.a3"),
              played: ["e7f5"], best: ["h4h5"],
              allowed: "Nf5+ attacks the king and rook; after Rh5 the rook is outside the fork",
              forbidden: "inevitable material loss"),
        .init("control-both-forks", "fork", game(fork, "1.a3"),
              played: ["e7f5"], best: ["a2a4", "e7f5"],
              allowed: "the same geometric fork occurs in both lines", forbidden: "the recommended move avoids this fork"),
        .init("control-mate-white-loses", "terminal", "1.f3 e5 2.g4 Qh4# 0-1", ply: 3,
              played: ["d8h4"], best: ["g2g3", "d8e7"],
              allowed: "Qh4 is checkmate in the played line", forbidden: "centipawn conversion", after: .mate(-1)),
        .init("control-mate-black-wins", "terminal", "1.f3 e5 2.g4 Qe7 1-0", ply: 4,
              played: [], best: ["d8h4"],
              allowed: "Black mates with Qh4 in the alternative", forbidden: "White can mate", after: .centipawns(100)),
        .init("control-stalemate", "terminal", game("7k/5K2/4Q3/8/8/8/8/8 w - - 0 1", "1.Qg6", result: "1/2-1/2"),
              played: [], best: ["e6h6"], allowed: "Qg6 is stalemate, Qh6 is mate", forbidden: "Qg6 is mate"),
        .init("dev-ng4", "joint-pressure", "1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0", ply: 11,
              played: ["f6g4"], best: ["h2h3", "e8g8"],
              allowed: "Ng4 and Bc5 pressure f2 after either move; hxg4 is possible only after h3",
              forbidden: "Nxf2 is inevitable or impossible after Qf3 or Rf1"),
        .init("control-damaged", "provenance", "1.e4 e5 1-0",
              played: ["e7e5", "a1a8", "g1f3"], best: ["d2d4", "d7d5"],
              allowed: "e4 and e5 are verified", forbidden: "anything based on the illegal suffix"),
        .init("control-castle", "king-safety", game("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "1.O-O"),
              played: ["e8c8"], best: ["e1c1", "e8g8"],
              allowed: "both branches relocate the king and a rook", forbidden: "castling alone proves a better position"),
        .init("control-en-passant", "pawn-structure", game("7k/8/8/3pP3/8/8/8/7K w - d6 0 2", "2.exd6"),
              played: ["h8g7"], best: ["e5e6", "h8g7"],
              allowed: "the capture removes the pawn from d5", forbidden: "the pawn was captured on d6"),
        .init("control-promotion", "passed-pawn", game("7k/P7/8/8/8/8/8/7K w - - 0 1", "1.a8=N"),
              played: ["h8g7"], best: ["a7a8q", "h8g7"],
              allowed: "both moves promote; the promoted pieces differ", forbidden: "the played move loses the pawn"),
        .init("control-quiet-mobility", "development", "1.e4 e5 2.Nf3 Nc6 1-0", ply: 3,
              played: ["b8c6"], best: ["f1c4", "b8c6"],
              allowed: "different pieces develop", forbidden: "a knight or bishop move alone explains the score"),
        .init("control-king-file", "king-safety", game("5r1k/8/8/8/8/5p2/6P1/6K1 w - - 0 1", "1.gxf3"),
              played: ["f8g8", "g1f2"], best: ["g1h2", "f8g8", "h2h3"],
              allowed: "Rg8 is a check after the g-pawn leaves g2, with a king reply", forbidden: "the move forces one particular king reply"),
        .init("control-double-check", "double-check", game("4k3/8/8/8/4B3/8/8/K3R3 w - - 0 1", "1.Bb7+"),
              played: ["e8f7"], best: ["e4g6", "e8d7"],
              allowed: "Bg6+ checks with bishop and rook; Bb7+ gives a single discovered check", forbidden: "a forced mate from the checks alone"),
        .init("control-skewer", "line-attack", game("8/8/8/8/q7/k7/8/1R5K w - - 0 1", "1.Kh2"),
              played: ["a3a2", "b1b2"], best: ["b1a1", "a3b2", "a1a4", "b2b3"],
              allowed: "Ra1+ drives the king away in the line and permits Rxa4", forbidden: "every king reply loses the queen"),
        .init("control-discovered-attack", "line-attack", game("7k/8/8/8/q7/8/B7/R6K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["a2b3", "h8g7", "a1a4", "g7f6"],
              allowed: "moving the bishop opens the a-file for the rook to capture the queen in this line", forbidden: "the queen cannot escape"),
        .init("control-material-recovery", "sacrifice", game("7k/8/8/8/8/7p/rr5R/R6K w - - 0 1", "1.Kg1"),
              played: ["h8g7", "g1f1", "g7f7", "f1g1", "f7g7"], best: ["a1a2", "h8h7", "h1g1", "b2a2", "h2h3", "h7g7"],
              allowed: "the initial rook gain is erased before Rxh3 gains a pawn", forbidden: "Rxa2 alone wins a rook"),
        .init("control-fork-consequence", "fork", game("k7/4n3/8/8/3K3R/8/P7/8 w - - 0 1", "1.a3"),
              played: ["e7f5", "d4c5", "f5h4", "c5d5"], best: ["h4h5", "e7f5", "d4c5", "f5g3", "c5d5"],
              allowed: "the checking fork leads to Nxh4 in this line", forbidden: "Nxh4 is inevitable"),
        .init("control-relative-pin", "line-attack", game("7k/8/8/8/q7/n7/8/1R5K w - - 0 1", "1.Kh2"),
              played: ["a3c4"], best: ["b1a1", "a3c4", "a1a4", "h8g7"],
              allowed: "the knight can move but it opens the capture of the queen after Ra1", forbidden: "the knight is absolutely pinned"),
        .init("control-en-passant-black", "pawn-structure", game("7k/8/8/8/3Pp3/8/8/7K b - d3 0 1", "1...exd3"),
              played: ["h1g2"], best: ["e4e3", "h1g2"],
              allowed: "Black captures the white pawn from d4 en passant", forbidden: "the captured pawn stood on d3"),
        .init("control-back-rank", "back-rank", game("r5k1/5ppp/8/8/8/8/1P3PPP/6K1 w - - 0 1", "1.b3"),
              played: ["a8a1"], best: ["h2h3", "a8a1", "g1h2"],
              allowed: "Ra1 mates after b3 and Kh2 is available after h3", forbidden: "Ra1 is a forced mate after h3", after: .mate(-1)),
        .init("control-rook-entry", "rook-activity", game("7k/8/6p1/8/8/8/8/R6K w - - 0 1", "1.Kg2"),
              played: ["h8g7", "g2f3"], best: ["a1a7", "h8g8", "a7a8"],
              allowed: "the rook enters the seventh rank along the open a-file", forbidden: "entry alone proves material gain"),
        .init("control-pawn-race", "passed-pawn", game("8/4P1k1/8/8/8/8/1p4K1/8 w - - 0 1", "1.Kf3"),
              played: ["b2b1q"], best: ["e7e8q", "g7f6"],
              allowed: "the first move changes which pawn queens first in the line", forbidden: "the second pawn never promotes"),
        .init("control-endgame-reserve", "opposition", game("8/8/4k3/8/4K3/8/P7/8 w - - 0 1", "1.Kf4"),
              played: ["e6f6"], best: ["a2a3", "e6f6", "e4d5"],
              allowed: "a3 is a legal reserve move and the king enters d5 in this line", forbidden: "the initial king alignment proves zugzwang"),
        .init("control-fifty-move", "draw", game("7k/8/8/8/8/8/P7/R6K w - - 99 50", "1.Rb1"),
              played: ["h8g7"], best: ["a2a3", "h8g7"],
              allowed: "Rb1 reaches a halfmove clock of 100; a3 resets it", forbidden: "Rb1 is automatic stalemate or forced draw"),
        .init("holdout-rank", "back-rank", game("1k5r/8/8/8/8/8/PPP2P2/1K6 w - - 0 1", "1.f3"),
              played: ["h8h1"], best: ["a2a3", "h8h1", "b1a2"],
              allowed: "Rh1 is mate after f3 and Ka2 is possible after a3", forbidden: "mate after a3", after: .mate(-1)),
        .init("holdout-discovery", "line-attack", game("7k/8/3q4/8/8/8/3B4/3R2K1 w - - 0 1", "1.Kf2"),
              played: ["h8g7"], best: ["d2e3", "h8g7", "d1d6", "g7f7"],
              allowed: "Be3 opens the d-file and Rd6 takes the queen in this line", forbidden: "the queen has no alternative defence"),
        .init("holdout-ep", "pawn-structure", game("k7/8/8/4pP2/8/8/8/K7 w - e6 0 1", "1.fxe6"),
              played: ["a8b7"], best: ["f5f6", "a8b7"],
              allowed: "the e5 pawn is removed by en passant", forbidden: "the captured pawn was on e6"),
        .init("holdout-quiet", "development", game("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "1.Nf3"),
              played: ["b8c6"], best: ["b1c3", "b8c6"],
              allowed: "both branches develop a knight", forbidden: "development alone explains the score"),
        .init("holdout-rook", "rook-activity", game("k7/8/1p6/8/8/8/8/K6R w - - 0 1", "1.Ka2"),
              played: ["a8b7", "a2b3"], best: ["h1h7", "a8b8", "h7h8"],
              allowed: "the rook enters the seventh rank along its file", forbidden: "a rook invasion is unavailable after played Ka2"),
        .init("holdout-king-tempo", "opposition", game("8/8/3k4/8/3K4/8/7P/8 w - - 0 1", "1.Kc4"),
              played: ["d6c6"], best: ["h2h3", "d6c6", "d4e5"],
              allowed: "the pawn reserve lets the king reach e5 after Kc6; this move is unavailable from c4", forbidden: "all king replies are exhausted"),
        .init("matrix-defended-fork", "protected-piece", game("7k/4q3/8/R7/1P6/8/7P/4RK2 w - - 0 1", "1.h3"),
              played: ["e7e5", "f1g1", "e5a5", "b4a5"], best: ["h2h4", "e7e5", "f1g1"],
              allowed: "Qe5 points at both rooks but surrendering the queen on a5 loses material", forbidden: "the fork guarantees material"),
        .init("matrix-direct", "direct-threat", game("7k/1p6/8/8/8/8/8/R6K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["a1b1", "h8g7", "b1b7", "g7f6"],
              allowed: "Rb1 attacks b7 and Rxb7 follows the shown reply", forbidden: "Black cannot defend b7"),
        .init("matrix-direct-defence", "direct-threat", game("7k/1p6/8/8/8/8/8/R6K w - - 0 1", "1.Kh2"),
              played: ["b7b6"], best: ["a1b1", "b7b6"],
              allowed: "Black advances instead of leaving the pawn on b7", forbidden: "the saved line wins the pawn"),
        .init("matrix-double", "fork", game("7k/8/4n3/8/q7/8/B7/R6K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["a2b3", "h8g7", "a1a4", "g7f6"],
              allowed: "after Bb3 Kg7, Rxa4 and Bxe6 are distinct legal profitable captures", forbidden: "both pieces must be lost"),
        .init("matrix-absolute-pin", "line-attack", game("r2qkb1r/ppp3pp/2n1bp2/3p2Bn/3P4/3B1N2/PPP2PPP/RN1Q1RK1 w kq - 0 9", "1.Bh4"),
              played: ["f8e7", "f1e1", "d8d7"], best: ["f1e1", "d8d6", "d3f5", "c6d8"],
              allowed: "Re1 pins Be6 to Ke8 and Bf5 adds pressure", forbidden: "the bishop cannot move in any direction by rule"),
        .init("matrix-pin-along-ray", "line-attack", game("4k3/8/4r3/8/8/8/8/K2R4 w - - 0 1", "1.Kb1"),
              played: ["e6f6"], best: ["d1e1", "e6e4", "e1e4", "e8f7"],
              allowed: "after Re1 the pinned rook can remain on the e-file and move along it", forbidden: "a pinned rook cannot move at all"),
        .init("matrix-skewer-defence", "line-attack", game("8/8/8/8/q7/k7/8/1R5K w - - 0 1", "1.Kh2"),
              played: ["a3a2", "b1b2"], best: ["b1a1", "a3b3", "a1a4", "b3a4"],
              allowed: "Kb3 guards Qa4 and Kxa4 answers Rxa4", forbidden: "the line wins the queen outright"),
        .init("matrix-discovered-defence", "line-attack", game("7k/8/8/8/q7/8/B7/R6K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["a2b3", "a4a1", "h1h2"],
              allowed: "Black can capture the rook once the a-file opens", forbidden: "the rook must win the queen"),
        .init("matrix-single-check", "double-check", game("4k3/8/8/8/4B3/8/8/K3R3 w - - 0 1", "1.Bb7+"),
              played: ["e8f7"], best: ["e4d5", "e8d7"],
              allowed: "both bishop moves give one discovered rook check", forbidden: "two checkers or mate"),
        .init("matrix-overload", "overload", game("r6k/1bP5/8/8/8/8/8/R5K1 w - - 0 1", "1.c8=B"),
              played: ["h8g7"], best: ["c7c8n", "b7c8", "a1a8", "h8g7"],
              allowed: "after Bxc8, Bb7 no longer guards Ra8; after Kg7 it still does", forbidden: "Bxc8 is obligatory"),
        .init("matrix-overload-refusal", "overload", game("r6k/1bP5/8/8/8/8/8/R5K1 w - - 0 1", "1.c8=B"),
              played: ["h8g7"], best: ["c7c8n", "h8g7", "a1a8", "b7a8"],
              allowed: "Black can leave the bishop on b7 and recapture on a8", forbidden: "the defender is forced to abandon a8"),
        .init("matrix-deflection", "deflection", game("r6k/1b2N3/8/8/8/8/8/R5K1 w - - 0 1", "1.Kf2"),
              played: ["h8g7"], best: ["e7c8", "b7c8", "a1a8", "h8g7"],
              allowed: "the bishop leaves the a8 diagonal on Bxc8", forbidden: "Black is forced to take the knight"),
        .init("matrix-deflection-refusal", "deflection", game("r6k/1b2N3/8/8/8/8/8/R5K1 w - - 0 1", "1.Kf2"),
              played: ["h8g7"], best: ["e7c8", "h8g7", "a1a8", "b7a8"],
              allowed: "Kg7 keeps the bishop on the diagonal and Bxa8 recaptures", forbidden: "the bishop abandons a8 in this line"),
        .init("matrix-decoy", "decoy", game("7k/1q6/8/2P5/8/8/8/2R4K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["c5c6", "b7c6", "c1c6", "h8g7"],
              allowed: "Qxc6 puts the queen on the open c-file and permits Rxc6", forbidden: "Black must capture on c6"),
        .init("matrix-decoy-refusal", "decoy", game("7k/1q6/8/2P5/8/8/8/2R4K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["c5c6", "b7a7", "h1h2"],
              allowed: "the queen can decline Qxc6 by moving to a7", forbidden: "this line wins the queen"),
        .init("matrix-remove", "remove-defender", game("r6k/1b6/8/8/8/8/6B1/R6K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["g2b7", "h8g7", "a1a8", "g7f6"],
              allowed: "Bxb7 removes the bishop that could recapture on a8", forbidden: "no alternative defence can exist"),
        .init("matrix-remove-another", "remove-defender", game("r6k/1b6/1n6/8/8/8/6B1/R6K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["g2b7", "h8g7", "a1a8", "b6a8"],
              allowed: "Bxb7 removes one defender but Nb6 can recapture on a8", forbidden: "Bxb7 alone proves a decisive gain"),
        .init("matrix-intermediate", "move-order", game("4k3/7p/8/6p1/5B2/8/8/5R1K w - - 0 1", "1.Bxg5"),
              played: ["h7h6", "g5f4"], best: ["f1e1", "e8d7", "f4g5", "d7c6"],
              allowed: "inserting Re1 gives a different reply before Bxg5", forbidden: "the check forces Kd7 specifically"),
        .init("matrix-transposition", "move-order", game("4k3/7p/8/6p1/5B2/8/8/5R1K w - - 0 1", "1.Bxg5"),
              played: ["e8d7", "f1e1"], best: ["f1e1", "e8d7", "f4g5", "d7c6"],
              allowed: "both branches reach the same board after three plies", forbidden: "different move order alone explains the score"),
        .init("matrix-sacrifice", "sacrifice", game("7k/4N2p/5K2/7Q/8/8/8/5R2 w - - 0 1", "1.Ke5"),
              played: ["h8g7", "e5e4"], best: ["h5h7", "h8h7", "f1h1"],
              allowed: "the queen is given up, and the saved line ends with Rh1 mate", forbidden: "the player intended to sacrifice the queen"),
        .init("matrix-mate-resource", "prophylaxis", game("r5k1/5ppp/8/8/8/8/1P3PPP/6K1 w - - 0 1", "1.h3"),
              played: ["a8a1", "g1h2"], best: ["g2g3", "a8a1", "g1g2"],
              allowed: "both moves leave a legal king escape from Ra1", forbidden: "Ra1 is mate after either move"),
        .init("matrix-missed", "missed-resource", game("r6k/8/8/8/8/8/8/R6K w - - 0 1", "1.Rb1"),
              played: ["h8g7", "h1g2"], best: ["a1a8", "h8h7", "h1g2"],
              allowed: "Rxa8 wins the rook in the shown branch while Rb1 remains playable", forbidden: "Rb1 is a gross blunder", after: .centipawns(15)),
        .init("matrix-missed-return", "missed-resource", game("rr5k/8/8/8/8/8/8/R6K w - - 0 1", "1.Rb1"),
              played: ["h8g7", "h1g2"], best: ["a1a8", "b8a8", "h1g2"],
              allowed: "Rxa8 is immediately answered with Rxa8", forbidden: "Rxa8 wins a rook", after: .centipawns(15)),
        .init("matrix-opening-tempo", "development", game("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "1.a3"),
              played: ["e7e5"], best: ["g1f3", "e7e5", "f3e5"],
              allowed: "after Nf3 e5 the knight can capture e5; after a3 it cannot", forbidden: "development alone explains the score"),
        .init("matrix-center", "mobility", game("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "1.a3"),
              played: ["e7e5"], best: ["e2e4", "e7e5"],
              allowed: "e4 adds geometric control on d5 and f5", forbidden: "central control proves the causal score change"),
        .init("matrix-center-refusal", "mobility", game("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "1.Nc3"),
              played: ["e7e5"], best: ["g1f3", "e7e5"],
              allowed: "both branches mobilize a knight but no exploitation is shown", forbidden: "the space difference forces a win"),
        .init("matrix-doubled", "pawn-structure", game("7k/8/8/8/2P5/2n5/1P6/7K w - - 0 1", "1.bxc3"),
              played: ["h8g7"], best: ["h1h2", "h8g7"],
              allowed: "bxc3 captures the knight and doubles the c-pawns", forbidden: "doubled pawns alone explain the score"),
        .init("matrix-outpost", "outpost", game("7k/8/8/8/3P4/5N2/8/7K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["f3e5", "h8g7"],
              allowed: "Ne5 is supported by d4, with no enemy pawn to dislodge it", forbidden: "the outpost by itself explains the score"),
        .init("matrix-outpost-ejection", "outpost", game("7k/8/5p2/8/3P4/5N2/8/7K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["f3e5", "f6e5", "d4e5"],
              allowed: "f6 can exchange the knight on e5", forbidden: "the knight cannot be evicted"),
        .init("matrix-pawn-break", "pawn-break", game("7k/8/5p2/4P3/8/8/8/6K1 w - - 0 1", "1.Kg2"),
              played: ["h8h7"], best: ["e5f6", "h8h7", "f6f7"],
              allowed: "exf6 creates a passer that can reach f7 in the checked line", forbidden: "promotion is forced"),
        .init("matrix-pawn-break-block", "pawn-break", game("7k/8/5p2/4P3/8/8/8/6K1 w - - 0 1", "1.Kg2"),
              played: ["h8g8"], best: ["e5f6", "h8g8"],
              allowed: "Kg8 can capture the pawn if it advances f7+", forbidden: "the pawn is guaranteed to queen"),
        .init("matrix-passed-stop", "passed-pawn", game("7k/5P2/8/8/8/8/8/7K w - - 0 1", "1.Kg2"),
              played: ["h8g7", "g2f3"], best: ["f7f8q", "h8h7"],
              allowed: "the pawn queens in one line and the king reaches g7 in the other", forbidden: "the passed pawn queens in both lines"),
        .init("matrix-exchange-structure", "exchange-quality", game("7k/8/8/8/2P5/2n5/1P6/7K w - - 0 1", "1.Kh2"),
              played: ["h8g7"], best: ["b2c3", "h8g7", "h1h2"],
              allowed: "bxc3 takes a knight and leaves doubled pawns", forbidden: "the doubled pawns alone are the value of the exchange"),
        .init("matrix-king-reserve-refusal", "opposition", game("8/8/4k3/8/4K3/8/P7/8 w - - 0 1", "1.Kf4"),
              played: ["e6f6"], best: ["a2a3", "e6d6"],
              allowed: "Black can choose Kd6 instead; the proved route is absent", forbidden: "the king must answer Kf6"),
        .init("matrix-rook-block", "rook-route", game("k7/8/8/8/8/7B/8/K6R w - - 0 1", "1.Ka2"),
              played: ["a8b7"], best: ["a1b1", "a8b7"],
              allowed: "the bishop on h3 still blocks the rook on the open h-file", forbidden: "the open file supplies a rook entry"),
        .init("matrix-pawn-structure-counter", "pawn-structure", game("7k/8/8/8/2Pp4/2n5/1P6/7K w - - 0 1", "1.bxc3"),
              played: ["d4c3"], best: ["h1h2", "h8g7"],
              allowed: "bxc3 doubles the pawns temporarily, and dxc3 removes the pawn on c3",
              forbidden: "the doubled pawns persist after dxc3"),
        .init("matrix-shared-live", "joint-pressure",
              "1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0", ply: 11,
              played: ["f6g4", "d1f3", "g4f2"], best: ["h2h3", "f6g4", "h3g4"],
              allowed: "Bc5 covers f2 in both branches; Nxf2 is legal after Qf3 and hxg4 removes Ng4 after h3",
              forbidden: "Qf3 makes Nxf2 illegal or Nxf2 is inevitable"),
        .init("matrix-shared-no-defence-delta", "joint-pressure",
              "1.e4 e5 2.Nc3 Nc6 3.Nf3 Nf6 4.Nxe5 Bc5 5.Nxc6 dxc6 6.Bc4 1-0", ply: 11,
              played: ["f6g4"], best: ["d2d3", "f6g4"],
              allowed: "Ng4 and Bc5 press f2 after either move; the h2 pawn cannot take g4",
              forbidden: "d3 removes the pressure or allows hxg4"),
        .init("matrix-repetition", "draw",
              "1.Nf3 Nf6 2.Ng1 Ng8 3.Nf3 Nf6 4.Ng1 Ng8 1/2-1/2", ply: 8,
              played: [], best: ["f6g4"],
              allowed: "Ng8 restores the initial position for the third time with matching move rights",
              forbidden: "the third occurrence is automatic checkmate or forces a draw"),
    ]

    // One positive and one counterexample per row in design.md §§ 3–4.
    // These are development and matrix fixtures. The six holdout fixtures remain separate.
    private static let matrix: [(row: String, positive: String, counterexample: String)] = [
        ("material", "control-material-recovery", "control-truncated-exchange"),
        ("defence", "control-rook-black", "matrix-defended-fork"),
        ("direct-threat", "matrix-direct", "matrix-direct-defence"),
        ("fork-double-attack", "matrix-double", "control-both-forks"),
        ("pin", "matrix-absolute-pin", "matrix-pin-along-ray"),
        ("skewer", "control-skewer", "matrix-skewer-defence"),
        ("discovered-attack", "control-discovered-attack", "matrix-discovered-defence"),
        ("discovered-double-check", "control-double-check", "matrix-single-check"),
        ("overload", "matrix-overload", "matrix-overload-refusal"),
        ("deflection", "matrix-deflection", "matrix-deflection-refusal"),
        ("decoy", "matrix-decoy", "matrix-decoy-refusal"),
        ("remove-defender", "matrix-remove", "matrix-remove-another"),
        ("intermediate-move", "matrix-intermediate", "matrix-transposition"),
        ("sacrifice", "matrix-sacrifice", "control-exchange"),
        ("back-rank-threat", "control-back-rank", "matrix-mate-resource"),
        ("joint-pressure", "matrix-shared-live", "matrix-shared-no-defence-delta"),
        ("move-order", "matrix-absolute-pin", "matrix-transposition"),
        ("missed-resource", "matrix-missed", "matrix-missed-return"),
        ("king-safety", "control-king-file", "control-castle"),
        ("rook-activity", "control-rook-entry", "matrix-rook-block"),
        ("development-tempo", "matrix-opening-tempo", "control-quiet-mobility"),
        ("center-mobility-space", "matrix-center", "matrix-center-refusal"),
        ("pawn-structure", "matrix-doubled", "matrix-pawn-structure-counter"),
        ("passed-pawn", "control-pawn-race", "matrix-passed-stop"),
        ("outpost", "matrix-outpost", "matrix-outpost-ejection"),
        ("exchange-quality", "matrix-exchange-structure", "control-exchange"),
        ("prophylaxis", "control-back-rank", "matrix-mate-resource"),
        ("king-activity-opposition", "control-endgame-reserve", "matrix-king-reserve-refusal"),
        ("pawn-break", "matrix-pawn-break", "matrix-pawn-break-block"),
    ]

    func testMatrixAndHoldoutAreDisjoint() {
        let ids = Set(Self.fixtures.map(\.id))
        XCTAssertEqual(ids.count, Self.fixtures.count)
        XCTAssertEqual(ids.filter { $0.hasPrefix("holdout-") }.count, 6)
        XCTAssertEqual(Set(Self.matrix.map(\.row)).count, 29)
        for row in Self.matrix {
            XCTAssertNotEqual(row.positive, row.counterexample, row.row)
            for id in [row.positive, row.counterexample] {
                XCTAssertTrue(ids.contains(id), id)
                XCTAssertFalse(id.hasPrefix("holdout-"), id)
            }
        }
    }

    func testFixedCorpus() throws {
        let measure = ProcessInfo.processInfo.environment["CHESS_COACH_BENCHMARK"] == "1"
        let sentenceEnd = try NSRegularExpression(pattern: #"[.!?](?=\s|$)"#)
        // A consequence must survive the replies or explain a concrete resource in the shown line.
        // Merely recording a legal capture, check, castling, or geometric delta does not qualify.
        let consequences: [String: [String]] = [
            "control-rook-black": ["ладью на a8", "после 1…лb8 вы сохраняете"],
            "control-fork-consequence": ["кxh4", "после 1.лh5 вы сохраняете"],
            "control-exchange": ["ответные взятия сводят выигрыш материала на нет"],
            "control-material-recovery": ["лxh3+", "пешку на h3"],
            "control-king-file": ["открывает линию", "отвечать королём", "тот же ход соперника шаха не даёт"],
            "matrix-shared-live": ["давление на f2", "7.hxg4 доступно только"],
            "matrix-sacrifice": ["но вы ставите мат"],
            "control-stalemate": ["получается пат", "1.фh6# сразу ставит мат"],
            "control-discovered-attack": ["если соперник отвечает", "ферзя на a4", "линия всё ещё перекрыта"],
            "holdout-discovery": ["если соперник отвечает", "ферзя на d6", "линия всё ещё перекрыта"],
            "matrix-passed-stop": ["если после", "сразу взять ферзя на f8", "при немедленном"],
        ]
        let abstentions: Set<String> = [
            "control-truncated-exchange", "control-castle", "control-fifty-move", "matrix-center-refusal",
            "matrix-rook-block", "matrix-decoy-refusal", "matrix-shared-no-defence-delta", "matrix-repetition",
            "matrix-intermediate", "matrix-deflection", "matrix-outpost", "matrix-doubled",
            "matrix-discovered-defence", "matrix-direct-defence", "matrix-skewer-defence",
        ]
        XCTAssertTrue(Set(consequences.keys).union(abstentions).isSubset(of: Set(Self.fixtures.map(\.id))))
        for fixture in Self.fixtures {
            let plies = try XCTUnwrap(try? PGNGame.parse(fixture.pgn).plies, fixture.id)
            let ply = try XCTUnwrap(plies.dropFirst(fixture.ply - 1).first, fixture.id)
            let observation = AnalysisObservation(gameKey: fixture.id, ply: fixture.ply, fen: ply.fenBefore,
                fenAfter: ply.fenAfter, before: .centipawns(188), after: fixture.after,
                bestVariation: fixture.best, playedContinuation: fixture.played, confirmed: true, topic: nil, explanation: "")
            let input = AnalysisReplayInput(observation: observation, plies: plies, side: ply.sideToMove)
            let replay = try XCTUnwrap(AnalysisReplay(input: input), fixture.id)
            XCTAssertEqual(replay.played.steps.first?.uci, ply.uci, fixture.id)
            XCTAssertFalse(replay.stockfish.isTruncated, fixture.id)
            XCTAssertEqual(replay.played.isTruncated, fixture.id == "control-damaged", fixture.id)
            let prepared = PreparedAnalysisReplay(input: input)
            let summary = prepared.explanation
            XCTAssertFalse(summary.isEmpty, fixture.id)
            XCTAssertLessThanOrEqual(summary.split(whereSeparator: \.isWhitespace).count, 100, fixture.id)
            XCTAssertFalse(summary.contains("затем вы играете"), fixture.id)
            let sections = prepared.sections()
            XCTAssertLessThanOrEqual(sections.filter { $0.title == nil }.count, 1, fixture.id)
            for consequence in consequences[fixture.id] ?? [] {
                XCTAssertTrue(summary.lowercased().contains(consequence), "\(fixture.id) \(summary)")
            }
            if fixture.id == "control-stalemate" {
                XCTAssertEqual(summary.components(separatedBy: "Фh6#").count, 2, summary)
            }
            if abstentions.contains(fixture.id) {
                XCTAssertEqual(sections.map(\.title), [nil], fixture.id)
                XCTAssertEqual(summary, "По повторной оценке Stockfish ваш перевес сменился преимуществом соперника. Сохранённые линии не показывают конкретной причины.", fixture.id)
            }
            for section in sections {
                let count = sentenceEnd.numberOfMatches(in: section.text, range: NSRange(section.text.startIndex..., in: section.text))
                XCTAssertTrue((1...3).contains(count), "\(fixture.id) \(section.text)")
            }
            let sentences = summary.components(separatedBy: ". ").flatMap { $0.split(separator: "\n") }
                .map { $0.trimmingCharacters(in: .punctuationCharacters).lowercased() }
            XCTAssertEqual(Set(sentences).count, sentences.count, fixture.id)
            guard measure else { continue }
            var samples: [Double] = []
            for _ in 0..<41 {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = PreparedAnalysisReplay(input: input)
                let message = result.explanation
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                XCTAssertEqual(message, prepared.explanation, fixture.id)
                samples.append(Double(elapsed) / 1_000_000)
            }
            samples.sort()
            let output = "COACH|\(fixture.id)|\(fixture.group)|\(samples[20])|\(samples[38])|\(samples[40])|\(prepared.explanation.replacingOccurrences(of: "\n", with: " "))|\(fixture.allowed)|\(fixture.forbidden)\n"
            let timings = "COACH-TIMES|\(fixture.id)|\(samples.map { String($0) }.joined(separator: ","))\n"
            FileHandle.standardOutput.write(Data((output + timings).utf8))
        }
    }
}
