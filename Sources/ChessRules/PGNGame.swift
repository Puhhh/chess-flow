import Foundation

public struct PGNPly: Sendable {
    public let fenBefore: String
    public let fenAfter: String
    public let uci: String
    public let san: String
    public let sideToMove: ChessSide
}

public struct PGNGame: Sendable {
    public let initialFEN: String
    public let tags: [String: String]
    public let plies: [PGNPly]
    public let result: String

    public static func parse(_ source: String) throws -> Self {
        guard source.utf8.count <= 262_144 else { throw PGNError.invalidNotation }
        var tokens = PGNTokens(source)
        let tags = try tokens.tags()
        guard tags["Variant"].map({ $0.lowercased() == "standard" }) ?? true,
              tags["SetUp"].map({ ["0", "1"].contains($0) }) ?? true,
              (tags["SetUp"] == "1") == (tags["FEN"] != nil) else { throw PGNError.invalidNotation }
        var position = try Position(tags["FEN"] ?? Position.standard)
        let initialFEN = position.fen
        var plies: [PGNPly] = []
        var result: String?
        while let token = try tokens.next() {
            guard result == nil else { throw PGNError.invalidNotation }
            if ["1-0", "0-1", "1/2-1/2", "*"].contains(token) {
                result = token
                continue
            }
            guard plies.count < 1_000 else { throw PGNError.invalidNotation }
            let san = String(token.dropLast(token.reversed().prefix { "!?".contains($0) }.count))
            let suffix = san.last.flatMap { "+#".contains($0) ? $0 : nil }
            let stem = suffix == nil ? san : String(san.dropLast())
            let legal = position.legalMoves()
            guard let move = legal.first(where: { position.sanStem($0, legal: legal) == stem }) else {
                throw PGNError.illegalMove(plies.count + 1)
            }
            let next = position.applying(move)
            let suffixExpected: Character? = next.inCheck(next.side) ? (next.legalMoves().isEmpty ? "#" : "+") : nil
            guard suffix == suffixExpected else { throw PGNError.illegalMove(plies.count + 1) }
            plies.append(PGNPly(fenBefore: position.fen, fenAfter: next.fen, uci: move.uci,
                                san: san, sideToMove: position.side))
            position = next
        }
        guard let result, tags["Result"].map({ $0 == result }) ?? true else { throw PGNError.invalidNotation }
        if position.legalMoves().isEmpty {
            let expected = position.inCheck(position.side) ? (position.side == .white ? "0-1" : "1-0") : "1/2-1/2"
            guard result == expected else { throw PGNError.invalidNotation }
        }
        return Self(initialFEN: initialFEN, tags: tags, plies: plies, result: result)
    }
}

private struct PGNTokens {
    var input: Substring

    init(_ source: String) { input = source.drop(while: { $0 == "\u{FEFF}" }) }

    mutating func tags() throws -> [String: String] {
        var tags: [String: String] = [:]
        try skipTrivia()
        while input.first == "[" {
            input.removeFirst()
            skipSpace()
            let key = String(input.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
            input.removeFirst(key.count)
            skipSpace()
            guard !key.isEmpty, tags[key] == nil, input.first == "\"" else { throw PGNError.invalidNotation }
            input.removeFirst()
            var value = ""
            var closed = false
            while let char = input.popFirst() {
                if char == "\"" { closed = true; break }
                guard !char.isNewline else { throw PGNError.invalidNotation }
                if char == "\\" {
                    guard let escaped = input.popFirst(), escaped == "\\" || escaped == "\"" else {
                        throw PGNError.invalidNotation
                    }
                    value.append(escaped)
                } else {
                    value.append(char)
                }
            }
            skipSpace()
            guard closed, input.popFirst() == "]" else { throw PGNError.invalidNotation }
            tags[key] = value
            try skipTrivia()
        }
        return tags
    }

    mutating func next() throws -> String? {
        var depth = 0
        while let char = input.first {
            switch char {
            case _ where char.isWhitespace:
                skipSpace()
            case "{", ";":
                try skipTrivia()
            case "(":
                depth += 1
                input.removeFirst()
            case ")":
                guard depth > 0 else { throw PGNError.invalidNotation }
                depth -= 1
                input.removeFirst()
            default:
                if depth > 0 {
                    input = input.drop(while: { !$0.isWhitespace && !"{}();".contains($0) })
                    if input.first == "}" { throw PGNError.invalidNotation }
                } else if char == "$" {
                    input.removeFirst()
                    let digits = input.prefix { $0.isASCII && $0.isNumber }
                    guard !digits.isEmpty else { throw PGNError.invalidNotation }
                    input.removeFirst(digits.count)
                } else {
                    let digits = input.prefix { $0.isASCII && $0.isNumber }
                    let tail = input.dropFirst(digits.count)
                    if !digits.isEmpty, tail.first == "." {
                        let dots = tail.prefix { $0 == "." }
                        guard dots.count == 1 || dots.count == 3 else { throw PGNError.invalidNotation }
                        input = tail.dropFirst(dots.count)
                        continue
                    }
                    let token = input.prefix { !$0.isWhitespace && !"{}();$".contains($0) }
                    guard !token.isEmpty else { throw PGNError.invalidNotation }
                    input.removeFirst(token.count)
                    return String(token)
                }
            }
        }
        guard depth == 0 else { throw PGNError.invalidNotation }
        return nil
    }

    private mutating func skipSpace() { input = input.drop(while: \.isWhitespace) }

    private mutating func skipTrivia() throws {
        skipSpace()
        while let first = input.first {
            switch first {
            case "{":
                guard let end = input.firstIndex(of: "}") else { throw PGNError.invalidNotation }
                input = input[input.index(after: end)...]
            case ";":
                input = input.drop(while: { !$0.isNewline })
            default:
                return
            }
            skipSpace()
        }
    }
}
