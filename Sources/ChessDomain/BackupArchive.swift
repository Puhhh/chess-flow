import Foundation

public enum BackupArchive {
    public static let maximumBytes = 100 * 1024 * 1024
    public static func encode(_ snapshot: TrainingSnapshot) throws -> Data {
        try snapshot.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data.count <= maximumBytes else { throw DomainError.invalid("Архив превышает 100 MiB.") }
        return data
    }
    public static func decode(_ data: Data) throws -> TrainingSnapshot {
        guard data.count <= maximumBytes else { throw DomainError.invalid("Архив превышает 100 MiB.") }
        let snapshot = try JSONDecoder().decode(TrainingSnapshot.self, from: data)
        try snapshot.validate()
        return snapshot
    }
    public static func read(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw DomainError.invalid("Архив превышает 100 MiB.") }
        return data
    }
}
