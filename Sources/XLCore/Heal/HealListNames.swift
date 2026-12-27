import XLPackage

/// The defined names of a plan as `names.getItem` finds them.
enum HealListNames {
    /// One name of the plan. `task` is nil: Excel could take another one for it.
    struct Found {
        let task: NameTask?
        /// The position of the tab the name belongs to.
        let sheet: Int?
    }

    static func scan(
        _ workbook: PartName, of package: ZipPackage, limits: ReadLimits
    ) throws(HealListError) -> HealListBookPass {
        let handler = HealListBookPass()
        do throws(PartReadError) {
            _ = try XMLReader(vocabulary: HealListBookPass.vocabulary, limits: limits)
                .parse(try package.stream(workbook), handler: handler)
        } catch {
            throw Task.isCancelled ? .cancelled : .unreadable(workbook)
        }
        if Task.isCancelled { throw .cancelled }
        return handler
    }

    static func names(
        _ cut: IndexedCut, in book: HealListBookPass, _ workbook: PartName, _ sheets: HealListSheets
    ) throws(HealListError) -> [Found] {
        let items = book.items
        guard items.count == cut.total, cut.indices.allSatisfy({ $0 < items.count }) else {
            throw .countsDiffer(workbook)
        }
        // Two names of one scope that Excel may take for one: which of them it would delete is not known. Those that stay
        // count, and so does the text as it is written.
        var sole = SoleNames<HealListBookPass.Scope>()
        for item in items {
            sole.add(item.name, in: item.scope)
            if let shown = item.shown, shown != item.name { sole.add(shown, in: item.scope) }
        }
        return cut.indices.map { index in
            let item = items[Int(index)]
            var position: Int?
            if case .sheet(let number) = item.scope { position = Int(exactly: number) }
            return Found(task: task(item, sole, sheets, position), sheet: position)
        }
    }

    private static func task(
        _ item: HealListBookPass.Item, _ sole: SoleNames<HealListBookPass.Scope>, _ sheets: HealListSheets,
        _ position: Int?
    ) -> NameTask? {
        guard let name = item.shown, sole.isSole(name, in: item.scope), NameBody.isOneWord(name),
            // `_xl…` is Office's own (MS-OI29500, 2.1.568); no plan has one, but an escape could hide it
            !NameKey.of(name).starts(with: "_xl".utf8)
        else { return nil }
        if case .workbook = item.scope { return NameTask(name: name, sheet: nil, isHidden: item.isHidden) }
        return sheets.title(at: position).map { NameTask(name: name, sheet: $0, isHidden: item.isHidden) }
    }
}

/// The names of the workbook part and whether its structure is locked.
final class HealListBookPass: XMLEventHandler {
    enum Scope: Hashable {
        case workbook
        case sheet(UInt32)
        case unreadable
    }

    struct Item {
        let name: String
        let shown: String?
        let scope: Scope
        let isHidden: Bool
    }

    private static let definedName = XMLName(.spreadsheetML, "definedName")
    private static let protection = XMLName(.spreadsheetML, "workbookProtection")
    private static let attributes = ["name", "localSheetId", "hidden", "lockStructure"].map { XMLName(nil, $0) }
    static let vocabulary = XMLVocabulary([definedName, protection] + attributes)
    private static let itemID = vocabulary.id(of: definedName)

    private static let protectionID = vocabulary.id(of: protection)

    private(set) var items: [Item] = []
    private(set) var isStructureLocked = false

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        func value(_ index: Int) -> String? {
            Self.vocabulary.id(of: Self.attributes[index]).flatMap { element.attribute($0) }
        }
        guard let id = element.name else { return .proceed }
        if id == Self.protectionID, SheetProtection.isOn(value(3)) { isStructureLocked = true }
        guard id == Self.itemID else { return .proceed }
        let name = value(0) ?? ""
        let scope: Scope =
            switch value(1) {
            case nil: .workbook
            case let text?: Self.number(text).map { .sheet($0) } ?? .unreadable
            }
        items.append(
            Item(
                name: name, shown: ExcelText.shown(name), scope: scope,
                isHidden: value(2) == "1" || value(2) == "true"))
        return .proceed
    }

    private static func number(_ text: String) -> UInt32? {
        text.utf8.allSatisfy { $0 &- 48 < 10 } ? UInt32(text) : nil
    }
}
