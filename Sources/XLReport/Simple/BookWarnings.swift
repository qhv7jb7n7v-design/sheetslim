import XLCore
import XLModules

extension Finding {
    /// The names of the warnings of the search for names, links and styles: macros, `INDIRECT`, Power Query. They stand
    /// on the cards, in the sheet of confirmations and in the questions, not among what will not be done.
    public var isBookWarning: Bool {
        guard ["NAME-001.", "LINK-001.", "STYLE-002.", "STYLE-003."].contains(where: code.rawValue.hasPrefix) else {
            return false
        }
        return BookWarning.allCases.contains { code.rawValue.hasSuffix(".\($0.rawValue)") }
    }

    public func isOf(_ modules: some Sequence<ModuleID>) -> Bool {
        modules.contains { code.rawValue.hasPrefix($0.rawValue + ".") }
    }
}
