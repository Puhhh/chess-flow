import Foundation
import CryptoKit

public struct EngineSettings: Codable, Equatable, Sendable {
    public var threads = 2
    public var hashMiB = 128
    public var primaryNodes = 100_000
    public var primaryMilliseconds = 2_000
    public var confirmNodes = 200_000
    public var confirmMilliseconds = 3_000
    public init() {}
    public func validate() throws {
        guard (1...2).contains(threads), (1...128).contains(hashMiB),
              (1...100_000).contains(primaryNodes), (1...2_000).contains(primaryMilliseconds),
              (1...200_000).contains(confirmNodes), (1...3_000).contains(confirmMilliseconds) else {
            throw DomainError.invalid("Настройки анализа превышают ограничения ресурсов.")
        }
    }
}
public enum EngineScore: Codable, Equatable, Sendable {
    case centipawns(Int), mate(Int), checkmate(winning: Bool)
    public var flipped: Self {
        switch self { case .centipawns(let cp): .centipawns(-cp); case .mate(let moves): .mate(-moves)
        case .checkmate(let winning): .checkmate(winning: !winning) }
    }
    public func loss(to other: Self) -> Int? {
        guard case .centipawns(let before) = self, case .centipawns(let after) = other,
              (-1_000_000...1_000_000).contains(before), (-1_000_000...1_000_000).contains(after) else { return nil }
        return max(0, before - after)
    }
    public func validate() throws {
        let valid: Bool
        switch self { case .centipawns(let cp): valid = (-1_000_000...1_000_000).contains(cp)
        case .mate(let moves): valid = (-1_000...1_000).contains(moves)
        case .checkmate: valid = true }
        guard valid else { throw DomainError.invalid("Оценка движка вне поддерживаемого диапазона.") }
    }
    public var display: String {
        switch self { case .centipawns(let cp): String(format: "%.2f", Double(cp) / 100)
        case .mate(let moves): "Мат: \(moves)"
        case .checkmate(let winning): winning ? "Мат в пользу игрока" : "Мат против игрока" }
    }
}
public enum AnalysisStatus: String, Codable, Sendable { case partial, complete, cancelled, failed }

public struct SameReplyEvidence: Codable, Equatable, Sendable {
    public static let maxContinuationPlies = 6
    public let reply: String
    public let continuation: [String]
    public let score: EngineScore

    public init(reply: String, continuation: [String], score: EngineScore) {
        self.reply = reply
        self.continuation = continuation
        self.score = score
    }

    fileprivate func validate() throws {
        guard (1...Self.maxContinuationPlies).contains(continuation.count),
              ([reply] + continuation).allSatisfy(Self.validMove) else {
            throw DomainError.invalid("Некорректное дополнительное продолжение анализа.")
        }
        try score.validate()
    }

    private static func validMove(_ move: String) -> Bool {
        let bytes = Array(move.utf8.prefix(6))
        guard bytes.count == 4 || bytes.count == 5 else { return false }
        return (97...104).contains(bytes[0]) && (49...56).contains(bytes[1])
            && (97...104).contains(bytes[2]) && (49...56).contains(bytes[3])
            && (bytes.count == 4 || [113, 114, 98, 110].contains(bytes[4]))
    }
}

public struct AnalysisObservation: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID = UUID()
    public var gameKey: String
    public var ply: Int
    public var fen: String
    public var fenAfter: String
    public var before: EngineScore
    public var after: EngineScore
    public var bestVariation: [String]
    public var playedContinuation: [String]
    public var confirmed: Bool
    public var topic: TrainingTopic?
    public var explanation: String
    public var sameReplyEvidence: SameReplyEvidence?
    public var lossCP: Int? { before.loss(to: after) }
    public var needsSameReplyProbe: Bool {
        guard confirmed, sameReplyEvidence == nil, !bestVariation.isEmpty,
              let reply = playedContinuation.first else { return false }
        return bestVariation.dropFirst().first != reply
    }
    public init(gameKey: String, ply: Int, fen: String, fenAfter: String, before: EngineScore,
                after: EngineScore, bestVariation: [String], playedContinuation: [String],
                confirmed: Bool, topic: TrainingTopic?, explanation: String) {
        self.gameKey = gameKey; self.ply = ply; self.fen = fen; self.fenAfter = fenAfter
        self.before = before; self.after = after; self.bestVariation = bestVariation
        self.playedContinuation = playedContinuation; self.confirmed = confirmed
        self.topic = topic; self.explanation = explanation
    }
}
public struct AnalysisRecord: Identifiable, Codable, Equatable, Sendable {
    public static let currentRuleVersion = 2
    public static let currentSameReplyVersion = 1
    public static let currentEngineSHA256 = "90e22de2eec95bedfd536d7521f29a46d9c81ae2b150b7cbe82021279bc54830"
    public var id: String { gameKey }
    public var gameKey: String
    public var inputFingerprint: String
    public var engineVersion: String
    public var engineFingerprint: String? = currentEngineSHA256
    public var settings: EngineSettings
    public var ruleVersion = currentRuleVersion
    public var sameReplyVersion: Int?
    public var updatedAt: Date
    public var status: AnalysisStatus = .partial
    public var analyzedDecisions = 0
    public var totalDecisions: Int
    public var observations: [AnalysisObservation] = []
    public var errorMessage: String?
    public init(gameKey: String, inputFingerprint: String, engineVersion: String,
                settings: EngineSettings, totalDecisions: Int, updatedAt: Date = Date()) {
        self.gameKey = gameKey; self.inputFingerprint = inputFingerprint; self.engineVersion = engineVersion
        self.settings = settings; self.totalDecisions = totalDecisions; self.updatedAt = updatedAt
    }
    public static func fingerprint(_ game: LibraryGame) -> String {
        let fields = [game.key, game.connectionGeneration.uuidString, game.username,
                      String(game.endedAt.timeIntervalSince1970), game.result.rawValue, game.variant,
                      game.timeControl, String(game.baseSeconds), String(game.incrementSeconds), game.side.rawValue, game.pgn]
        return SHA256.hash(data: Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    public func isCurrent(for game: LibraryGame, settings: EngineSettings = .init()) -> Bool {
        inputFingerprint == Self.fingerprint(game) && ruleVersion == Self.currentRuleVersion && self.settings == settings &&
            engineVersion.hasPrefix("Stockfish 19") && engineFingerprint == Self.currentEngineSHA256
    }
    public func needsSameReplyPreparation(for game: LibraryGame, settings: EngineSettings = .init()) -> Bool {
        game.isAnalysisEligible && status == .complete && isCurrent(for: game, settings: settings)
            && sameReplyVersion != Self.currentSameReplyVersion && observations.contains(where: \.needsSameReplyProbe)
    }
    public func validate() throws {
        try settings.validate()
        guard inputFingerprint.count == 64, inputFingerprint.allSatisfy(\.isHexDigit),
              (0...2_000).contains(totalDecisions), (0...totalDecisions).contains(analyzedDecisions),
              status != .complete || analyzedDecisions == totalDecisions,
              updatedAt.timeIntervalSince1970.isFinite, engineVersion.count <= 200,
              engineFingerprint.map({ $0.count == 64 && $0.allSatisfy(\.isHexDigit) }) ?? true,
              observations.allSatisfy({ $0.gameKey == gameKey && (1...4_000).contains($0.ply) &&
                  $0.fen.count <= 200 && $0.fenAfter.count <= 200 && $0.bestVariation.count <= 256 &&
                  $0.playedContinuation.count <= 256 && $0.explanation.count <= 10_000 &&
                  ($0.topic == nil || $0.confirmed) }) else { throw DomainError.invalid("Некорректное происхождение анализа.") }
        for observation in observations {
            try observation.before.validate()
            try observation.after.validate()
            try observation.sameReplyEvidence?.validate()
        }
    }
}
