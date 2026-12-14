import ChessRules

package enum ExplanationPositionalCause: Sendable {
    case kingLine(ExplanationSupportedCause)
    case route(Route)

    package struct Route: Sendable {
        package enum Kind: Sendable, Equatable { case rookEntry, pawnBreak, kingTempo, prophylaxis }
        package let kind: Kind
        package let alternative: ChessPosition.ReplayStep
        package let reply: ChessPosition.ReplayStep
        package let effect: ChessPosition.ReplayStep
        package let location: ExplanationLocation
    }
}

extension ExplanationEngine {
    static func positionalContrast(in replay: ExplanationReplay, lines: ExplanationComparison) -> ExplanationPositionalCause? {
        guard let played = lines.played.first, let best = lines.best.first else { return nil }
        if let kingLine = kingLine(in: replay) { return .kingLine(kingLine) }

        let side = replay.start.sideToMove
        guard let reply = lines.best.dropFirst().first, let effect = lines.best.dropFirst(2).first,
              let actualReply = lines.played.dropFirst().first else { return nil }
        let location = ExplanationLocation(branch: .stockfish, rootFEN: replay.start.fen, step: 3,
            fen: effect.position.fen, moves: [best.uci, reply.uci, effect.uci], source: .savedVariation)

        let kind: ExplanationPositionalCause.Route.Kind
        if actualReply.isCheckmate, reply.uci == actualReply.uci,
           !reply.isCheckmate, reply.position.isInCheck,
           reply.position.piece(at: effect.origin)?.kind == .king {
            kind = .prophylaxis
        } else {
            // Compare the same legal opposing reply. A different principal variation
            // by itself cannot show that the named route is unavailable.
            guard actualReply.uci == reply.uci,
                  !actualReply.position.hasSameMoveRights(as: reply.position),
                  (try? actualReply.position.applying(uci: effect.uci)) == nil,
                  let mover = replay.start.piece(at: best.origin) else { return nil }
            switch mover.kind {
            case .rook:
                let seventh: Character = side == .white ? "7" : "2"
                guard best.origin.first == best.destination.first, best.destination.last == seventh,
                      best.origin.last != seventh, effect.origin == best.destination,
                      effect.capture != nil || effect.position.isInCheck,
                      let file = best.destination.first else { return nil }
                guard !ChessPosition.squares.contains(where: {
                    guard $0.first == file, let piece = replay.start.piece(at: $0) else { return false }
                    return piece.kind == .pawn && piece.side == side
                }),
                      (try? actualReply.position.applying(uci: best.uci)) == nil,
                      !effect.position.legalCaptures.contains(where: {
                          $0.capturedSquare == effect.destination && $0.value >= mover.kind.materialValue
                      }) else { return nil }
                kind = .rookEntry
            case .pawn:
                if best.capture?.piece.kind == .pawn, effect.origin == best.destination,
                   !isPassedPawn(on: best.origin, in: replay.start, side: side),
                   isPassedPawn(on: best.destination, in: best.position, side: side),
                   !effect.position.legalCaptures.contains(where: { $0.capturedSquare == effect.destination }) {
                    kind = .pawnBreak
                } else {
                    guard best.capture == nil,
                          hasEndgameMaterial(in: replay.start),
                          replay.start.piece(at: played.origin)?.kind == .king,
                          reply.position.piece(at: effect.origin)?.kind == .king,
                          replay.start.kingSquare(for: side) == effect.origin,
                          actualReply.position.piece(at: effect.destination)?.side != side,
                          let actualKing = actualReply.position.kingSquare(for: side),
                          !actualReply.position.legalMoves.contains(actualKing + effect.destination) else { return nil }
                    kind = .kingTempo
                }
            default: return nil
            }
        }
        return .route(.init(kind: kind, alternative: best, reply: reply, effect: effect, location: location))
    }

    private static func isPassedPawn(on square: String, in position: ChessPosition, side: ChessSide) -> Bool {
        guard let file = square.utf8.first, let rank = square.utf8.last else { return false }
        return !ChessPosition.squares.contains { candidate in
            guard let otherFile = candidate.utf8.first, let otherRank = candidate.utf8.last,
                  abs(Int(file) - Int(otherFile)) <= 1,
                  side == .white ? otherRank > rank : otherRank < rank else { return false }
            guard let piece = position.piece(at: candidate) else { return false }
            return piece.kind == .pawn && piece.side == side.opposite
        }
    }

    private static func hasEndgameMaterial(in position: ChessPosition) -> Bool {
        let pieces = ChessPosition.squares.compactMap { position.piece(at: $0)?.kind }
        return !pieces.contains(.queen) && pieces.filter { $0 != .pawn && $0 != .king }.count <= 4
    }
}

package struct ExplanationSupportedCause: Sendable {
    package let location: ExplanationLocation
    package let alternative: ChessPosition.ReplayStep
    package let intrusion: ChessPosition.ReplayStep
    package let shield: ExplanationPiece
    package let king: ExplanationPiece
}

extension ExplanationEngine {
    static func kingLine(in replay: ExplanationReplay) -> ExplanationSupportedCause? {
        guard let played = replay.played.steps.first, let best = replay.stockfish.steps.first,
              played.uci != best.uci, let intrusion = replay.played.steps.dropFirst().first,
              let shield = ExplanationPiece(played.origin, in: replay.start), shield.piece.kind == .pawn,
              let kingSquare = played.position.kingSquare(for: replay.start.sideToMove),
              let king = ExplanationPiece(kingSquare, in: intrusion.position),
              king.square.first == shield.square.first, played.destination.first != shield.square.first,
              abs(Int(shield.square.utf8.last ?? 0) - Int(king.square.utf8.last ?? 0)) == 1,
              best.position.piece(at: shield.square) == shield.piece,
              intrusion.destination.first == king.square.first,
              let attacker = intrusion.position.piece(at: intrusion.destination),
              attacker.kind == .rook || attacker.kind == .queen,
              intrusion.position.checkingSquares == [intrusion.destination],
              intrusion.position.checkForcesKingMove,
              let alternativeReply = try? best.position.replayStep(uci: intrusion.uci),
              !alternativeReply.position.isInCheck else { return nil }
        let location = ExplanationLocation(branch: .played, rootFEN: replay.start.fen, step: 2,
            fen: intrusion.position.fen, moves: [played.uci, intrusion.uci], source: .rules)
        return ExplanationSupportedCause(location: location, alternative: best,
            intrusion: intrusion, shield: shield, king: king)
    }
}
