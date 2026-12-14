import Foundation
import ChessDomain

public enum GameSyncMode: Sendable {
    case recentRapid, fullArchive
}

public actor GameSyncService {
    public typealias Checkpoint = @Sendable (GameLibrary) async throws -> Void

    private static let day: TimeInterval = 86_400
    private static let gameLimit = 100
    private let transport: any GameHTTPTransport
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private var busy = false

    public init(transport: any GameHTTPTransport = URLSessionGameTransport(),
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = {
                    try await Task.sleep(for: .seconds($0))
                }) {
        self.transport = transport
        self.pause = pause
    }

    public func sync(provider: Provider, library: GameLibrary, now: Date = .now, mode: GameSyncMode = .recentRapid,
                     checkpoint: Checkpoint? = nil) async -> GameLibrary {
        guard !busy, var connection = library.connections[provider], connection.provider == provider,
              (try? connection.validate()) != nil,
              now.timeIntervalSince1970.isFinite, now.timeIntervalSince1970 >= 1_356_998_401,
              now.timeIntervalSince1970 <= 253_402_300_799 else { return library }
        if let retryAfter = connection.retryAfter, retryAfter > now { return library }
        busy = true
        defer { busy = false }
        if mode == .fullArchive {
            return await syncFullArchive(connection: connection, library: library, now: now, checkpoint: checkpoint)
        }
        var state = SyncState(library: library, connection: connection)
        let minimum = Date(timeIntervalSince1970: 1_356_998_400.070)
        let overlap = connection.cursor?.addingTimeInterval(-2 * Self.day) ?? now.addingTimeInterval(-30 * Self.day)
        let since = min(now, max(minimum, overlap))
        let window = connection.pendingWindow ?? GameSyncWindow(since: since, until: min(now, since.addingTimeInterval(30 * Self.day)))
        if connection.pendingWindow == nil { connection.skipped = [:] }
        connection.pendingWindow = window
        connection.retryAfter = nil
        connection.status = .partial
        state.connection = connection
        do {
            try Task.checkCancellation()
            let complete: Bool
            switch provider {
            case .chessCom:
                complete = try await syncChessCom(window: window, now: now, state: &state, checkpoint: checkpoint)
            case .lichess:
                complete = try await syncLichess(window: window, now: now, state: &state, checkpoint: checkpoint)
            }
            try Task.checkCancellation()
            if complete {
                state.connection.cursor = max(window.until, state.connection.cursor ?? window.until)
                state.connection.lastSuccessfulSync = now
                state.connection.pendingWindow = nil
                state.connection.status = .success
            }
            try await state.publish(checkpoint)
        } catch {
            let previousProgress = state.committed.connections[provider]?.pendingWindow
            state.library = state.committed
            state.connection = state.committed.connections[provider] ?? connection
            state.connection.pendingWindow = previousProgress ?? window
            if Task.isCancelled || error is CancellationError {
                state.connection.status = .cancelled
            } else if let problem = error as? SyncProblem {
                state.connection.status = .failure(problem.text)
                if case .limited(let retryAfter) = problem { state.connection.retryAfter = retryAfter }
            } else {
                state.connection.status = .failure(SyncProblem.unavailable.text)
            }
            // A cancelled caller may be unable to write, but can still persist this returned state.
            _ = try? await state.publish(checkpoint)
        }
        return state.library
    }

    public func refreshLichessRapidRating(library: GameLibrary, now: Date = .now,
                                          checkpoint: Checkpoint? = nil) async -> GameLibrary {
        guard !busy, let connection = library.connections[.lichess], connection.provider == .lichess,
              (try? connection.validate()) != nil, (0...253_402_300_799).contains(now.timeIntervalSince1970),
              connection.retryAfter.map({ $0 <= now }) ?? true else { return library }
        busy = true
        defer { busy = false }
        var state = SyncState(library: library, connection: connection)
        do {
            try await fetchLichessRapidRating(now: now, state: &state)
            try await state.publish(checkpoint)
        } catch SyncProblem.limited(let retryAfter) {
            state.connection.retryAfter = retryAfter
            state.connection.status = .failure(SyncProblem.limited(retryAfter).text)
            try? await state.publish(checkpoint)
        } catch {
            return library
        }
        return state.committed
    }

    private func syncFullArchive(connection: GameConnection, library: GameLibrary, now: Date,
                                 checkpoint: Checkpoint?) async -> GameLibrary {
        var state = SyncState(library: library, connection: connection)
        let overlap = connection.provider == .chessCom
            ? connection.fullArchiveCursor?.addingTimeInterval(-2 * Self.day) : nil
        let since = min(now, max(Date(timeIntervalSince1970: 0), overlap ?? Date(timeIntervalSince1970: 0)))
        let window = connection.pendingFullArchive ?? GameFullArchiveProgress(since: since, until: now)
        if connection.pendingFullArchive == nil { state.connection.skipped = [:] }
        state.connection.pendingFullArchive = window
        state.connection.status = .partial
        state.connection.retryAfter = nil
        do {
            try Task.checkCancellation()
            switch connection.provider {
            case .chessCom:
                try await syncFullChessCom(window: window, now: now, state: &state, checkpoint: checkpoint)
            case .lichess:
                if connection.pendingFullArchive == nil || connection.rapidRating == nil {
                    do { try await fetchLichessRapidRating(now: now, state: &state) }
                    catch let error as SyncProblem {
                        if case .limited = error { throw error }
                        // A profile failure must not replace the rating or stop the games export.
                    }
                    try await state.publish(checkpoint)
                }
                try await syncFullLichess(window: window, now: now, state: &state, checkpoint: checkpoint)
            }
            try Task.checkCancellation()
            state.connection.fullArchiveCursor = max(window.until, state.connection.fullArchiveCursor ?? window.until)
            state.connection.lastSuccessfulSync = now
            state.connection.pendingFullArchive = nil
            state.connection.status = .success
            try await state.publish(checkpoint)
        } catch {
            let latest = state.committed.connections[connection.provider] ?? connection
            state.library = state.committed
            state.connection = latest
            state.connection.pendingFullArchive = latest.pendingFullArchive ?? window
            state.connection.retryAfter = nil
            if Task.isCancelled || error is CancellationError {
                state.connection.status = .cancelled
            } else if let problem = error as? SyncProblem {
                state.connection.status = .failure(problem.text)
                if case .limited(let retryAfter) = problem { state.connection.retryAfter = retryAfter }
            } else {
                state.connection.status = .failure(SyncProblem.unavailable.text)
            }
            // Keep the status available to a caller that can save after cancellation.
            try? await state.publish(checkpoint)
        }
        return state.library
    }

    private func fetchLichessRapidRating(now: Date, state: inout SyncState) async throws {
        let username = state.connection.username.lowercased()
        guard let url = URL(string: "https://lichess.org/api/user/\(username)?profile=false") else {
            throw SyncProblem.endpoint
        }
        let response = try await fetch(url, accept: "application/json", cache: nil, now: now)
        guard response.status == 200 else { throw SyncProblem.interrupted }
        let profile: LichessPublicProfile = try decode(response.body)
        guard profile.id.lowercased() == username else { throw SyncProblem.interrupted }
        if let rating = profile.perfs.rapid?.rating {
            guard (1...9_999).contains(rating) else { throw SyncProblem.interrupted }
            state.connection.rapidRating = Rating(provider: .lichess, value: rating, recordedAt: now, source: .provider)
        }
        state.connection.retryAfter = nil
    }

    private func syncFullChessCom(window: GameFullArchiveProgress, now: Date, state: inout SyncState,
                                 checkpoint: Checkpoint?) async throws {
        let (months, indexURL, indexCache) = try await chessComIndex(state.connection, now: now)
        let first = monthStart(window.since)
        let last = monthStart(window.until)
        let visibleMonths = months.filter { entry in
            entry.month >= first && entry.month <= last &&
                (window.chessComBeforeMonth.map { entry.month < $0 } ?? true)
        }
        // Cache the index, leaving response bodies out of the archived snapshot.
        state.connection.archiveCache = [:]
        state.connection.cacheArchive(indexCache, for: indexURL.absoluteString)
        for month in visibleMonths {
            let (body, _) = try await fetchCached(month.url, nil, now)
            let archive: ChessComArchive = try decode(body)
            var skips: [GameSkipReason: Int] = [:]
            var saved = state.added
            for row in archive.games {
                try Task.checkCancellation()
                guard let endedAt = row.endedAt else {
                    skips[.metadata, default: 0] += 1
                    continue
                }
                guard endedAt >= window.since, endedAt <= window.until else { continue }
                switch row.normalized(for: state.connection, fullArchive: true) {
                case .skip(let reason): skips[reason, default: 0] += 1
                case .game(let game): state.insert(game)
                }
                if state.added - saved == Self.gameLimit {
                    try await state.publish(checkpoint)
                    saved = state.added
                }
            }
            state.connection.skipped.merge(skips, uniquingKeysWith: +)
            state.connection.pendingFullArchive?.chessComBeforeMonth = month.month
            try await state.publish(checkpoint)
        }
    }

    private func syncFullLichess(window: GameFullArchiveProgress, now: Date, state: inout SyncState,
                                 checkpoint: Checkpoint?) async throws {
        var until = window.lichessPageUntil ?? (milliseconds(window.until) + 1)
        while true {
            let rows = try await lichessPage(connection: state.connection, since: nil, until: until, now: now)
            var skips: [GameSkipReason: Int] = [:]
            for row in rows {
                try Task.checkCancellation()
                if let ended = row.lastMoveAt, ended > milliseconds(window.until) { continue }
                switch row.normalized(for: state.connection, fullArchive: true) {
                case .skip(let reason): skips[reason, default: 0] += 1
                case .game(let game): state.insert(game)
                }
            }
            state.connection.skipped.merge(skips, uniquingKeysWith: +)
            if rows.count < Self.gameLimit { return }
            guard let tail = rows.last else { return }
            // The service's exclusive upper bound includes the boundary millisecond on the next page.
            let boundary = tail.createdAt + 1
            if boundary >= until {
                try await state.publish(checkpoint)
                throw SyncProblem.paging
            }
            until = boundary
            state.connection.pendingFullArchive?.lichessPageUntil = boundary
            try await state.publish(checkpoint)
        }
    }

    private func chessComIndex(_ connection: GameConnection, now: Date) async throws -> ([MonthArchive], URL, GameCacheEntry?) {
        let root = "https://api.chess.com/pub/player/\(connection.username.lowercased())/games"
        guard let url = URL(string: root + "/archives") else { throw SyncProblem.endpoint }
        let (body, cache) = try await fetchCached(url, connection.archiveCache[url.absoluteString], now)
        let list: ArchiveList = try decode(body)
        let months = Set(try list.archives.map { try archiveURL($0, root: root) }).sorted { $0.month > $1.month }
        return (months, url, cache)
    }

    private func syncChessCom(window: GameSyncWindow, now: Date, state: inout SyncState,
                              checkpoint: Checkpoint?) async throws -> Bool {
        let (entries, indexURL, indexCache) = try await chessComIndex(state.connection, now: now)
        let months = entries.filter { $0.month >= monthStart(window.since) && $0.month <= monthStart(window.until) }
        let keep = Set(months.map { $0.url.absoluteString } + [indexURL.absoluteString])
        state.connection.archiveCache = state.connection.archiveCache.filter { keep.contains($0.key) }
        state.connection.cacheArchive(indexCache, for: indexURL.absoluteString)

        var skips: [GameSkipReason: Int] = [:]
        for month in months {
            try Task.checkCancellation()
            let key = month.url.absoluteString
            let (body, cache) = try await fetchCached(month.url, state.connection.archiveCache[key], now)
            let archive: ChessComArchive = try decode(body)
            state.connection.cacheArchive(cache, for: key)
            let ordered = archive.games.sorted { ($0.endTime ?? 0, $0.url ?? "") > ($1.endTime ?? 0, $1.url ?? "") }
            for row in ordered {
                try Task.checkCancellation()
                guard let endedAt = row.endedAt else {
                    skips[.metadata, default: 0] += 1
                    continue
                }
                guard endedAt >= window.since, endedAt <= window.until else { continue }
                let candidate = row.normalized(for: state.connection)
                switch candidate {
                case .skip(let reason):
                    skips[reason, default: 0] += 1
                case .game(let game):
                    guard state.library.permitsImport(game.key) else { continue }
                    if state.added == Self.gameLimit {
                        state.connection.skipped = skips
                        try await state.publish(checkpoint)
                        return false
                    }
                    state.insert(game)
                }
            }
            state.connection.skipped = skips
            try await state.publish(checkpoint)
        }
        return true
    }

    private func syncLichess(window: GameSyncWindow, now: Date, state: inout SyncState,
                             checkpoint: Checkpoint?) async throws -> Bool {
        let since = milliseconds(window.since)
        let until = milliseconds(window.lichessPageUntil ?? window.until)
        let rows = try await lichessPage(connection: state.connection, since: since, until: until, now: now)
        for row in rows {
            try Task.checkCancellation()
            if let ended = row.lastMoveAt, ended > milliseconds(window.until) {
                state.connection.skipped[.metadata, default: 0] += 1
                continue
            }
            switch row.normalized(for: state.connection) {
            case .skip(let reason): state.connection.skipped[reason, default: 0] += 1
            case .game(let game): state.insert(game)
            }
        }
        if rows.count == Self.gameLimit, let tail = rows.last {
            // Include the boundary millisecond next time so ties cannot be skipped.
            let boundary = tail.createdAt + 1
            guard boundary < until else {
                try await state.publish(checkpoint)
                throw SyncProblem.paging
            }
            state.connection.pendingWindow?.lichessPageUntil = Date(timeIntervalSince1970: Double(boundary) / 1_000)
            try await state.publish(checkpoint)
            return false
        }
        return true
    }

    private func lichessPage(connection: GameConnection, since: Int64?, until: Int64, now: Date) async throws -> [LichessGame] {
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "lichess.org"
        endpoint.path = "/api/games/user/\(connection.username.lowercased())"
        var query = [("until", String(until)), ("max", String(Self.gameLimit)), ("sort", "dateDesc"),
                     ("ongoing", "false"), ("finished", "true"), ("pgnInJson", "true")]
        if let since { query += [("since", String(since)), ("perfType", "rapid")] }
        endpoint.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = endpoint.url else { throw SyncProblem.endpoint }
        let response = try await fetch(url, accept: "application/x-ndjson", cache: nil, now: now)
        guard response.status == 200 else { throw SyncProblem.interrupted }
        let page = response.body
        guard page.isEmpty || page.last == 10 else { throw SyncProblem.interrupted }
        let rows: [LichessGame] = try page.split(separator: 10).compactMap { line in
            try Task.checkCancellation()
            if line.allSatisfy({ [9, 13, 32].contains($0) }) { return nil }
            return try decode(Data(line))
        }
        guard rows.count <= Self.gameLimit,
              rows.allSatisfy({ ((since ?? 0)...until).contains($0.createdAt) }),
              zip(rows, rows.dropFirst()).allSatisfy({ $0.createdAt >= $1.createdAt }) else {
            throw SyncProblem.interrupted
        }
        return rows
    }

    private func fetchCached(_ url: URL, _ cache: GameCacheEntry?, _ now: Date) async throws -> (Data, GameCacheEntry?) {
        if let cache, let freshUntil = cache.freshUntil, freshUntil > now { return (cache.body, cache) }
        let response = try await fetch(url, accept: "application/json", cache: cache, now: now)
        if response.status == 304 {
            guard let cache else { throw SyncProblem.interrupted }
            let updated = HTTPGameResponse(status: 304, headers: response.headers, body: cache.body)
            return (cache.body, updated.cacheEntry(now: now, previous: cache))
        }
        return (response.body, response.cacheEntry(now: now, previous: nil))
    }

    private func fetch(_ url: URL, accept: String, cache: GameCacheEntry?, now: Date) async throws -> HTTPGameResponse {
        guard GameEndpoint.valid(url) else { throw SyncProblem.endpoint }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue("ChessFlow/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(cache?.etag, forHTTPHeaderField: "If-None-Match")
        request.setValue(cache?.lastModified, forHTTPHeaderField: "If-Modified-Since")
        var elapsed: TimeInterval = 0
        let start = ContinuousClock.now
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let response: HTTPGameResponse
            do {
                response = try await transport.fetch(request)
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                guard [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
                    .contains(error.code), attempt < 2 else { throw SyncProblem.unavailable }
                let delay = Double(attempt + 1)
                try await pause(delay)
                elapsed += delay
                continue
            }
            try Task.checkCancellation()
            guard response.body.count <= URLSessionGameTransport.bodyLimit else { throw SyncProblem.tooLarge }
            switch response.status {
            case 200, 304: return response
            case 404, 410: throw SyncProblem.notFound
            case 300...399: throw SyncProblem.endpoint
            case 429:
                let advance = start.duration(to: .now).components
                let current = now.addingTimeInterval(max(elapsed, Double(advance.seconds) + Double(advance.attoseconds) / 1e18))
                let minimum: TimeInterval = url.host == "lichess.org" ? 60 : Double(attempt + 1)
                let delay = max(minimum, retryDelay(response.header("Retry-After"), current))
                guard attempt < 2, delay <= 10 else { throw SyncProblem.limited(current.addingTimeInterval(delay)) }
                try await pause(delay)
                elapsed += delay
            case 500...599 where attempt < 2:
                let delay = Double(attempt + 1)
                try await pause(delay)
                elapsed += delay
            default: throw SyncProblem.unavailable
            }
        }
        throw SyncProblem.unavailable
    }

    private func retryDelay(_ value: String?, _ now: Date) -> TimeInterval {
        guard let value else { return 0 }
        if let seconds = Double(value), seconds.isFinite { return max(0, min(seconds, 86_400)) }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return max(0, min(date.date(from: value)?.timeIntervalSince(now) ?? 0, 86_400))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw SyncProblem.interrupted }
    }

    private struct MonthArchive: Hashable {
        let url: URL
        let month: Date
    }

    private func archiveURL(_ value: String, root: String) throws -> MonthArchive {
        guard let url = URL(string: value), GameEndpoint.valid(url), value.hasPrefix(root + "/") else {
            throw SyncProblem.endpoint
        }
        let parts = value.dropFirst(root.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
              let year = Int(parts[0]), (2000...9999).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              parts.joined().utf8.allSatisfy({ (48...57).contains($0) }),
              let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: 1)) else {
            throw SyncProblem.endpoint
        }
        return MonthArchive(url: url, month: date)
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func monthStart(_ date: Date) -> Date {
        utcCalendar.dateInterval(of: .month, for: date)!.start
    }

    private func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }
}

private extension GameConnection {
    mutating func cacheArchive(_ entry: GameCacheEntry?, for key: String) {
        archiveCache[key] = entry
        var bytes = archiveCache.values.reduce(0) { $0 + $1.body.count }
        for existing in archiveCache.keys.sorted() where existing != key && bytes > Self.cacheBudget {
            bytes -= archiveCache.removeValue(forKey: existing)?.body.count ?? 0
        }
    }
}

private struct SyncState {
    var library: GameLibrary
    var committed: GameLibrary
    var connection: GameConnection
    var added = 0

    init(library: GameLibrary, connection: GameConnection) {
        self.library = library
        committed = library
        self.connection = connection
    }

    mutating func insert(_ game: LibraryGame) {
        if let existing = library.games[game.key] {
            guard existing.connectionGeneration == game.connectionGeneration, existing.pgn.isEmpty,
                  game.isAnalysisEligible else { return }
        } else {
            guard library.permitsImport(game.key) else { return }
        }
        library.games[game.key] = game
        added += 1
    }

    mutating func publish(_ checkpoint: GameSyncService.Checkpoint?) async throws {
        library.connections[connection.provider] = connection
        do { try await checkpoint?(library) }
        catch is CancellationError { throw CancellationError() }
        catch let error as DomainError where error == .invalid("Архив превышает 100 MiB.") {
            throw SyncProblem.capacity
        }
        catch { throw SyncProblem.storage }
        committed = library
    }
}
