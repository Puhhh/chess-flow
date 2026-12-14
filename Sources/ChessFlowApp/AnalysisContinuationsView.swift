import SwiftUI
import Foundation
import ChessDomain
import ChessRules

struct ShowAnalysisEvidence: Equatable {
    let evidence: ExplanationHighlight
    private let id = UUID()
}

struct AnalysisReplayPanel<Continuations: View>: View {
    let sections: [ExplanationSection]
    @ViewBuilder let continuations: (ShowAnalysisEvidence?) -> Continuations
    @State private var selectedEvidence: ShowAnalysisEvidence?

    var body: some View {
        let showsExplanation = !sections.isEmpty
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 10) {
                continuations(selectedEvidence)
                    .frame(maxHeight: geometry.size.height * (showsExplanation ? 0.67 : 1))
                    .layoutPriority(1)
                if showsExplanation {
                    Divider()
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionList(sections)
                        }
                        .padding(.trailing, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.top)
                }
            }
        }
        .onChange(of: sections) { _, content in
            if let selectedEvidence, !content.contains(where: { $0.highlight == selectedEvidence.evidence }) {
                self.selectedEvidence = nil
            }
        }
    }

    private func sectionList(_ sections: [ExplanationSection]) -> some View {
        ForEach(sections.indices, id: \.self) { index in
            let section = sections[index]
            if index > 0 { Divider() }
            VStack(alignment: .leading, spacing: 4) {
                if let title = section.title {
                    Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                }
                Text(verbatim: section.text)
                    .font(.callout)
                    .foregroundStyle(section.title == nil ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let evidence = section.highlight, evidence.location.branch != .conditional {
                    Button("Показать на доске", systemImage: "scope") {
                        selectedEvidence = ShowAnalysisEvidence(evidence: evidence)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
        }
    }
}

struct AnalysisContinuationsView: View {
    private struct EvaluationKey: Hashable {
        let fen: String
        let side: ChessSide
    }

    @Environment(AppModel.self) private var model
    let side: ChessSide
    let evidence: ShowAnalysisEvidence?
    @State private var cursor: AnalysisReplayCursor
    @State private var evaluations: [EvaluationKey: EngineScore] = [:]
    @State private var unavailable: EvaluationKey?

    init(replay: AnalysisReplay, side: ChessSide, evidence: ShowAnalysisEvidence? = nil) {
        self.side = side
        self.evidence = evidence
        _cursor = State(initialValue: AnalysisReplayCursor(replay))
    }

    var body: some View {
        let steps = cursor.line.steps
        let position = cursor.position
        let key = EvaluationKey(fen: position.fen, side: side)
        let score = cursor.score ?? evaluations[key]
        let request = score == nil && !model.analyzing ? key : nil
        return AnalysisBoardLayout {
            Picker("Линия", selection: Binding(get: { cursor.branch }, set: {
                cursor.select($0)
            })) {
                Text("Ваш ход").tag(AnalysisReplayCursor.Branch.played)
                Text("Вариант Stockfish").tag(AnalysisReplayCursor.Branch.stockfish)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            AnalysisEvaluationBar(score: score, side: side, evaluating: request != nil && unavailable != request)
            ChessReplayBoard(position: position, side: side, lastMove: cursor.lastMove,
                             highlightedSquares: cursor.highlightedSquares(evidence?.evidence))

            navigation(steps: steps)
        }
        .onChange(of: evidence, initial: true) { _, evidence in
            if let evidence { cursor.show(evidence.evidence) }
        }
        .task(id: request) {
            guard let request else { return }
            unavailable = nil
            do {
                try await Task.sleep(for: .milliseconds(160))
                let score = try await model.evaluateReplay(position: position, side: request.side)
                try Task.checkCancellation()
                evaluations[request] = score
            } catch {
                if !Task.isCancelled { unavailable = request }
            }
        }
    }

    private func navigation(steps: [ChessPosition.ReplayStep]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    cursor.go(to: cursor.step - 1)
                } label: {
                    Label("Предыдущая позиция", systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .disabled(cursor.step == 0)

                Button {
                    cursor.go(to: cursor.step + 1)
                } label: {
                    Label("Следующая позиция", systemImage: "chevron.right").labelStyle(.iconOnly)
                }
                .disabled(cursor.step == steps.count)

                Text(cursor.step == 0 ? "Перед вашим ходом" : "Шаг \(cursor.step) из \(steps.count)")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }

            if steps.isEmpty {
                Text("Ходы в этой линии недоступны.").foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach(steps.indices, id: \.self) { index in
                                let selected = cursor.step == index + 1
                                Button(steps[index].notation) {
                                    cursor.go(to: index + 1)
                                }
                                .buttonStyle(.bordered)
                                .tint(selected ? Color.accentColor : nil)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.22))
                                    }
                                }
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .id(index + 1)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(height: 34)
                    .onChange(of: cursor.step, initial: true) { _, step in
                        proxy.scrollTo(max(1, step), anchor: .center)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                        proxy.scrollTo(max(1, cursor.step), anchor: .center)
                    }
                }
                .id(cursor.branch)
                if cursor.line.isTruncated {
                    Text("Продолжение доступно до последнего проверенного хода.").foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct AnalysisBoardLayout: Layout {
    private let spacing: CGFloat = 8
    private let barWidth: CGFloat = 34

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 414
        let controlProposal = ProposedViewSize(width: width, height: nil)
        let controls = subviews[0].sizeThatFits(controlProposal).height + subviews[3].sizeThatFits(controlProposal).height
        let idealHeight = max(0, width - barWidth - spacing) + controls + 2 * spacing
        let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? idealHeight
        return CGSize(width: width, height: min(height, idealHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let controlProposal = ProposedViewSize(width: bounds.width, height: nil)
        let pickerHeight = subviews[0].sizeThatFits(controlProposal).height
        let navigationHeight = subviews[3].sizeThatFits(controlProposal).height
        let boardTop = bounds.minY + pickerHeight + spacing
        let boardSize = max(0, min(bounds.width - barWidth - spacing,
                                   bounds.height - pickerHeight - navigationHeight - 2 * spacing))
        let left = bounds.midX - (barWidth + spacing + boardSize) / 2

        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: controlProposal)
        subviews[1].place(at: CGPoint(x: left, y: boardTop), anchor: .topLeading,
                          proposal: ProposedViewSize(width: barWidth, height: boardSize))
        subviews[2].place(at: CGPoint(x: left + barWidth + spacing, y: boardTop), anchor: .topLeading,
                          proposal: ProposedViewSize(width: boardSize, height: boardSize))
        subviews[3].place(at: CGPoint(x: bounds.minX, y: boardTop + boardSize + spacing),
                          anchor: .topLeading, proposal: controlProposal)
    }
}

struct ChessReplayBoard: View {
    let position: ChessPosition
    let side: ChessSide
    var lastMove: ChessPosition.ReplayStep? = nil
    var highlightedSquares: Set<String> = []

    var body: some View {
        let files = Array(side == .white ? "abcdefgh" : "hgfedcba")
        let ranks = Array(side == .white ? "87654321" : "12345678")
        GeometryReader { geometry in
            let tile = geometry.size.width / 8
            VStack(spacing: 0) {
                ForEach(ranks.indices, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(files.indices, id: \.self) { column in
                            square(file: files[column], rank: ranks[row], size: tile,
                                   light: (row + column).isMultiple(of: 2),
                                   showsRank: column == 0, showsFile: row == 7)
                        }
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Шахматная доска")
        .accessibilityValue(([lastMove.map { "Последний ход \($0.origin) – \($0.destination)" },
             highlightedSquares.isEmpty ? nil : "Свидетельство \(highlightedSquares.sorted().joined(separator: ", "))"])
                .compactMap { $0 }.joined(separator: ". "))
    }

    private func square(file: Character, rank: Character, size: CGFloat, light: Bool,
                        showsRank: Bool, showsFile: Bool) -> some View {
        let name = String([file, rank])
        let piece = position.piece(at: name)
        let background: Color
        let darkCoordinates: Bool
        if name == lastMove?.origin {
            background = Color(red: 0.62, green: 0.63, blue: 0.32)
            darkCoordinates = true
        } else if name == lastMove?.destination {
            background = Color(red: 0.73, green: 0.76, blue: 0.42)
            darkCoordinates = true
        } else {
            background = light ? Color(red: 0.93, green: 0.85, blue: 0.72) : Color(red: 0.61, green: 0.42, blue: 0.31)
            darkCoordinates = light
        }
        return background.overlay {
            if let piece {
                ChessReplayPiece(piece: piece)
                    .frame(width: size * 0.90, height: size * 0.90)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(name), \(piece.side == .white ? "белые" : "чёрные"), \(pieceLabel(piece.kind))")
            }
        }
        .overlay {
            if highlightedSquares.contains(name) {
                Rectangle().strokeBorder(.cyan, lineWidth: 3).accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            if showsRank { coordinate(rank, size: size, onLightBackground: darkCoordinates) }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsFile { coordinate(file, size: size, onLightBackground: darkCoordinates) }
        }
        .frame(width: size, height: size)
    }

    private func coordinate(_ character: Character, size: CGFloat, onLightBackground: Bool) -> some View {
        Text(String(character))
            .font(.system(size: size * 0.20, weight: .semibold))
            .foregroundStyle(onLightBackground ? Color(white: 0.21) : .white)
            .padding(3)
            .accessibilityHidden(true)
    }

    private func pieceLabel(_ kind: ChessPieceKind) -> String {
        switch kind {
        case .king: "король"
        case .queen: "ферзь"
        case .rook: "ладья"
        case .bishop: "слон"
        case .knight: "конь"
        case .pawn: "пешка"
        }
    }
}
