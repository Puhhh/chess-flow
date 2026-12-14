import Foundation
import ChessDomain

enum WorkbookArithmetic {
    /// Evaluates bounded decimal constant expressions and retains operands at the final division.
    static func ratio(_ expression: String) -> (numerator: Double, denominator: Double)? {
        guard expression.utf8.count <= 256 else { return nil }
        var parser = Parser(bytes: Array(expression.utf8))
        parser.skipWhitespace()
        if parser.current == 61 { parser.index += 1 }
        guard let value = parser.expression(minPrecedence: 0, depth: 0),
              parser.index == parser.bytes.count else { return nil }
        return value.division
    }

    private struct Value {
        var number: Double
        var division: (Double, Double)?
    }

    private struct Parser {
        var bytes: [UInt8]
        var index = 0
        var current: UInt8? { index < bytes.count ? bytes[index] : nil }

        mutating func skipWhitespace() {
            while let current, [9, 10, 13, 32].contains(current) { index += 1 }
        }

        mutating func expression(minPrecedence: Int, depth: Int) -> Value? {
            skipWhitespace()
            guard depth <= 16, var left = operand(depth: depth) else { return nil }
            skipWhitespace()
            while let op = current, let precedence = precedence(op), precedence >= minPrecedence {
                index += 1
                guard let right = expression(minPrecedence: precedence + 1, depth: depth + 1) else { return nil }
                let a = left.number
                let b = right.number
                switch op {
                case 43: left = Value(number: a + b)
                case 45: left = Value(number: a - b)
                case 42: left = Value(number: a * b)
                case 47:
                    guard b != 0 else { return nil }
                    left = Value(number: a / b, division: (a, b))
                default: return nil
                }
                guard left.number.isFinite else { return nil }
                skipWhitespace()
            }
            return left
        }

        private func precedence(_ byte: UInt8) -> Int? {
            switch byte {
            case 43, 45: 1
            case 42, 47: 2
            default: nil
            }
        }

        private mutating func operand(depth: Int) -> Value? {
            if current == 40 {
                index += 1
                guard let value = expression(minPrecedence: 0, depth: depth + 1), current == 41 else { return nil }
                index += 1
                return value
            }
            let start = index
            if current == 43 || current == 45 { index += 1 }
            while let byte = current, (48...57).contains(byte) || byte == 46 { index += 1 }
            guard let number = Double(String(decoding: bytes[start..<index], as: UTF8.self)), number.isFinite else {
                return nil
            }
            return Value(number: number)
        }
    }
}

enum WorkbookCalendar {
    static func day(serial: String, date1904: Bool) throws -> LocalDay {
        guard let value = Double(serial), value.isFinite, (0...2_958_465).contains(value) else {
            throw DomainError.invalid("Некорректная дата Excel.")
        }
        let whole = Int(value.rounded(.down))
        guard date1904 || whole != 60 else { throw DomainError.invalid("В Excel нет календарной даты для числа 60.") }
        let days = date1904 ? whole - 24_107 : whole - (whole < 60 ? 25_568 : 25_569)
        let date = Date(timeIntervalSince1970: Double(days) * 86_400)
        let localDay = try LocalDay(date: date, timeZoneID: "GMT")
        try localDay.validate()
        return localDay
    }
}
