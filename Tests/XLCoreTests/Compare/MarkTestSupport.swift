import Foundation
import Testing

@testable import XLCore
@testable import XLPackage

struct MarkSilentLog: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}

/// A folder of its own per test.
final class MarkWorkspace {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "xlopt-mark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func url(_ name: String) -> URL { folder.appending(path: name) }

    func save(_ bytes: [UInt8], as name: String = "new.xlsx") throws -> URL {
        try Data(bytes).write(to: url(name))
        return url(name)
    }

    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
}

enum MarkTest {
    static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let list = MarkedSheet(
        name: "Изменения", intro: ["Сравнение: было.xlsx → стало.xlsx", "Отметки видны и на печати"],
        legend: [
            .edited: "Изменено", .added: "Добавлено", .removed: "Удалено", .moved: "Переставлено",
            .recalculated: "Пересчитано",
        ],
        headers: ["Место", "Где", "Что", "Было", "Стало"],
        rows: [
            MarkedSheet.Row(isHeading: true, cells: ["S – 3 изменения", "", "", "", ""]),
            MarkedSheet.Row(
                cells: ["B2", "Кабель · Цена", "Изменено значение", "100", "=SUM(A1:A3)"], tone: .edited,
                link: MarkedSheet.Link(sheet: "S", address: CompareAddress(row: 2, column: 2))),
            MarkedSheet.Row(cells: ["Строка 7", "", "Удалена", " a\tb\u{1} _x0041_ <&>\n\"'", ""], tone: .removed),
        ])

    struct Sheet {
        var name: String
        var content: String
        var attributes = ""
    }

    static func sheet(_ data: String, before: String = "", after: String = "") -> String {
        "<worksheet xmlns=\"\(main)\" xmlns:r=\"\(office)\">\(before)<sheetData>\(data)</sheetData>\(after)</worksheet>"
    }

    /// Ten rows of A to D.
    static let data = (1...10).map { row in
        "<row r=\"\(row)\">"
            + ["A", "B", "C", "D"].map { "<c r=\"\($0)\(row)\"><v>\(row * 7)</v></c>" }.joined() + "</row>"
    }.joined()

    static func book(
        _ sheets: [Sheet], styles: String? = nil, before: String = "", after: String = "", hasChain: Bool = false
    ) -> [PackagePart] {
        var parts = smallWorkbook(
            workbook: "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\">\(before)<sheets>"
                + sheets.enumerated().map {
                    "<sheet name=\"\($1.name)\" sheetId=\"\($0 + 3)\" r:id=\"rId\($0 + 1)\"\($1.attributes)/>"
                }.joined() + "</sheets>\(after)</workbook>")
        parts.removeLast(2)
        var relationships = sheets.indices.map { number in
            "<Relationship Id=\"rId\(number + 1)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\(number + 1).xml\"/>"
        }
        for (number, sheet) in sheets.enumerated() {
            parts.append(PackagePart("xl/worksheets/sheet\(number + 1).xml", sheet.content))
        }
        var overrides = ""
        if let styles {
            relationships.append("<Relationship Id=\"rIdS\" Type=\"\(office)/styles\" Target=\"styles.xml\"/>")
            parts.append(PackagePart("xl/styles.xml", styles))
        }
        if hasChain {
            relationships.append(
                "<Relationship Id=\"rIdC\" Type=\"\(office)/calcChain\" Target=\"/xl/calcChain.xml\"/>")
            parts.append(
                PackagePart("xl/calcChain.xml", "<calcChain xmlns=\"\(main)\"><c r=\"A1\" i=\"3\"/></calcChain>"))
            overrides =
                "<Override PartName=\"/xl/calcChain.xml\" ContentType="
                + "\"application/vnd.openxmlformats-officedocument.spreadsheetml.calcChain+xml\"/>"
        }
        parts.append(
            PackagePart(
                "xl/_rels/workbook.xml.rels",
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                    + relationships.joined() + "</Relationships>"))
        parts[0].data = Array(
            String(decoding: parts[0].data, as: UTF8.self).replacing("</Types>", with: overrides + "</Types>").utf8)
        return parts
    }

    static func diff(
        _ name: String = "S", index: Int = 0, cells: [(Int, Int)] = [(2, 2)], rows: [LineDiff] = [],
        columns: [LineDiff] = [], kind: CellDiff.Kind = .value
    ) -> SheetDiff {
        var diff = SheetDiff(kind: .matched, oldName: name, newName: name, oldIndex: index, newIndex: index)
        diff.cells = cells.map {
            let place = CompareAddress(row: $0.0, column: $0.1)
            return CellDiff(kind: kind, old: place, new: place, before: .empty, after: .empty)
        }
        diff.rows = rows
        diff.columns = columns
        return diff
    }

    static func open(_ url: URL) async -> PreflightResult {
        await preflight(url, limits: ReadLimits(), log: MarkSilentLog())
    }

    static func text(_ part: String, _ book: PreflightResult) throws -> String {
        let bytes = try #require(book.package).stream(PartName(rawValue: part)).readAll(maxBytes: 1 << 26)
        return String(decoding: bytes, as: UTF8.self)
    }
}
