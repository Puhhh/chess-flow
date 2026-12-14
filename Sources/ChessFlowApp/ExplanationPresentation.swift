import ChessDomain
import ChessEngine
import ChessRules

struct ExplanationHighlight: Equatable, Sendable {
    let location: ExplanationLocation
    let squares: Set<String>
}

struct ExplanationSection: Equatable, Sendable {
    let title: String?
    let text: String
    var highlight: ExplanationHighlight? = nil
}

extension MoveExplanation {
    static func sections(replay: AnalysisReplay?, report: ExplanationReport?, confirmed: Bool) -> [ExplanationSection] {
        let (message, highlight) = render(replay, report: report, confirmed: confirmed)
        return [.init(title: nil, text: message.text, highlight: highlight)]
    }

    static func render(_ replay: AnalysisReplay?, report: ExplanationReport?, confirmed: Bool) -> (Message, ExplanationHighlight?) {
        guard let replay, let report else {
            return (.limitation("Не удалось восстановить исходную позицию разбора."), nil)
        }
        if let issue = report.issue {
            if issue == .damaged, confirmed, let reply = report.reply, let pressure = reply.pressure {
                return (.limitation("\(issue.rawValue) \(replyText(reply))"), pressureHighlight(pressure))
            }
            return (.limitation(issue.rawValue), nil)
        }
        guard confirmed else {
            return (.evaluation("Повторный анализ Stockfish не подтвердил значимого ухудшения после вашего хода."), nil)
        }

        if let tactic = report.tactic {
            let detail = text(for: tactic, after: replay.verifiedAfter?.score)
            switch tactic {
            case .mate(let step, let branch):
                let mark = highlight(step, branch: branch, in: replay)
                return (.chess(mateText(detail, at: step, branch: branch, in: replay, report: report)), mark)
            case .material(let step, let branch, _):
                let coversPartOfLoss = branch == .played && report.materialEpisode?.played.recoveredLoss == true
                let summary = coversPartOfLoss ? "\(detail) Ответное взятие покрывает лишь часть потерь." : detail
                return (.chess(summary), highlight(step, branch: branch, in: replay))
            case .fork(_, let reply, _, _, let first, _, let second, _, _):
                return (.chess(detail), highlight(reply, branch: .played, in: replay, squares: [reply.destination, first, second]))
            default:
                return (.chess(detail), nil)
            }
        }

        guard let after = replay.verifiedAfter?.score else {
            return (.limitation(MoveExplanationLines.Issue.playedMoveUnverified.rawValue), nil)
        }
        let evaluation = assessment(before: replay.startScore, after: after)
        guard ExplanationEngine.showsDeterioration(before: replay.startScore, after: after) else { return (evaluation, nil) }

        let outcome = assessment(before: replay.startScore, after: after, withEvidence: true).text

        if let episode = report.materialEpisode,
           !episode.isComparable, episode.played.balance < 0, episode.played.recoveredLoss,
           let loss = episode.played.steps.filter({ $0.capture?.piece.side == report.side })
            .max(by: { ($0.capture?.piece.kind.materialValue ?? 0) < ($1.capture?.piece.kind.materialValue ?? 0) }),
           let capture = loss.capture {
            let underCheck = episode.played.steps.last.map {
                $0.position.isInCheck && $0.position.sideToMove == report.side
            } ?? false
            let counterplay = underCheck
                ? "Ответное взятие покрывает лишь часть потерь, а на последний шах приходится отвечать."
                : "Ответное взятие покрывает лишь часть потерь."
            let detail = "В показанной линии соперник забирает \(name(of: capture.piece.kind)) ходом \(loss.notation). \(counterplay)"
            return (.evaluation("\(detail) \(outcome)"), highlight(loss, branch: .played, in: replay))
        }

        if let cause = report.positionalContrast {
            let (detail, mark) = positionalText(cause)
            return (.evaluation("\(detail) \(outcome)"), mark)
        }
        if let reply = report.reply, let pressure = reply.pressure {
            return (.evaluation("\(replyText(reply)) \(outcome)"), pressureHighlight(pressure))
        }
        if let episode = report.materialEpisode, episode.isComparable,
           episode.played.balance == 0, episode.best.balance == 0, episode.best.returnedGain {
            return (.evaluation("\(evaluation.text) В показанной линии Stockfish ответные взятия сводят выигрыш материала на нет."), nil)
        }
        if let contrast = immediateContrast(in: replay) {
            return (.chess(contrast), nil)
        }
        return (evaluation, nil)
    }

    // Both roots have already passed ExplanationComparison. Check only one concrete resource
    // against the other line, without treating that line as a prediction of the opponent's choice.
    private static func immediateContrast(in replay: AnalysisReplay) -> String? {
        guard let played = replay.played.steps.first, let best = replay.stockfish.steps.first,
              let reply = replay.played.steps.dropFirst().first else { return nil }
        if reply.isCheckmate, let alternative = try? best.position.replayStep(uci: reply.uci),
           !alternative.isCheckmate {
            let difference = alternative.position.isInCheck ? "не ставит мат" : "не даёт шаха"
            return "В показанной линии после \(played.notation) соперник ставит мат ходом \(reply.notation). После \(best.notation) тот же ход соперника \(difference)."
        }

        if let promotion = best.promotion, best.capture == nil,
           let delayed = try? reply.position.replayStep(uci: best.uci),
           delayed.position.legalCaptures.contains(where: { $0.capturedSquare == delayed.destination }),
           !best.position.legalMoves.isEmpty,
           !best.position.legalCaptures.contains(where: { $0.capturedSquare == best.destination }) {
            return "Если после \(played.notation) соперник сыграет \(reply.notation), после превращения он сможет сразу взять \(name(of: promotion)) на \(best.destination). При немедленном \(best.notation) такого взятия нет."
        }

        let alternative = replay.stockfish.steps.dropFirst()
        guard let sameReply = alternative.first, sameReply.uci == reply.uci,
              let attack = alternative.dropFirst().first,
              let capture = attack.capture, let attacker = reply.position.piece(at: attack.origin),
              sameReply.position.piece(at: attack.origin) == attacker,
              reply.position.piece(at: capture.square) == capture.piece,
              let blocker = replay.start.piece(at: best.origin), blocker.side == attacker.side,
              reply.position.piece(at: best.origin) == blocker,
              ChessPosition.squaresBetween(attack.origin, capture.square).contains(best.origin),
              !attack.position.legalCaptures.contains(where: { $0.capturedSquare == attack.destination }) else { return nil }
        return "После \(best.notation) \(attackerName(attacker.kind)) на \(attack.origin) получает открытую линию. Если соперник отвечает \(reply.notation), можно взять \(name(of: capture.piece.kind)) на \(capture.square), а после \(played.notation) линия всё ещё перекрыта."
    }

    private static func pressureHighlight(_ pressure: ExplanationReply.Pressure) -> ExplanationHighlight {
        .init(location: pressure.playedLocation,
              squares: Set(pressure.playedAttackers.map(\.square) + [pressure.target.square]))
    }

    private static func mateText(_ detail: String, at step: ChessPosition.ReplayStep, branch: ExplanationBranch,
                                 in replay: AnalysisReplay, report: ExplanationReport) -> String {
        if let index = index(of: step, branch: branch, in: replay), index >= 2 {
            let steps = branch == .played ? replay.played.steps : replay.stockfish.steps
            let setup = steps[index - 2], reply = steps[index - 1]
            if let capture = reply.capture, capture.square == setup.destination,
               capture.piece.side == step.position.sideToMove.opposite,
               capture.piece.kind.materialValue >= ChessPieceKind.knight.materialValue {
                let actor = branch == .stockfish ? "соперник забирает" : "вы забираете"
                let winner = branch == .stockfish ? "вы ставите" : "соперник ставит"
                let source = branch == .stockfish ? "В рекомендации Stockfish" : "В продолжении после вашего хода"
                return "\(source) \(actor) \(name(of: capture.piece.kind)), но \(winner) мат ходом \(step.notation). В другой показанной линии этого мата нет."
            }
        }
        if branch == .played, case .route(let fact) = report.positionalContrast, fact.kind == .prophylaxis {
            return "В продолжении после вашего хода соперник ставит мат ходом \(step.notation). После \(fact.alternative.notation) на тот же шах можно ответить ходом \(fact.effect.notation)."
        }
        if branch == .played, report.facts.contains(where: {
            guard $0.location.branch == .played, $0.location.fen == step.position.fen else { return false }
            if case .backRankMate = $0.effect { return true }
            return false
        }) { return detail + " Это мат по последней горизонтали." }
        if branch == .stockfish, report.facts.contains(where: {
            guard $0.location.branch == .played else { return false }
            if case .stalemate = $0.effect { return true }
            return false
        }) {
            let mate = index(of: step, branch: branch, in: replay) == 0
                ? "Рекомендация \(step.notation) сразу ставит мат."
                : "В рекомендации Stockfish вы ставите мат ходом \(step.notation)."
            return "В показанном продолжении после вашего хода получается пат. \(mate)"
        }
        return detail
    }

    private static func positionalText(_ evidence: ExplanationPositionalCause) -> (String, ExplanationHighlight) {
        switch evidence {
        case .kingLine(let cause):
            let mark = ExplanationHighlight(location: cause.location,
                squares: [cause.intrusion.destination, cause.shield.square, cause.king.square])
            return ("Уход пешки с \(cause.shield.square) открывает линию к вашему королю. Шах \(cause.intrusion.notation) вынуждает отвечать королём, а после \(cause.alternative.notation) тот же ход соперника шаха не даёт.", mark)
        case .route(let fact):
            let text: String
            switch fact.kind {
            case .rookEntry:
                let resource = fact.effect.capture.map { "берёт \(name(of: $0.piece.kind)) на \($0.square)" } ?? "даёт шах"
                text = "Ход \(fact.alternative.notation) выводит ладью на \(fact.alternative.destination). При том же ответе соперника ладья \(resource) ходом \(fact.effect.notation)."
            case .pawnBreak:
                text = "Ход \(fact.alternative.notation) создаёт проходную пешку. При том же ответе соперника она может продвинуться ходом \(fact.effect.notation)."
            case .kingTempo:
                text = "Ход \(fact.alternative.notation) сохраняет позицию короля. После \(fact.reply.notation) он может занять \(fact.effect.destination), а после вашего хода это поле ему недоступно."
            case .prophylaxis:
                text = "После вашего хода соперник ставит мат этим шахом. После \(fact.alternative.notation) на тот же шах можно ответить ходом \(fact.effect.notation)."
            }
            return (text, .init(location: fact.location, squares: [fact.alternative.destination, fact.effect.destination]))
        }
    }

    private static func index(of step: ChessPosition.ReplayStep, branch: ExplanationBranch, in replay: AnalysisReplay) -> Int? {
        let steps = branch == .played ? replay.played.steps : replay.stockfish.steps
        return steps.firstIndex { $0.uci == step.uci && $0.position.fen == step.position.fen }
    }

    private static func highlight(_ step: ChessPosition.ReplayStep, branch: ExplanationBranch, in replay: AnalysisReplay,
                                  squares: Set<String>? = nil) -> ExplanationHighlight? {
        let steps = branch == .played ? replay.played.steps : replay.stockfish.steps
        guard let index = index(of: step, branch: branch, in: replay) else { return nil }
        let location = ExplanationLocation(branch: branch, rootFEN: replay.start.fen, step: index + 1,
            fen: step.position.fen, moves: steps.prefix(index + 1).map(\.uci),
            source: branch == .played && index == 0 ? .game : .savedVariation)
        return .init(location: location, squares: squares ?? [step.destination, step.capture?.square ?? step.origin])
    }
}
