import Foundation
import XCTest
@testable import ChessDomain
@testable import ChessPersistence

final class BackupTests: XCTestCase, @unchecked Sendable {
    func testTodaySectionsDefaultForLegacyArchivesAndPreserveHistoryWhenHidden() throws {
        let original = try fixture()
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: BackupArchive.encode(original)) as? [String: Any])
        archive.removeValue(forKey: "todaySections")
        var restored = try BackupArchive.decode(JSONSerialization.data(withJSONObject: archive))
        XCTAssertEqual(restored.todaySections, TodaySections())
        XCTAssertTrue(Activity.journalCategories.allSatisfy(restored.todaySections.includes))

        restored.todaySections.tactics = false
        restored.todaySections.game = false
        restored.todaySections.review = false
        restored.todaySections.lesson = false
        let reopened = try BackupArchive.decode(BackupArchive.encode(restored))
        XCTAssertTrue(reopened.todaySections.isEmpty)
        XCTAssertTrue(Activity.allCases.allSatisfy { !reopened.todaySections.includes($0) })
        XCTAssertEqual(reopened.sessions, original.sessions)
        XCTAssertEqual(reopened.plans, original.plans)
        XCTAssertEqual(reopened.analyses, original.analyses)

        restored.todaySections.review = true
        XCTAssertTrue(restored.todaySections.includes(.review))
        XCTAssertFalse(restored.todaySections.includes(.tactics))
        XCTAssertFalse(restored.todaySections.includes(.game))
        XCTAssertFalse(restored.todaySections.includes(.lesson))
    }

    private func fixture() throws -> TrainingSnapshot {
        var snapshot = TrainingSnapshot()
        try snapshot.configure(budgetMinutes: 150, timeZoneID: "Europe/Moscow", initialRating: 1458,
                               now: Date(timeIntervalSince1970: 1_700_000_000))
        let day = try LocalDay("2026-11-24")
        snapshot.plans = [DailyPlan(day: day, budgetMinutes: 150)]
        snapshot.sessions = [TrainingSession(day: day, activity: .game, result: .score(1.5, total: 5),
            provenance: Provenance(source: "xlsx", fingerprint: "synthetic-sha256", sheet: "Шахматы_2026",
                coordinate: "B52", rawValue: "1.5/5", formula: "1.5/5", cachedValue: "0.3", confirmed: true))]
        let connection = try GameConnection(provider: .lichess, username: "synthetic")
        let game = LibraryGame(connection: connection, providerID: "synthetic", endedAt: Date(timeIntervalSince1970: 1_700_000_000),
            result: .whiteWin, variant: "standard", timeControl: "600+0", baseSeconds: 600,
            incrementSeconds: 0, side: .white, pgn: "1. e4 1-0", url: URL(string: "https://lichess.org/synthetic")!)
        snapshot.gameLibrary.games[game.key] = game
        var record = AnalysisRecord(gameKey: game.key, inputFingerprint: AnalysisRecord.fingerprint(game),
            engineVersion: "Stockfish 19", settings: .init(), totalDecisions: 1)
        record.observations = [AnalysisObservation(gameKey: game.key, ply: 1,
            fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
            fenAfter: "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1",
            before: .centipawns(40), after: .centipawns(-120), bestVariation: ["d2d4"],
            playedContinuation: ["e7e5"], confirmed: true, topic: nil, explanation: "Синтетическое наблюдение")]
        record.analyzedDecisions = 1
        record.status = .complete
        snapshot.analyses[game.key] = record
        return snapshot
    }

    func testExportRestoreRoundTripInSeparateStorePreservesProvenance() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try LocalStore(url: directory.appendingPathComponent("original/journal.store"))
        let snapshot = try fixture()
        try await original.save(snapshot)
        let data = try await original.exportArchive()
        let restored = try LocalStore(url: directory.appendingPathComponent("restored/journal.store"))
        let preview = try await restored.prepareRestore(data)
        XCTAssertEqual(preview.sessionCount, 1)
        XCTAssertEqual(preview.planCount, 1)
        let before = try await restored.load()
        XCTAssertEqual(before.sessions.count, 0)
        try await restored.confirmRestore(preview.id, confirmed: true)
        let after = try await restored.load()
        XCTAssertEqual(after, snapshot)
    }

    func testCorruptionVersionAndMissingReferencesAreRejectedWithoutChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore(url: directory.appendingPathComponent("journal.store"))
        let snapshot = try fixture()
        try await store.save(snapshot)
        var unsupported = snapshot; unsupported.formatVersion = 999
        var dangling = snapshot; dangling.sessions[0].planTaskID = UUID()
        let invalidArchives = [Data("invalid".utf8), try JSONEncoder().encode(unsupported),
                               try JSONEncoder().encode(dangling)]
        for data in invalidArchives {
            do { _ = try await store.prepareRestore(data); XCTFail("Accepted bad archive") } catch { }
            let current = try await store.load()
            XCTAssertEqual(current, snapshot)
        }
    }

    func testConfirmationAndRevisionRequiredAndPreviousSnapshotBackedUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore(url: directory.appendingPathComponent("journal.store"))
        let old = try fixture()
        try await store.save(old)
        let replacement = TrainingSnapshot()
        let preview = try await store.prepareRestore(BackupArchive.encode(replacement))
        do { try await store.confirmRestore(preview.id, confirmed: false); XCTFail("Missing confirmation") } catch { }
        let unchanged = try await store.load()
        XCTAssertEqual(unchanged, old)
        var edited = old; edited.sessions[0].note = "manual edit"
        try await store.save(edited)
        do { try await store.confirmRestore(preview.id, confirmed: true); XCTFail("Stale restore") } catch { }
        let newPreview = try await store.prepareRestore(BackupArchive.encode(replacement))
        try await store.confirmRestore(newPreview.id, confirmed: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try BackupArchive.decode(Data(contentsOf: XCTUnwrap(files.first))), edited)
        let replaced = try await store.load()
        XCTAssertEqual(replaced, replacement)
    }

    func testArchiveSizeLimitBeforeDecoding() {
        XCTAssertThrowsError(try BackupArchive.decode(Data(count: BackupArchive.maximumBytes + 1)))
    }
}
