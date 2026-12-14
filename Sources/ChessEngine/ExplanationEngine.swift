import ChessDomain
import ChessRules

package enum ExplanationBranch: Sendable, Hashable {
    case played
    case stockfish
    case conditional
}

package enum ExplanationSource: Sendable, Hashable {
    case game
    case savedVariation
    case savedSameReply
    case rules
    case freeSearch
    case targetedSearch
}

package struct ExplanationLocation: Sendable, Equatable {
    package let branch: ExplanationBranch
    package let rootFEN: String
    package let step: Int
    package let fen: String
    package let moves: [String]
    package let source: ExplanationSource

    package init(branch: ExplanationBranch, rootFEN: String, step: Int, fen: String, moves: [String], source: ExplanationSource) {
        self.branch = branch
        self.rootFEN = rootFEN
        self.step = step
        self.fen = fen
        self.moves = moves
        self.source = source
    }
}

package struct ExplanationPiece: Sendable, Equatable {
    package let piece: ChessPiece
    package let square: String

    init?(_ square: String, in position: ChessPosition) {
        guard let piece = position.piece(at: square) else { return nil }
        self.piece = piece
        self.square = square
    }
}

package struct ExplanationFact: Sendable {
    package enum Effect: Sendable {
        case capture(ChessPosition.ReplayStep.Capture)
        case promotion(ChessPieceKind)
        case castling
        case check
        case discoveredCheck
        case doubleCheck
        case checkmate
        case backRankMate
        case stalemate
        case repetition
        case fiftyMoveCount
    }

    package let location: ExplanationLocation
    package let move: ChessPosition.ReplayStep
    package let effect: Effect
    package let pieces: [ExplanationPiece]
}

package enum ExplanationEngine {
    package static let maxPliesPerBranch = 32

    package static func facts(in replay: ExplanationReplay) -> [ExplanationFact] {
        facts(in: replay.played.steps, branch: .played, root: replay.start, history: replay.history)
        + facts(in: replay.stockfish.steps, branch: .stockfish, root: replay.start, history: replay.history)
    }

    static func facts(in steps: [ChessPosition.ReplayStep], branch: ExplanationBranch,
                              root: ChessPosition, source: ExplanationSource = .savedVariation, history: [String] = []) -> [ExplanationFact] {
        var result: [ExplanationFact] = []
        var moves: [String] = []
        let rootFEN = root.fen
        var occurrences: [String: Int] = [:]
        for key in history { occurrences[key, default: 0] += 1 }
        occurrences[ChessPosition.repeatedPositionKey(rootFEN), default: 0] += 1
        var halfmove = root.halfmoveClock

        for step in steps.prefix(maxPliesPerBranch) {
            guard !Task.isCancelled else { break }
            moves.append(step.uci)
            var effects: [ExplanationFact.Effect] = []
            if let capture = step.capture { effects.append(.capture(capture)) }
            if let promotion = step.promotion { effects.append(.promotion(promotion)) }
            if step.castlingRookMove != nil { effects.append(.castling) }
            let checkingSquares = step.position.checkingSquares
            if step.isCheckmate {
                effects.append(.checkmate)
                if isBackRankMate(step, checkingSquares: checkingSquares) { effects.append(.backRankMate) }
            } else if checkingSquares.count > 1 {
                effects.append(.doubleCheck)
            } else if let checker = checkingSquares.first {
                let moved = checker == step.destination || checker == step.castlingRookMove?.destination
                effects.append(moved ? .check : .discoveredCheck)
            }
            else if moves.count == min(steps.count, maxPliesPerBranch), step.position.legalMoves.isEmpty {
                effects.append(.stalemate)
            }
            let fen = step.position.fen
            if !step.isCheckmate {
                let key = ChessPosition.repeatedPositionKey(fen)
                occurrences[key, default: 0] += 1
                if occurrences[key] == 3 { effects.append(.repetition) }
                if halfmove < 100 && step.position.halfmoveClock == 100 { effects.append(.fiftyMoveCount) }
            }
            halfmove = step.position.halfmoveClock
            guard !effects.isEmpty else { continue }
            let location = ExplanationLocation(branch: branch, rootFEN: rootFEN, step: moves.count,
                fen: fen, moves: moves, source: branch == .played && moves.count == 1 ? .game : source)
            let squares = [step.destination, step.castlingRookMove?.destination].compactMap { $0 }
            let participantSquares = squares + checkingSquares.filter { !squares.contains($0) }
            let pieces = participantSquares.compactMap { ExplanationPiece($0, in: step.position) }
            result += effects.map { ExplanationFact(location: location, move: step, effect: $0, pieces: pieces) }
        }
        return result
    }
    private static func isBackRankMate(_ step: ChessPosition.ReplayStep, checkingSquares: [String]) -> Bool {
        let defendingSide = step.position.sideToMove
        let rank: Character = defendingSide == .white ? "1" : "8"
        guard checkingSquares.count == 1, let checker = checkingSquares.first, checker.last == rank,
              let kind = step.position.piece(at: checker)?.kind, kind == .rook || kind == .queen,
              step.position.kingSquare(for: defendingSide)?.last == rank else { return false }
        return true
    }

}

package struct ExplanationReport: Sendable {
    package let tactic: ExplanationTactic?
    package let materialEpisode: ExplanationMaterialEpisode?
    package let reply: ExplanationReply?
    package let positionalContrast: ExplanationPositionalCause?
    package let facts: [ExplanationFact]
    package let issue: ExplanationComparison.Issue?
    package let side: ChessSide
}

extension ExplanationEngine {
    package static func explain(_ replay: ExplanationReplay, confirmed: Bool) -> ExplanationReport {
        let comparison: ExplanationComparison?
        let issue: ExplanationComparison.Issue?
        do {
            comparison = try ExplanationComparison(replay: replay)
            issue = nil
        } catch {
            comparison = nil
            issue = error
        }
        let consistent = replay.verifiedAfter.map { showsDeterioration(before: replay.startScore, after: $0.score) } ?? false
        let episode = materialEpisode(in: comparison, replay: replay)
        let tactic = confirmed && consistent ? comparison.flatMap { self.tactic(in: $0, replay: replay, episode: episode) } : nil
        let reply = tactic == nil ? compareReply(in: replay) : nil
        let facts = facts(in: replay)
        let contrast: ExplanationPositionalCause?
        if case .mate(_, .played) = tactic {
            contrast = comparison.flatMap { positionalContrast(in: replay, lines: $0) }
        } else if tactic == nil && reply?.pressure == nil {
            contrast = comparison.flatMap { positionalContrast(in: replay, lines: $0) }
        } else {
            contrast = nil
        }
        return ExplanationReport(tactic: tactic, materialEpisode: episode,
            reply: reply, positionalContrast: contrast, facts: facts, issue: issue, side: replay.start.sideToMove)
    }

    package static func showsDeterioration(before: EngineScore, after: EngineScore) -> Bool {
        if case .centipawns(let first) = before, case .centipawns(let second) = after { return first > second }
        if case .mate(0) = before { return false }
        if case .mate(0) = after { return false }
        return ExplanationScoreComparison(played: after, alternative: before, scope: .decisions).confirmsDeterioration
    }

}
