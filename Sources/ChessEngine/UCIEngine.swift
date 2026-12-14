import Foundation
import CryptoKit
import Darwin
import ChessDomain
import ChessRules

public enum EngineError: Error, LocalizedError, Equatable {
    case missing, integrity, timeout, outputLimit, invalidOutput, crashed, unsafeInput
    public var errorDescription: String? {
        switch self {
        case .missing: "Локальный движок не найден. Базовый план доступен без анализа."
        case .integrity: "Целостность локального движка не подтверждена."
        case .timeout: "Движок превысил ограничение ожидания и остановлен."
        case .outputLimit: "Вывод движка превысил ограничение и остановлен."
        case .invalidOutput: "Движок вернул неподдерживаемый ответ."
        case .crashed: "Процесс движка завершился до ответа."
        case .unsafeInput: "Позиция или настройки анализа не поддерживаются."
        }
    }
}
public enum EngineDistribution {
    public static let signedSHA256 = AnalysisRecord.currentEngineSHA256
    public static func bundledExecutable() throws -> URL {
        guard let resources = Bundle.main.resourceURL else { throw EngineError.missing }
        let url = resources.appendingPathComponent("Engine/stockfish")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw EngineError.missing }
        return url
    }
}
public struct UCIEvaluation: Sendable, Equatable {
    public let score: EngineScore
    public let pv: [String]
}
public struct UCIInfo: Sendable {
    public let score: EngineScore
    public let pv: [String]
    public static func parse(_ line: String) -> Self? {
        let tokens = line.split(whereSeparator: \.isWhitespace)
        if let multipv = tokens.firstIndex(of: "multipv") {
            guard tokens.indices.contains(multipv + 1), tokens[multipv + 1] == "1" else { return nil }
        }
        return exact(tokens)
    }

    static func exact(_ tokens: [Substring]) -> Self? {
        guard tokens.first == "info", tokens.dropFirst().first != "string",
              let index = tokens.firstIndex(of: "score"), index + 2 < tokens.count,
              let number = Int(tokens[index + 2]), !tokens.contains("lowerbound"), !tokens.contains("upperbound") else { return nil }
        let score: EngineScore
        switch tokens[index + 1] {
        case "cp" where (-1_000_000...1_000_000).contains(number): score = .centipawns(number)
        case "mate" where (-1_000...1_000).contains(number): score = .mate(number)
        default: return nil
        }
        let pv = tokens.firstIndex(of: "pv").map { tokens.dropFirst($0 + 1).map(String.init) } ?? []
        guard pv.count <= 256, pv.allSatisfy(validMove) else { return nil }
        return Self(score: score, pv: pv)
    }
    static func validMove(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 4 || bytes.count == 5 else { return false }
        return (97...104).contains(bytes[0]) && (49...56).contains(bytes[1]) &&
            (97...104).contains(bytes[2]) && (49...56).contains(bytes[3]) &&
            (bytes.count == 4 || [113,114,98,110].contains(bytes[4]))
    }
}

/// Nonblocking bounded pipe reads keep cancellation/watchdogs responsive.
public actor UCIEngine {
    private let executableURL: URL
    private let expectedSHA256: String?
    private let handshakeMilliseconds: Int
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var errors: FileHandle?
    private var buffered = Data()
    private var operationBytes = 0
    private var version = ""
    private var multiPV = 1
    private var operationActive = false

    public init(executableURL: URL, expectedSHA256: String?, handshakeMilliseconds: Int = 3_000) {
        self.executableURL = executableURL; self.expectedSHA256 = expectedSHA256
        self.handshakeMilliseconds = max(1, min(5_000, handshakeMilliseconds))
    }
    public func start(settings: EngineSettings) async throws -> String {
        try await start(settings: settings, deadline: nil)
    }

    func start(settings: EngineSettings, deadline absoluteDeadline: ContinuousClock.Instant?) async throws -> String {
        guard !operationActive else { throw EngineError.unsafeInput }
        operationActive = true
        defer { operationActive = false }
        await stop()
        try Task.checkCancellation()
        if let absoluteDeadline, ContinuousClock.now >= absoluteDeadline { throw EngineError.timeout }
        try settings.validate()
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else { throw EngineError.missing }
        if let expectedSHA256 {
            let hash = SHA256.hash(data: try Data(contentsOf: executableURL)).map { String(format: "%02x", $0) }.joined()
            guard hash == expectedSHA256 else { throw EngineError.integrity }
        }
        try Task.checkCancellation()
        if let absoluteDeadline, ContinuousClock.now >= absoluteDeadline { throw EngineError.timeout }
        let child = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        child.executableURL = executableURL; child.arguments = []
        child.standardInput = stdin; child.standardOutput = stdout; child.standardError = stderr
        child.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        try child.run()
        process = child; input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading; errors = stderr.fileHandleForReading
        guard let input, fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            await stop(); throw EngineError.crashed
        }
        for handle in [input, output, errors].compactMap({ $0 }) {
            let descriptor = handle.fileDescriptor
            guard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) != -1 else {
                await stop(); throw EngineError.crashed
            }
        }
        do {
            try send("uci")
            let handshake = ContinuousClock.now + .milliseconds(handshakeMilliseconds)
            let deadline = min(handshake, absoluteDeadline ?? handshake)
            while true {
                let line = try await readLine(until: deadline)
                if line.hasPrefix("id name ") { version = String(line.dropFirst(8)) }
                if line == "uciok" { break }
            }
            guard !version.isEmpty else { throw EngineError.invalidOutput }
            try send("setoption name Threads value \(settings.threads)")
            try send("setoption name Hash value \(settings.hashMiB)")
            try send("isready")
            while try await readLine(until: deadline) != "readyok" { }
            return version
        } catch { await stop(); throw error }
    }
    public func evaluate(fen: String, nodes: Int, milliseconds: Int) async throws -> UCIEvaluation {
        guard !operationActive, process?.isRunning == true, (1...200_000).contains(nodes), (1...3_000).contains(milliseconds),
              fen.utf8.count <= 200, !fen.contains("\n"), !fen.contains("\r") else { throw EngineError.unsafeInput }
        operationActive = true
        defer { operationActive = false }
        let position = try ChessPosition(fen: fen)
        let canonical = position.fen
        operationBytes = 0
        do {
            try configureMultiPV(1)
            try send("position fen " + canonical)
            try send("go nodes \(nodes) movetime \(milliseconds)")
            let deadline = ContinuousClock.now + .milliseconds(milliseconds + 500)
            var info: UCIInfo?
            while true {
                let line = try await readLine(until: deadline)
                if let parsed = UCIInfo.parse(line) { info = parsed }
                if line.hasPrefix("bestmove ") {
                    guard let info else { throw EngineError.invalidOutput }
                    var replay = position
                    for move in info.pv { replay = try replay.applying(uci: move) }
                    let score: EngineScore
                    if case .mate(0) = info.score {
                        guard position.legalMoves.isEmpty else { throw EngineError.invalidOutput }
                        score = position.isInCheck ? .checkmate(winning: false) : .centipawns(0)
                    } else { score = info.score }
                    return UCIEvaluation(score: score, pv: info.pv)
                }
            }
        } catch { await stop(); throw error }
    }
    package func search(_ request: ExplanationSearchRequest,
                        deadline absoluteDeadline: ContinuousClock.Instant) async throws -> ExplanationSearchResult? {
        guard !operationActive, process?.isRunning == true else { throw EngineError.unsafeInput }
        let (position, legal) = try request.verifiedRoot()
        try Task.checkCancellation()
        guard ContinuousClock.now < absoluteDeadline else { throw EngineError.timeout }
        if legal.isEmpty {
            return ExplanationSearchResult(request: request, depth: nil, ranks: [], nodes: nil,
                terminal: position.isInCheck ? .checkmate : .stalemate)
        }
        operationActive = true
        defer { operationActive = false }
        operationBytes = 0
        do {
            try configureMultiPV(request.ranks)
            try send("setoption name Clear Hash")
            try send("isready")
            let deadline = min(absoluteDeadline, ContinuousClock.now + .milliseconds(request.profile.milliseconds + 500))
            while try await readLine(until: deadline) != "readyok" { }
            try send("position fen " + position.fen)
            var command = "go nodes \(request.profile.nodes) movetime \(request.profile.milliseconds)"
            if case .restricted(let moves) = request.mode { command += " searchmoves " + moves.joined(separator: " ") }
            try send(command)
            var iterations = RankedUCIIterations()
            while true {
                let line = try await readLine(until: deadline)
                let tokens = line.split(whereSeparator: \.isWhitespace)
                if tokens.first == "bestmove" {
                    guard tokens.count == 2 || (tokens.count == 4 && tokens[2] == "ponder" && UCIInfo.validMove(String(tokens[3]))),
                          legal.contains(String(tokens[1])) else { throw EngineError.invalidOutput }
                    return iterations.latest
                }
                iterations.receive(line, request: request)
            }
        } catch { await stop(); throw error }
    }

    public func stop() async {
        guard let child = process else { return }
        if child.isRunning { child.terminate(); _ = Darwin.kill(child.processIdentifier, SIGKILL) }
        try? input?.close(); try? output?.close(); try? errors?.close()
        input = nil; output = nil; errors = nil
        while child.isRunning {
            await Task.detached { try? await Task.sleep(for: .milliseconds(10)) }.value
        }
        guard process === child else { return }
        process = nil
        buffered.removeAll(keepingCapacity: false); operationBytes = 0; version = ""; multiPV = 1
    }

    private func configureMultiPV(_ ranks: Int) throws {
        guard multiPV != ranks else { return }
        try send("setoption name MultiPV value \(ranks)")
        multiPV = ranks
    }

    private func send(_ command: String) throws {
        guard command.utf8.count <= 512, !command.contains("\n"), !command.contains("\r"),
              let input else { throw EngineError.unsafeInput }
        try input.write(contentsOf: Data((command + "\n").utf8))
    }
    private func readLine(until deadline: ContinuousClock.Instant) async throws -> String {
        while true {
            try Task.checkCancellation()
            if ContinuousClock.now >= deadline { throw EngineError.timeout }
            if let index = buffered.firstIndex(of: 10) {
                let data = buffered[..<index]
                guard data.count <= 16_384, let line = String(data: data, encoding: .utf8) else { throw EngineError.invalidOutput }
                buffered.removeSubrange(...index)
                return line.trimmingCharacters(in: .newlines)
            }
            guard let output, let errors, let child = process else { throw CancellationError() }
            try drain(output, capture: true)
            try drain(errors, capture: false)
            if !child.isRunning && buffered.isEmpty { throw EngineError.crashed }
            if !buffered.contains(10) {
                guard buffered.count <= 16_384 else { throw EngineError.outputLimit }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }
    private func drain(_ handle: FileHandle, capture: Bool) throws {
        var bytes = [UInt8](repeating: 0, count: 4096)
        for _ in 0..<64 {
            let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
            if count > 0 {
                operationBytes += count
                guard operationBytes <= 1_048_576 else { throw EngineError.outputLimit }
                if capture { buffered.append(contentsOf: bytes.prefix(count)) }
            } else if count == 0 || errno == EAGAIN || errno == EWOULDBLOCK { return }
            else if errno != EINTR { throw EngineError.crashed }
        }
    }
}
