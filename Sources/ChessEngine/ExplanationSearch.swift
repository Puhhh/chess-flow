import ChessDomain
import ChessRules

package struct ExplanationSearchProfile: Codable, Hashable, Sendable {
    package let nodes: Int
    package let milliseconds: Int
    package let hashMiB: Int
    package let engineFingerprint: String

    package init(settings: EngineSettings, engineFingerprint: String) {
        nodes = max(1, min(settings.confirmNodes, 60_000))
        milliseconds = max(1, min(settings.confirmMilliseconds, 500))
        hashMiB = max(1, min(settings.hashMiB, 32))
        self.engineFingerprint = engineFingerprint
    }

    var valid: Bool {
        (1...60_000).contains(nodes) && (1...500).contains(milliseconds) && (1...32).contains(hashMiB)
    }
}

package struct ExplanationSearchRequest: Codable, Hashable, Sendable {
    package enum Mode: Codable, Hashable, Sendable {
        case free
        case restricted([String])
    }
    package let fen: String
    package let mode: Mode
    package let ranks: Int
    package let profile: ExplanationSearchProfile

    package init(position: ChessPosition, mode: Mode, ranks: Int, profile: ExplanationSearchProfile) throws {
        fen = position.fen
        self.mode = mode
        self.ranks = ranks
        self.profile = profile
        _ = try verifiedRoot()
    }

    func verifiedRoot() throws -> (position: ChessPosition, legal: Set<String>) {
        guard fen.utf8.count <= 200, (1...3).contains(ranks), profile.valid,
              let position = try? ChessPosition(fen: fen), position.fen == fen else { throw EngineError.unsafeInput }
        let legal = Set(position.legalMoves)
        switch mode {
        case .free:
            guard ranks <= max(1, legal.count) else { throw EngineError.unsafeInput }
            return (position, legal)
        case .restricted(let moves):
            let allowed = Set(moves)
            guard (1...3).contains(moves.count), moves.count == allowed.count,
                  ranks <= moves.count, allowed.isSubset(of: legal) else { throw EngineError.unsafeInput }
            return (position, allowed)
        }
    }
}

package struct ExplanationSearchResult: Codable, Equatable, Sendable {
    package struct Rank: Codable, Equatable, Sendable {
        package let score: EngineScore
        package let moves: [String]
    }
    package enum Terminal: String, Codable, Sendable { case checkmate, stalemate }
    package let request: ExplanationSearchRequest
    package let depth: Int?
    package let ranks: [Rank]
    package let nodes: Int?
    package let terminal: Terminal?

    package func validated() -> Bool {
        guard let (position, legal) = try? request.verifiedRoot() else { return false }
        if let terminal {
            return legal.isEmpty && depth == nil && ranks.isEmpty && nodes == nil
                && (terminal == .checkmate) == position.isInCheck
        }
        guard let depth, (1...256).contains(depth), nodes.map({ $0 >= 0 }) ?? true,
              ranks.count == request.ranks, Set(ranks.compactMap { $0.moves.first }).count == ranks.count else { return false }
        return ranks.allSatisfy { rank in
            guard let first = rank.moves.first, legal.contains(first), rank.moves.count <= 256 else { return false }
            switch rank.score {
            case .centipawns(let cp): guard (-1_000_000...1_000_000).contains(cp) else { return false }
            case .mate(let moves): guard (-1000...1000).contains(moves), moves != 0 else { return false }
            case .checkmate: return false
            }
            return rank.moves.reduce(Optional(position)) { current, move in try? current?.applying(uci: move) } != nil
        }
    }
}

struct RankedUCIIterations {
    private var pending: (depth: Int, ranks: [Int: ExplanationSearchResult.Rank], nodes: Int?)?
    private(set) var latest: ExplanationSearchResult?

    mutating func receive(_ line: String, request: ExplanationSearchRequest) {
        let tokens = line.split(whereSeparator: \.isWhitespace)
        guard tokens.first == "info", tokens.dropFirst().first != "string",
              tokens.contains("score") || tokens.contains("pv") else { return }
        func value(after key: String) -> Substring? {
            guard let i = tokens.firstIndex(of: Substring(key)), i + 1 < tokens.count else { return nil }
            return tokens[i + 1]
        }
        let fields: [Substring] = ["depth", "multipv", "score", "pv", "nodes"]
        guard fields.allSatisfy({ field in tokens.count(where: { $0 == field }) <= 1 }),
              let rawDepth = value(after: "depth"), let depth = Int(rawDepth), (1...256).contains(depth),
              let rawRank = value(after: "multipv"), let rank = Int(rawRank), (1...request.ranks).contains(rank),
              let info = UCIInfo.exact(tokens), !info.pv.isEmpty else {
            pending = nil
            return
        }
        let nodes = value(after: "nodes").flatMap { Int($0) }.flatMap { $0 >= 0 ? $0 : nil }
        if rank == 1 { pending = (depth, [:], nodes) }
        guard var iteration = pending, iteration.depth == depth, iteration.ranks[rank] == nil,
              !iteration.ranks.values.contains(where: { $0.moves.first == info.pv.first }) else {
            pending = nil
            return
        }
        iteration.ranks[rank] = .init(score: info.score, moves: info.pv)
        iteration.nodes = max(iteration.nodes ?? 0, nodes ?? 0) > 0 ? max(iteration.nodes ?? 0, nodes ?? 0) : nil
        if iteration.ranks.count == request.ranks {
            let result = ExplanationSearchResult(request: request, depth: depth,
                ranks: (1...request.ranks).compactMap { iteration.ranks[$0] }, nodes: iteration.nodes, terminal: nil)
            if depth >= (latest?.depth ?? 0), result.validated() { latest = result }
            pending = nil
        } else {
            pending = iteration
        }
    }
}

package struct ExplanationScoreComparison: Sendable, Equatable {
    package enum Scope: Sendable, Equatable { case decisions, sameReply(String) }
    package let played: EngineScore
    package let alternative: EngineScore
    package let scope: Scope

    package init(played: EngineScore, alternative: EngineScore, scope: Scope) {
        self.played = played
        self.alternative = alternative
        self.scope = scope
    }

    package var confirmsDeterioration: Bool {
        switch (alternative, played) {
        case (.centipawns, .centipawns): (alternative.loss(to: played) ?? 0) >= 150
        case (.mate(let best), .mate(let actual)) where best > 0 && actual > 0: best < actual
        case (.mate(let best), .mate(let actual)) where best < 0 && actual < 0: best < actual
        default: outcome(alternative) > outcome(played)
        }
    }

    private func outcome(_ score: EngineScore) -> Int {
        switch score {
        case .centipawns: 0
        case .mate(let moves): moves.signum()
        case .checkmate(let winning): winning ? 1 : -1
        }
    }

    package static func pair(_ played: ExplanationSearchResult, _ alternative: ExplanationSearchResult,
                             side: ChessSide) -> Self? {
        guard played.request.fen != alternative.request.fen, played.depth == alternative.depth,
              played.depth != nil, played.request.profile == alternative.request.profile,
              played.request.ranks == alternative.request.ranks, played.validated(), alternative.validated(),
              let actual = played.ranks.first, let best = alternative.ranks.first,
              let actualRoot = try? played.request.verifiedRoot().position,
              let bestRoot = try? alternative.request.verifiedRoot().position,
              actualRoot.sideToMove == bestRoot.sideToMove else { return nil }
        let scope: Scope
        switch (played.request.mode, alternative.request.mode) {
        case (.free, .free): scope = .decisions
        case (.restricted(let first), .restricted(let second)) where first.count == 1 && first == second:
            scope = .sameReply(first[0])
        default: return nil
        }
        let flip = actualRoot.sideToMove != side
        return Self(played: flip ? actual.score.flipped : actual.score,
            alternative: flip ? best.score.flipped : best.score, scope: scope)
    }
}
