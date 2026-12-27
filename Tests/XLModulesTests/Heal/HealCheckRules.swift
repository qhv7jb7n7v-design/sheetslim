import Foundation
import Testing

@testable import XLCore
@testable import XLModules
@testable import XLPackage

/// How `HealCheck` (design 9.1, section 5) finds what was ticked and what it calls a difference even in ticked rows,
/// written once more from its description: a list that it would not take is a wrong list.
enum HealCheckRules {
    /// The fields of `HealRemoval`.
    struct Ticked: Decodable {
        struct Name: Decodable {
            let name: String
            let sheet: String?
        }

        struct Rows: Decodable {
            let sheet: String
            let first, last: Int
        }

        let names: [Name]
        let styles: [String]
        let rows: [Rows]
    }

    static func expectNoDifference(_ url: URL, isPrivate: Bool = false) async throws {
        let book = try await HealPlanned(url)
        guard !book.selection.isEmpty else { return }
        let tasks = try await book.list().tasks
        let label: Comment = isPrivate ? "a private workbook" : "\(url.lastPathComponent)"
        let package = try #require(book.source.gate.package)
        let context = try #require(book.source.gate.context)
        let workbook = try #require(book.source.gate.format.mainPart)

        // by any spelling, without case, with the title of the sheet as it is written
        func key(_ name: String, _ sheet: String?) -> String { L2Fold.of(name) + ":" + (sheet.map(L2Fold.of) ?? "") }
        let titles = context.sheets.entries.map { entry -> String? in
            if case .value(let name) = entry.name { name.value } else { nil }
        }
        let names = NamePass()
        _ = try XMLReader(vocabulary: NamePass.vocabulary, limits: context.limits)
            .parse(try package.stream(workbook), handler: names)
        var known: [String: Int] = [:]
        for item in names.items {
            let sheet = item.sheet.flatMap { Int($0) }.flatMap { titles.indices.contains($0) ? titles[$0] : nil }
            for spelling in Set(L2StyleText(item.name).spellings.map { key($0, sheet) }) {
                known[spelling, default: 0] += 1
            }
        }
        let strangers = tasks.names.count { known[key($0.name, $0.sheet)] != 1 }
        #expect(strangers == 0, label)
        // two ticks may not be one for the check
        #expect(Set(tasks.names.map { key($0.name, $0.sheet) }).count == tasks.names.count, label)

        guard !tasks.styles.isEmpty || !tasks.rows.isEmpty else { return }
        let part = try L2Styles.part(graph: context.graph, mainPart: workbook)
        if let part {
            let sheet = try L2StyleSheet.read(try package.stream(part), limits: context.limits)
            var styles: [String: Int] = [:]
            for name in sheet.names { styles[L2Fold.of(name.text.spellings.last ?? ""), default: 0] += 1 }
            let others = tasks.styles.count { styles[L2Fold.of($0)] != 1 }
            #expect(others == 0, label)
        }

        let looks = try L2Styles.read(try part.map { try package.stream($0) }, limits: context.limits)
        for (title, tasks) in Dictionary(grouping: tasks.rows, by: \.sheet) {
            let position = titles.firstIndex(of: title)
            let sheet = try #require(position.flatMap { context.sheets.entries[$0].part })
            let pass = RowPass(looks, tasks.map { $0.first...$0.last })
            _ = try XMLReader(vocabulary: RowPass.vocabulary, limits: context.limits)
                .parse(try package.stream(sheet), handler: pass)
            #expect(pass.seen == tasks.reduce(0) { $0 + $1.count }, label)
            #expect(pass.looks == 0, label)
            #expect(pass.heldUp == 0, label)
        }
    }

    private static func main(_ name: String) -> XMLName { XMLName(.spreadsheetML, name) }
    private static func plain(_ name: String) -> XMLName { XMLName(nil, name) }

    private final class NamePass: XMLEventHandler {
        static let vocabulary = XMLVocabulary([main("definedName"), plain("name"), plain("localSheetId")])
        private let name = vocabulary.id(of: plain("name"))
        private let sheet = vocabulary.id(of: plain("localSheetId"))
        private let item = vocabulary.id(of: main("definedName"))
        private(set) var items: [(name: String, sheet: String?)] = []

        func start(_ element: borrowing XMLStartElement) -> XMLDirective {
            if let id = element.name, id == item {
                items.append((name.flatMap { element.attribute($0) } ?? "", sheet.flatMap { element.attribute($0) }))
            }
            return .proceed
        }
    }

    /// `emptyLook` and `isHeldUp` of the check: the cells of a ticked row against a row and columns without a style.
    private final class RowPass: XMLEventHandler {
        static let vocabulary = XMLVocabulary([main("row"), main("c")] + ["r", "s", "customHeight"].map(plain))
        private let row = vocabulary.id(of: main("row"))
        private let cell = vocabulary.id(of: main("c"))
        private let number = vocabulary.id(of: plain("r"))
        private let style = vocabulary.id(of: plain("s"))
        private let customHeight = vocabulary.id(of: plain("customHeight"))
        private let styles: L2Styles
        private let ticked: [ClosedRange<Int>]
        private var next = 0
        private var current = 0
        private var isTicked = false
        private var isHeightFixed = false
        private(set) var seen = 0
        private(set) var looks = 0
        private(set) var heldUp = 0

        init(_ styles: L2Styles, _ ticked: [ClosedRange<Int>]) {
            self.styles = styles
            self.ticked = ticked
        }

        func start(_ element: borrowing XMLStartElement) -> XMLDirective {
            guard let name = element.name else { return .proceed }
            if name == row {
                current = number.flatMap { element.attribute($0) }.flatMap { Int($0) } ?? current + 1
                while next < ticked.count, ticked[next].upperBound < current { next += 1 }
                isTicked = next < ticked.count && ticked[next].contains(current)
                if isTicked { seen += 1 }
                let fixed = customHeight.flatMap { element.attribute($0) }
                isHeightFixed = fixed == "1" || fixed == "true"
            } else if name == cell, isTicked {
                let own = style.flatMap { element.attribute($0) }.flatMap { Int($0) } ?? 0
                if styles.look(own) != styles.look(0) { looks += 1 }
                if !isHeightFixed, styles.line(own) != 0, styles.line(own) != styles.line(0) { heldUp += 1 }
            }
            return .proceed
        }
    }
}
