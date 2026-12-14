import Foundation
import XCTest
@testable import ChessDomain
@testable import ChessPersistence

final class StorageTests: XCTestCase, @unchecked Sendable {
    func testImportCreatesLogicalBackupAndInvalidCandidateLeavesCurrentState() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore(url: directory.appendingPathComponent("journal.store"))
        var original = TrainingSnapshot(); original.profile = try PlayerProfile()
        try await store.save(original)
        var imported = original
        imported.sessions = [TrainingSession(day: try LocalDay("2026-11-24"), activity: .tactics, result: .count(0))]
        try await store.saveImportedSnapshot(imported)
        let files = try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try BackupArchive.decode(Data(contentsOf: XCTUnwrap(files.first))), original)
        var invalid = imported; invalid.sessions[0].result = .count(-1)
        do { try await store.saveImportedSnapshot(invalid); XCTFail("Invalid import accepted") } catch { }
        let current = try await store.load()
        XCTAssertEqual(current, imported)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Backups").path).count, 1)
    }
    func testNewStoreDirectoryIsPrivateAndSharedExistingDirectoryIsRejected() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let privateDirectory = parent.appendingPathComponent("private")
        _ = try LocalStore(url: privateDirectory.appendingPathComponent("journal.store"))
        let permissions = try FileManager.default.attributesOfItem(atPath: privateDirectory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(try XCTUnwrap(permissions).intValue & 0o777, 0o700)
        let sharedDirectory = parent.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: sharedDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sharedDirectory.path)
        XCTAssertThrowsError(try LocalStore(url: sharedDirectory.appendingPathComponent("journal.store")))
        let unchanged = try FileManager.default.attributesOfItem(atPath: sharedDirectory.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(try XCTUnwrap(unchanged).intValue & 0o777, 0o755)
    }
    func testReopenPreservesProfileJournalPlanAndProvenance() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let profile = try PlayerProfile(budgetMinutes: 180, timeZoneID: "Europe/Moscow")
        let day = try LocalDay("2026-11-24")
        let session = TrainingSession(day: day, activity: .rushSurvival, actualMinutes: 12,
            result: .count(24), provenance: Provenance(source: "xlsx", fingerprint: "synthetic",
                sheet: "Шахматы_2026", coordinate: "F5", rawValue: "24", confirmed: true))
        let plan = DailyPlan(day: day, budgetMinutes: 180)
        var snapshot = TrainingSnapshot()
        snapshot.profile = profile; snapshot.sessions = [session]; snapshot.plans = [plan]
        try await writeAndRelease(snapshot, url: url)
        let reopened = try LocalStore(url: url)
        let loaded = try await reopened.load()
        XCTAssertEqual(loaded, snapshot)
    }

    private func writeAndRelease(_ snapshot: TrainingSnapshot, url: URL) async throws {
        let store = try LocalStore(url: url)
        try await store.save(snapshot)
    }

    func testInvalidWriteDoesNotReplaceExistingData() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore(url: directory.appendingPathComponent("journal.store"))
        var good = TrainingSnapshot(); good.profile = try PlayerProfile()
        try await store.save(good)
        var invalid = good; invalid.profile?.budgetMinutes = 10
        do { try await store.save(invalid); XCTFail("Accepted invalid profile") } catch { }
        let loaded = try await store.load()
        XCTAssertEqual(loaded, good)
    }

    func testSetupPreservesRatingSourceAndLocalDayAcrossTimezoneChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let instant = Date(timeIntervalSince1970: 1_700_000_000)
        var snapshot = TrainingSnapshot()
        try snapshot.configure(budgetMinutes: 150, timeZoneID: "Europe/Moscow", initialRating: 1458, now: instant)
        XCTAssertEqual(try snapshot.localDay(at: instant).value, "2023-11-15")
        try await writeAndRelease(snapshot, url: url)
        let store = try LocalStore(url: url)
        var restored = try await store.load()
        try restored.configure(budgetMinutes: 180, timeZoneID: "America/Los_Angeles", initialRating: 100, now: instant)
        XCTAssertEqual(try restored.localDay(at: instant).value, "2023-11-14")
        XCTAssertEqual(try restored.localDay(at: instant.addingTimeInterval(86_400)).value, "2023-11-15")
        XCTAssertEqual(restored.profile?.ratings.first?.value, 1458)
        XCTAssertEqual(restored.profile?.ratings.first?.source, .user)
        XCTAssertEqual(restored.profile?.ratings.first?.recordedAt, instant)
        try await store.save(restored)
        let reloaded = try await store.load()
        XCTAssertEqual(reloaded.profile?.budgetMinutes, 180)
        XCTAssertEqual(reloaded.profile?.timeZoneID, "America/Los_Angeles")
    }
}
