import SwiftUI

struct StatisticsPercentage: View {
    enum Band {
        case red, orange, yellow, green

        var background: Color {
            switch self {
            case .red: Color(red: 0.88, green: 0.40, blue: 0.40)
            case .orange: Color(red: 0.98, green: 0.79, blue: 0.61)
            case .yellow: Color(red: 1.00, green: 0.90, blue: 0.59)
            case .green: Color(red: 0.58, green: 0.77, blue: 0.49)
            }
        }
    }

    let rate: Decimal
    var inParentheses = false

    var band: Band {
        switch rate {
        case ..<(Decimal(51) / 100): .red
        case ..<(Decimal(75) / 100): .orange
        case ..<(Decimal(89) / 100): .yellow
        default: .green
        }
    }

    var displayedRate: Decimal {
        var value = rate
        var rounded = Decimal.zero
        NSDecimalRound(&rounded, &value, 4, .down)
        return rounded
    }

    var body: some View {
        let percent = displayedRate.formatted(.percent.precision(.fractionLength(0...2)))
        Text(inParentheses ? "(\(percent))" : percent)
            .monospacedDigit()
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(band.background, in: RoundedRectangle(cornerRadius: 4))
    }
}
