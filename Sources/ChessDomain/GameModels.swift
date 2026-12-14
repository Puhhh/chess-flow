import Foundation

public extension Provider {
    var gameServiceName: String { self == .chessCom ? "Chess.com" : "Lichess" }
}

public enum GameSide: String, Codable, Sendable { case white, black }

public enum GameResult: String, Codable, Sendable {
    case whiteWin = "1-0", blackWin = "0-1", draw = "1/2-1/2"
}

public enum PlayerGameOutcome {
    case win, loss, draw
}

public enum GameSkipReason: String, Codable, Sendable, CaseIterable {
    case unfinished, variant, timeControl, participant, invalidPGN, metadata

    public var title: String {
        switch self {
        case .unfinished: "Нет подтверждённого результата"
        case .variant: "Неподдерживаемый вариант"
        case .timeControl: "Контроль вне стандартного рапида"
        case .participant: "Не удалось определить сторону игрока"
        case .invalidPGN: "Некорректная или неподдерживаемая запись ходов"
        case .metadata: "Некорректные сведения о партии"
        }
    }
}

public enum GameSyncStatus: Codable, Equatable, Sendable {
    case idle, loading, success, partial, cancelled
    case failure(String)

    public var title: String {
        switch self {
        case .idle: "Ожидает загрузки"
        case .loading: "Загрузка…"
        case .success: "Обновлено"
        case .partial: "Достигнут лимит. Продолжите следующим обновлением."
        case .cancelled: "Загрузка отменена"
        case .failure(let message): message
        }
    }
}

public struct LibraryGame: Codable, Equatable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String { "\(provider.rawValue):\(providerID)" }
    public let provider: Provider
    public let providerID: String
    public let connectionGeneration: UUID
    public let username: String
    public let endedAt: Date
    public let result: GameResult
    public let variant: String
    public let speed: String?
    public let timeControl: String
    public let baseSeconds: Int
    public let incrementSeconds: Int
    public var isTenPlusZero: Bool { baseSeconds == 600 && incrementSeconds == 0 }
    public let side: GameSide
    public var playerOutcome: PlayerGameOutcome {
        switch (result, side) {
        case (.draw, _): .draw
        case (.whiteWin, .white), (.blackWin, .black): .win
        default: .loss
        }
    }
    public let pgn: String
    public let archivedPGN: String?
    public let url: URL
    public let playerRating: Int?
    public var isAnalysisEligible: Bool {
        variant == "standard" && (speed ?? "rapid") == "rapid" && baseSeconds > 0 && !pgn.isEmpty
    }

    public init(connection: GameConnection, providerID: String, endedAt: Date, result: GameResult,
                variant: String, timeControl: String, baseSeconds: Int, incrementSeconds: Int,
                side: GameSide, pgn: String, url: URL, playerRating: Int? = nil, speed: String? = nil,
                archivedPGN: String? = nil) {
        provider = connection.provider
        connectionGeneration = connection.generation
        username = connection.username
        self.providerID = providerID
        self.endedAt = endedAt
        self.result = result
        self.variant = variant
        self.speed = speed
        self.timeControl = timeControl
        self.baseSeconds = baseSeconds
        self.incrementSeconds = incrementSeconds
        self.side = side
        self.pgn = pgn
        self.archivedPGN = archivedPGN
        self.url = url
        self.playerRating = playerRating
    }

    public func validate() throws {
        guard GameConnection.isValidUsername(username), (1...100).contains(providerID.utf8.count),
              providerID.utf8.allSatisfy(GameConnection.isIdentifierByte),
              Self.validArchiveLabel(variant), speed.map(Self.validArchiveLabel) ?? isAnalysisEligible,
              (0...86_400).contains(baseSeconds), (0...3_600).contains(incrementSeconds),
              baseSeconds > 0 || incrementSeconds == 0,
              (1...64).contains(timeControl.utf8.count),
              speed == nil || timeControl.utf8.allSatisfy({ (32...126).contains($0) }),
              GameConnection.validDate(endedAt), pgn.utf8.count <= 262_144,
              pgn.isEmpty || isAnalysisEligible, validGameURL,
              archivedPGN.map({ speed != nil && pgn.isEmpty && (1...262_144).contains($0.utf8.count) }) ?? true,
              playerRating.map({ (1...9_999).contains($0) }) ?? true else {
            throw DomainError.invalid("Некорректные сведения о сохранённой партии.")
        }
    }

    private static func validArchiveLabel(_ value: String) -> Bool {
        (1...32).contains(value.utf8.count) && value.utf8.allSatisfy(GameConnection.isIdentifierByte)
    }

    private var validGameURL: Bool {
        guard URLPolicy.browser(url), let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil else { return false }
        switch provider {
        case .chessCom:
            guard ["chess.com", "www.chess.com"].contains(components.host?.lowercased() ?? "") else { return false }
            let livePath = speed == nil ? components.path : components.percentEncodedPath
            if livePath == "/game/live/\(providerID)" { return true }
            guard speed != nil, !isAnalysisEligible else { return false }
            let parts = components.percentEncodedPath.split(separator: "/")
            if parts.count == 3, parts[0] == "game", parts[1] == "daily", Self.numericChessComID(parts[2]) {
                return components.percentEncodedPath == "/game/daily/\(parts[2])" && providerID == "daily-\(parts[2])"
            }
            if parts.count == 4, parts[0] == "variants", Self.validArchiveLabel(String(parts[1])),
               parts[2] == "game", Self.numericChessComID(parts[3]) {
                return components.percentEncodedPath == "/variants/\(parts[1])/game/\(parts[3])" &&
                    providerID == "variant-\(parts[1])-\(parts[3])"
            }
            return false
        case .lichess:
            let path = speed == nil ? components.path : components.percentEncodedPath
            return components.host?.lowercased() == "lichess.org" && path == "/\(providerID)"
        }
    }

    private static func numericChessComID(_ id: Substring) -> Bool {
        (1...20).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) }
    }
}

public struct GameSyncWindow: Codable, Equatable, Sendable {
    public let since: Date
    public let until: Date
    public var lichessPageUntil: Date?

    public init(since: Date, until: Date, lichessPageUntil: Date? = nil) {
        self.since = since
        self.until = until
        self.lichessPageUntil = lichessPageUntil
    }
}

public struct GameFullArchiveProgress: Codable, Equatable, Sendable {
    public let since: Date
    public let until: Date
    public var chessComBeforeMonth: Date?
    public var lichessPageUntil: Int64?

    public init(since: Date, until: Date) {
        self.since = since
        self.until = until
    }

    func validate(for provider: Provider) -> Bool {
        guard GameConnection.validDate(since), GameConnection.validDate(until), since <= until else { return false }
        switch provider {
        case .chessCom:
            return lichessPageUntil == nil &&
                (chessComBeforeMonth.map { GameConnection.validDate($0) && $0 <= until } ?? true)
        case .lichess:
            return chessComBeforeMonth == nil &&
                (lichessPageUntil.map { $0 >= 0 && Double($0) <= (until.timeIntervalSince1970 * 1_000).rounded() + 1 } ?? true)
        }
    }
}

public struct GameCacheEntry: Codable, Equatable, Sendable {
    public let body: Data
    public let etag: String?
    public let lastModified: String?
    public let freshUntil: Date?

    public init(body: Data, etag: String?, lastModified: String?, freshUntil: Date?) {
        self.body = body
        self.etag = etag
        self.lastModified = lastModified
        self.freshUntil = freshUntil
    }

    func validate() -> Bool {
        body.count <= 20 * 1_024 * 1_024 && [etag, lastModified].allSatisfy { header in
            guard let header else { return true }
            return (1...1_024).contains(header.utf8.count) && header.utf8.allSatisfy { (32...126).contains($0) }
        } && (freshUntil?.timeIntervalSince1970.isFinite ?? true)
    }
}

public struct GameConnection: Codable, Equatable, Sendable {
    public static let cacheBudget = 20 * 1_024 * 1_024
    public let provider: Provider
    public let username: String
    public let generation: UUID
    public var lastSuccessfulSync: Date?
    public var cursor: Date?
    public var status: GameSyncStatus = .idle
    public var skipped: [GameSkipReason: Int] = [:]
    public var pendingWindow: GameSyncWindow?
    public var fullArchiveCursor: Date?
    public var pendingFullArchive: GameFullArchiveProgress?
    public var rapidRating: Rating?
    public var retryAfter: Date?
    public var archiveCache: [String: GameCacheEntry] = [:]

    public init(provider: Provider, username: String, generation: UUID = UUID()) throws {
        guard Self.isValidUsername(username) else {
            throw DomainError.invalid("Ник должен содержать 1–32 латинские буквы, цифры, дефисы или подчёркивания.")
        }
        self.provider = provider
        self.username = username
        self.generation = generation
    }

    static func isValidUsername(_ username: String) -> Bool {
        (1...32).contains(username.utf8.count) && username.utf8.allSatisfy(isIdentifierByte)
    }

    static func isIdentifierByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
    }

    static func validDate(_ date: Date) -> Bool {
        (0...253_402_300_799).contains(date.timeIntervalSince1970)
    }

    public func validate() throws {
        let dates = [lastSuccessfulSync, cursor, fullArchiveCursor, retryAfter, pendingWindow?.since, pendingWindow?.until,
                     pendingWindow?.lichessPageUntil].compactMap { $0 }
        guard Self.isValidUsername(username), dates.allSatisfy(Self.validDate),
              pendingFullArchive?.validate(for: provider) ?? true,
              rapidRating.map({ provider == .lichess && $0.provider == provider && $0.source == .provider &&
                                $0.control == "rapid" && (1...9_999).contains($0.value) &&
                                Self.validDate($0.recordedAt) }) ?? true,
              skipped.values.allSatisfy({ $0 >= 0 }), archiveCache.count <= 4,
              archiveCache.allSatisfy({ $0.key.utf8.count <= 256 && $0.value.validate() }),
              archiveCache.values.reduce(0, { $0 + $1.body.count }) <= Self.cacheBudget,
              pendingWindow.map({ $0.since <= ($0.lichessPageUntil ?? $0.until) &&
                                  ($0.lichessPageUntil ?? $0.until) <= $0.until &&
                                  $0.until.timeIntervalSince($0.since) <= 30 * 86_400 }) ?? true else {
            throw DomainError.invalid("Некорректное состояние подключения к площадке.")
        }
    }
}

public struct GameLibrary: Codable, Equatable, Sendable {
    public var connections: [Provider: GameConnection] = [:]
    public var games: [String: LibraryGame] = [:]
    private var removedGameKeys: Set<String>?

    public init() {}

    public func gameDays(calendar: Calendar) -> [Date] {
        Set(games.values.map { calendar.startOfDay(for: $0.endedAt) }).sorted(by: >)
    }

    public func games(on day: Date, calendar: Calendar) -> [LibraryGame] {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return [] }
        return games.values.filter { $0.endedAt >= interval.start && $0.endedAt < interval.end }
            .sorted { ($0.endedAt, $0.key) > ($1.endedAt, $1.key) }
    }

    public func permitsImport(_ key: String) -> Bool {
        games[key] == nil && removedGameKeys?.contains(key) != true
    }

    public mutating func removeGame(_ key: String) {
        guard games.removeValue(forKey: key) != nil else { return }
        var removed = removedGameKeys ?? []
        removed.insert(key)
        removedGameKeys = removed
    }

    public mutating func setUsername(_ raw: String, for provider: Provider) throws {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            connections.removeValue(forKey: provider)
        } else if connections[provider]?.username.lowercased() != name.lowercased() {
            connections[provider] = try GameConnection(provider: provider, username: name)
        }
    }

    public var providerRatings: [Rating] {
        Provider.allCases.compactMap { provider in
            guard let connection = connections[provider] else { return nil }
            if let rating = connection.rapidRating { return rating }
            guard let latest = games.values.lazy.filter({
                $0.connectionGeneration == connection.generation && $0.provider == provider &&
                    $0.variant == "standard" && ($0.speed ?? "rapid") == "rapid" && $0.playerRating != nil
            }).max(by: { ($0.endedAt, $0.key) < ($1.endedAt, $1.key) }),
                  let value = latest.playerRating else { return nil }
            return Rating(provider: provider, value: value, recordedAt: latest.endedAt, source: .provider)
        }
    }

    public func validate() throws {
        if let removedGameKeys {
            guard removedGameKeys.allSatisfy({ key in
                let parts = key.split(separator: ":", maxSplits: 1)
                return parts.count == 2 && Provider(rawValue: String(parts[0])) != nil &&
                    (1...100).contains(parts[1].utf8.count) &&
                    parts[1].utf8.allSatisfy(GameConnection.isIdentifierByte) && games[key] == nil
            }) else { throw DomainError.invalid("Некорректный список удалённых партий.") }
        }
        for (provider, connection) in connections {
            guard provider == connection.provider else { throw DomainError.invalid("Площадка подключения не совпадает.") }
            try connection.validate()
        }
        for (key, game) in games {
            guard key == game.key else { throw DomainError.invalid("Идентификатор партии не совпадает.") }
            try game.validate()
        }
    }
}
