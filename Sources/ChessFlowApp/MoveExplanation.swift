import ChessDomain
import ChessEngine
import ChessRules

typealias MoveExplanationLines = ExplanationComparison

extension ExplanationComparison.Issue {
    var rawValue: String {
        switch self {
        case .playedMoveUnverified: "Сыгранный ход не удалось подтвердить по записи партии."
        case .damaged: "В одном из сохранённых продолжений есть ход, который не удалось проверить."
        case .missing: "Для сравнения не хватает одного из сохранённых продолжений."
        case .identicalMove: "В сохранённом анализе Stockfish предлагает тот же ход, что и вы."
        }
    }
}

enum MoveExplanation {
    enum Message: Equatable {
        case chess(String)
        case evaluation(String)
        case limitation(String)

        var text: String {
            switch self {
            case .chess(let text), .evaluation(let text), .limitation(let text): text
            }
        }
    }

    static func explain(_ replay: AnalysisReplay?, confirmed: Bool) -> Message {
        render(replay, report: replay.map { ExplanationEngine.explain($0, confirmed: confirmed) }, confirmed: confirmed).0
    }

    static func replyText(_ evidence: ExplanationReply) -> String {
        if let pressure = evidence.pressure {
            let attackers = pressure.playedAttackers.map { "\(attackerName($0.piece.kind)) на \($0.square)" }
                .joined(separator: " и ")
            let alternativeAttackers = pressure.alternativeAttackers.map { "\(attackerName($0.piece.kind)) на \($0.square)" }
                .joined(separator: " и ")
            let target = pressure.target.square
            let pressureText = attackers == alternativeAttackers
                ? "Ответ \(evidence.playedReply.notation) создаёт давление на \(target) после обоих ходов, \(evidence.playedMove.notation) и \(evidence.bestMove.notation): \(attackers)."
                : "После \(evidence.playedMove.notation) \(evidence.playedReply.notation) на \(target) давят \(attackers). При том же ответе после \(evidence.bestMove.notation) — \(alternativeAttackers)."
            return "\(pressureText) Взятие \(pressure.defense.notation) доступно только после \(evidence.bestMove.notation)."
        }
        return ""
    }

    static func text(for tactic: ExplanationTactic, after: EngineScore?) -> String {
        switch tactic {
        case .mate(let step, let branch):
            if branch == .played {
                return "В показанном продолжении соперник ставит мат ходом \(step.notation). В показанном варианте Stockfish этого мата нет."
            }
            return "В варианте Stockfish вы ставите мат ходом \(step.notation). После вашего хода в показанном продолжении этого мата нет."
        case .material(let step, let branch, let best):
            guard let capture = step.capture else { return "" }
            let target = "\(name(of: capture.piece.kind)) на \(capture.square)"
            if branch == .played {
                return "В показанном продолжении соперник забирает \(target) ходом \(step.notation). В варианте Stockfish после \(best.notation) вы сохраняете эту фигуру."
            }
            let context: String
            switch after {
            case .centipawns(-30...30): context = " После вашего хода позиция остаётся примерно равной."
            case .centipawns(31...): context = " После вашего хода у вас остаётся преимущество."
            default: context = ""
            }
            let opening = step.position.fen == best.position.fen ? "В варианте Stockfish" : "В варианте Stockfish после \(best.notation)"
            return "\(opening) ходом \(step.notation) забираете \(target) и выигрываете материал.\(context)"
        case .fork(let played, let reply, let attacker, let first, let firstSquare,
                   let second, let secondSquare, let best, let difference):
            let contrast: String
            switch difference {
            case .bothCanBeDefended: contrast = "обе цели можно защитить одним ходом"
            case .targetEscapes: contrast = "этот ответ уже не атакует обе фигуры"
            case .replyIllegal: contrast = "этот ответ невозможен"
            }
            return "В продолжении после \(played.notation) соперник играет \(reply.notation): \(attackerName(attacker)) атакует \(name(of: first)) на \(firstSquare) и \(name(of: second)) на \(secondSquare). После \(best.notation) в альтернативной ветке \(contrast)."
        case .pin(let best, let attacker, let target, let pin, let pressure, let played, let reply, let delayed):
            return "После \(best.notation) \(attackerName(attacker)) связывает \(name(of: target)) на \(pin.target) с королём на \(pin.king), а \(pressure.notation) усиливает нападение. После вашего \(played.notation) соперник успевает сыграть \(reply.notation), и отложенный ход \(delayed.notation) уже не создаёт эту связку."
        case .kingReply(let check, let reply, let nextCheck, let played, let playedReply):
            return "Ход \(check.notation) вынуждает соперника ходить королём. После \(reply.notation) вы продолжаете атаку шахом \(nextCheck.notation). После вашего \(played.notation) соперник отвечает \(playedReply.notation), сохраняя короля на \(reply.origin)."
        case .checkBeforeAttack(let check, let block, let attack, let target, let pinned, let king, let played, let escape):
            return "Ход \(check.notation) сначала даёт шах. В сохранённом варианте соперник отвечает \(block.notation), оставляя \(name(of: pinned)) на \(block.destination) в связке с королём на \(king). Затем \(attack.notation) нападает на ферзя на \(target). После вашего немедленного \(played.notation) ферзь сразу уходит ходом \(escape.notation)."
        }
    }

    static func assessment(before: EngineScore, after: EngineScore, withEvidence: Bool = false) -> Message {
        if let outcome = numericOutcome(before: before, after: after) {
            let limitation = withEvidence ? "" : " Сохранённые линии не показывают конкретной причины."
            return .evaluation("По повторной оценке Stockfish \(outcome)\(limitation)")
        }
        switch (before, after) {
        case (_, .mate(let moves)) where moves < 0:
            return .evaluation("По повторной оценке Stockfish у соперника есть мат. Сохранённая линия не подтверждает конкретную комбинацию.")
        case (_, .mate(let moves)) where moves > 0:
            return .evaluation("По повторной оценке Stockfish у вас есть мат. Сохранённая линия не подтверждает конкретную комбинацию.")
        case (_, .checkmate(let winning)):
            return .evaluation(winning ? "Stockfish оценил позицию после вашего хода как мат в вашу пользу."
                : "Stockfish оценил позицию после вашего хода как мат в пользу соперника.")
        case (.mate(let moves), .centipawns) where moves != 0:
            let side = moves > 0 ? "в вашу пользу" : "в пользу соперника"
            return .evaluation("До вашего хода Stockfish видел мат \(side). После вашего хода движок его больше не показывает.")
        default:
            return .limitation("Сохранённые оценки не позволяют надёжно сравнить исходы.")
        }
    }

    private static func numericOutcome(before: EngineScore, after: EngineScore) -> String? {
        guard case .centipawns(let previous) = before, case .centipawns(let current) = after else { return nil }
        guard previous > current else { return "после вашего хода снижение оценки не видно." }
        switch current {
        case 31...: return "ваш перевес уменьшился, но сохранился."
        case -30...30:
            return previous > 30 ? "ваш перевес исчез, и позиция стала примерно равной."
                : "позиция осталась примерно равной."
        default:
            if previous > 30 { return "ваш перевес сменился преимуществом соперника." }
            if previous >= -30 { return "после вашего хода соперник получил перевес." }
            return "перевес соперника увеличился."
        }
    }

    static func attackerName(_ kind: ChessPieceKind) -> String {
        switch kind {
        case .pawn: "пешка"
        case .knight: "конь"
        case .bishop: "слон"
        case .rook: "ладья"
        case .queen: "ферзь"
        case .king: "король"
        }
    }

    static func name(of kind: ChessPieceKind) -> String {
        switch kind {
        case .pawn: "пешку"
        case .knight: "коня"
        case .bishop: "слона"
        case .rook: "ладью"
        case .queen: "ферзя"
        case .king: "короля"
        }
    }

}
