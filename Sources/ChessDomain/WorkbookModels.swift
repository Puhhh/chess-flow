import Foundation

public struct WorkbookImportBatch: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let contentSHA256: String
    public let importedAt: Date
    public let insertedSessionIDs: [UUID]
    public let replacedSessionIDs: [UUID]

    public init(id: UUID = UUID(), contentSHA256: String, importedAt: Date = Date(),
                insertedSessionIDs: [UUID], replacedSessionIDs: [UUID]) {
        self.id = id
        self.contentSHA256 = contentSHA256
        self.importedAt = importedAt
        self.insertedSessionIDs = insertedSessionIDs
        self.replacedSessionIDs = replacedSessionIDs
    }
}
