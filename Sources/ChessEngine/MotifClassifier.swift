import Foundation
import ChessDomain
import ChessRules

/// Narrow geometry/material rules, applied only after the engine confirms loss twice.
public enum MotifClassifier {
    public static func classify(afterFEN: String, continuation: [String], playerSide: GameSide,
                                confirmedLossCP: Int?) throws -> TrainingTopic? {
        guard let loss = confirmedLossCP, loss >= 150, (3...256).contains(continuation.count) else { return nil }
        let side: ChessSide = playerSide == .white ? .white : .black
        let initial = try ChessPosition(fen: afterFEN)
        guard initial.sideToMove != side else { return nil }
        var positions = [initial]
        for move in continuation { positions.append(try positions.last!.applying(uci: move)) }
        guard initial.materialBalance(for: side) - positions.last!.materialBalance(for: side) >= 3 else { return nil }
        let first = continuation[0]
        let target = String(first.dropFirst(2).prefix(2))
        if continuation[2].hasPrefix(target) {
            let forked = positions[1].captureThreatsByPreviousMover(from: target).filter { square in
                guard let victim = positions[1].piece(at: square) else { return false }
                return victim.kind.materialValue >= 3
            }
            let captureTarget = String(continuation[2].dropFirst(2).prefix(2))
            if forked.count >= 2, forked.contains(captureTarget),
               let captured = positions[2].piece(at: captureTarget), captured.side == side,
               captured.kind.materialValue >= 3 { return .fork }
        }
        if let captured = initial.piece(at: target), captured.side == side, captured.kind.materialValue >= 3 {
            let defended = ChessPosition.squares.contains { square in
                guard square != target, let piece = initial.piece(at: square), piece.side == side else { return false }
                return initial.geometricallyAttacks(from: square, to: target)
            }
            if !defended { return .hangingPiece }
        }
        return nil
    }
}
