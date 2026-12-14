import Foundation
import SwiftData
import ChessDomain

enum StoreSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { .init(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [StateRecord.self] }

    @Model final class StateRecord {
        @Attribute(.unique) var key: String
        var payload: Data
        init(payload: Data) { key = "training"; self.payload = payload }
    }
}
enum StoreMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [StoreSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

/// Owns both container and context; only Sendable domain values leave this actor.
public actor LocalStore {
    private let container: ModelContainer
    private let context: ModelContext
    private let directory: URL
    private var revision: UInt64 = 0
    private var preparedRestore: (id: UUID, revision: UInt64, snapshot: TrainingSnapshot)?
    public init(url: URL) throws {
        directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o077 == 0 else {
            throw DomainError.invalid("Для личной истории нужен отдельный закрытый каталог данных (права 700).")
        }
        let schema = Schema(versionedSchema: StoreSchemaV1.self)
        let configuration = ModelConfiguration("ChessTrainer", schema: schema, url: url, cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, migrationPlan: StoreMigrationPlan.self, configurations: [configuration])
        context = ModelContext(container)
        context.autosaveEnabled = false
    }
    public static func defaultURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
            .appendingPathComponent("ChessTrainer", isDirectory: true).appendingPathComponent("journal.store")
    }
    public func load() throws -> TrainingSnapshot {
        let records = try context.fetch(FetchDescriptor<StoreSchemaV1.StateRecord>())
        guard records.count <= 1 else { throw DomainError.invalid("Повреждено локальное хранилище.") }
        guard let record = records.first else { return TrainingSnapshot() }
        return try BackupArchive.decode(record.payload)
    }
    public func save(_ snapshot: TrainingSnapshot) throws {
        let payload = try BackupArchive.encode(snapshot)
        do {
            let records = try context.fetch(FetchDescriptor<StoreSchemaV1.StateRecord>())
            guard records.count <= 1 else { throw DomainError.invalid("Повреждено локальное хранилище.") }
            if let record = records.first { record.payload = payload }
            else { context.insert(StoreSchemaV1.StateRecord(payload: payload)) }
            try context.save()
            revision &+= 1
        } catch {
            context.rollback()
            throw error
        }
    }

    public func exportArchive() throws -> Data { try BackupArchive.encode(load()) }
    public func saveImportedSnapshot(_ snapshot: TrainingSnapshot) throws {
        try snapshot.validate()
        try backupBeforeReplacement()
        try save(snapshot)
    }

    /// Produces a logical consistent snapshot, independent of SQLite's WAL files.
    @discardableResult
    public func backupBeforeReplacement() throws -> URL {
        let data = try exportArchive()
        let backupDirectory = directory.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let url = backupDirectory.appendingPathComponent("before-\(UUID().uuidString).json")
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    public func prepareRestore(_ data: Data) async throws -> RestorePreview {
        preparedRestore = nil
        let snapshot = try BackupArchive.decode(data)
        let startingRevision = revision
        let temporaryDirectory = directory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let verified = try await Self.verifyInTemporaryStore(snapshot, directory: temporaryDirectory)
        guard startingRevision == revision else { throw DomainError.invalid("Данные изменились. Повторите проверку копии.") }
        let id = UUID()
        preparedRestore = (id, revision, verified)
        return RestorePreview(id: id, sessionCount: verified.sessions.count, planCount: verified.plans.count)
    }
    private static func verifyInTemporaryStore(_ snapshot: TrainingSnapshot, directory: URL) async throws -> TrainingSnapshot {
        let temporary = try LocalStore(url: directory.appendingPathComponent("journal.store"))
        try await temporary.save(snapshot)
        return try await temporary.load()
    }
    public func confirmRestore(_ id: UUID, confirmed: Bool) throws {
        guard confirmed, let prepared = preparedRestore, prepared.id == id,
              prepared.revision == revision else {
            throw DomainError.invalid("Требуется актуальный предпросмотр и подтверждение восстановления.")
        }
        try backupBeforeReplacement()
        // The single-record SwiftData transaction replaces the entire validated state atomically.
        try save(prepared.snapshot)
        preparedRestore = nil
    }
}

public struct RestorePreview: Identifiable, Sendable {
    public let id: UUID
    public let sessionCount: Int
    public let planCount: Int
}
