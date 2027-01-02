import Foundation
import Testing

@testable import XLCore
@testable import XLPackage

/// Every open book there is gets marks on each of its sheets: it is written and passes the check, or `blocker` has said
/// why not. Every tenth of them here; with `MARK_OUT` all, and the copies and a list of refusals stay in that folder, to
/// be read by other programs. `MARK_BOOKS` names one more folder of books.
@Suite struct MarkCorpusTests {
    private static let roots =
        [
            Fixtures.root, Fixtures.root.deletingLastPathComponent().appending(path: "Corpus/public"),
        ] + (ProcessInfo.processInfo.environment["MARK_BOOKS"].map { [URL(filePath: $0)] } ?? [])

    private static var books: [(name: String, url: URL)] {
        roots.flatMap { root -> [(String, URL)] in
            let names = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []
            return names.filter {
                ["xlsx", "xlsm", "xltx", "xltm", "xlsb", "xlam"].contains($0.lowercased().suffix(4))
            }
            .sorted().map { (root.lastPathComponent + "/" + $0, root.appending(path: $0)) }
        }
    }

    /// Something of everything, wherever the cells of the sheet are.
    private static func diff(_ context: AnalysisContext) -> BookDiff {
        BookDiff(
            sheets: context.sheets.entries.enumerated().compactMap { index, entry in
                guard entry.kind == .worksheet, entry.part != nil, case .value(let name) = entry.name else {
                    return nil
                }
                var diff = MarkTest.diff(
                    name.value, index: index, cells: [(1, 1), (1, 2), (2, 1), (2, 2), (5, 4), (9, 2)],
                    rows: [LineDiff(kind: .added, old: nil, new: 3), LineDiff(kind: .moved, old: 9, new: 6)],
                    columns: [LineDiff(kind: .added, old: nil, new: 3)])
                let place = CompareAddress(row: 7, column: 1)
                diff.cells.append(
                    CellDiff(kind: .recalculated, old: place, new: place, before: .empty, after: .empty))
                return diff
            })
    }

    /// At two of its changed cells, at one that is none, and with a text of more than one line.
    private static func notes(_ diff: BookDiff) -> [MarkedSheet.Note] {
        diff.sheets.flatMap { sheet in
            [(1, 1), (5, 4), (300, 40)].map { row, column in
                MarkedSheet.Note(
                    link: MarkedSheet.Link(
                        sheet: sheet.newName ?? "", address: CompareAddress(row: row, column: column)),
                    text: "Было: <1>\nСтало: \(row)")
            }
        }
    }

    @Test func everyOpenBook() async throws {
        let all = ProcessInfo.processInfo.environment["MARK_OUT"] != nil
        let books = Self.books.enumerated().filter { all || $0.offset % 10 == 0 }.map(\.element)
        try #require(books.count > 50)
        let space = try MarkWorkspace()
        let kept = ProcessInfo.processInfo.environment["MARK_OUT"].map { URL(filePath: $0) }
        var written = 0
        var noted = 0
        var refusals: [String] = []
        var copies: [String] = []
        for (number, (name, source)) in books.enumerated() {
            let new = await MarkTest.open(source)
            guard new.package != nil else {
                #expect(MarkedBook.blocker(of: new) != nil)
                refusals.append("\(name)\tnot opened")
                continue
            }
            let blocker = MarkedBook.blocker(of: new)
            let target = (kept ?? space.folder).appending(path: "\(number)_\(source.lastPathComponent)")
            do throws(ExecutionError) {
                let diff = new.context.map(Self.diff) ?? BookDiff(sheets: [])
                var list = MarkTest.list
                list.notes = Self.notes(diff)
                let report = try await MarkedBook.write(
                    diff, sheet: list, new: new, source: source, to: .sibling(target, overwrite: true))
                written += 1
                copies.append("\(target.lastPathComponent)\t\(source.path)\t\(report.notes)\t\(report.notesSkipped)")
                #expect(report.notes + report.notesSkipped == list.notes.count, "\(name)")
                noted += report.notes > 0 ? 1 : 0
                #expect(blocker == nil, "\(name)")
                let copy = await MarkTest.open(target)
                #expect(copy.policy.writeBlockers.isEmpty, "\(name)")
                if kept == nil { try? FileManager.default.removeItem(at: target) }
            } catch {
                refusals.append("\(name)\t\(blocker == nil ? "WRITE" : "blocker")\t\(error)")
                #expect(!FileManager.default.fileExists(atPath: target.path))
                if case .validationFailed(let report) = error { Issue.record("\(name): \(report)") }
            }
        }
        if let kept {
            try copies.joined(separator: "\n")
                .write(to: kept.appending(path: "copies.txt"), atomically: true, encoding: .utf8)
            try (["books \(books.count), written \(written)"] + refusals).joined(separator: "\n")
                .write(to: kept.appending(path: "list.txt"), atomically: true, encoding: .utf8)
        }
        #expect(written > books.count / 2)
        #expect(noted > written * 9 / 10)
    }
}
