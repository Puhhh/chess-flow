import Foundation
import ChessDomain
import ChessRules

package struct ExplanationInput: Equatable, Sendable {
    package let observation: AnalysisObservation
    package let side: ChessSide
    package let verifiedMove: String?
    let history: [String]

    package init(observation: AnalysisObservation, plies: [PGNPly], side: ChessSide) {
        self.observation = observation
        self.side = side
        verifiedMove = ExplanationReplay.verifiedPlayedMove(observation, plies: plies, side: side)
        if verifiedMove != nil {
            history = plies.prefix(observation.ply - 1).suffix(150).map {
                ChessPosition.repeatedPositionKey($0.fenBefore)
            }
        } else {
            history = []
        }
    }
}

package struct ExplanationReplay: Sendable {
    package struct Line: Sendable {
        package var steps: [ChessPosition.ReplayStep] = []
        package var isTruncated = false
    }

    package let start: ChessPosition
    package let played: Line
    package let stockfish: Line
    package let startScore: EngineScore
    let history: [String]
    package let verifiedAfter: (fen: String, score: EngineScore)?
    package let sameReply: (reply: ChessPosition.ReplayStep, continuation: [ChessPosition.ReplayStep], score: EngineScore, source: ExplanationSource)?

    package init?(observation: AnalysisObservation, plies: [PGNPly], side: ChessSide) {
        self.init(input: ExplanationInput(observation: observation, plies: plies, side: side))
    }

    package init?(input: ExplanationInput) {
        let observation = input.observation
        guard !Task.isCancelled, let start = try? ChessPosition(fen: observation.fen),
              start.sideToMove == input.side else { return nil }
        self.start = start
        startScore = observation.before
        history = input.history

        if let move = input.verifiedMove,
           let first = try? start.replayStep(uci: move),
           first.position.fen == observation.fenAfter {
            verifiedAfter = (observation.fenAfter, observation.after)
            played = Self.line(from: first.position, moves: observation.playedContinuation, first: first)
        } else {
            verifiedAfter = nil
            played = Line()
        }
        stockfish = Self.line(from: start, moves: observation.bestVariation)
        sameReply = Self.sameReply(played: played, stockfish: stockfish, observation: observation)
    }

    private static func sameReply(played: Line, stockfish: Line, observation: AnalysisObservation)
        -> (reply: ChessPosition.ReplayStep, continuation: [ChessPosition.ReplayStep], score: EngineScore, source: ExplanationSource)? {
        guard observation.confirmed,
              let best = stockfish.steps.first, let reply = played.steps.dropFirst().first else { return nil }
        if let shared = stockfish.steps.dropFirst().first, shared.uci == reply.uci {
            return (shared, Array(stockfish.steps.dropFirst(2).prefix(SameReplyEvidence.maxContinuationPlies)), observation.before, .savedVariation)
        }
        guard let evidence = observation.sameReplyEvidence, evidence.reply == reply.uci,
              (1...SameReplyEvidence.maxContinuationPlies).contains(evidence.continuation.count),
              let shared = try? best.position.replayStep(uci: reply.uci) else { return nil }
        let continuation = line(from: shared.position, moves: evidence.continuation)
        guard !continuation.isTruncated else { return nil }
        return (shared, continuation.steps, evidence.score, .savedSameReply)
    }

    package static func verifiedPlayedMove(_ observation: AnalysisObservation, plies: [PGNPly],
                                   side: ChessSide) -> String? {
        guard observation.ply > 0, observation.ply <= plies.count else { return nil }
        let ply = plies[observation.ply - 1]
        guard ply.sideToMove == side, ply.fenBefore == observation.fen,
              ply.fenAfter == observation.fenAfter else { return nil }
        return ply.uci
    }

    static func line(from start: ChessPosition, moves: [String],
                             first: ChessPosition.ReplayStep? = nil) -> Line {
        let maxSavedMoves = 256
        var line = Line(steps: first.map { [$0] } ?? [], isTruncated: moves.count > maxSavedMoves)
        var position = start
        for move in moves.prefix(maxSavedMoves) {
            guard !Task.isCancelled, let step = try? position.replayStep(uci: move) else {
                line.isTruncated = true
                break
            }
            line.steps.append(step)
            position = step.position
        }
        return line
    }
}
