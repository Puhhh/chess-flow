import Foundation
import ChessDomain
import ChessRules

struct ArchiveList: Decodable { let archives: [String] }
struct ChessComArchive: Decodable { let games: [ChessComGame] }

struct LichessPublicProfile: Decodable {
    struct Performance: Decodable { let rating: Int }
    struct Performances: Decodable { let rapid: Performance? }
    let id: String
    let perfs: Performances
}

struct ChessComGame: Decodable {
    struct Player: Decodable {
        let username: String?
        let result: String?
        let rating: Int?
    }

    let url: String?
    let endTime: Int?
    let timeClass: String?
    let rules: String?
    let timeControl: String?
    let pgn: String?
    let white: Player?
    let black: Player?

    private enum CodingKeys: String, CodingKey {
        case url, rules, pgn, white, black
        case endTime = "end_time"
        case timeClass = "time_class"
        case timeControl = "time_control"
    }

    var endedAt: Date? { endTime.map { Date(timeIntervalSince1970: Double($0)) } }

    private var result: GameResult? {
        let losses = Set(["checkmated", "resigned", "timeout", "abandoned", "lose",
                          "kingofthehill", "threecheck", "bughousepartnerlose"])
        let draws = Set(["agreed", "repetition", "stalemate", "insufficient", "50move", "timevsinsufficient"])
        guard let white = white?.result, let black = black?.result else { return nil }
        if white == "win", losses.contains(black) { return .whiteWin }
        if black == "win", losses.contains(white) { return .blackWin }
        if draws.contains(white), draws.contains(black) { return .draw }
        return nil
    }

    func normalized(for connection: GameConnection, fullArchive: Bool = false) -> GameCandidate {
        guard let result else { return .skip(.unfinished) }
        if !fullArchive && rules != "chess" { return .skip(.variant) }
        guard let rules, let timeClass else { return .skip(.metadata) }
        let variant = rules == "chess" ? "standard" : rules
        let control = timeControl ?? "-"
        let clock = timeControl.flatMap(ClockControl.init)
        guard fullArchive || (timeClass == "rapid" && clock != nil) else {
            return .skip(.timeControl)
        }
        guard let side = participant(connection.username, white?.username, black?.username) else {
            return .skip(.participant)
        }
        guard let rawURL = url, let components = URLComponents(string: rawURL),
              let url = components.url, URLPolicy.browser(url),
              ["chess.com", "www.chess.com"].contains(components.host?.lowercased() ?? ""),
              components.query == nil, components.fragment == nil, let endedAt else {
            return .skip(.metadata)
        }
        guard let key = providerID(for: components.percentEncodedPath, fullArchive: fullArchive) else {
            return .skip(.metadata)
        }
        return validatedCandidate(connection: connection, providerID: key, endedAt: endedAt, result: result,
                                  variant: variant, timeControl: control, speed: timeClass, clock: clock,
                                  side: side, source: pgn, url: url,
                                  rating: side == .white ? white?.rating : black?.rating,
                                  fullArchive: fullArchive)
    }

    private func providerID(for path: String, fullArchive: Bool) -> String? {
        let parts = path.split(separator: "/")
        guard let id = parts.last, (1...20).contains(id.utf8.count),
              id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        if path == "/game/live/\(id)" { return String(id) }
        guard fullArchive else { return nil }
        if path == "/game/daily/\(id)" { return "daily-\(id)" }
        if parts.count == 4, path == "/variants/\(parts[1])/game/\(id)" { return "variant-\(parts[1])-\(id)" }
        return nil
    }
}

struct LichessGame: Decodable {
    struct Player: Decodable {
        struct User: Decodable { let id: String }
        let user: User?
        let rating: Int?
    }

    struct Players: Decodable {
        let white: Player
        let black: Player
    }

    struct Clock: Decodable {
        let initial: Int
        let increment: Int
    }

    let id: String?
    let createdAt: Int64
    let lastMoveAt: Int64?
    let variant: String?
    let speed: String?
    let status: String?
    let winner: String?
    let pgn: String?
    let players: Players?
    let clock: Clock?
    let daysPerTurn: Int?

    private var result: GameResult? {
        switch status {
        case "draw", "stalemate", "insufficientMaterialClaim":
            return winner == nil ? .draw : nil
        case "mate", "resign", "timeout", "outoftime", "cheat", "noStart", "variantEnd":
            switch winner {
            case "white": return .whiteWin
            case "black": return .blackWin
            case nil where status == "outoftime": return .draw
            default: return nil
            }
        default:
            return nil
        }
    }

    func normalized(for connection: GameConnection, fullArchive: Bool = false) -> GameCandidate {
        guard let result else { return .skip(.unfinished) }
        if !fullArchive && variant != "standard" { return .skip(.variant) }
        guard let variant, let speed else { return .skip(.metadata) }
        let clockControl = clock.map { "\($0.initial)+\($0.increment)" }
        let correspondenceControl = daysPerTurn.flatMap { days in
            (1...365).contains(days) ? "1/\(days * 86_400)" : nil
        }
        let timeControl = clockControl ?? correspondenceControl ?? "-"
        let clock = clockControl.flatMap(ClockControl.init)
        guard fullArchive || (speed == "rapid" && clock != nil) else {
            return .skip(.timeControl)
        }
        guard let side = participant(connection.username, players?.white.user?.id, players?.black.user?.id) else {
            return .skip(.participant)
        }
        guard let id, id.utf8.count == 8, id.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
        }), let url = URL(string: "https://lichess.org/\(id)"),
              let lastMoveAt, lastMoveAt >= createdAt else { return .skip(.metadata) }
        return validatedCandidate(connection: connection, providerID: id,
                                  endedAt: Date(timeIntervalSince1970: Double(lastMoveAt) / 1_000), result: result,
                                  variant: variant, timeControl: timeControl, speed: speed, clock: clock,
                                  side: side, source: pgn, url: url,
                                  rating: side == .white ? players?.white.rating : players?.black.rating,
                                  fullArchive: fullArchive)
    }
}

private func participant(_ username: String, _ white: String?, _ black: String?) -> GameSide? {
    let whiteMatches = white?.lowercased() == username.lowercased()
    let blackMatches = black?.lowercased() == username.lowercased()
    guard whiteMatches != blackMatches else { return nil }
    return whiteMatches ? .white : .black
}

private struct ClockControl {
    let base: Int
    let increment: Int

    init?(_ raw: String) {
        let parts = raw.split(separator: "+", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }), let base = Int(parts[0]), (1...86_400).contains(base),
        let increment = parts.count == 1 ? 0 : Int(parts[1]), (0...3_600).contains(increment) else {
            return nil
        }
        self.base = base
        self.increment = increment
    }
}

enum GameCandidate {
    case game(LibraryGame), skip(GameSkipReason)
}

private func validatedCandidate(connection: GameConnection, providerID: String, endedAt: Date, result: GameResult,
                                variant: String, timeControl: String, speed: String, clock: ClockControl?,
                                side: GameSide, source: String?, url: URL, rating: Int?, fullArchive: Bool) -> GameCandidate {
    var pgn = ""
    let boundedSource = source.flatMap { (1...262_144).contains($0.utf8.count) ? $0 : nil }
    if let source = boundedSource {
        let end = source.reversed().drop(while: \.isWhitespace).prefix(while: { !$0.isWhitespace })
        let terminal = String(end.prefix(8).reversed())
        if terminal == "*" || GameResult(rawValue: terminal).map({ $0 != result }) == true {
            return .skip(.unfinished)
        }
        if variant == "standard", speed == "rapid", clock != nil,
           let parsed = try? PGNGame.parse(source) {
            guard GameResult(rawValue: parsed.result) == result else { return .skip(.unfinished) }
            if !parsed.plies.isEmpty { pgn = source }
        }
    }
    guard fullArchive || !pgn.isEmpty else { return .skip(.invalidPGN) }
    let rating = rating.flatMap { (1...9_999).contains($0) ? $0 : nil }
    let game = LibraryGame(connection: connection, providerID: providerID, endedAt: endedAt, result: result,
                           variant: variant, timeControl: timeControl, baseSeconds: clock?.base ?? 0,
                           incrementSeconds: clock?.increment ?? 0, side: side, pgn: pgn, url: url,
                           playerRating: rating, speed: fullArchive ? speed : nil,
                           archivedPGN: fullArchive && pgn.isEmpty ? boundedSource : nil)
    guard (try? game.validate()) != nil else { return .skip(.metadata) }
    return .game(game)
}
