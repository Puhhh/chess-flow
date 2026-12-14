import Foundation

public enum ChessSide: String, Codable, Sendable {
    case white, black
    public var opposite: Self { self == .white ? .black : .white }
    var direction: Int { self == .white ? 1 : -1 }
}

public enum PGNError: Error, LocalizedError, Equatable {
    case invalidNotation, invalidPosition, illegalMove(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidNotation: "Неподдерживаемая запись PGN."
        case .invalidPosition: "Некорректная позиция FEN."
        case .illegalMove(let ply): "Недопустимый ход PGN (полуход \(ply))."
        }
    }
}

struct Piece: Equatable, Sendable {
    let kind: Character
    let side: ChessSide

    init?(_ symbol: Character) {
        guard symbol.isASCII, "PNBRQKpnbrqk".contains(symbol) else { return nil }
        kind = Character(symbol.uppercased())
        side = symbol.isUppercase ? .white : .black
    }

    var symbol: Character { side == .white ? kind : Character(kind.lowercased()) }
}

struct Square: Equatable, Sendable {
    let file: Int
    let rank: Int

    init?(_ file: Int, _ rank: Int) {
        guard (0..<8).contains(file), (0..<8).contains(rank) else { return nil }
        self.file = file
        self.rank = rank
    }

    init(_ index: Int) {
        file = index % 8
        rank = index / 8
    }

    init?(_ name: Substring) {
        let bytes = Array(name.utf8)
        guard bytes.count == 2 else { return nil }
        self.init(Int(bytes[0]) - 97, Int(bytes[1]) - 49)
    }

    var index: Int { rank * 8 + file }
    var name: String { "\(Character(UnicodeScalar(97 + file)!))\(rank + 1)" }
    func offset(_ df: Int, _ dr: Int) -> Self? { Self(file + df, rank + dr) }
}

struct Move {
    let from: Square
    let to: Square
    var promotion: Character?
    var enPassant = false
    var castle = false
    var uci: String { from.name + to.name + (promotion?.lowercased() ?? "") }
}

struct Position: Sendable {
    static let standard = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    var board = [Piece?](repeating: nil, count: 64)
    var side: ChessSide
    var rights: String
    var ep: Square?
    var halfmove: Int
    var fullmove: Int

    subscript(_ square: Square) -> Piece? {
        get { board[square.index] }
        set { board[square.index] = newValue }
    }

    init(_ fen: String) throws {
        let fields = fen.split(separator: " ")
        guard fields.count == 6, fields[1] == "w" || fields[1] == "b",
              let halfmove = Int(fields[4]), (0...1_000_000).contains(halfmove),
              let fullmove = Int(fields[5]), (1...1_000_000).contains(fullmove) else {
            throw PGNError.invalidPosition
        }
        side = fields[1] == "w" ? .white : .black
        rights = fields[2] == "-" ? "" : String(fields[2])
        guard String("KQkq".filter(rights.contains)) == rights else { throw PGNError.invalidPosition }
        self.halfmove = halfmove
        self.fullmove = fullmove
        let rows = fields[0].split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { throw PGNError.invalidPosition }
        for (offset, row) in rows.enumerated() {
            let rank = 7 - offset
            var file = 0
            for symbol in row {
                if let count = symbol.wholeNumberValue, symbol.isASCII, (1...8).contains(count) {
                    file += count
                } else if let piece = Piece(symbol), let square = Square(file, rank),
                          piece.kind != "P" || (1...6).contains(rank) {
                    self[square] = piece
                    file += 1
                } else {
                    throw PGNError.invalidPosition
                }
            }
            guard file == 8 else { throw PGNError.invalidPosition }
        }
        for color in [ChessSide.white, .black] {
            let pieces = board.compactMap { $0 }.filter { $0.side == color }
            guard pieces.filter({ $0.kind == "K" }).count == 1, pieces.count <= 16,
                  pieces.filter({ $0.kind == "P" }).count <= 8 else { throw PGNError.invalidPosition }
        }
        for (right, rank, rookFile, color) in [("K", 0, 7, ChessSide.white), ("Q", 0, 0, .white),
                                               ("k", 7, 7, .black), ("q", 7, 0, .black)] where rights.contains(right) {
            guard self[Square(4, rank)!]?.side == color, self[Square(4, rank)!]?.kind == "K",
                  self[Square(rookFile, rank)!]?.side == color, self[Square(rookFile, rank)!]?.kind == "R"
            else { throw PGNError.invalidPosition }
        }
        if fields[3] != "-" {
            guard let target = Square(fields[3]), target.rank == (side == .white ? 5 : 2),
                  let pawn = target.offset(0, -side.direction), let origin = target.offset(0, side.direction),
                  self[target] == nil, self[origin] == nil, self[pawn]?.side == side.opposite,
                  self[pawn]?.kind == "P", halfmove == 0 else { throw PGNError.invalidPosition }
            ep = target
        }
        guard !inCheck(side.opposite) else { throw PGNError.invalidPosition }
    }

    var fen: String {
        let rows = (0..<8).reversed().map { rank in
            var row = ""
            var spaces = 0
            for file in 0..<8 {
                guard let piece = self[Square(file, rank)!] else {
                    spaces += 1
                    continue
                }
                if spaces > 0 { row += String(spaces); spaces = 0 }
                row.append(piece.symbol)
            }
            if spaces > 0 { row += String(spaces) }
            return row
        }
        return "\(rows.joined(separator: "/")) \(side == .white ? "w" : "b") \(rights.isEmpty ? "-" : rights) \(ep?.name ?? "-") \(halfmove) \(fullmove)"
    }

    func inCheck(_ color: ChessSide) -> Bool {
        guard let king = board.firstIndex(where: { $0?.kind == "K" && $0?.side == color }) else { return true }
        return attacked(Square(king), by: color.opposite)
    }

    private func attacked(_ target: Square, by color: ChessSide) -> Bool {
        board.indices.contains { board[$0]?.side == color && attacks(target, from: Square($0)) }
    }

    func attacks(_ target: Square, from origin: Square) -> Bool {
        guard let piece = self[origin] else { return false }
        let df = target.file - origin.file
        let dr = target.rank - origin.rank
        switch piece.kind {
        case "P": return abs(df) == 1 && dr == piece.side.direction
        case "N": return abs(df * dr) == 2
        case "K": return max(abs(df), abs(dr)) == 1
        default: return canSlide(piece.kind, origin, target)
        }
    }

    func legalCapture(from origin: Square, to target: Square) -> Bool {
        guard let attacker = self[origin], attacker.side == side,
              let victim = self[target], victim.side != side, victim.kind != "K",
              let move = pseudoMove(attacker, origin, target) else { return false }
        return !applying(move).inCheck(side)
    }

    private func canSlide(_ kind: Character, _ origin: Square, _ target: Square) -> Bool {
        let df = target.file - origin.file
        let dr = target.rank - origin.rank
        let line = (df == 0) != (dr == 0)
        let diagonal = df != 0 && abs(df) == abs(dr)
        guard (kind != "B" && line) || (kind != "R" && diagonal) else { return false }
        return (1..<max(abs(df), abs(dr))).allSatisfy { distance in
            self[origin.offset(df.signum() * distance, dr.signum() * distance)!] == nil
        }
    }

    func legalMoves() -> [Move] {
        var result: [Move] = []
        for (index, piece) in board.enumerated() {
            guard let piece, piece.side == side else { continue }
            let origin = Square(index)
            for targetIndex in 0..<64 {
                let target = Square(targetIndex)
                guard target != origin, self[target]?.side != side, self[target]?.kind != "K",
                      let move = pseudoMove(piece, origin, target) else { continue }
                let promotions: [Character?] = piece.kind == "P" && (target.rank == 0 || target.rank == 7)
                    ? ["Q", "R", "B", "N"] : [nil]
                for promotion in promotions {
                    var candidate = move
                    candidate.promotion = promotion
                    if !applying(candidate).inCheck(side) { result.append(candidate) }
                }
            }
        }
        return result
    }

    private func pseudoMove(_ piece: Piece, _ origin: Square, _ target: Square) -> Move? {
        var move = Move(from: origin, to: target)
        let df = target.file - origin.file
        let dr = target.rank - origin.rank
        switch piece.kind {
        case "P":
            if df == 0 {
                guard self[target] == nil else { return nil }
                if dr != side.direction {
                    guard dr == 2 * side.direction, origin.rank == (side == .white ? 1 : 6),
                          self[origin.offset(0, side.direction)!] == nil else { return nil }
                }
            } else {
                guard abs(df) == 1, dr == side.direction else { return nil }
                if self[target] == nil {
                    guard target == ep else { return nil }
                    move.enPassant = true
                }
            }
        case "N": guard abs(df * dr) == 2 else { return nil }
        case "K":
            if max(abs(df), abs(dr)) != 1 {
                guard canCastle(origin, target) else { return nil }
                move.castle = true
            }
        default: guard canSlide(piece.kind, origin, target) else { return nil }
        }
        return move
    }

    private func canCastle(_ origin: Square, _ target: Square) -> Bool {
        let rank = side == .white ? 0 : 7
        guard origin == Square(4, rank), target.rank == rank, [2, 6].contains(target.file) else { return false }
        let short = target.file == 6
        let right = short ? "K" : "Q"
        guard rights.contains(side == .white ? right : right.lowercased()),
              (short ? [5, 6] : [1, 2, 3]).allSatisfy({ self[Square($0, rank)!] == nil }),
              !inCheck(side) else { return false }
        let crossing = origin.offset(short ? 1 : -1, 0)!
        return !applying(Move(from: origin, to: crossing)).inCheck(side)
    }

    func applying(_ move: Move) -> Self {
        var next = self
        let piece = self[move.from]!
        let capture = self[move.to] != nil || move.enPassant
        next[move.from] = nil
        next[move.to] = move.promotion.flatMap { Piece(side == .white ? $0 : Character($0.lowercased())) } ?? piece
        if move.enPassant { next[move.to.offset(0, -side.direction)!] = nil }
        if move.castle {
            let short = move.to.file == 6
            let rook = Square(short ? 7 : 0, move.from.rank)!
            next[Square(short ? 5 : 3, move.from.rank)!] = next[rook]
            next[rook] = nil
        }
        if piece.kind == "K" { next.rights.removeAll { side == .white ? $0.isUppercase : $0.isLowercase } }
        for (corner, right): (Int, Character) in [(0, "Q"), (7, "K"), (56, "q"), (63, "k")] {
            if move.from.index == corner || move.to.index == corner { next.rights.removeAll { $0 == right } }
        }
        next.ep = piece.kind == "P" && abs(move.from.rank - move.to.rank) == 2
            ? move.from.offset(0, side.direction) : nil
        next.halfmove = piece.kind == "P" || capture ? 0 : halfmove + 1
        next.fullmove = fullmove + (side == .black ? 1 : 0)
        next.side = side.opposite
        return next
    }

    func sanStem(_ move: Move, legal: [Move]) -> String {
        if move.castle { return move.to.file == 6 ? "O-O" : "O-O-O" }
        let kind = self[move.from]!.kind
        let capture = self[move.to] != nil || move.enPassant
        var stem = kind == "P" ? "" : String(kind)
        if kind == "P" {
            if capture { stem.append(move.from.name.first!) }
        } else {
            let alternatives = legal.filter { $0.from != move.from && $0.to == move.to && self[$0.from]?.kind == kind }
            if !alternatives.isEmpty {
                if alternatives.allSatisfy({ $0.from.file != move.from.file }) {
                    stem.append(move.from.name.first!)
                } else if alternatives.allSatisfy({ $0.from.rank != move.from.rank }) {
                    stem.append(move.from.name.last!)
                } else {
                    stem += move.from.name
                }
            }
        }
        if capture { stem += "x" }
        stem += move.to.name
        if let promotion = move.promotion { stem += "=\(promotion)" }
        return stem
    }
}

public enum ChessPieceKind: String, Sendable {
    case pawn = "P", knight = "N", bishop = "B", rook = "R", queen = "Q", king = "K"

    /// Nominal pawn units, used to track exchanges independently of engine scores.
    public var materialValue: Int {
        switch self {
        case .pawn: 1
        case .knight, .bishop: 3
        case .rook: 5
        case .queen: 9
        case .king: 0
        }
    }
}

public struct ChessPiece: Equatable, Sendable {
    public let kind: ChessPieceKind
    public let side: ChessSide
}

public struct ChessPosition: Sendable {
    private let position: Position

    public init(fen: String) throws { position = try Position(fen) }
    private init(position: Position) { self.position = position }

    public var fen: String { position.fen }
    package var halfmoveClock: Int { position.halfmove }

    package static func repeatedPositionKey(_ fen: String) -> String {
        fen.split(separator: " ").prefix(4).joined(separator: " ")
    }

    public var sideToMove: ChessSide { position.side }
    public var legalMoves: [String] { position.legalMoves().map(\.uci) }

    public static let squares: [String] = (0..<64).map { Square($0).name }

    public var isInCheck: Bool { position.inCheck(position.side) }

    public var legalCheckingMoves: [String] {
        position.legalMoves().compactMap { move in
            let next = position.applying(move)
            return next.inCheck(next.side) ? move.uci : nil
        }
    }

    /// Includes pinned pieces. A geometric attack is different from a legal capture.
    public func geometricallyAttacks(from origin: String, to target: String) -> Bool {
        guard let source = Square(origin[...]), let destination = Square(target[...]) else { return false }
        return position.attacks(destination, from: source)
    }

    public func canLegallyCapture(from origin: String, to target: String) -> Bool {
        guard let source = Square(origin[...]), let destination = Square(target[...]) else { return false }
        if position.legalCapture(from: source, to: destination) { return true }
        guard position[destination] == nil, position.ep == destination else { return false }
        return position.legalMoves().contains { $0.from == source && $0.to == destination && $0.enPassant }
    }

    package static func squaresBetween(_ from: String, _ to: String) -> [String] {
        guard let first = Square(from[...]), let last = Square(to[...]) else { return [] }
        let df = last.file - first.file, dr = last.rank - first.rank
        let distance = max(abs(df), abs(dr))
        guard distance > 1, df == 0 || dr == 0 || abs(df) == abs(dr) else { return [] }
        return (1..<distance).compactMap { first.offset($0 * df.signum(), $0 * dr.signum())?.name }
    }

    package func hasSameMoveRights(as other: ChessPosition) -> Bool {
        guard position.board == other.position.board, position.side == other.position.side,
              position.rights == other.position.rights else { return false }
        if position.ep == other.position.ep { return true }
        return !position.legalMoves().contains(where: \.enPassant)
            && !other.position.legalMoves().contains(where: \.enPassant)
    }

    package struct LegalCapture: Sendable {
        package let origin: String
        package let destination: String
        package let capturedSquare: String
        package let value: Int
    }

    package var legalCaptures: [LegalCapture] {
        position.legalMoves().compactMap { move in
            let square = move.enPassant ? move.to.offset(0, -position.side.direction) : move.to
            guard let square, let victim = piece(at: square.name) else { return nil }
            return LegalCapture(origin: move.from.name, destination: move.to.name,
                                capturedSquare: square.name, value: victim.kind.materialValue)
        }
    }

    package var hasMateInOne: Bool {
        position.legalMoves().contains { move in
            let next = position.applying(move)
            return next.inCheck(next.side) && next.legalMoves().isEmpty
        }
    }

    public func materialBalance(for side: ChessSide) -> Int {
        position.board.compactMap { $0 }.reduce(0) { total, piece in
            guard let kind = ChessPieceKind(rawValue: String(piece.kind)) else { return total }
            return total + kind.materialValue * (piece.side == side ? 1 : -1)
        }
    }

    public var checkingSquares: [String] {
        guard let kingIndex = position.board.firstIndex(where: { $0?.kind == "K" && $0?.side == position.side }) else {
            return []
        }
        let king = Square(kingIndex)
        return position.board.indices.compactMap { index in
            let source = Square(index)
            guard position[source]?.side == position.side.opposite, position.attacks(king, from: source) else { return nil }
            return source.name
        }
    }

    public func kingSquare(for side: ChessSide) -> String? {
        position.board.firstIndex { $0?.kind == "K" && $0?.side == side }.map { Square($0).name }
    }

    public var checkForcesKingMove: Bool {
        guard position.inCheck(position.side) else { return false }
        let replies = position.legalMoves()
        return !replies.isEmpty && replies.allSatisfy { position[$0.from]?.kind == "K" }
    }

    public struct AbsolutePin: Equatable, Sendable {
        public let attacker: String
        public let target: String
        public let king: String
    }

    public func absolutePins(by side: ChessSide) -> [AbsolutePin] {
        var pins: [AbsolutePin] = []
        for index in position.board.indices {
            let attacker = Square(index)
            guard let piece = position[attacker], piece.side == side,
                  ["B", "R", "Q"].contains(piece.kind) else { continue }
            for direction in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)] {
                let diagonal = direction.0 != 0 && direction.1 != 0
                guard piece.kind == "Q" || (diagonal ? piece.kind == "B" : piece.kind == "R") else { continue }
                var cursor = attacker.offset(direction.0, direction.1)
                var target: Square?
                while let square = cursor {
                    if let encountered = position[square] {
                        guard encountered.side != side else { break }
                        if encountered.kind == "K" {
                            if let target { pins.append(AbsolutePin(attacker: attacker.name, target: target.name, king: square.name)) }
                            break
                        }
                        guard target == nil else { break }
                        target = square
                    }
                    cursor = square.offset(direction.0, direction.1)
                }
            }
        }
        return pins
    }

    /// Captures available to the previous mover if the opponent could pass.
    /// A checked opponent cannot pass, so checking positions yield no threats here.
    public func captureThreatsByPreviousMover(from name: String) -> Set<String> {
        guard !position.inCheck(position.side), let source = Square(name[...]) else { return [] }
        let hypothetical = previousMoverGeometry
        return Set(hypothetical.legalMoves().compactMap { move in
            guard move.from == source, let victim = hypothetical[move.to],
                  victim.side == position.side, victim.kind != "K" else { return nil }
            return move.to.name
        })
    }

    public func forkTargetsByPreviousMover(from name: String) -> [String] {
        guard let origin = Square(name[...]), position[origin]?.side == position.side.opposite else { return [] }
        let attack = previousMoverGeometry
        return position.board.indices.compactMap { index in
            let target = Square(index)
            guard let piece = position[target], piece.side == position.side, piece.kind != "P" else { return nil }
            let threatened = piece.kind == "K" ? position.attacks(target, from: origin)
                : attack.legalCapture(from: origin, to: target)
            return threatened ? target.name : nil
        }
    }

    // Geometry for historical fork detection. Never used as a continuation or a move in a PV.
    private var previousMoverGeometry: Position {
        var geometry = position
        geometry.side = position.side.opposite
        geometry.ep = nil
        return geometry
    }

    /// Can the defender make a single legal reply that protects both targets from the moved attacker?
    public func canDefuseFork(from name: String, on targets: [String]) -> Bool {
        guard let origin = Square(name[...]) else { return true }
        let squares = targets.compactMap { Square($0[...]) }
        let replies = position.legalMoves()
        return replies.isEmpty || replies.contains { move in
            let next = position.applying(move)
            return !squares.contains { square in
                let destination: Square
                if square == move.from {
                    destination = move.to
                } else if move.castle, square.rank == move.from.rank, square.file == (move.to.file == 6 ? 7 : 0) {
                    destination = Square(move.to.file == 6 ? 5 : 3, square.rank) ?? square
                } else {
                    destination = square
                }
                guard next.legalCapture(from: origin, to: destination),
                      let attacker = next[origin], let victim = next[destination],
                      let attackerKind = ChessPieceKind(rawValue: String(attacker.kind)),
                      let victimKind = ChessPieceKind(rawValue: String(victim.kind)) else { return false }
                if victimKind.materialValue > attackerKind.materialValue { return true }
                let afterCapture = next.applying(Move(from: origin, to: destination))
                return !afterCapture.board.indices.contains { index in
                    afterCapture.legalCapture(from: Square(index), to: destination)
                }
            }
        }
    }

    public func piece(at name: String) -> ChessPiece? {
        guard let square = Square(name[...]), let piece = position[square],
              let kind = ChessPieceKind(rawValue: String(piece.kind)) else { return nil }
        return ChessPiece(kind: kind, side: piece.side)
    }

    public func applying(uci: String) throws -> Self {
        guard let move = position.legalMoves().first(where: { $0.uci == uci }) else {
            throw PGNError.illegalMove(1)
        }
        return Self(position: position.applying(move))
    }

    public struct ReplayStep: Sendable {
        public struct Capture: Sendable {
            public let square: String
            public let piece: ChessPiece
        }

        public let position: ChessPosition
        public let notation: String
        public let uci: String
        public let origin: String
        public let destination: String
        public let capture: Capture?
        public let promotion: ChessPieceKind?
        public let castlingRookMove: (origin: String, destination: String)?
        public let isCheckmate: Bool
    }

    public func replayStep(uci: String) throws -> ReplayStep {
        try replayStep(uci: uci, index: 0, numberBlackMove: true)
    }

    public func displayLine(_ moves: [String]) throws -> String {
        var current = self
        var result: [String] = []
        for (index, uci) in moves.enumerated() {
            let step = try current.replayStep(uci: uci, index: index, numberBlackMove: index == 0)
            result.append(step.notation)
            current = step.position
        }
        return result.joined(separator: " ")
    }

    private func replayStep(uci: String, index: Int, numberBlackMove: Bool) throws -> ReplayStep {
        guard (4...5).contains(uci.utf8.prefix(6).count) else { throw PGNError.illegalMove(index + 1) }
        let legal = position.legalMoves()
        guard let move = legal.first(where: { $0.uci == uci }) else { throw PGNError.illegalMove(index + 1) }

        let next = position.applying(move)
        let pieces: [Character: String] = ["K": "Кр", "Q": "Ф", "R": "Л", "B": "С", "N": "К"]
        let stem = position.sanStem(move, legal: legal).map { pieces[$0] ?? String($0) }.joined()
        let check = next.inCheck(next.side)
        let checkmate = check && next.legalMoves().isEmpty
        let suffix = checkmate ? "#" : check ? "+" : ""
        let number = position.side == .white ? "\(position.fullmove)." : numberBlackMove ? "\(position.fullmove)…" : ""
        let captureSquare = move.enPassant ? move.to.offset(0, -position.side.direction) : move.to
        let capture = captureSquare.flatMap { square in
            piece(at: square.name).map { ReplayStep.Capture(square: square.name, piece: $0) }
        }
        let castlingRookMove: (origin: String, destination: String)?
        if move.castle, let origin = Square(move.to.file == 6 ? 7 : 0, move.from.rank),
           let destination = Square(move.to.file == 6 ? 5 : 3, move.from.rank) {
            castlingRookMove = (origin.name, destination.name)
        } else {
            castlingRookMove = nil
        }
        return ReplayStep(position: ChessPosition(position: next), notation: number + stem + suffix, uci: move.uci,
                          origin: move.from.name, destination: move.to.name, capture: capture,
                          promotion: move.promotion.flatMap { ChessPieceKind(rawValue: String($0)) },
                          castlingRookMove: castlingRookMove, isCheckmate: checkmate)
    }
}
