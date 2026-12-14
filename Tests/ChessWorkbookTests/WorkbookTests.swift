import Foundation
import XCTest
import ZIPFoundation
import ChessDomain
@testable import ChessWorkbook

final class WorkbookTests: XCTestCase {
    func testBulkGameSkipsAndTacticsKeepOriginalsAndLeaveOtherSuggestionsAlone() throws {
        let xml = """
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
        <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>Игра онлайн</t></is></c>
        <c r="C1" t="inlineStr"><is><t>Связка</t></is></c><c r="D1" t="inlineStr"><is><t>Тренировка дебюта за белых</t></is></c>
        <c r="E1" t="inlineStr"><is><t>Пешечный эндшпиль</t></is></c></row>
        <row r="2"><c r="A2" s="1"><v>46032</v></c><c r="B2" t="inlineStr"><is><t>−</t></is></c>
        <c r="C2"><f>(19*2+2-13)/(19*2+2)</f><v>0.675</v></c><c r="D2"><f>4/5</f><v>0.8</v></c>
        <c r="E2"><f>(38-6)/38</f><v>0.84210526315789469</v></c></row>
        <row r="3"><c r="A3" s="1"><v>46033</v></c><c r="B3"><f>1.5/5</f><v>0.3</v></c>
        <c r="C3"><f>SUM(1)</f><v>1</v></c></row>
        <row r="4"><c r="A4" s="1"><v>46034</v></c><c r="B4"><f>0/1</f><v>0</v></c></row>
        </sheetData></worksheet>
        """
        try withBook(extra: ["xl/worksheets/sheet2.xml": xml]) { url in
            let initial = TrainingSnapshot()
            let preview = try WorkbookImporter.preview(url: url, snapshot: initial)
            var choices = WorkbookConfirmation()
            XCTAssertEqual(choices.bulkCount(.gameSkips, in: preview), 1)
            XCTAssertEqual(choices.bulkCount(.gameScores, in: preview), 2)
            XCTAssertEqual(choices.bulkCount(.exerciseAccuracy, in: preview), 2)
            choices.accept(.gameSkips, in: preview)
            choices.accept(.gameScores, in: preview)
            choices.accept(.exerciseAccuracy, in: preview)
            XCTAssertEqual(choices.meanings, [
                "Шахматы_2026!B2": .markSkipped, "Шахматы_2026!C2": .correct, "Шахматы_2026!E2": .correct,
                "Шахматы_2026!B3": .score, "Шахматы_2026!B4": .score
            ])
            let imported = try WorkbookImporter.prepare(preview: preview, confirmation: choices, snapshot: initial)
            XCTAssertTrue(initial.sessions.isEmpty)
            let skip = try XCTUnwrap(imported.sessions.first { $0.provenance.sheet == "Шахматы_2026" && $0.provenance.coordinate == "B2" })
            XCTAssertEqual(skip.status, .skipped)
            XCTAssertEqual(skip.provenance.rawValue, "−")
            let tactics = try XCTUnwrap(imported.sessions.first { $0.result == .correct(27, attempted: 40) })
            XCTAssertEqual(tactics.provenance.formula, "(19*2+2-13)/(19*2+2)")
            XCTAssertEqual(tactics.provenance.cachedValue, "0.675")
            XCTAssertTrue(imported.sessions.contains { $0.result == .score(0, total: 1) && $0.status == .completed })
            XCTAssertTrue(imported.sessions.contains { $0.result == .score(1.5, total: 5) })
            let endgame = try XCTUnwrap(imported.sessions.first { $0.result == .correct(32, attempted: 38) })
            XCTAssertEqual(endgame.provenance.formula, "(38-6)/38")
            XCTAssertTrue(imported.sessions.contains { $0.result == .rawUnmapped("=4/5") })
        }
    }

    func testBulkCompletionOnlyAcceptsUnresolvedPlusesWithoutConflicts() throws {
        try withBook { url in
            let preview = try WorkbookImporter.preview(url: url, snapshot: .init())
            let plus = try XCTUnwrap(preview.rows.first { $0.proposed == .markCompleted })
            var choices = WorkbookConfirmation()
            XCTAssertEqual(choices.bulkCount(.completionMarks, in: preview), 1)
            choices.accept(.completionMarks, in: preview)
            XCTAssertEqual(choices.meanings, [plus.id: .markCompleted])
            let imported = try WorkbookImporter.prepare(preview: preview, confirmation: choices, snapshot: .init())
            XCTAssertEqual(imported.sessions.filter { $0.result == .completion }.count, 1)
            XCTAssertTrue(imported.sessions.contains { $0.result == .rawUnmapped("-") })

            let raw = WorkbookConfirmation(meanings: [plus.id: .raw])
            var selected = raw
            selected.accept(.completionMarks, in: preview)
            XCTAssertEqual(selected.meanings, raw.meanings)

            var existing = TrainingSnapshot()
            try existing.upsert(TrainingSession(day: plus.day, activity: plus.mapping.activity, topic: plus.mapping.topic))
            let conflict = try WorkbookImporter.preview(url: url, snapshot: existing)
            let repeated = try WorkbookImporter.preview(url: url, snapshot: imported)
            XCTAssertEqual(WorkbookConfirmation().bulkCount(.completionMarks, in: conflict), 0)
            XCTAssertEqual(WorkbookConfirmation().bulkCount(.completionMarks, in: repeated), 0)
        }
    }

    func testChangedNonnumericCellTypeIsNotDeduplicatedAsSameSource() throws {
        try withBook(countType: "str") { firstURL in
            let first = try WorkbookImporter.preview(url: firstURL, snapshot: .init())
            let imported = try WorkbookImporter.prepare(preview: first, confirmation: .init(), snapshot: .init())
            XCTAssertEqual(imported.sessions.first { $0.provenance.coordinate == "B2" }?.provenance.cellType, "str")
            try withBook(countType: "b") { changedURL in
                let changed = try WorkbookImporter.preview(url: changedURL, snapshot: imported)
                let row = try XCTUnwrap(changed.rows.first { $0.id == "Шахматы_2025!B2" })
                XCTAssertFalse(row.alreadyImported)
                XCTAssertEqual(row.conflicts.count, 1)
            }
        }
    }
    func testArithmeticPreservesOperandsAndRejectsUnsupportedInput() {
        XCTAssertEqual(WorkbookArithmetic.ratio("1.5/5")?.numerator, 1.5)
        XCTAssertEqual(WorkbookArithmetic.ratio("24/(24+35)")?.denominator, 59)
        XCTAssertEqual(WorkbookArithmetic.ratio("(38-6)/38")?.numerator, 32)
        XCTAssertEqual(WorkbookArithmetic.ratio(" (38 - 6) / 38 ")?.numerator, 32)
        XCTAssertNil(WorkbookArithmetic.ratio("1 2/20"))
        XCTAssertNil(WorkbookArithmetic.ratio("8/0"))
        XCTAssertNil(WorkbookArithmetic.ratio("SUM(2,3)/5"))
        XCTAssertNil(WorkbookArithmetic.ratio("[external.xlsx]Sheet!A1/5"))
    }

    func testCalendarSystemsPreserveLocalDay() throws {
        XCTAssertEqual(try WorkbookCalendar.day(serial: "46032.9", date1904: false).value, "2026-01-10")
        XCTAssertEqual(try WorkbookCalendar.day(serial: "0", date1904: true).value, "1904-01-01")
        XCTAssertEqual(try WorkbookCalendar.day(serial: "59", date1904: false).value, "1900-02-28")
        XCTAssertThrowsError(try WorkbookCalendar.day(serial: "60", date1904: false))
    }

    func testPreviewConfirmationAndConflictInSupportedSheets() throws {
        try withBook { url in
            let original = TrainingSnapshot()
            let preview = try WorkbookImporter.preview(url: url, snapshot: original)
            XCTAssertEqual(preview.rows.count, 5)
            XCTAssertEqual(preview.sheets, ["Шахматы_2025", "Шахматы_2026"])
            XCTAssertEqual(preview.exclusions.count, 2)
            XCTAssertTrue(original.sessions.isEmpty)

            let defaults = try WorkbookImporter.prepare(preview: preview, confirmation: .init(), snapshot: original)
            XCTAssertEqual(defaults.sessions.filter { !$0.provenance.confirmed }.count, 4)

            var confirmation = WorkbookConfirmation()
            confirmation.meanings = [preview.rows[1].id: .markCompleted,
                                     preview.rows[2].id: .markSkipped,
                                     preview.rows[3].id: .score]
            let imported = try WorkbookImporter.prepare(preview: preview, confirmation: confirmation, snapshot: original)
            XCTAssertTrue(imported.sessions.contains { $0.result == .score(1.5, total: 5) })
            XCTAssertTrue(imported.sessions.contains { $0.status == .skipped })
            XCTAssertTrue(imported.sessions.contains { $0.result == .count(0) })
            XCTAssertTrue(imported.sessions.contains { $0.result == .rawUnmapped("=SUM(1)") && $0.provenance.cachedValue == "1" })
            XCTAssertEqual(try WorkbookImporter.prepare(preview: preview, confirmation: confirmation, snapshot: imported), imported)

            var manual = imported
            manual.sessions[3].result = .score(2, total: 5)
            try withBook(score: "2.5/5") { editedURL in
                let changed = try WorkbookImporter.preview(url: editedURL, snapshot: manual)
                let conflict = try XCTUnwrap(changed.rows.first { !$0.conflicts.isEmpty })
                XCTAssertEqual(try WorkbookImporter.prepare(preview: changed, confirmation: .init(), snapshot: manual), manual)
                let updated = try WorkbookImporter.prepare(preview: changed,
                    confirmation: .init(meanings: [conflict.id: .score], replacements: [conflict.id: conflict.conflicts[0].id]),
                    snapshot: manual)
                XCTAssertEqual(updated.sessions.count, manual.sessions.count)
                XCTAssertTrue(updated.sessions.contains { $0.result == .score(2.5, total: 5) })
            }
        }
    }

    func testInvalidArchiveAndXMLAreRejected() throws {
        for badPath in ["../traversal.xml", "xl/vbaProject.bin"] {
            try withBook(extra: [badPath: "x"]) { url in
                XCTAssertThrowsError(try WorkbookImporter.preview(url: url, snapshot: .init()))
            }
        }
        try withBook(workbookPrefix: "<!DOCTYPE workbook [<!ENTITY x SYSTEM 'file:///unused'>]>") { url in
            XCTAssertThrowsError(try WorkbookImporter.preview(url: url, snapshot: .init()))
        }
        try withBook(score: String(repeating: "1", count: 10_001)) { url in
            XCTAssertThrowsError(try WorkbookImporter.preview(url: url, snapshot: .init()))
        }
    }

    func testCompressedSizeAndUncompressedSizeLimits() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(count: WorkbookLimits.file + 1).write(to: url)
        XCTAssertThrowsError(try WorkbookImporter.preview(url: url, snapshot: .init())) { error in
            XCTAssertTrue(error.localizedDescription.contains("20 МиБ"))
        }
        try FileManager.default.removeItem(at: url)
        let archive = try Archive(url: url, accessMode: .create)
        try archive.addEntry(with: "xl/excess.xml", type: .file,
                             uncompressedSize: Int64(WorkbookLimits.uncompressed + 1), compressionMethod: .deflate) {
            _, size in Data(count: size)
        }
        XCTAssertThrowsError(try WorkbookImporter.preview(url: url, snapshot: .init())) { error in
            XCTAssertTrue(error.localizedDescription.contains("100 МиБ"))
        }
    }

    func testUnsupportedAverageInDatedRowIsKeptForReview() throws {
        try withBook(score: "AVERAGE(B4:B5)") { url in
            let preview = try WorkbookImporter.preview(url: url, snapshot: .init())
            XCTAssertEqual(preview.rows.count, 5)
            XCTAssertEqual(preview.exclusions.count, 2)
            let row = try XCTUnwrap(preview.rows.first { $0.formula == "AVERAGE(B4:B5)" })
            XCTAssertTrue(row.resultNeedsReview)
        }
    }

    func testStyledCellsIn1904WorkbookKeepDatesAndPercentNeedsConfirmation() throws {
        try withBook(date1904: true) { url in
            let preview = try WorkbookImporter.preview(url: url, snapshot: .init())
            XCTAssertEqual(preview.rows.filter { $0.mapping.sheet == "Шахматы_2025" }.first?.day.value, "2025-01-09")
            let modern = try XCTUnwrap(preview.rows.first { $0.id == "Шахматы_2026!C3" })
            XCTAssertEqual(modern.day.value, "2026-01-10")
            XCTAssertEqual(modern.proposed, .percentage)
            XCTAssertEqual(modern.proposedTypedResult, .percentageOnly(40))
        }
    }

    private func withBook(score: String = "1.5/5", extra: [String: String] = [:], workbookPrefix: String = "",
                          date1904: Bool = false, countType: String = "n", run: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url, accessMode: .create)
        let sheets = ["Шахматы_2025", "Шахматы_2026", "Тренеры"]
        let elements = sheets.enumerated().map { "<sheet name=\"\($1)\" sheetId=\"\($0 + 1)\" r:id=\"r\($0 + 1)\"/>" }.joined()
        let relationships = sheets.indices.map { "<Relationship Id=\"r\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>" }.joined()
        let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let epoch = date1904 ? 1_462 : 0
        let formulas = date1904 ? "<c r=\"C3\" s=\"2\"><v>0.4</v></c>" : "<c r=\"C3\"><f>SUM(1)</f><v>1</v></c>"
        var parts = [
            "[Content_Types].xml": "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/></Types>",
            "xl/workbook.xml": "\(workbookPrefix)<workbook xmlns=\"\(ns)\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><workbookPr date1904=\"\(date1904 ? 1 : 0)\"/><sheets>\(elements)</sheets></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relationships)</Relationships>",
            "xl/styles.xml": "<styleSheet xmlns=\"\(ns)\"><cellXfs count=\"3\"><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/><xf numFmtId=\"9\"/></cellXfs></styleSheet>",
            "xl/sharedStrings.xml": "<sst xmlns=\"\(ns)\"><si><t>День</t></si><si><t>+</t></si></sst>"
        ]
        func inline(_ coordinate: String, _ value: String) -> String { "<c r=\"\(coordinate)\" t=\"inlineStr\"><is><t>\(value)</t></is></c>" }
        func header(_ names: [String]) -> String {
            "<row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c>" + names.enumerated().map {
                inline("\(UnicodeScalar(66 + $0)!)1", $1)
            }.joined() + "</row>"
        }
        let old = header(["Chess.com Rush (3 min)", "Задачи", "Иващенко"]) +
            "<row r=\"2\"><c r=\"A2\" s=\"1\"><v>\(45666 - epoch)</v></c><c r=\"B2\" t=\"\(countType)\"><v>0</v></c><c r=\"C2\" t=\"s\"><v>1</v></c>\(inline("D2", "-"))</row>"
        let new = header(["Игра онлайн", "Вилка"]) +
            "<row r=\"2\"><c r=\"B2\"><f>AVERAGE(B3:B4)</f><v>0.5</v></c></row>" +
            "<row r=\"3\"><c r=\"A3\" s=\"1\"><v>\(46032 - epoch)</v></c><c r=\"B3\"><f>\(score)</f><v>0.3</v></c>\(formulas)</row>" +
            "<row r=\"4\"><c r=\"A4\" s=\"1\"><v>\(46385 - epoch)</v></c></row>"
        for (index, rows) in [old, new, ""].enumerated() {
            parts["xl/worksheets/sheet\(index + 1).xml"] = "<worksheet xmlns=\"\(ns)\"><sheetData>\(rows)</sheetData></worksheet>"
        }
        for (path, xml) in parts.merging(extra, uniquingKeysWith: { _, new in new }) {
            let data = Data(xml.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                position, size in data.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        try run(url)
    }
}
