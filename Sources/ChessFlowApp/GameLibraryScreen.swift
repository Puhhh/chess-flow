import SwiftUI
import AppKit
import ChessDomain
import ChessRules

struct GameLibraryScreen: View {
    @Environment(AppModel.self) private var model
    let openAnalysis: (LibraryGame) -> Void
    @State private var deleting: LibraryGame?
    private var eligibleGames: [LibraryGame] {
        model.snapshot?.gameLibrary.games.values.filter(\.isAnalysisEligible) ?? []
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.analyzing {
                    ProgressView().controlSize(.small)
                    Text(model.analysisProgress).lineLimit(1)
                    Button("Отменить анализ") { model.cancelAnalysis() }
                } else {
                    Button("Анализировать партии") {
                        model.startAnalysis(eligibleGames)
                    }.disabled(eligibleGames.isEmpty || model.restoringAnalysis)
                    if eligibleGames.isEmpty {
                        Text("Нет завершённых партий в рапид для анализа.").foregroundStyle(.secondary)
                    } else if !model.analysisProgress.isEmpty {
                        Text(model.analysisProgress).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }.padding(12)
            GamesView(library: model.snapshot?.gameLibrary ?? .init(),
                timeZone: model.snapshot?.profile.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current,
                activeProvider: model.activeProvider,
                synchronize: { model.synchronize($0, fullArchive: true) }, cancel: { model.cancelSynchronization() },
                openAnalysis: { game in
                    openAnalysis(game)
                    if game.isAnalysisEligible, model.canStartAnalysis, model.snapshot?.analyses[game.key] == nil {
                        model.startAnalysis([game])
                    }
                }, analysisStatus: { key in
                    guard let record = model.snapshot?.analyses[key] else { return "Анализ ещё не выполнен" }
                    return "\(record.status.rawValue): \(record.analyzedDecisions)/\(record.totalDecisions) · наблюдений \(record.observations.count)"
                }, delete: { deleting = $0 })
        }
        .confirmationDialog("Удалить партию и её анализ?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Удалить", role: .destructive) {
                    if let game = deleting { Task { await model.deleteGame(game) } }
                    deleting = nil
                }
            } message: { Text("Новые приоритеты перестанут учитывать эту партию. Исторические объяснения планов сохранятся.") }
    }
}

@MainActor
final class AnalysisDetailWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var gameKey: String?

    func show(_ game: LibraryGame, model: AppModel) {
        if gameKey == game.key, let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let isNew = window == nil
        let size = NSSize(width: 840, height: 670)
        let window = window ?? NSWindow(contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Разбор партии"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingController(rootView: AnalysisDetailView(gameKey: game.key, close: { [weak window] in
            window?.performClose(nil)
        }).environment(model))
        host.sizingOptions = []
        window.contentViewController = host
        window.contentMinSize = NSSize(width: 640, height: 500)
        if isNew {
            window.setContentSize(size)
            window.center()
        }
        self.window = window
        gameKey = game.key
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.contentViewController = nil
        window = nil
        gameKey = nil
    }
}

private struct AnalysisDetailView: View {
    private struct ObservationSelection: Hashable {
        let index: Int
        let id: UUID
    }

    @Environment(AppModel.self) private var model
    let gameKey: String
    let close: () -> Void
    @State private var parsedPGN: (source: String, plies: [PGNPly])?
    @State private var selection: ObservationSelection?
    @State private var replayPreparation = AnalysisReplayPreparation()
    @State private var preparedRequest: ExplanationRequest?
    var body: some View {
        if let game = model.snapshot?.gameLibrary.games[gameKey] {
            detail(for: game)
        } else {
            ContentUnavailableView("Разбор недоступен", systemImage: "doc.questionmark")
        }
    }

    private func detail(for game: LibraryGame) -> some View {
        let record = model.snapshot?.analyses[game.key]
        let plies = parsedPGN?.source == game.pgn ? parsedPGN?.plies : nil
        let side: ChessSide = game.side == .white ? .white : .black
        return VStack(alignment: .leading) {
            Button("Закрыть", action: close)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .keyboardShortcut(.cancelAction)
            if let record {
                if !record.isCurrent(for: game) { Text("Версия или исходные данные изменились: анализ исключён из текущей диагностики.") }
                if let error = record.errorMessage { Text(error).foregroundStyle(.red) }
                observationsView(record.observations, plies: plies, side: side)
            } else if !game.isAnalysisEligible {
                Text("Разбор этой партии недоступен.").foregroundStyle(.secondary)
                Spacer()
            } else if model.analyzing {
                ProgressView(model.analysisProgress).controlSize(.small)
                Spacer()
            } else if model.canStartAnalysis {
                Button("Запустить анализ") { model.startAnalysis([game]) }
                Spacer()
            } else {
                Text("Stockfish недоступен.").foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                if URLPolicy.browser(game.url) { Link("Открыть завершённую партию", destination: game.url) }
                Spacer()
                if let record, (record.status != .complete || !record.isCurrent(for: game)),
                   game.isAnalysisEligible, model.canStartAnalysis {
                    Button("Повторить анализ") { model.startAnalysis([game]) }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: game.pgn) {
                guard game.isAnalysisEligible else { return }
                let pgn = game.pgn
                let plies = await Task.detached(priority: .utility) { (try? PGNGame.parse(pgn).plies) ?? [] }.value
                guard !Task.isCancelled else { return }
                parsedPGN = (pgn, plies)
            }
    }

    private struct ExplanationRequest: Equatable {
        let input: AnalysisReplayInput?
        let epoch: UUID
        let sourceVersion: UUID?
        let restoring: Bool
    }

    private func observationsView(_ observations: [AnalysisObservation], plies: [PGNPly]?,
                                  side: ChessSide) -> some View {
        let active = selection.flatMap { selected in
            observations.indices.contains(selected.index) && observations[selected.index].id == selected.id
                ? selected : nil
        }
        let replayInput = active.flatMap { selected in
            plies.map { AnalysisReplayInput(observation: observations[selected.index], plies: $0, side: side) }
        }
        let request = ExplanationRequest(input: replayInput, epoch: model.explanationEpoch,
            sourceVersion: replayInput.flatMap { model.explanationSourceVersion(for: $0.observation.gameKey) },
            restoring: model.restoringAnalysis)
        let prepared = request == preparedRequest ? replayPreparation.result(for: replayInput) : nil
        return HStack(alignment: .top, spacing: 16) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(observations.indices, id: \.self) { index in
                        let observation = observations[index]
                        let item = ObservationSelection(index: index, id: observation.id)
                        let expanded = active == item
                        AnalysisObservationCard(observation: observation, plies: plies ?? [], side: side,
                                                expanded: expanded) {
                            model.trackExplanationSource(observation.gameKey)
                            selection = active == item ? nil : item
                        }
                    }
                    if observations.isEmpty {
                        Text("Поддерживаемых наблюдений пока нет. Это не доказывает отсутствие ошибок.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(idealWidth: 250, maxWidth: active == nil ? .infinity : 300)
            .layoutPriority(1)
            if active != nil {
                Divider()
                Group {
                    if let prepared {
                        AnalysisReplayPanel(sections: prepared.sections()) { evidence in
                            if let replay = prepared.replay {
                                AnalysisContinuationsView(replay: replay, side: side, evidence: evidence)
                            } else {
                                Text("Просмотр на доске недоступен.").foregroundStyle(.secondary)
                            }
                        }
                        .id(replayPreparation.generation)
                    } else {
                        ProgressView("Подготовка позиции…").controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: request) {
            guard !Task.isCancelled else { return }
            preparedRequest = nil
            if request.restoring {
                replayPreparation = AnalysisReplayPreparation()
                return
            }
            guard let replayInput else {
                replayPreparation = AnalysisReplayPreparation()
                return
            }
            let generation = replayPreparation.begin(replayInput)
            let prepared = await PreparedAnalysisReplay.prepare(replayInput)
            replayPreparation.publish(prepared, generation: generation)
            guard !Task.isCancelled, replayPreparation.generation == generation else { return }
            preparedRequest = request
        }
        .onChange(of: active) { _, current in
            if current == nil { selection = nil }
        }
    }
}

struct AnalysisObservationCard: View {
    let observation: AnalysisObservation
    let plies: [PGNPly]
    let side: ChessSide
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let savedPosition = try? ChessPosition(fen: observation.fen)
        let start = savedPosition?.sideToMove == side ? savedPosition : nil
        let moveNumber = observation.fen.split(separator: " ").last.flatMap { Int($0) } ?? (observation.ply + 1) / 2
        return Button(action: toggle) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ход \(moveNumber) · \(side == .white ? "вы играли белыми" : "вы играли чёрными")").font(.headline)
                if let move = AnalysisReplay.verifiedPlayedMove(observation, plies: plies, side: side) {
                    Text("Ваш ход: \(moveTitle(move, from: start))")
                }
                Text("Предложение Stockfish: \(moveTitle(observation.bestVariation.first, from: start))")
                Text("До вашего хода: \(score(observation.before, playerSide: side)). После: \(score(observation.after, playerSide: side)).")
            }
            .multilineTextAlignment(.leading)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(expanded ? .isSelected : [])
        .accessibilityHint(expanded ? "Скрыть доску" : "Открыть доску")
        .background {
            if expanded {
                RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.14))
            }
        }
        .overlay {
            if expanded {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor.opacity(0.45))
                    .allowsHitTesting(false)
            }
        }
    }

    private func moveTitle(_ move: String?, from position: ChessPosition?) -> String {
        guard let move, let position,
              let step = try? position.replayStep(uci: move) else { return "вариант недоступен" }
        return step.notation
    }

    private func score(_ value: EngineScore, playerSide: ChessSide) -> String {
        switch value {
        case .centipawns(let cp):
            let text = whiteScoreLabel(value, playerSide: playerSide)
            if cp == 0 { return "примерное равенство (0,00)" }
            return cp > 0 ? "преимущество у вас (\(text))" : "преимущество у соперника (\(text))"
        case .mate(let moves):
            if moves == 0 { return "мат" }
            return moves > 0 ? "у вас мат за \(moves)" : "у соперника мат за \(abs(moves))"
        case .checkmate(let winning): return winning ? "вы поставили мат" : "вам поставили мат"
        }
    }
}
