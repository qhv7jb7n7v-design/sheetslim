import Foundation
import Testing

@testable import XLCore
@testable import XLPackage

#if canImport(FoundationXML)
    import FoundationXML
#endif

/// Copies to be opened in Excel by hand. `NOTES_OUT` is a folder with books in `sources/`, each with a line about it in
/// a `.txt` beside it if need be; it gets a copy of each with notes around those of the book and at an empty place of
/// every sheet, `list.md` with their cells, and `expected.json`: how many notes, old and new, each sheet must have.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOTES_OUT"] != nil))
struct MarkNotesSetTests {
    /// The notes of a sheet, by a reader of its own.
    private static func own(_ sheet: PartName, _ book: PreflightResult) throws -> [CompareAddress] {
        let links = try #require(book.context?.graph).relationships(from: sheet)
        guard let link = links.first(where: { $0.kind.rawValue == "comments" }), case .part(let part) = link.target
        else { return [] }
        return try XMLDocument(xmlString: MarkTest.text(part.rawValue, book))
            .nodes(forXPath: "//*[local-name()='comment']/@ref").compactMap {
                let text = $0.stringValue ?? ""
                let cell = Array(text.utf8).withUnsafeBufferPointer { XMLCellAddress($0) }
                return cell.map { CompareAddress(row: $0.row, column: $0.column) }
            }.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
    }

    /// Before, between and behind the notes of the sheet, and where nothing is.
    private static func places(_ sheet: PartName, _ own: [CompareAddress], _ book: PreflightResult) throws
        -> [CompareAddress]
    {
        let tree = try XMLDocument(xmlString: MarkTest.text(sheet.rawValue, book))
        let merges = try tree.nodes(forXPath: "//*[local-name()='mergeCell']/@ref")
            .compactMap { GridArea($0.stringValue ?? "") }
        let cells = try tree.nodes(forXPath: "//*[local-name()='c']/@r").compactMap { GridArea($0.stringValue ?? "") }
        var taken = Set(own)
        func take(_ wanted: [CompareAddress], _ isRight: (CompareAddress) -> Bool) -> CompareAddress? {
            let found = wanted.first { cell in
                cell.row > 0 && cell.column > 0 && !taken.contains(cell) && isRight(cell)
                    && !merges.contains {
                        Int($0.firstRow)...Int($0.lastRow) ~= cell.row
                            && Int($0.firstColumn)...Int($0.lastColumn) ~= cell.column
                    }
            }
            if let found { taken.insert(found) }
            return found
        }
        func near(_ cell: CompareAddress) -> [CompareAddress] {
            [(0, 1), (0, -1), (1, 0), (-1, 0), (0, 2), (2, 0), (0, -2), (-2, 0)].map {
                CompareAddress(row: cell.row + $0.0, column: cell.column + $0.1)
            }
        }
        func isBefore(_ one: CompareAddress, _ other: CompareAddress) -> Bool {
            (one.row, one.column) < (other.row, other.column)
        }
        var places: [CompareAddress?] = []
        if let first = own.first, let last = own.last {
            places.append(take(near(first)) { isBefore($0, first) })
            places.append(take(own.flatMap(near)) { isBefore(first, $0) && isBefore($0, last) })
            places.append(take(near(last)) { isBefore(last, $0) })
        }
        let end = max(cells.map { Int($0.lastRow) }.max() ?? 0, own.last?.row ?? 0)
        places.append(take([CompareAddress(row: end + 3, column: 2)]) { _ in true })
        return places.compactMap { $0 }
    }

    @Test func theSet() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["NOTES_OUT"]))
        let sources = folder.appending(path: "sources")
        let books = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { ["xlsx", "xlsm"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try #require(!books.isEmpty)
        var lines = [
            "# Копии с примечаниями для проверки в Excel", "",
            "Исходники – в `sources/`. Лист «Изменения» в копиях первый. Сколько примечаний на листе, своих и новых "
                + "вместе, – в `expected.json`.", "",
        ]
        var expected: [String: [String: Int]] = [:]
        for source in books {
            let name = source.lastPathComponent
            let about = try? String(contentsOf: source.appendingPathExtension("txt"), encoding: .utf8)
            lines += ["## \(name)", "", about ?? "", ""]
            let new = await MarkTest.open(source)
            var list = MarkTest.list
            var diffs: [SheetDiff] = []
            var counts: [(sheet: String, own: Int, places: [CompareAddress])] = []
            for (index, entry) in try #require(new.context).sheets.entries.enumerated() {
                guard entry.kind == .worksheet, let part = entry.part, case .value(let found) = entry.name else {
                    continue
                }
                let own = try Self.own(part, new)
                let places = try Self.places(part, own, new)
                counts.append((found.value, own.count, places))
                diffs.append(MarkTest.diff(found.value, index: index, cells: places.map { ($0.row, $0.column) }))
                list.notes += places.map {
                    MarkedSheet.Note(
                        link: MarkedSheet.Link(sheet: found.value, address: $0),
                        text: "Изменено значение\nБыло: 100\nСтало: 250")
                }
            }
            let report = try await MarkedBook.write(
                BookDiff(sheets: diffs), sheet: list, new: new, source: source,
                to: .sibling(folder.appending(path: name), overwrite: true))
            // all or nothing: a book of this set that is between the two needs a look
            #expect(report.notes == 0 || report.notesSkipped == 0, "\(name)")
            for (sheet, own, places) in counts {
                let isTaken = report.notes > 0
                expected[name, default: [:]][sheet] = own + (isTaken ? places.count : 0)
                let cells = places.map(\.text).joined(separator: ", ")
                lines.append("- «\(sheet)»: своих \(own); новые: \(isTaken ? cells : "нет (просили \(cells))")")
            }
            lines += ["", "Записано \(report.notes), пропущено \(report.notesSkipped).", ""]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(expected).write(to: folder.appending(path: "expected.json"))
        try lines.joined(separator: "\n").write(
            to: folder.appending(path: "list.md"), atomically: true, encoding: .utf8)
    }
}
