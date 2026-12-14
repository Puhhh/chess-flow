import ChessDomain
import ChessRules

package struct ExplanationComparison {
    package enum Issue: Error {
        case playedMoveUnverified
        case damaged
        case missing
        case identicalMove
    }

    package let played: ArraySlice<ChessPosition.ReplayStep>
    package let best: ArraySlice<ChessPosition.ReplayStep>

    package init(replay: ExplanationReplay) throws(Issue) {
        guard replay.verifiedAfter != nil else { throw .playedMoveUnverified }
        guard !replay.played.isTruncated, !replay.stockfish.isTruncated else { throw .damaged }
        guard let playedMove = replay.played.steps.first, let bestMove = replay.stockfish.steps.first else {
            throw .missing
        }
        guard playedMove.uci != bestMove.uci else { throw .identicalMove }
        played = replay.played.steps.prefix(ExplanationEngine.maxPliesPerBranch)
        best = replay.stockfish.steps.prefix(ExplanationEngine.maxPliesPerBranch)
    }

    package var comparablePlies: Int { min(played.count, best.count) }

    // A material comparison ends at a shared move boundary, after the last known
    // exchange and its reply. Quiet suffixes are needed only to verify a live defence.
    package var materialHorizons: ClosedRange<Int>? {
        let lastPlayed = played.prefix(comparablePlies).lastIndex { $0.capture != nil || $0.promotion != nil || $0.position.isInCheck }
        let lastBest = best.prefix(comparablePlies).lastIndex { $0.capture != nil || $0.promotion != nil || $0.position.isInCheck }
        let lastEvent = max(lastPlayed ?? -1, lastBest ?? -1)
        guard lastEvent >= 0 else { return nil }
        let first = lastEvent + 2
        guard first <= comparablePlies else { return nil }
        return first...comparablePlies
    }

}

package enum ExplanationTactic: Sendable {
    package enum ForkDifference: Sendable {
        case bothCanBeDefended, targetEscapes, replyIllegal
    }
    package typealias Step = ChessPosition.ReplayStep
    case mate(step: Step, branch: ExplanationBranch)
    case material(step: Step, branch: ExplanationBranch, best: Step)
    case fork(played: Step, reply: Step, attacker: ChessPieceKind,
              first: ChessPieceKind, firstSquare: String, second: ChessPieceKind, secondSquare: String,
              best: Step, difference: ForkDifference)
    case pin(first: Step, attacker: ChessPieceKind, target: ChessPieceKind, pin: ChessPosition.AbsolutePin,
             pressure: Step, played: Step, reply: Step, delayed: Step)
    case kingReply(check: Step, reply: Step, nextCheck: Step, played: Step, playedReply: Step)
    case checkBeforeAttack(check: Step, block: Step, attack: Step, target: String, pinned: ChessPieceKind,
                           king: String, played: Step, escape: Step)
}

extension ExplanationEngine {
    static func tactic(in lines: ExplanationComparison, replay: ExplanationReplay,
                       episode: ExplanationMaterialEpisode?) -> ExplanationTactic? {
        let forkIsConsistent = episode.map {
            $0.played.changeCount == 0 || ($0.isComparable && $0.played.balance < min(0, $0.best.balance))
        } ?? true
        return mateOrMaterial(in: lines, replay: replay, episode: episode) ?? (forkIsConsistent ? fork(in: lines) : nil)
            ?? pinAndMoveOrder(in: lines, replay: replay) ?? forcedKingAttack(in: lines)
            ?? checkBeforeQueenAttack(in: lines)
    }

    private static func checkBeforeQueenAttack(in lines: ExplanationComparison) -> ExplanationTactic? {
        guard let best = lines.best.first, best.notation.hasSuffix("+"),
              let block = lines.best.dropFirst().first,
              let attack = lines.best.dropFirst(2).first,
              let played = lines.played.first, attack.uci == played.uci,
              let escape = lines.played.dropFirst().first,
              played.position.piece(at: escape.origin)?.kind == .queen,
              attack.position.piece(at: escape.origin)?.kind == .queen,
              attack.position.forkTargetsByPreviousMover(from: attack.destination).contains(escape.origin),
              let pin = block.position.absolutePins(by: attack.position.sideToMove.opposite)
                .first(where: { $0.attacker == best.destination && $0.target == block.destination }),
              let blocker = block.position.piece(at: pin.target) else { return nil }
        return .checkBeforeAttack(check: best, block: block, attack: attack,
            target: escape.origin, pinned: blocker.kind, king: pin.king, played: played, escape: escape)
    }

    private static func forcedKingAttack(in lines: ExplanationComparison) -> ExplanationTactic? {
        guard let best = lines.best.first, best.position.checkForcesKingMove,
              let kingReply = lines.best.dropFirst().first,
              best.position.piece(at: kingReply.origin)?.kind == .king,
              let followUp = lines.best.dropFirst(2).first,
              followUp.notation.hasSuffix("+"),
              let played = lines.played.first,
              !played.notation.hasSuffix("+"), !played.isCheckmate,
              let playedReply = lines.played.dropFirst().first,
              playedReply.position.piece(at: kingReply.origin)?.kind == .king else { return nil }
        return .kingReply(check: best, reply: kingReply, nextCheck: followUp, played: played, playedReply: playedReply)
    }

    private static func pinAndMoveOrder(in lines: ExplanationComparison, replay: ExplanationReplay) -> ExplanationTactic? {
        guard let best = lines.best.first, let played = lines.played.first,
              let reply = lines.played.dropFirst().first,
              let delayed = try? reply.position.replayStep(uci: best.uci) else { return nil }
        let side = replay.start.sideToMove
        let newPins = best.position.absolutePins(by: side).filter {
            !replay.start.absolutePins(by: side).contains($0)
                && !played.position.absolutePins(by: side).contains($0)
                && !delayed.position.absolutePins(by: side).contains($0)
        }
        for pin in newPins {
            guard let target = best.position.piece(at: pin.target),
                  target.kind != .pawn, let attacker = best.position.piece(at: pin.attacker),
                  let bestReply = lines.best.dropFirst().first,
                  bestReply.position.absolutePins(by: side).contains(pin),
                  let pressure = lines.best.dropFirst(2).first,
                  pressure.position.absolutePins(by: side).contains(pin),
                  pressure.destination != pin.attacker,
                  pressure.position.forkTargetsByPreviousMover(from: pressure.destination).contains(pin.target) else { continue }
            return .pin(first: best, attacker: attacker.kind, target: target.kind, pin: pin,
                pressure: pressure, played: played, reply: reply, delayed: delayed)
        }
        return nil
    }

    private static func mateOrMaterial(in lines: ExplanationComparison, replay: ExplanationReplay,
                                       episode: ExplanationMaterialEpisode?) -> ExplanationTactic? {
        let side = replay.start.sideToMove
        let playedMate = lines.played.last.flatMap { $0.isCheckmate ? $0 : nil }
        let bestMate = lines.best.last.flatMap { $0.isCheckmate ? $0 : nil }
        if playedMate != nil || bestMate != nil {
            if let bestMate, bestMate.position.sideToMove != side, playedMate?.position.sideToMove != bestMate.position.sideToMove,
               coversMate(at: lines.best.count, other: lines.played) {
                return .mate(step: bestMate, branch: .stockfish)
            }
            if let playedMate, playedMate.position.sideToMove == side, bestMate?.position.sideToMove != side,
               coversMate(at: lines.played.count, other: lines.best) {
                return .mate(step: playedMate, branch: .played)
            }
            return nil
        }

        guard let episode, episode.isComparable, episode.best.balance > episode.played.balance,
              episode.played.steps.last?.position.legalMoves.isEmpty == false,
              episode.best.steps.last?.position.legalMoves.isEmpty == false,
              let bestMove = episode.best.steps.first else { return nil }
        let played = episode.played
        let best = episode.best
        if played.balance < 0, let loss = played.distinctCapture(takenFrom: side, comparedWith: best) {
            return .material(step: loss, branch: .played, best: bestMove)
        }
        if best.balance > 0, let gain = best.distinctCapture(takenFrom: side.opposite, comparedWith: played) {
            return .material(step: gain, branch: .stockfish, best: bestMove)
        }
        return nil
    }

    static func materialEpisode(in lines: ExplanationComparison?, replay: ExplanationReplay) -> ExplanationMaterialEpisode? {
        let played = replay.played.steps.prefix(maxPliesPerBranch)
        let best = replay.stockfish.steps.prefix(maxPliesPerBranch)
        let hasMaterialChange: (ChessPosition.ReplayStep) -> Bool = { $0.capture != nil || $0.promotion != nil }
        guard played.contains(where: hasMaterialChange) || best.contains(where: hasMaterialChange) else { return nil }
        let side = replay.start.sideToMove
        let observed = ExplanationMaterialEpisode(played: .init(steps: played, side: side),
                                                    best: .init(steps: best, side: side), isComparable: false)
        // A known forcing move in the longer line prevents comparison at the shorter boundary.
        guard let lines, let horizons = lines.materialHorizons, ![played, best].contains(where: {
            $0.dropFirst(lines.comparablePlies).contains {
                hasMaterialChange($0) || $0.position.isInCheck
            }
        }) else { return observed }

        for horizon in horizons {
            guard !Task.isCancelled else { return nil }
            let actual = ExplanationMaterialEpisode.Line(steps: played.prefix(horizon), side: side)
            let alternative = ExplanationMaterialEpisode.Line(steps: best.prefix(horizon), side: side)
            if !actual.unresolved && !alternative.unresolved {
                return .init(played: actual, best: alternative, isComparable: true)
            }
        }
        return observed
    }

    private static func fork(in lines: ExplanationComparison) -> ExplanationTactic? {
        guard !Task.isCancelled,
              let playedMove = lines.played.first, let bestMove = lines.best.first,
              let reply = lines.played.dropFirst().first, !reply.isCheckmate,
              let attacker = reply.position.piece(at: reply.destination) else { return nil }
        let targets = reply.position.forkTargetsByPreviousMover(from: reply.destination)
        guard targets.count >= 2 else { return nil }

        let alternative = try? bestMove.position.replayStep(uci: reply.uci)
        let alternativeTargets = alternative?.position.forkTargetsByPreviousMover(from: reply.destination) ?? []
        for (index, first) in targets.enumerated() {
            for second in targets.dropFirst(index + 1) {
                guard let firstPiece = reply.position.piece(at: first),
                      let secondPiece = reply.position.piece(at: second),
                      !reply.position.canDefuseFork(from: reply.destination, on: [first, second]) else { continue }

                let difference: ExplanationTactic.ForkDifference
                if let alternative {
                    let otherSquares = [first, second].map {
                        correspondingSquare($0, playedMove: playedMove, bestMove: bestMove)
                    }
                    guard zip(otherSquares, [firstPiece, secondPiece]).allSatisfy({ square, piece in
                        alternative.position.piece(at: square) == piece
                    }) else { continue }
                    if otherSquares.allSatisfy(alternativeTargets.contains) {
                        guard alternative.position.canDefuseFork(from: reply.destination, on: otherSquares) else { continue }
                        difference = .bothCanBeDefended
                    } else {
                        difference = .targetEscapes
                    }
                } else {
                    difference = .replyIllegal
                }
                return .fork(played: playedMove, reply: reply, attacker: attacker.kind,
                    first: firstPiece.kind, firstSquare: first, second: secondPiece.kind, secondSquare: second,
                    best: bestMove, difference: difference)
            }
        }
        return nil
    }

    private static func correspondingSquare(_ square: String, playedMove: ChessPosition.ReplayStep,
                                            bestMove: ChessPosition.ReplayStep) -> String {
        var origin = square
        if playedMove.destination == square { origin = playedMove.origin }
        if let rook = playedMove.castlingRookMove, rook.destination == square { origin = rook.origin }
        if bestMove.origin == origin { return bestMove.destination }
        if let rook = bestMove.castlingRookMove, rook.origin == origin { return rook.destination }
        return origin
    }

    private static func coversMate(at depth: Int, other: ArraySlice<ChessPosition.ReplayStep>) -> Bool {
        other.count >= depth || other.last?.position.legalMoves.isEmpty == true
    }
}

package struct ExplanationMaterialEpisode: Sendable {
    package let played: Line
    package let best: Line
    package let isComparable: Bool
    package struct Line: Sendable {
        typealias Step = ChessPosition.ReplayStep

        package let steps: ArraySlice<ChessPosition.ReplayStep>
        let side: ChessSide
        let changeCount: Int
        private let balances: [Int]

        init(steps: ArraySlice<Step>, side: ChessSide) {
            self.steps = steps
            self.side = side
            var balances = [0]
            var balance = 0
            var changeCount = 0
            for step in steps {
                if step.capture != nil || step.promotion != nil { changeCount += 1 }
                if let capture = step.capture {
                    balance += capture.piece.kind.materialValue * (capture.piece.side == side ? -1 : 1)
                }
                if let promotion = step.promotion {
                    balance += (promotion.materialValue - ChessPieceKind.pawn.materialValue)
                        * (step.position.sideToMove == side ? -1 : 1)
                }
                balances.append(balance)
            }
            self.balances = balances
            self.changeCount = changeCount
        }

        package var balance: Int { balances[balances.count - 1] }
        package var recoveredLoss: Bool {
            zip(steps, balances).contains { step, before in
                before < min(0, balance) && step.capture?.piece.side == side.opposite
            }
        }

        package var returnedGain: Bool {
            zip(steps, balances).contains { step, before in
                before > max(0, balance) && step.capture?.piece.side == side
            }
        }

        var unresolved: Bool {
            guard let last = steps.last else { return true }
            if last.position.isInCheck { return true }
            let position = last.position
            let disadvantaged = position.sideToMove == side ? balance < 0 : balance > 0
            guard last.capture != nil || disadvantaged else { return false }
            let captures = position.legalCaptures
            return captures.contains { capture in
                (last.capture != nil && capture.capturedSquare == last.destination)
                    || (disadvantaged && capture.value >= abs(balance))
            } || (disadvantaged && position.hasMateInOne)
        }

        func distinctCapture(takenFrom victimSide: ChessSide, comparedWith other: Self)
            -> Step? {
            let direction = victimSide == side ? -1 : 1
            for (index, step) in steps.dropLast().enumerated() {
                guard let capture = step.capture, capture.piece.side == victimSide else { continue }
                var baseline = direction * balances[index]
                if index > 0 {
                    let previous = steps[index - 1]
                    // Recovering a deficit after an opposing capture can leave material unchanged.
                    if previous.capture != nil, baseline < 0 || previous.destination == capture.square {
                        baseline = max(baseline, direction * balances[index - 1])
                    }
                }
                // A later gain cannot restore the evidence for a capture whose advantage was erased.
                guard balances[(index + 2)...].allSatisfy({ direction * $0 > baseline }) else { continue }
                let origin = originalSquare(of: capture.square, before: index)
                guard other.preserves(capture.piece, from: origin) else { continue }
                return step
            }
            return nil
        }

        private func originalSquare(of square: String, before index: Int) -> String {
            var square = square
            for step in steps.prefix(index).reversed() {
                if step.destination == square {
                    square = step.origin
                } else if let rook = step.castlingRookMove, rook.destination == square {
                    square = rook.origin
                }
            }
            return square
        }

        private func preserves(_ piece: ChessPiece, from origin: String) -> Bool {
            var square = origin
            for step in steps {
                if step.capture?.square == square { return false }
                if step.origin == square {
                    square = step.destination
                } else if let rook = step.castlingRookMove, rook.origin == square {
                    square = rook.destination
                }
            }
            return steps.last?.position.piece(at: square) == piece
        }

    }
}
