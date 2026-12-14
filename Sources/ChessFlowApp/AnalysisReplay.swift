import Foundation
import ChessDomain
import ChessEngine
import ChessRules

typealias AnalysisReplayInput = ExplanationInput
typealias AnalysisReplay = ExplanationReplay

struct PreparedAnalysisReplay: Sendable {
    let replay: AnalysisReplay?
    let report: ExplanationReport?
    let confirmed: Bool
    var explanation: String { sections().map(\.text).joined(separator: "\n") }

    func sections() -> [ExplanationSection] {
        MoveExplanation.sections(replay: replay, report: report, confirmed: confirmed)
    }

    init(input: AnalysisReplayInput) {
        let replay = AnalysisReplay(input: input)
        self.replay = replay
        confirmed = input.observation.confirmed
        report = replay.map { ExplanationEngine.explain($0, confirmed: input.observation.confirmed) }
    }

    static func prepare(_ input: AnalysisReplayInput) async -> Self {
        let worker = Task.detached(priority: .utility) { Self(input: input) }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

struct AnalysisReplayPreparation: Sendable {
    private(set) var generation: UUID?
    private var input: AnalysisReplayInput?
    private var result: PreparedAnalysisReplay?

    mutating func begin(_ input: AnalysisReplayInput) -> UUID {
        let generation = UUID()
        self.generation = generation
        self.input = input
        result = nil
        return generation
    }

    mutating func publish(_ result: PreparedAnalysisReplay, generation: UUID) {
        guard !Task.isCancelled, self.generation == generation else { return }
        self.result = result
    }

    func result(for input: AnalysisReplayInput?) -> PreparedAnalysisReplay? {
        guard self.input == input else { return nil }
        return result
    }
}

struct AnalysisReplayCursor {
    enum Branch: Hashable {
        case played
        case stockfish
    }

    private let replay: AnalysisReplay
    private(set) var branch: Branch
    private(set) var step = 0

    init(_ replay: AnalysisReplay) {
        self.replay = replay
        branch = replay.played.steps.isEmpty && !replay.stockfish.steps.isEmpty ? .stockfish : .played
    }

    var line: AnalysisReplay.Line { branch == .played ? replay.played : replay.stockfish }
    var lastMove: ChessPosition.ReplayStep? { step == 0 ? nil : line.steps[step - 1] }
    var position: ChessPosition { lastMove?.position ?? replay.start }
    var score: EngineScore? {
        if step == 0 { return replay.startScore }
        guard let after = replay.verifiedAfter, position.fen == after.fen else { return nil }
        return after.score
    }

    func highlightedSquares(_ evidence: ExplanationHighlight?) -> Set<String> {
        guard let evidence, evidence.location.branch == (branch == .played ? .played : .stockfish),
              evidence.location.step == step, evidence.location.rootFEN == replay.start.fen,
              evidence.location.fen == position.fen else { return [] }
        return evidence.squares
    }

    mutating func show(_ evidence: ExplanationHighlight) {
        let target = evidence.location
        let branch: Branch
        switch target.branch {
        case .played: branch = .played
        case .stockfish: branch = .stockfish
        case .conditional: return
        }
        let steps = branch == .played ? replay.played.steps : replay.stockfish.steps
        guard target.rootFEN == replay.start.fen, target.step > 0, target.step <= steps.count,
              steps[target.step - 1].position.fen == target.fen else { return }
        select(branch)
        go(to: target.step)
    }

    mutating func go(to step: Int) {
        self.step = min(max(step, 0), line.steps.count)
    }

    mutating func select(_ branch: Branch) {
        guard self.branch != branch else { return }
        self.branch = branch
        step = 0
    }
}
