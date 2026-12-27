import XLCore
import XLModules

/// What the modules could not look through, so that the user may know better than they do.
public enum SimpleUnseen: Sendable, Equatable, CaseIterable {
    /// The macros could not be read at all.
    case macros
    /// A macro, a formula that makes a reference of a text, a query of Power Query or a control may use the names.
    case namesInMacros, linksInMacros, namesInFormulas, namesInQueries, namesInControls
}

extension SimpleQuestion {
    /// In the order to be said. That a macro may name a removed style is in `grants`. `hasMacros`: the workbook has
    /// some, whatever the modules say.
    public func unseen(hasMacros: Bool) -> [SimpleUnseen] {
        func warns(_ warning: BookWarning, _ module: ModuleID) -> Bool {
            warnings.contains("\(module.rawValue).\(warning.rawValue)")
        }
        let isUnread = warnings.contains { $0.hasSuffix(".\(BookWarning.vbaUnreadable.rawValue)") }
        let (names, links) = (NameOptimizer.moduleID, LinkOptimizer.moduleID)
        var unseen: [SimpleUnseen] = []
        if isUnread {
            unseen.append(.macros)
        } else {
            if grants.contains(.definedNameRemoval), hasMacros || warns(.vba, names) { unseen.append(.namesInMacros) }
            if grants.contains(.externalLinkRemoval), hasMacros || warns(.vba, links) { unseen.append(.linksInMacros) }
        }
        if warns(.indirect, names) { unseen.append(.namesInFormulas) }
        if warns(.powerQuery, names) || warns(.powerQuery, links) { unseen.append(.namesInQueries) }
        if warns(.activeXBinary, names) || warns(.activeXBinary, links) { unseen.append(.namesInControls) }
        return unseen
    }
}
