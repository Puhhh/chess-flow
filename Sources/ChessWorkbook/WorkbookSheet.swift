import Foundation
import ChessDomain

struct WorkbookSheet {
    struct Cell {
        let coordinate: String
        let raw: String?
        let formula: String?
        let cached: String?
        let originalType: String
        let originalStyle: String
        let isNumeric: Bool
        let isDate: Bool
        let isPercent: Bool
        var hasValue: Bool { formula != nil || raw.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true }
    }

    let name: String
    let rows: [[String: Cell]]

    private static let relationshipBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    static func read(from archive: WorkbookArchive) throws -> (sheets: [WorkbookSheet], ignored: [String], date1904: Bool) {
        let workbook = try archive.xml("xl/workbook.xml", root: "workbook")
        let relationships = try archive.xml("xl/_rels/workbook.xml.rels", root: "Relationships")
        let definitions = workbook.child("sheets")?.children.filter { $0.name == "sheet" } ?? []
        guard (1...WorkbookLimits.sheets).contains(definitions.count) else {
            throw invalidWorkbook("Книга должна содержать от 1 до 10 листов.")
        }
        var targets: [String: WorkbookXML.Node] = [:]
        for relationship in relationships.children where relationship.name == "Relationship" {
            guard let id = relationship.attrs["Id"], targets.updateValue(relationship, forKey: id) == nil else {
                throw invalidWorkbook("Повторяющаяся или отсутствующая связь листа XLSX.")
            }
        }
        let strings: [String] = try linkedPart("sharedStrings", defaultPath: "xl/sharedStrings.xml", root: "sst",
                                     relationships: targets, archive: archive)?.children.filter { $0.name == "si" }.map {
            let value = $0.richText
            guard value.utf8.count <= 40_000, value.count <= WorkbookLimits.cell else {
                throw invalidWorkbook("Ячейка XLSX превышает 10000 символов.")
            }
            return value
        } ?? []
        let styles = try Styles(linkedPart("styles", defaultPath: "xl/styles.xml", root: "styleSheet",
                                          relationships: targets, archive: archive))
        var sheets: [WorkbookSheet] = []
        var ignored: [String] = []
        var names: Set<String> = []
        for definition in definitions {
            guard let name = definition.attrs["name"], names.insert(name).inserted,
                  let id = definition.attrs["r:id"] ?? definition.attrs.first(where: { $0.key.hasSuffix(":id") })?.value,
                  let target = targets[id] else {
                throw invalidWorkbook("Повторяющееся имя или отсутствующая связь листа XLSX.")
            }
            let path = try internalPath(target, type: "worksheet")
            let sheet = try archive.xml(path, root: "worksheet")
            guard let rows = sheet.child("sheetData")?.children, rows.count <= WorkbookLimits.rows else {
                throw invalidWorkbook("Лист XLSX повреждён или превышает 10000 строк.")
            }
            guard ["Шахматы_2025", "Шахматы_2026"].contains(name) else {
                ignored.append(name)
                continue
            }
            var previous = 0
            let parsed = try rows.filter { $0.name == "row" }.map { row -> [String: Cell] in
                guard let index = row.attrs["r"].flatMap(Int.init), index > previous, index <= 1_048_576 else {
                    throw invalidWorkbook("Координата строки XLSX некорректна.")
                }
                previous = index
                var cells: [String: Cell] = [:]
                for element in row.children where element.name == "c" {
                    let cell = try parseCell(element, row: index, styles: styles, strings: strings)
                    let column = String(cell.coordinate.prefix { $0.isLetter })
                    guard cells.updateValue(cell, forKey: column) == nil else {
                        throw invalidWorkbook("Повторяющаяся координата ячейки XLSX.")
                    }
                }
                return cells
            }
            sheets.append(WorkbookSheet(name: name, rows: parsed))
        }
        guard !sheets.isEmpty else { throw invalidWorkbook("Нет листов «Шахматы_2025» или «Шахматы_2026».") }
        let dateSystem = workbook.child("workbookPr")?.attrs["date1904"] ?? "0"
        guard ["0", "1", "true", "false"].contains(dateSystem) else {
            throw invalidWorkbook("Система дат Excel не распознана.")
        }
        return (sheets, ignored, dateSystem == "1" || dateSystem == "true")
    }

    private static func internalPath(_ node: WorkbookXML.Node, type: String) throws -> String {
        guard node.attrs["Type"] == relationshipBase + type,
              node.attrs["TargetMode"] == nil || node.attrs["TargetMode"] == "Internal",
              let target = node.attrs["Target"] else {
            throw invalidWorkbook("Внешняя или неподдерживаемая связь XLSX.")
        }
        let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        guard WorkbookArchive.isSafe(path: path), path.hasPrefix("xl/"), path.hasSuffix(".xml") else {
            throw invalidWorkbook("Некорректный путь части XLSX.")
        }
        return path
    }

    private static func linkedPart(_ type: String, defaultPath: String, root: String,
                                   relationships: [String: WorkbookXML.Node],
                                   archive: WorkbookArchive) throws -> WorkbookXML.Node? {
        let links = relationships.values.filter { $0.attrs["Type"] == relationshipBase + type }
        guard links.count <= 1 else { throw invalidWorkbook("Повторяющаяся часть XLSX.") }
        guard let link = links.first else { return try archive.optionalXML(defaultPath, root: root) }
        return try archive.xml(internalPath(link, type: type), root: root)
    }

    private static func parseCell(_ node: WorkbookXML.Node, row: Int, styles: Styles, strings: [String]) throws -> Cell {
        guard let coordinate = node.attrs["r"], coordinate.utf8.count <= 10 else {
            throw invalidWorkbook("Некорректная координата ячейки XLSX.")
        }
        let column = coordinate.utf8.prefix { (65...90).contains($0) }
        let number = column.reduce(0) { $0 * 26 + Int($1) - 64 }
        guard (1...3).contains(column.count), (1...16_384).contains(number),
              coordinate.dropFirst(column.count) == String(row) else {
            throw invalidWorkbook("Некорректная координата ячейки XLSX.")
        }
        let style = try styles.style(node.attrs["s"])
        let value = node.child("v")?.text
        let formula = node.child("f").map { $0.text }
        let type = node.attrs["t"] ?? "n"
        let raw: String?
        switch type {
        case "s":
            guard let index = value.flatMap(Int.init), strings.indices.contains(index) else {
                throw invalidWorkbook("Строковая ссылка XLSX некорректна.")
            }
            raw = strings[index]
        case "inlineStr": raw = node.child("is")?.richText
        case "n", "str", "d", "b", "e": raw = value
        default: throw invalidWorkbook("Тип ячейки XLSX не поддерживается.")
        }
        guard [raw, formula, value].compactMap({ $0 }).allSatisfy({
            $0.utf8.count <= 40_000 && $0.count <= WorkbookLimits.cell
        }) else { throw invalidWorkbook("Ячейка XLSX превышает 10000 символов.") }

        return Cell(coordinate: coordinate, raw: formula == nil ? raw : nil, formula: formula,
                    cached: formula == nil ? nil : raw, originalType: type,
                    originalStyle: "index:\(node.attrs["s"] ?? "default");date:\(type == "d" || style.date);percent:\(style.percent)", isNumeric: type == "n",
                    isDate: type == "d" || style.date, isPercent: style.percent)
    }

    private struct Styles {
        let formats: [(date: Bool, percent: Bool)]

        init(_ node: WorkbookXML.Node?) throws {
            var custom: [Int: String] = [:]
            for definition in node?.child("numFmts")?.children ?? [] where definition.name == "numFmt" {
                guard let id = definition.attrs["numFmtId"].flatMap(Int.init),
                      let code = definition.attrs["formatCode"], custom.updateValue(code, forKey: id) == nil else {
                    throw invalidWorkbook("Некорректный числовой формат XLSX.")
                }
            }
            formats = try (node?.child("cellXfs")?.children.filter { $0.name == "xf" } ?? []).map {
                guard let id = $0.attrs["numFmtId"].flatMap(Int.init) else {
                    throw invalidWorkbook("Некорректный числовой стиль XLSX.")
                }
                let code = custom[id]?.lowercased().replacingOccurrences(
                    of: #""[^"]*"|\\.|\[[^\]]*\]|_.|\*."#, with: "", options: .regularExpression
                ) ?? ""
                let date = (14...17).contains(id) || id == 22 || (27...31).contains(id) || (34...36).contains(id)
                    || (50...58).contains(id) || code.contains("y") || code.contains("d")
                return (date, id == 9 || id == 10 || code.contains("%"))
            }
        }

        func style(_ value: String?) throws -> (date: Bool, percent: Bool) {
            guard let value else { return (false, false) }
            guard let id = Int(value), formats.indices.contains(id) else {
                throw invalidWorkbook("Ссылка на стиль ячейки XLSX некорректна.")
            }
            return formats[id]
        }
    }
}
