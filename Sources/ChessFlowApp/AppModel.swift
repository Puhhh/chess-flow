import Foundation
import AppKit
import Observation
import ChessDomain
import ChessPersistence
import ChessWorkbook
import ChessGames
import ChessEngine
import ChessRules

@MainActor @Observable
final class AppModel {
    var snapshot: TrainingSnapshot?
    var error: String?
    var busy = false
    var restorePreview: RestorePreview?
    var activeProvider: Provider?
    var analyzing = false
    var analysisProgress = ""
    private(set) var trainingTimer: TrainingTimer?
    private var store: LocalStore?
    private var revision: UInt64 = 0
    private var workbookPreviewRevision: UInt64?
    private var syncTask: Task<Void, Never>?
    private var syncToken: UUID?
    private var analysisTask: Task<Void, Never>?
    private var analysisToken: UUID?
    private let analysisQueue = AnalysisQueue()
    private var explanationSourceVersions: [String: UUID] = [:]
    private(set) var explanationEpoch = UUID()
    private(set) var restoringAnalysis = false
    private let storeURL: URL?
    private let gameSyncService: GameSyncService
    private let analysisExecutable: () throws -> URL
    private let playTimerSound: @MainActor () -> Void
    @ObservationIgnored private var timerSoundTask: Task<Void, Never>?

    init(storeURL: URL? = nil, gameSyncService: GameSyncService = .init(),
         playTimerSound: @escaping @MainActor () -> Void = { NSSound.beep() },
         analysisExecutable: @escaping () throws -> URL = EngineDistribution.bundledExecutable) {
        self.storeURL = storeURL; self.gameSyncService = gameSyncService
        self.playTimerSound = playTimerSound
        self.analysisExecutable = analysisExecutable
    }

    func open() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let url: URL
            if let storeURL { url = storeURL }
            else if let directory = ProcessInfo.processInfo.environment["CHESS_TRAINER_DATA_DIRECTORY"] {
                url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("journal.store")
            } else { url = try LocalStore.defaultURL() }
            let opened = try LocalStore(url: url)
            let loaded = try await opened.load()
            store = opened; snapshot = loaded
        } catch { self.error = error.localizedDescription }
    }

    func configure(zone: String, timeControl: RapidTimeControl, todaySections: TodaySections? = nil) async {
        guard var updated = snapshot else { return }
        do {
            let budget = updated.profile?.budgetMinutes ?? PlayerProfile.defaultBudgetMinutes
            updated.profile = try PlayerProfile(budgetMinutes: budget, timeZoneID: zone,
                                                ratings: updated.profile?.ratings ?? [],
                                                timeControl: timeControl)
            if let todaySections { updated.todaySections = todaySections }
            let now = Date()
            let today = try updated.localDay(at: now)
            if updated.plans.contains(where: { $0.day == today }) {
                _ = try updated.ensurePlan(at: now)
            }
            try await persist(updated)
        } catch { self.error = error.localizedDescription }
    }

    func addSubtopic(_ name: String, for activity: Activity) async throws {
        guard var updated = snapshot else { throw DomainError.invalid("Хранилище не открыто.") }
        try updated.subtopics.add(name, for: activity)
        try await persist(updated)
    }

    func retireSubtopic(_ name: String, for activity: Activity) async throws {
        guard var updated = snapshot else { throw DomainError.invalid("Хранилище не открыто.") }
        try updated.retireSubtopic(name, for: activity)
        try await persist(updated)
    }

    func persist(_ updated: TrainingSnapshot) async throws {
        guard let store else { throw DomainError.invalid("Хранилище не открыто.") }
        guard !busy else { throw DomainError.invalid("Дождитесь завершения текущей операции.") }
        busy = true
        defer { busy = false }
        try await store.save(updated)
        let changedSources = explanationSourceVersions.keys.filter { key in
            snapshot?.gameLibrary.games[key] != updated.gameLibrary.games[key]
                || snapshot?.analyses[key] != updated.analyses[key]
        }
        for key in changedSources { explanationSourceVersions[key] = UUID() }
        snapshot = updated
        revision &+= 1
    }

    func startTrainingTimer(minutes: Int, at now: ContinuousClock.Instant = .now) {
        guard trainingTimer == nil, var timer = TrainingTimer(minutes: minutes) else { return }
        timer.resume(at: now)
        trainingTimer = timer
        scheduleTimerSound(at: timer.deadline)
    }

    func toggleTrainingTimer(at now: ContinuousClock.Instant = .now) {
        guard var timer = trainingTimer, timer.seconds(at: now) > 0 else { return }
        if timer.isRunning(at: now) { timer.pause(at: now) }
        else { timer.resume(at: now) }
        trainingTimer = timer
        scheduleTimerSound(at: timer.deadline)
    }

    func resetTrainingTimer() {
        trainingTimer = nil
        scheduleTimerSound(at: nil)
    }

    private func scheduleTimerSound(at deadline: ContinuousClock.Instant?) {
        timerSoundTask?.cancel()
        timerSoundTask = nil
        guard let deadline else { return }
        timerSoundTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            guard !Task.isCancelled, let self, trainingTimer?.deadline == deadline else { return }
            timerSoundTask = nil
            playTimerSound()
        }
    }

    func saveSession(_ session: TrainingSession) async -> Bool {
        do {
            try await persistSession(session)
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func persistSession(_ session: TrainingSession) async throws {
        guard var updated = snapshot else { throw DomainError.invalid("Хранилище не открыто.") }
        try SessionEntryRules.validateManual(session, replacing: updated.sessions.first { $0.id == session.id }, in: updated)
        try updated.upsert(session)
        try await persist(updated)
    }

    func exportArchive() async -> Data? {
        guard let store, !busy else { return nil }
        busy = true
        defer { busy = false }
        do { return try await store.exportArchive() }
        catch { self.error = error.localizedDescription; return nil }
    }

    func previewRestore(from url: URL) async {
        guard let store, !busy else { return }
        busy = true; restorePreview = nil
        defer { busy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try await Task.detached(priority: .utility) { try BackupArchive.read(url) }.value
            restorePreview = try await store.prepareRestore(data)
        } catch { self.error = error.localizedDescription }
    }

    func confirmRestore() async {
        guard let store, let preview = restorePreview, !busy else { return }
        syncTask?.cancel(); syncToken = nil; activeProvider = nil
        analysisTask?.cancel(); analysisToken = nil; analyzing = false; analysisProgress = ""
        restoringAnalysis = true
        explanationEpoch = UUID()
        busy = true
        defer { busy = false; restoringAnalysis = false }
        await analysisQueue.cancelForRestore()
        do {
            try await store.confirmRestore(preview.id, confirmed: true)
            explanationSourceVersions.removeAll()
            snapshot = try await store.load(); restorePreview = nil; revision &+= 1
        } catch { self.error = error.localizedDescription; restorePreview = nil }
    }

    func ensureToday(at date: Date) async {
        guard var updated = snapshot, updated.profile != nil, !busy else { return }
        do {
            _ = try updated.ensurePlan(at: date)
            if updated != snapshot { try await persist(updated) }
        } catch { self.error = error.localizedDescription }
    }
    func replanToday(at date: Date) async {
        guard var updated = snapshot, updated.profile != nil, !busy else { return }
        do {
            try updated.replanDay(at: date)
            try await persist(updated)
        } catch { self.error = error.localizedDescription }
    }
    func restoreResourceAvailability() async {
        guard var updated = snapshot, !busy, !updated.resourceAvailability.disabledIDs.isEmpty else { return }
        do {
            updated.resourceAvailability.disabledIDs.removeAll()
            updated.resourceAvailability.replacementReasons.removeAll()
            try updated.replanDay(at: .now)
            try await persist(updated)
        } catch { self.error = error.localizedDescription }
    }

    func previewWorkbook(_ url: URL) async throws -> WorkbookPreview {
        guard let current = snapshot, !busy else { throw DomainError.invalid("Дождитесь открытия журнала или окончания операции.") }
        busy = true; workbookPreviewRevision = nil
        defer { busy = false }
        let preview = try await Task.detached(priority: .utility) { try WorkbookImporter.preview(url: url, snapshot: current) }.value
        workbookPreviewRevision = revision
        return preview
    }
    func applyWorkbook(_ preview: WorkbookPreview, _ confirmation: WorkbookConfirmation) async throws {
        guard let current = snapshot, let store, !busy, workbookPreviewRevision == revision else {
            throw DomainError.invalid("Журнал изменился после предпросмотра. Выберите книгу заново.")
        }
        busy = true
        defer { busy = false }
        let prepared = try await Task.detached(priority: .utility) {
            try WorkbookImporter.prepare(preview: preview, confirmation: confirmation, snapshot: current)
        }.value
        if prepared != current { try await store.saveImportedSnapshot(prepared) }
        snapshot = prepared; revision &+= 1; workbookPreviewRevision = nil
    }

    func setUsername(_ username: String, for provider: Provider) async {
        guard var updated = snapshot, !busy, activeProvider != provider else { return }
        do { try updated.gameLibrary.setUsername(username, for: provider); try await persist(updated) }
        catch { self.error = error.localizedDescription }
    }
    func synchronize(_ provider: Provider, fullArchive: Bool = false) {
        guard let current = snapshot, current.gameLibrary.connections[provider] != nil,
              activeProvider == nil, !busy else { return }
        let token = UUID()
        syncToken = token; activeProvider = provider
        syncTask = Task {
            let result = await gameSyncService.sync(provider: provider, library: current.gameLibrary, now: Date(),
                mode: fullArchive ? .fullArchive : .recentRapid,
                checkpoint: { incoming in try await self.saveProviderPage(incoming, provider: provider, token: token) })
            guard syncToken == token else { return }
            do {
                // Final cancellation state must settle even if the request task was cancelled while a local save was busy.
                try await Task.detached { try await self.saveProviderPage(result, provider: provider, token: token) }.value
            }
            catch { self.error = error.localizedDescription }
            if syncToken == token { activeProvider = nil; syncToken = nil; syncTask = nil }
        }
    }
    private func saveProviderPage(_ incoming: GameLibrary, provider: Provider, token: UUID) async throws {
        while busy { try await Task.sleep(for: .milliseconds(10)) }
        guard syncToken == token, var updated = snapshot,
              let connection = incoming.connections[provider],
              updated.gameLibrary.connections[provider]?.generation == connection.generation else { throw CancellationError() }
        let now = Date()
        let today = try? updated.localDay(at: now)
        let profile = updated.profile
        var importedTrainingGame = false
        updated.gameLibrary.connections[provider] = connection
        for (key, game) in incoming.games where game.provider == provider {
            if !importedTrainingGame, let today, let profile,
               updated.gameLibrary.permitsImport(key),
               game.connectionGeneration == connection.generation,
               game.variant == "standard", (game.speed ?? "rapid") == "rapid",
               game.baseSeconds == profile.baseSeconds, game.incrementSeconds == profile.incrementSeconds,
               game.endedAt <= now, (try? updated.localDay(at: game.endedAt)) == today {
                importedTrainingGame = true
            }
            updated.gameLibrary.games[key] = game
        }
        if updated.profile != nil {
            updated.profile?.ratings.removeAll { $0.provider == provider && $0.source == .provider }
            updated.profile?.ratings.append(contentsOf: updated.gameLibrary.providerRatings.filter { $0.provider == provider })
        }
        if importedTrainingGame, let today {
            let plan = updated.plans.first { $0.day == today } ?? (try? updated.ensurePlan(at: now))
            if let task = plan?.tasks.first(where: { $0.activity == .game && $0.status == .pending }) {
                var session = updated.sessions.first { $0.planTaskID == task.id }
                    ?? TrainingSession(day: today, activity: .game, topic: task.topic,
                                       status: .pending, planTaskID: task.id)
                if session.status == .pending, session.day == today, session.activity == .game {
                    session.status = .completed
                    if session.result == .unknown { session.result = .completion }
                    try updated.upsert(session)
                }
            }
        }
        if updated != snapshot { try await persist(updated) }
    }
    func cancelSynchronization() {
        syncTask?.cancel()
    }

    func evaluateReplay(position: ChessPosition, side: ChessSide) async throws -> EngineScore {
        guard !restoringAnalysis else { throw CancellationError() }
        let executable = try analysisExecutable()
        return try await analysisQueue.evaluateReplay(position: position, side: side, executableURL: executable)
    }

    func explanationSourceVersion(for gameKey: String) -> UUID? { explanationSourceVersions[gameKey] }

    func trackExplanationSource(_ gameKey: String) {
        guard explanationSourceVersions[gameKey] == nil else { return }
        explanationSourceVersions[gameKey] = UUID()
    }

    var canStartAnalysis: Bool { !analyzing && !restoringAnalysis && (try? analysisExecutable()) != nil }

    func startAnalysis(_ games: [LibraryGame], reportErrors: Bool = true) {
        guard !analyzing, !restoringAnalysis, let snapshot else { return }
        let supported = games.filter(\.isAnalysisEligible)
        guard !supported.isEmpty else { return }
        analysisProgress = ""
        do {
            let executable = try analysisExecutable()
            let token = UUID(); analysisToken = token; analyzing = true
            analysisProgress = "Подготовка анализа…"
            analysisTask = Task {
                defer {
                    if analysisToken == token {
                        analyzing = false; analysisToken = nil; analysisTask = nil
                    }
                }
                do {
                    let results = try await analysisQueue.run(games: supported, existing: snapshot.analyses, executableURL: executable,
                        progress: { record in await self.reportAnalysisProgress(record, token: token) },
                        checkpoint: { record in
                            // A cancelled batch can still save its last game's result after a foreground write.
                            try await Task.detached { try await self.saveAnalysis(record, token: token) }.value
                        })
                    guard analysisToken == token else { return }
                    if Task.isCancelled || results.last?.status == .cancelled {
                        analysisProgress = "Анализ отменён."
                    } else if results.isEmpty {
                        analysisProgress = "Все доступные партии уже проанализированы."
                    } else {
                        let completed = results.count(where: { $0.status == .complete })
                        let failed = results.count - completed
                        analysisProgress = failed == 0 ? "Проанализировано партий: \(completed)." :
                            "Проанализировано партий: \(completed). С ошибкой: \(failed)."
                    }
                } catch {
                    guard analysisToken == token else { return }
                    if error is CancellationError {
                        analysisProgress = "Анализ отменён."
                    } else {
                        analysisProgress = ""
                        if reportErrors { self.error = error.localizedDescription }
                    }
                }
            }
        } catch { if reportErrors { self.error = error.localizedDescription } }
    }
    private func reportAnalysisProgress(_ record: AnalysisRecord, token: UUID) {
        guard analysisToken == token else { return }
        analysisProgress = "\(record.gameKey): \(record.analyzedDecisions) / \(record.totalDecisions) решений"
    }
    private func saveAnalysis(_ record: AnalysisRecord, token: UUID) async throws {
        while busy { try await Task.sleep(for: .milliseconds(10)) }
        guard analysisToken == token, var updated = snapshot, let game = updated.gameLibrary.games[record.gameKey],
              record.inputFingerprint == AnalysisRecord.fingerprint(game) else { throw CancellationError() }
        updated.analyses[record.gameKey] = record
        try await persist(updated)
    }
    func cancelAnalysis() {
        analysisTask?.cancel()
    }
    func deleteGame(_ game: LibraryGame) async {
        guard !busy, activeProvider != game.provider else { return }
        if analyzing {
            cancelAnalysis(); analysisToken = nil; analyzing = false; analysisProgress = "Анализ отменён."
        }
        guard var updated = snapshot else { return }
        updated.gameLibrary.removeGame(game.key)
        updated.analyses.removeValue(forKey: game.key)
        do { try await persist(updated) } catch { self.error = error.localizedDescription }
    }
}
