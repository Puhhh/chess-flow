import CryptoKit
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import ZIPFoundation
import ChessDomain

enum WorkbookLimits {
    static let file = 20 * 1_024 * 1_024
    static let uncompressed = 100 * 1_024 * 1_024
    static let entries = 2_000
    static let sheets = 10
    static let rows = 10_000
    static let cell = 10_000
}

func invalidWorkbook(_ message: String) -> DomainError {
    .invalid(message)
}

struct WorkbookArchive {
    let fingerprint: String
    private let parts: [String: Data]

    init(url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "xlsx",
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw invalidWorkbook("Выберите локальный файл XLSX.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: WorkbookLimits.file + 1) ?? Data()
        guard bytes.count <= WorkbookLimits.file else { throw invalidWorkbook("Файл XLSX превышает 20 МиБ.") }
        let expectedCount = try Self.entryCount(bytes)
        let archive = try Archive(data: bytes, accessMode: .read)
        var entries: [Entry] = []
        var names: Set<String> = []
        var declared: UInt64 = 0
        for entry in archive {
            let name = entry.path
            let normalized = name.lowercased()
            guard entries.count < expectedCount, Self.isSafe(path: name), entry.type != .symlink,
                  names.insert(normalized).inserted, !normalized.contains("vbaproject"),
                  !normalized.contains("/macrosheets/") else {
                throw invalidWorkbook("Путь или тип записи XLSX не поддерживается.")
            }
            guard entry.uncompressedSize <= UInt64(WorkbookLimits.uncompressed) - declared else {
                throw invalidWorkbook("Распакованный XLSX превышает 100 МиБ.")
            }
            declared += entry.uncompressedSize
            entries.append(entry)
        }
        guard entries.count == expectedCount else { throw invalidWorkbook("Каталог ZIP повреждён.") }

        var extracted: [String: Data] = [:]
        var actual = 0
        for entry in entries where entry.type == .file {
            var data = Data()
            let checksum = try archive.extract(entry) { chunk in
                guard chunk.count <= WorkbookLimits.uncompressed - actual,
                      UInt64(data.count + chunk.count) <= entry.uncompressedSize else {
                    throw invalidWorkbook("Распакованный XLSX превышает объявленный размер.")
                }
                actual += chunk.count
                data.append(chunk)
            }
            guard checksum == entry.checksum, UInt64(data.count) == entry.uncompressedSize else {
                throw invalidWorkbook("Данные внутри XLSX повреждены.")
            }
            let name = entry.path.lowercased()
            if name.hasSuffix(".xml") || name.hasSuffix(".rels") || name.hasSuffix(".vml") {
                guard let xml = String(data: data, encoding: .utf8), !xml.contains("\0"),
                      !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
                    throw invalidWorkbook("XML с DTD, сущностями или неподдерживаемой кодировкой отклонён.")
                }
            }
            extracted[entry.path] = data
        }
        self.parts = extracted
        self.fingerprint = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let types = try xml("[Content_Types].xml", root: "Types")
        guard types.children.contains(where: {
            $0.attrs["PartName"] == "/xl/workbook.xml" &&
                $0.attrs["ContentType"] == "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
        }), !types.children.contains(where: {
            let type = $0.attrs["ContentType"]?.lowercased() ?? ""
            return type.contains("macroenabled") || type.contains("vbaproject") || type.contains("macrosheet")
        }) else {
            throw invalidWorkbook("Поддерживается только книга XLSX без макросов.")
        }
    }

    static func isSafe(path: String) -> Bool {
        let trimmed = path.hasSuffix("/") ? path.dropLast() : path[...]
        return !trimmed.isEmpty && !path.contains("\\") && !path.contains(":") &&
            !path.contains("\0") && !path.contains("%") &&
            trimmed.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }

    /// Validate offsets and ordinary ZIP metadata before passing untrusted bytes to the decoder.
    private static func entryCount(_ bytes: Data) throws -> Int {
        func word(_ index: Int) -> Int {
            Int(bytes[index]) | (Int(bytes[index + 1]) << 8)
        }
        func dword(_ index: Int) -> Int {
            word(index) | (word(index + 2) << 16)
        }
        let malformed = invalidWorkbook("Каталог ZIP повреждён или использует неподдерживаемый формат.")
        guard bytes.count >= 22 else { throw malformed }
        let minOffset = max(0, bytes.count - 65_557)
        for offset in stride(from: bytes.count - 22, through: minOffset, by: -1) {
            guard dword(offset) == 0x06054b50, offset + 22 + word(offset + 20) == bytes.count else { continue }
            let count = word(offset + 10)
            guard (1...WorkbookLimits.entries).contains(count) else {
                throw invalidWorkbook("Файл ZIP должен содержать от 1 до 2000 записей.")
            }
            let start = dword(offset + 16)
            let length = dword(offset + 12)
            guard word(offset + 4) == 0, word(offset + 6) == 0, word(offset + 8) == count,
                  start <= offset, length == offset - start else { throw malformed }

            func validateExtraFields(_ from: Int, length: Int) throws {
                var cursor = from
                let end = from + length
                while cursor < end {
                    guard end - cursor >= 4, word(cursor) != 1 else { throw malformed }
                    cursor += 4 + word(cursor + 2)
                    guard cursor <= end else { throw malformed }
                }
            }

            var cursor = start
            var ranges: [Range<Int>] = []
            for _ in 0..<count {
                guard offset - cursor >= 46, dword(cursor) == 0x02014b50,
                      (word(cursor + 6) & 0xFF) < 45, word(cursor + 34) == 0 else { throw malformed }
                let nameLength = word(cursor + 28)
                let extraLength = word(cursor + 30)
                let end = cursor + 46 + nameLength + extraLength + word(cursor + 32)
                let flags = word(cursor + 8)
                let method = word(cursor + 10)
                let compressed = dword(cursor + 20)
                let expanded = dword(cursor + 24)
                let local = dword(cursor + 42)
                guard end <= offset, flags & 0x41 == 0, [0, 8].contains(method),
                      start - local >= 30, dword(local) == 0x04034b50,
                      word(local + 6) == flags, word(local + 8) == method, word(local + 26) == nameLength,
                      method == 8 || compressed == expanded else { throw malformed }
                let localExtraLength = word(local + 28)
                let dataStart = local + 30 + nameLength + localExtraLength
                let dataEnd = dataStart + compressed
                let descriptorLength = flags & 8 != 0 ? 12 : 0
                guard dataEnd + descriptorLength <= start,
                      bytes[(cursor + 46)..<(cursor + 46 + nameLength)] == bytes[(local + 30)..<(local + 30 + nameLength)]
                else { throw malformed }
                try validateExtraFields(cursor + 46 + nameLength, length: extraLength)
                try validateExtraFields(local + 30 + nameLength, length: localExtraLength)
                ranges.append(local..<(dataEnd + descriptorLength))
                cursor = end
            }
            let ordered = ranges.sorted { $0.lowerBound < $1.lowerBound }
            guard cursor == offset, zip(ordered, ordered.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound })
            else { throw malformed }
            return count
        }
        throw malformed
    }

    func xml(_ path: String, root: String) throws -> WorkbookXML.Node {
        guard let bytes = parts[path] else { throw invalidWorkbook("В книге нет обязательной части XLSX.") }
        return try WorkbookXML.parse(bytes, root: root)
    }
    func optionalXML(_ path: String, root: String) throws -> WorkbookXML.Node? {
        parts[path] == nil ? nil : try xml(path, root: root)
    }
}

private final class WorkbookXMLDelegate: NSObject, XMLParserDelegate {
    var root: WorkbookXML.Node?
    var stack: [WorkbookXML.Node] = []
    var seen = 0
    var rejected = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        seen += 1
        guard stack.count < 40, seen <= 500_000,
              attributes.values.allSatisfy({ $0.utf8.count <= 40_000 && $0.count <= WorkbookLimits.cell }) else {
            rejected = true
            parser.abortParsing()
            return
        }
        let name = String(elementName.split(separator: ":").last ?? "")
        let node = WorkbookXML.Node(name: name, attrs: attributes)
        if let parent = stack.last { parent.children.append(node) }
        else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let node = stack.last else { return }
        node.text.append(string)
        guard node.text.utf8.count <= 40_000 else {
            rejected = true
            parser.abortParsing()
            return
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let string = String(data: CDATABlock, encoding: .utf8) else {
            rejected = true
            parser.abortParsing()
            return
        }
        self.parser(parser, foundCharacters: string)
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        rejected = true
        parser.abortParsing()
        return nil
    }
}

enum WorkbookXML {
    final class Node {
        let name: String
        let attrs: [String: String]
        var children: [Node] = []
        var text = ""
        init(name: String, attrs: [String: String]) {
            self.name = name
            self.attrs = attrs
        }
        func child(_ name: String) -> Node? { children.first { $0.name == name } }

        var richText: String {
            children.compactMap {
                if $0.name == "t" { return $0.text }
                if $0.name == "r" { return $0.child("t")?.text }
                return nil
            }.joined()
        }
    }

    static func parse(_ data: Data, root expectedRoot: String) throws -> Node {
        let parser = XMLParser(data: data)
        let delegate = WorkbookXMLDelegate()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), delegate.stack.isEmpty, !delegate.rejected, let root = delegate.root,
              root.name == expectedRoot else {
            throw invalidWorkbook("XML книги XLSX повреждён или превышает ограничения.")
        }
        return root
    }
}
