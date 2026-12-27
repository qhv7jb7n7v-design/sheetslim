import XLPackage

/// `sheetProtection/@sheet` and `workbookProtection/@lockStructure` (ECMA-376 Part 1, 18.3.1.85 and 18.2.29). A value
/// nobody can read counts as protection, and so does the element in a place where Excel would not look for it.
enum SheetProtection {
    static let element = XMLName(.spreadsheetML, "sheetProtection")
    static let isOnName = XMLName(nil, "sheet")

    static func isOn(_ value: String?) -> Bool {
        switch value {
        case nil, "0", "false": false
        default: true
        }
    }

    /// Reads the whole sheet: the element follows the cells.
    static func isOn(in part: PartName, of package: ZipPackage, limits: ReadLimits) throws(HealListError) -> Bool {
        let handler = SheetProtectionPass()
        do throws(PartReadError) {
            _ = try XMLReader(vocabulary: SheetProtectionPass.vocabulary, limits: limits)
                .parse(try package.stream(part), handler: handler)
        } catch {
            throw Task.isCancelled ? .cancelled : .unreadable(part)
        }
        if Task.isCancelled { throw .cancelled }
        return handler.isOn
    }
}

private final class SheetProtectionPass: XMLEventHandler {
    static let vocabulary = XMLVocabulary([SheetProtection.element, SheetProtection.isOnName])
    private static let element = vocabulary.id(of: SheetProtection.element)
    private static let isOnName = vocabulary.id(of: SheetProtection.isOnName)
    private(set) var isOn = false

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        if let name = element.name, name == Self.element,
            SheetProtection.isOn(Self.isOnName.flatMap { element.attribute($0) })
        {
            isOn = true
        }
        return .proceed
    }
}
