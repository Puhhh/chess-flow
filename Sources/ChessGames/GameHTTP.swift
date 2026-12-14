import Foundation
import ChessDomain

public struct HTTPGameResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    func header(_ key: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }
}

public protocol GameHTTPTransport: Sendable {
    func fetch(_ request: URLRequest) async throws -> HTTPGameResponse
}

public struct URLSessionGameTransport: GameHTTPTransport {
    static let bodyLimit = 20 * 1_024 * 1_024

    public init() {}

    public func fetch(_ request: URLRequest) async throws -> HTTPGameResponse {
        guard let url = request.url, GameEndpoint.valid(url) else { throw SyncProblem.endpoint }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, rawResponse) = try await session.bytes(for: request, delegate: RedirectPolicy(origin: url))
        guard let response = rawResponse as? HTTPURLResponse,
              let finalURL = response.url, GameEndpoint.valid(finalURL), finalURL.host == url.host else {
            throw SyncProblem.endpoint
        }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { headers, pair in
            guard let name = pair.key as? String else { return }
            headers[name] = String(describing: pair.value)
        }
        guard response.statusCode == 200 else {
            return HTTPGameResponse(status: response.statusCode, headers: headers, body: Data())
        }
        guard response.expectedContentLength <= Self.bodyLimit else { throw SyncProblem.tooLarge }
        var body = Data()
        if response.expectedContentLength > 0 { body.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard body.count < Self.bodyLimit else { throw SyncProblem.tooLarge }
            body.append(byte)
            if body.count.isMultiple(of: 16_384) { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        if encoding == nil || encoding == "identity", response.expectedContentLength >= 0,
           body.count != response.expectedContentLength {
            throw SyncProblem.interrupted
        }
        return HTTPGameResponse(status: 200, headers: headers, body: body)
    }
}

private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    let origin: URL
    init(origin: URL) { self.origin = origin }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, GameEndpoint.valid(url), url.host == origin.host,
              url.path.lowercased() == origin.path.lowercased(), url.query == origin.query else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum GameEndpoint {
    static func valid(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.user == nil, components.password == nil,
              components.port == nil || components.port == 443, components.fragment == nil else {
            return false
        }
        let path = components.percentEncodedPath
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        switch components.host {
        case "api.chess.com":
            guard components.query == nil, (6...7).contains(parts.count), parts[0].isEmpty, parts[1] == "pub",
                  parts[2] == "player", validUsername(parts[3]), parts[4] == "games" else { return false }
            if parts.count == 6 { return parts[5] == "archives" }
            return parts[5].utf8.count == 4 && parts[6].utf8.count == 2 &&
                parts[5].utf8.allSatisfy(isDigit) && parts[6].utf8.allSatisfy(isDigit)
        case "lichess.org":
            guard parts.first?.isEmpty == true, parts.last.map(validUsername) == true else { return false }
            if parts.count == 4, parts[1] == "api", parts[2] == "user" {
                return components.percentEncodedQuery == "profile=false"
            }
            return parts.count == 5 && parts[1] == "api" && parts[2] == "games" && parts[3] == "user"
        default:
            return false
        }
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private static func validUsername(_ value: Substring) -> Bool {
        (1...32).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || isDigit($0) || $0 == 45 || $0 == 95
        }
    }
}

enum SyncProblem: Error {
    case endpoint, tooLarge, interrupted, unavailable, notFound, limited(Date), paging, storage, capacity

    var text: String {
        switch self {
        case .endpoint: "Площадка вернула недопустимый адрес."
        case .tooLarge: "Ответ площадки превышает лимит 20 МиБ."
        case .interrupted: "Площадка вернула неполный или некорректный ответ."
        case .unavailable: "Не удалось загрузить партии. Сохранённая библиотека доступна."
        case .notFound: "Площадка не нашла ник или запрошенный архив."
        case .limited: "Площадка ограничила частоту запросов. Повторите загрузку после паузы."
        case .paging: "Площадка вернула неоднозначную границу страницы. Прогресс загрузки сохранён."
        case .storage: "Не удалось сохранить обновление библиотеки."
        case .capacity: "Локальное хранилище достигло лимита 100 МиБ. Сохранённый прогресс доступен."
        }
    }
}

extension HTTPGameResponse {
    func cacheEntry(now: Date, previous: GameCacheEntry?) -> GameCacheEntry? {
        let directives = (header("Cache-Control") ?? "").lowercased().split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard !directives.contains("no-store") else { return nil }
        let maxAge = directives.first { $0.hasPrefix("max-age=") }.flatMap { Double($0.dropFirst(8)) }
        let age = header("Age").flatMap(Double.init) ?? 0
        let freshUntil: Date?
        if !directives.contains("no-cache"), let maxAge, maxAge.isFinite, age.isFinite {
            freshUntil = now.addingTimeInterval(max(0, min(maxAge - max(0, age), 43_200)))
        } else {
            freshUntil = nil
        }
        return GameCacheEntry(body: body, etag: safeHeader("ETag") ?? previous?.etag,
                              lastModified: safeHeader("Last-Modified") ?? previous?.lastModified,
                              freshUntil: freshUntil)
    }

    func safeHeader(_ key: String) -> String? {
        guard let value = header(key), (1...1_024).contains(value.utf8.count),
              value.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return value
    }
}
