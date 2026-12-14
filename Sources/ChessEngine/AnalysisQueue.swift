import Foundation
import ChessDomain
import ChessRules

public actor AnalysisQueue {
    private var running = false
    private var cancelled = false
    private var engine: UCIEngine?
    private var replayJob: (id: UUID, task: Task<EngineScore, Error>)?

    public init() {}

    public func cancel() async {
        let batchEngine = requestCancellation()
        await batchEngine?.stop()
    }

    package func cancelForRestore() {
        if let batchEngine = requestCancellation() {
            Task { await batchEngine.stop() }
        }
    }

    private func requestCancellation() -> UCIEngine? {
        cancelled = true
        replayJob?.task.cancel()
        return engine
    }

    public func evaluateReplay(position: ChessPosition, side: ChessSide, executableURL: URL,
                               expectedSHA256: String? = EngineDistribution.signedSHA256) async throws -> EngineScore {
        guard !running else { throw CancellationError() }
        try Task.checkCancellation()

        let previous = replayJob?.task
        previous?.cancel()
        let id = UUID()
        let task = Task(priority: .utility) {
            _ = await previous?.result
            try Task.checkCancellation()
            return try await Self.replayScore(position: position, side: side, executableURL: executableURL,
                                              expectedSHA256: expectedSHA256)
        }
        replayJob = (id, task)
        defer {
            if replayJob?.id == id { replayJob = nil }
        }

        let score = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        guard replayJob?.id == id, !running else { throw CancellationError() }
        return score
    }

    private static func replayScore(position: ChessPosition, side: ChessSide, executableURL: URL,
                                    expectedSHA256: String?) async throws -> EngineScore {
        let client = UCIEngine(executableURL: executableURL, expectedSHA256: expectedSHA256)
        var settings = EngineSettings()
        settings.threads = 1
        settings.hashMiB = 32
        settings.primaryNodes = 20_000
        settings.primaryMilliseconds = 350

        do {
            _ = try await client.start(settings: settings)
            try Task.checkCancellation()
            let evaluation = try await client.evaluate(fen: position.fen, nodes: settings.primaryNodes,
                                                       milliseconds: settings.primaryMilliseconds)
            await client.stop()
            try Task.checkCancellation()
            return position.sideToMove == side ? evaluation.score : evaluation.score.flipped
        } catch {
            await client.stop()
            throw error
        }
    }

    /// Returns records for analysis attempts in this run, skipping current completed records.
    /// Progress reports in-flight decisions, while checkpoints contain terminal records for saving.
    public func run(games: [LibraryGame], existing: [String: AnalysisRecord], executableURL: URL,
                    expectedSHA256: String? = EngineDistribution.signedSHA256,
                    settings: EngineSettings = .init(),
                    progress: @escaping @Sendable (AnalysisRecord) async -> Void = { _ in },
                    checkpoint: @escaping @Sendable (AnalysisRecord) async throws -> Void = { _ in }) async throws -> [AnalysisRecord] {
        guard !running else { throw DomainError.invalid("Очередь анализа уже работает.") }
        try settings.validate()
        running = true; cancelled = false
        defer { running = false }
        let replay = replayJob?.task
        replay?.cancel()
        _ = await replay?.result
        let pending = games.sorted(by: { ($0.endedAt, $0.key) > ($1.endedAt, $1.key) }).lazy.filter { game in
            guard let record = existing[game.key] else { return true }
            return record.status != .complete || !record.isCurrent(for: game, settings: settings)
        }.prefix(100)
        var results: [AnalysisRecord] = []
        for game in pending {
            if cancelled || Task.isCancelled { break }
            var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
                engineVersion: "", settings: settings, totalDecisions: 0)
            record.engineFingerprint = expectedSHA256
            let client = UCIEngine(executableURL: executableURL, expectedSHA256: expectedSHA256)
            engine = client
            do {
                try game.validate()
                guard game.isAnalysisEligible else {
                    throw DomainError.invalid("Локальный анализ доступен для завершённого стандартного рапида.")
                }
                let parsed = try PGNGame.parse(game.pgn)
                guard parsed.result != "*", parsed.result == game.result.rawValue, game.variant == "standard" else {
                    throw DomainError.invalid("Нет подтверждённой завершённости стандартной партии.")
                }
                record.engineVersion = try await client.start(settings: settings)
                let side: ChessSide = game.side == .white ? .white : .black
                let decisions = parsed.plies.enumerated().filter { $0.element.sideToMove == side }
                record.totalDecisions = decisions.count
                await progress(record)
                for (index, ply) in decisions {
                    try checkCancellation()
                    let first = try await client.evaluate(fen: ply.fenBefore, nodes: settings.primaryNodes, milliseconds: settings.primaryMilliseconds)
                    let played = try await client.evaluate(fen: ply.fenAfter, nodes: settings.primaryNodes, milliseconds: settings.primaryMilliseconds)
                    let before = first.score
                    let after = played.score.flipped
                    if Self.isCandidate(before: before, after: after) {
                        try checkCancellation()
                        let confirmedBefore = try await client.evaluate(fen: ply.fenBefore, nodes: settings.confirmNodes, milliseconds: settings.confirmMilliseconds)
                        let confirmedPlayed = try await client.evaluate(fen: ply.fenAfter, nodes: settings.confirmNodes, milliseconds: settings.confirmMilliseconds)
                        let confirmedAfter = confirmedPlayed.score.flipped
                        let confirmed = Self.isCandidate(before: confirmedBefore.score, after: confirmedAfter)
                        let topic = confirmed ? try MotifClassifier.classify(afterFEN: ply.fenAfter,
                            continuation: confirmedPlayed.pv, playerSide: game.side,
                            confirmedLossCP: confirmedBefore.score.loss(to: confirmedAfter)) : nil
                        let explanation: String
                        if let topic { explanation = "Подтверждённый признак: \(topic.title). Легальный вариант показывает потерю материала; причина решения игрока неизвестна." }
                        else { explanation = "Момент для самостоятельного разбора. Тематическое правило не подтверждено; человеческая причина ошибки неизвестна." }
                        record.observations.append(AnalysisObservation(gameKey: game.key, ply: index + 1,
                            fen: ply.fenBefore, fenAfter: ply.fenAfter, before: confirmedBefore.score, after: confirmedAfter,
                            bestVariation: confirmedBefore.pv, playedContinuation: confirmedPlayed.pv,
                            confirmed: confirmed, topic: topic, explanation: explanation))
                    }
                    record.analyzedDecisions += 1; record.updatedAt = Date()
                    await progress(record)
                }
                record.status = .complete
            } catch {
                record.status = (cancelled || Task.isCancelled || error is CancellationError) ? .cancelled : .failed
                record.errorMessage = record.status == .cancelled ? "Анализ отменён." : error.localizedDescription
            }
            await client.stop(); engine = nil
            record.updatedAt = Date()
            results.append(record)
            if record.status == .cancelled { try? await checkpoint(record); break }
            try await checkpoint(record)
            if record.errorMessage == EngineError.missing.localizedDescription || record.errorMessage == EngineError.integrity.localizedDescription { break }
        }
        return results
    }

    private func checkCancellation() throws {
        if cancelled || Task.isCancelled { throw CancellationError() }
    }
    private static func isCandidate(before: EngineScore, after: EngineScore) -> Bool {
        if let loss = before.loss(to: after) { return loss >= 150 }
        switch (before, after) {
        case (_, .checkmate(let winning)): return !winning
        case (.checkmate(let winning), _): return winning
        case (.mate(let first), .mate(let second)): return first > 0 && second <= 0
        case (_, .mate(let second)): return second <= 0
        case (.mate(let first), _): return first > 0
        default: return false
        }
    }
}
