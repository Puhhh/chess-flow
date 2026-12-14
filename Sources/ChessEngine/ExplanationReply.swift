import ChessRules

/// A legal comparison of the same opponent move, without transferring a saved score to another root.
package struct ExplanationReply: Sendable {
    package let playedMove: ChessPosition.ReplayStep
    package let bestMove: ChessPosition.ReplayStep
    package let playedReply: ChessPosition.ReplayStep
    package let bestReply: ChessPosition.ReplayStep
    package let pressure: Pressure?
    package let savedFacts: [ExplanationFact]

    package struct Pressure: Sendable {
        package let playedAttackers: [ExplanationPiece]
        package let alternativeAttackers: [ExplanationPiece]
        package let target: ExplanationPiece
        package let defense: ChessPosition.ReplayStep
        package let playedLocation: ExplanationLocation
    }

    init?(replay: ExplanationReplay) {
        guard let playedMove = replay.played.steps.first, let bestMove = replay.stockfish.steps.first,
              playedMove.uci != bestMove.uci, let playedReply = replay.played.steps.dropFirst().first,
              let bestReply = try? bestMove.position.replayStep(uci: playedReply.uci) else { return nil }
        self.playedMove = playedMove
        self.bestMove = bestMove
        self.playedReply = playedReply
        self.bestReply = bestReply
        let location = ExplanationLocation(branch: .played, rootFEN: replay.start.fen, step: 2,
            fen: playedReply.position.fen, moves: [playedMove.uci, playedReply.uci], source: .rules)
        pressure = Self.pressure(after: playedReply, alternative: bestReply, location: location)
        if let saved = replay.sameReply, saved.source == .savedSameReply {
            savedFacts = ExplanationEngine.facts(in: [bestMove, saved.reply] + saved.continuation,
                branch: .conditional, root: replay.start, source: saved.source).filter { $0.location.step > 2 }
        } else {
            savedFacts = []
        }
        guard pressure != nil || !savedFacts.isEmpty else { return nil }
    }

    private static func pressure(after reply: ChessPosition.ReplayStep, alternative: ChessPosition.ReplayStep,
                                 location: ExplanationLocation) -> Pressure? {
        let played = reply.position
        let other = alternative.position
        let side = played.sideToMove
        let attacker = reply.destination
        guard let defenseMove = other.legalMoves.first(where: { move in
            String(move.dropFirst(2).prefix(2)) == attacker
                && !played.canLegallyCapture(from: String(move.prefix(2)), to: attacker)
        }), let defense = try? other.replayStep(uci: defenseMove), defense.capture?.square == attacker else { return nil }

        for square in ChessPosition.squares {
            guard let target = ExplanationPiece(square, in: played), target.piece.side == side,
                  target.piece.kind != .king, other.piece(at: square) == target.piece,
                  played.geometricallyAttacks(from: attacker, to: square),
                  other.geometricallyAttacks(from: attacker, to: square) else { continue }
            let playedAttackers = attackers(of: square, in: played, by: side.opposite)
            let alternativeAttackers = attackers(of: square, in: other, by: side.opposite)
            guard playedAttackers.count >= 2, alternativeAttackers.count >= 2 else { continue }
            return Pressure(playedAttackers: playedAttackers, alternativeAttackers: alternativeAttackers,
                target: target, defense: defense, playedLocation: location)
        }
        return nil
    }

    private static func attackers(of square: String, in position: ChessPosition, by side: ChessSide) -> [ExplanationPiece] {
        ChessPosition.squares.compactMap { origin in
            guard let piece = ExplanationPiece(origin, in: position), piece.piece.side == side,
                  position.geometricallyAttacks(from: origin, to: square) else { return nil }
            return piece
        }
    }
}

extension ExplanationEngine {
    package static func compareReply(in replay: ExplanationReplay) -> ExplanationReply? {
        ExplanationReply(replay: replay)
    }
}
