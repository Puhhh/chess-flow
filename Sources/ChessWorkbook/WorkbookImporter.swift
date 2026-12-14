import CryptoKit
import Foundation
import ChessDomain

public enum WorkbookMeaning: String, Sendable, Identifiable {
    case raw, markCompleted, markSkipped, score, correct, percentage, count
    public var id: Self { self }
    public var title: String {
        switch self {
        case .raw: "Сохранить исходное значение"
        case .markCompleted: "Отметить выполнение"
        case .markSkipped: "Отметить пропуск"
        case .score: "Очки и число партий"
        case .correct: "Верные решения и попытки"
        case .percentage: "Процент без знаменателя"
        case .count: "Количество"
        }
    }
}

public enum WorkbookBulkChoice: CaseIterable, Sendable {
    case completionMarks, gameSkips, gameScores, exerciseAccuracy

    public var title: String {
        switch self {
        case .completionMarks: "Считать «+» выполнением во всей книге"
        case .gameSkips: "Считать «−» в игровых столбцах пропуском"
        case .gameScores: "Принять очки и число партий в игровых столбцах"
        case .exerciseAccuracy: "Принять верные решения и попытки в задачах и пешечном эндшпиле"
        }
    }

    fileprivate func meaning(for row: WorkbookPreviewRow) -> WorkbookMeaning? {
        let text = row.original.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .completionMarks:
            guard row.proposed == .markCompleted, row.formula == nil, text == "+" else { return nil }
            return .markCompleted
        case .gameSkips:
            guard row.mapping.activity == .game, row.proposed == .markSkipped,
                  row.formula == nil, ["-", "−", "–"].contains(text) else { return nil }
            return .markSkipped
        case .gameScores:
            guard row.mapping.activity == .game, row.proposed == .score,
                  case .score? = row.proposedTypedResult else { return nil }
            return .score
        case .exerciseAccuracy:
            let pawnEndgame = row.mapping.activity == .lesson &&
                WorkbookImporter.normalize(row.mapping.header) == "пешечный эндшпиль"
            guard row.mapping.activity == .tactics || pawnEndgame, row.proposed == .correct,
                  case .correct? = row.proposedTypedResult else { return nil }
            return .correct
        }
    }
}

public struct WorkbookConfirmation: Sendable {
    public var meanings: [String: WorkbookMeaning]
    public var replacements: [String: UUID]

    public init(meanings: [String: WorkbookMeaning] = [:], replacements: [String: UUID] = [:]) {
        self.meanings = meanings
        self.replacements = replacements
    }

    public func bulkCount(_ choice: WorkbookBulkChoice, in preview: WorkbookPreview) -> Int {
        bulkSuggestions(choice, in: preview).count
    }

    public mutating func accept(_ choice: WorkbookBulkChoice, in preview: WorkbookPreview) {
        for (id, meaning) in bulkSuggestions(choice, in: preview) { meanings[id] = meaning }
    }

    private func bulkSuggestions(_ choice: WorkbookBulkChoice, in preview: WorkbookPreview) -> [(String, WorkbookMeaning)] {
        preview.rows.compactMap { row in
            guard !row.alreadyImported, row.conflicts.isEmpty, meanings[row.id] == nil,
                  let meaning = choice.meaning(for: row) else { return nil }
            return (row.id, meaning)
        }
    }
}

public struct WorkbookPreview: Sendable {
    public let contentSHA256: String
    public let sheets: [String]
    public let mappings: [WorkbookColumnMapping]
    public let rows: [WorkbookPreviewRow]
    public let exclusions: [WorkbookExclusion]
}

public struct WorkbookColumnMapping: Sendable, Identifiable {
    public let sheet: String
    public let column: String
    public let header: String
    public let activity: Activity
    public let topic: String
    public var id: String { sheet + "!" + column }
}

public struct WorkbookExclusion: Sendable, Identifiable {
    public let location: String
    public let reason: String
    public var id: String { location + reason }
}

public struct WorkbookPreviewRow: Sendable, Identifiable {
    public let mapping: WorkbookColumnMapping
    public let coordinate: String
    public let day: LocalDay
    public let original: String
    public let proposed: WorkbookMeaning?
    public let conflicts: [TrainingSession]
    public let alreadyImported: Bool
    public var id: String { mapping.sheet + "!" + coordinate }
    public var resultNeedsReview: Bool { result == nil }
    public var recognizedResult: TrainingResult? { result }
    public var proposedTypedResult: TrainingResult? { proposedResult }
    public var formula: String? { cell.formula }
    public var cachedValue: String? { cell.cached }
    let cell: WorkbookSheet.Cell
    let result: TrainingResult?
    let proposedResult: TrainingResult?
    let fingerprint: String
}

public enum WorkbookImporter {
    public static func preview(url: URL, snapshot: TrainingSnapshot) throws -> WorkbookPreview {
        let archive = try WorkbookArchive(url: url)
        let workbook = try WorkbookSheet.read(from: archive)
        var mappings: [WorkbookColumnMapping] = []
        var candidates: [WorkbookPreviewRow] = []
        var exclusions = workbook.ignored.map {
            WorkbookExclusion(location: $0, reason: "Лист не относится к журналу занятий.")
        }
        let existing = Dictionary(grouping: snapshot.sessions, by: LogicalKey.init)
        let fingerprints = Set(snapshot.sessions.compactMap { $0.provenance.fingerprint })
        for sheet in workbook.sheets {
            let headers = sheet.rows.first ?? [:]
            let dateHeaders = headers.filter { normalize($0.value.raw ?? "") == "день" }
            guard dateHeaders.count == 1, let dateHeader = dateHeaders.keys.first else {
                throw invalidWorkbook("В годовом листе XLSX должен быть один столбец «День».")
            }
            let columns = headers.filter { $0.key != dateHeader && $0.value.hasValue }
                .sorted { $0.key.count == $1.key.count ? $0.key < $1.key : $0.key.count < $1.key.count }
                .map { column, cell in
                    makeMapping(sheet: sheet.name, column: column, header: cell.raw ?? "")
                }
            mappings.append(contentsOf: columns)
            let knownColumns = Set(columns.map(\.column)).union([dateHeader])
            for row in sheet.rows.dropFirst() {
                let values = row.filter { $0.key != dateHeader && $0.value.hasValue }
                guard !values.isEmpty else { continue }
                let coordinate = values.values.map(\.coordinate).sorted().first ?? ""
                let location = sheet.name + "!" + coordinate
                guard let cell = row[dateHeader], let day = try? readDay(cell, date1904: workbook.date1904),
                      day.value.hasPrefix(String(sheet.name.suffix(4)) + "-") else {
                    let aggregate = values.values.contains(where: {
                        ($0.formula ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("AVERAGE(")
                    })
                    let reason = aggregate ? "Итоговая строка AVERAGE." : "Нет календарной даты этого годового листа."
                    exclusions.append(.init(location: location, reason: reason))
                    continue
                }
                for (column, cell) in values.sorted(by: { $0.key < $1.key }) where !knownColumns.contains(column) {
                    exclusions.append(.init(location: sheet.name + "!" + cell.coordinate,
                                            reason: "Значение в столбце без заголовка."))
                }
                for mapping in columns {
                    guard let cell = values[mapping.column] else { continue }
                    let fingerprint = fingerprint(cell, mapping: mapping, day: day)
                    let key = LogicalKey(day: day, activity: mapping.activity, topic: mapping.topic)
                    let interpretation = interpret(cell, mapping: mapping)
                    candidates.append(WorkbookPreviewRow(
                        mapping: mapping, coordinate: cell.coordinate, day: day,
                        original: cell.formula.map { $0.isEmpty ? "Общая формула Excel" : "=" + $0 } ?? cell.raw ?? "",
                        proposed: interpretation.meaning, conflicts: (existing[key] ?? []).filter {
                            $0.provenance.fingerprint != fingerprint
                        }, alreadyImported: fingerprints.contains(fingerprint), cell: cell,
                        result: interpretation.result, proposedResult: interpretation.proposed, fingerprint: fingerprint))
                }
            }
        }
        let counts = Dictionary(grouping: candidates) {
            LogicalKey(day: $0.day, activity: $0.mapping.activity, topic: $0.mapping.topic)
        }.mapValues(\.count)
        let rows = candidates.filter { item in
            let key = LogicalKey(day: item.day, activity: item.mapping.activity, topic: item.mapping.topic)
            if counts[key] == 1 { return true }
            exclusions.append(.init(location: item.id, reason: "Несколько ячеек книги задают одно занятие."))
            return false
        }
        return WorkbookPreview(contentSHA256: archive.fingerprint, sheets: workbook.sheets.map(\.name),
                               mappings: mappings, rows: rows, exclusions: exclusions)
    }

    public static func prepare(preview: WorkbookPreview, confirmation: WorkbookConfirmation,
                               snapshot: TrainingSnapshot) throws -> TrainingSnapshot {
        var candidate = snapshot
        var inserted: [UUID] = []
        var replaced: [UUID] = []
        let existing = Dictionary(grouping: snapshot.sessions, by: LogicalKey.init)
        let savedFingerprints = Set(snapshot.sessions.compactMap { $0.provenance.fingerprint })
        let rows = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.id, $0) })
        guard confirmation.meanings.allSatisfy({ id, choice in
            guard let row = rows[id] else { return false }
            return choice == .raw || choice == row.proposed
        }), confirmation.replacements.allSatisfy({ id, sessionID in
            rows[id]?.conflicts.contains(where: { $0.id == sessionID }) == true
        }) else {
            throw invalidWorkbook("Подтверждение не соответствует текущему предварительному просмотру.")
        }
        for row in preview.rows where !savedFingerprints.contains(row.fingerprint) {
            let key = LogicalKey(day: row.day, activity: row.mapping.activity, topic: row.mapping.topic)
            let conflicts = existing[key] ?? []
            let replacement: TrainingSession?
            if let id = confirmation.replacements[row.id] {
                guard let matched = conflicts.first(where: { $0.id == id }),
                      row.conflicts.contains(matched) else {
                    throw invalidWorkbook("Журнал изменился. Откройте предварительный просмотр заново.")
                }
                replacement = matched
            } else {
                guard conflicts.isEmpty else { continue }
                replacement = nil
            }
            let choice = confirmation.meanings[row.id]
            let resolved = choice != nil && choice == row.proposed
            let result = row.result ?? (resolved ? row.proposedResult : nil)
            let skipped = resolved && choice == .markSkipped
            let confirmed = skipped || result != nil
            var session = replacement ?? TrainingSession(day: row.day, activity: row.mapping.activity, topic: row.mapping.topic)
            session.status = skipped ? .skipped : confirmed ? .completed : .pending
            session.result = result ?? (skipped ? .unknown : .rawUnmapped(row.original.count > WorkbookLimits.cell ? (row.formula ?? row.original) : row.original))
            session.provenance = Provenance(
                source: "xlsx", fingerprint: row.fingerprint, sheet: row.mapping.sheet, coordinate: row.coordinate,
                rawValue: row.cell.raw, formula: row.formula, cachedValue: row.cachedValue, confirmed: confirmed,
                cellType: row.cell.originalType, cellStyle: row.cell.originalStyle,
                cachedValueType: row.formula == nil ? nil : row.cell.originalType
            )
            if replacement != nil {
                try candidate.upsert(session)
                replaced.append(session.id)
            } else {
                candidate.sessions.append(session)
                inserted.append(session.id)
            }
        }
        if !inserted.isEmpty || !replaced.isEmpty {
            candidate.workbookBatches.append(.init(contentSHA256: preview.contentSHA256,
                                                  insertedSessionIDs: inserted, replacedSessionIDs: replaced))
        }
        try candidate.validate()
        return candidate
    }

    private struct LogicalKey: Hashable {
        let day: LocalDay
        let activity: Activity
        let topic: String

        init(day: LocalDay, activity: Activity, topic: String) {
            self.day = day
            self.activity = activity
            self.topic = WorkbookImporter.normalize(topic)
        }

        init(_ session: TrainingSession) {
            self.init(day: session.day, activity: session.activity, topic: session.topic)
        }
    }

    private static func fingerprint(_ cell: WorkbookSheet.Cell, mapping: WorkbookColumnMapping, day: LocalDay) -> String {
        var hash = SHA256()
        for field in [mapping.sheet, cell.coordinate, mapping.header, day.value, cell.raw, cell.formula,
                      cell.cached, cell.originalType, cell.originalStyle] {
            hash.update(data: Data((field.map { "\($0.utf8.count):" + $0 } ?? "-:").utf8))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func readDay(_ cell: WorkbookSheet.Cell, date1904: Bool) throws -> LocalDay {
        guard cell.formula == nil, let raw = cell.raw, cell.isDate else {
            throw invalidWorkbook("Ожидается дата в календарном формате Excel.")
        }
        if cell.isNumeric { return try WorkbookCalendar.day(serial: raw, date1904: date1904) }
        if raw.count == 10 { return try LocalDay(raw) }
        guard raw.count > 10, raw.dropFirst(10).first == "T",
              ISO8601DateFormatter().date(from: raw) != nil || ISO8601DateFormatter().date(from: raw + "Z") != nil else {
            throw invalidWorkbook("Некорректная календарная дата Excel.")
        }
        return try LocalDay(String(raw.prefix(10)))
    }

    fileprivate static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    private static func makeMapping(sheet: String, column: String, header: String) -> WorkbookColumnMapping {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic: String
        let activity: Activity
        switch normalize(trimmed) {
        case "игра", "игра онлайн": activity = .game; topic = ""
        case "анализ партий": activity = .review; topic = ""
        case "лекции": activity = .lesson; topic = ""
        case "chess.com rush (3 min)": activity = .rushThreeMinutes; topic = ""
        case "chess.com rush (survival)": activity = .rushSurvival; topic = ""
        case "lichess storm", "puzzle storm": activity = .storm; topic = ""
        case "puzzle streak": activity = .streak; topic = ""
        case "задачи": activity = .tactics; topic = ""
        case "задачи lichess": activity = .tactics; topic = "Lichess"
        case "уничтожение защитника", "вилка", "незащищенная фигура", "связка", "ловля фигуры",
             "завлечение", "отвлечение", "перекрытие", "мат в х ходов", "этюды":
            activity = .tactics; topic = trimmed
        case "партии классиков", "тренировка дебюта за белых", "тренировка дебюта за черных", "пешечный эндшпиль":
            activity = .lesson; topic = trimmed
        default: activity = .other; topic = trimmed
        }
        return .init(sheet: sheet, column: column, header: trimmed, activity: activity, topic: topic)
    }

    private static func interpret(_ cell: WorkbookSheet.Cell, mapping: WorkbookColumnMapping)
        -> (result: TrainingResult?, meaning: WorkbookMeaning?, proposed: TrainingResult?) {
        let raw = (cell.formula ?? cell.raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if cell.formula == nil {
            if raw == "+" { return (nil, .markCompleted, .completion) }
            if ["-", "−", "–"].contains(raw) { return (nil, .markSkipped, nil) }
        }
        if normalize(mapping.header) == "иващенко" { return (nil, nil, nil) }
        if let ratio = WorkbookArithmetic.ratio(raw), let total = Int(exactly: ratio.denominator) {
            if mapping.activity == .game {
                let score = TrainingResult.score(ratio.numerator, total: total)
                if (try? score.validate()) != nil { return (nil, .score, score) }
            } else if [.tactics, .lesson, .review].contains(mapping.activity), let correct = Int(exactly: ratio.numerator) {
                let result = TrainingResult.correct(correct, attempted: total)
                if (try? result.validate()) != nil { return (nil, .correct, result) }
            }
        }
        guard cell.formula == nil else { return (nil, nil, nil) }
        if cell.isPercent || raw.hasSuffix("%") {
            let number = raw.hasSuffix("%") ? String(raw.dropLast()) : raw
            if let value = Double(number.replacingOccurrences(of: ",", with: ".")) {
                let result = TrainingResult.percentageOnly(raw.hasSuffix("%") ? value : value * 100)
                if (try? result.validate()) != nil { return (nil, .percentage, result) }
            }
        }
        if cell.isNumeric, !cell.isDate, !cell.isPercent, let decimal = Double(raw),
           let count = Int(exactly: decimal), count >= 0 {
            if [.rushThreeMinutes, .rushSurvival, .storm, .streak].contains(mapping.activity) {
                return (.count(count), nil, nil)
            }
            if [.lesson, .review, .tactics].contains(mapping.activity) {
                return (nil, .count, .count(count))
            }
        }
        return (nil, nil, nil)
    }
}
