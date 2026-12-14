import SwiftUI
import ChessDomain
import ChessRules

func whiteScoreLabel(_ score: EngineScore, playerSide: ChessSide) -> String {
    switch playerSide == .white ? score : score.flipped {
    case .centipawns(let cp):
        let format = cp == 0 ? "%.2f" : "%+.2f"
        return String(format: format, Double(cp) / 100).replacingOccurrences(of: ".", with: ",")
    case .mate(let moves) where moves != 0:
        return "\(moves > 0 ? "+" : "−")М\(moves.magnitude)"
    case .checkmate(let winning):
        return winning ? "+М" : "−М"
    case .mate:
        return "Мат"
    }
}

struct AnalysisEvaluationBar: View {
    let score: EngineScore?
    let side: ChessSide
    var evaluating = false

    var playerShare: CGFloat? {
        switch score {
        case .centipawns(let cp):
            return min(0.95, max(0.05, 0.5 + CGFloat(cp) / 1000))
        case .mate(let moves) where moves != 0:
            return moves > 0 ? 1 : 0
        case .checkmate(let winning):
            return winning ? 1 : 0
        case .mate, nil:
            return nil
        }
    }

    var label: String {
        guard let score else { return evaluating ? "…" : "—" }
        return whiteScoreLabel(score, playerSide: side)
    }

    var body: some View {
        GeometryReader { geometry in
            if let share = playerShare {
                let white = Color(white: 0.96)
                let black = Color(white: 0.18)
                let bottom = side == .white ? white : black
                let top = side == .white ? black : white
                let labelAtBottom = share > 0.5
                ZStack(alignment: .bottom) {
                    top
                    bottom.frame(height: geometry.size.height * share)
                    Color.clear.overlay(alignment: labelAtBottom ? .bottom : .top) {
                        scoreLabel
                            .foregroundStyle((side == .white) == labelAtBottom ? black : white)
                            .padding(.vertical, 5)
                    }
                }
            } else {
                Color(white: 0.30).overlay { scoreLabel.foregroundStyle(.white) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.16))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Оценка со стороны белых")
        .accessibilityValue(score == nil ? status : label)
        .help(score == nil ? status : "Оценка \(label). Плюс за белых.")
    }

    private var status: String { evaluating ? "Stockfish оценивает позицию" : "Оценка позиции недоступна" }

    private var scoreLabel: some View {
        Text(label)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .padding(.horizontal, 2)
    }
}
