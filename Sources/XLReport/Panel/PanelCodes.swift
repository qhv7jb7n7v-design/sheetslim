import XLCore

/// What the pane says of a finding. Every code is in one of three lists; a test walks all findings that have words.
enum PanelCodes {
    enum Role: Equatable {
        /// Something was not read or not decided: the words say what.
        case unread(String)
        case problem
        /// Said elsewhere, or of no use in the pane.
        case silent
    }

    static func role(of code: String, _ localizer: Localizer) -> Role {
        let module = String(code.prefix { $0 != "." })
        if silentModules.contains(module) || silent.contains(code) { return .silent }
        if localizer.hasText(for: "panel.unchecked.\(code)") {
            return .unread(localizer.string("panel.unchecked.\(code)"))
        }
        if looksUnread(code) { return .unread(moduleWords(module, localizer)) }
        return .problem
    }

    static func moduleWords(_ module: String, _ localizer: Localizer) -> String {
        let key = "panel.unchecked.module.\(module)"
        return localizer.string(
            localizer.hasText(for: key) ? key : "panel.unchecked.F-03.relationshipPartUnreadable")
    }

    /// The names such codes have had so far: a new one must not be taken for a problem of the workbook.
    static func looksUnread(_ code: String) -> Bool {
        let name = code.drop { $0 != "." }.dropFirst()
        return name.hasSuffix("Unreadable") || name.hasPrefix("unreadable") || name == "limitExceeded"
    }

    /// Operations of the app alone: what they leave is nothing to the pane.
    static let silentModules: Set<String> = ["LINK-001", "META-001", "PKG-001", "PKG-003", "STYLE-002"]

    /// `PANEL_SILENT` of `Tools/strings.py`.
    static let silent: Set<String> = [
        "A-02.dialogSheetsPresent", "A-02.hiddenDefinedNames", "A-02.macroSheetsPresent", "A-02.manyDxfs",
        "A-02.pivotCacheWithoutPivotTable", "A-02.vbaPresentAffectsNames", "A-03.unreferencedImageRelationship",
        "A-04.styleOverview", "A-06.activeXBinary", "A-06.powerQuery", "A-06.vba", "F-01.addIn", "F-01.formatRejected",
        "F-01.signedPackage", "NAME-001.activeXBinary", "NAME-001.indirect", "NAME-001.nothingUnused",
        "NAME-001.powerQuery", "NAME-001.vba", "RANGE-001.keptProtected", "RANGE-001.keptVisible",
        "RANGE-001.noDataCleared", "RANGE-002.keptProtected", "RANGE-002.keptVisible", "STYLE-003.noStyleSheet",
        "STYLE-003.unusedNamedStyles", "STYLE-003.vba", "moduleFailed",
    ]

    /// Notes (`Severity.info`) that are worth a line. The others do not make a workbook ill: a hidden sheet, `#N/A`
    /// the author meant, a picture that is stored twice.
    static let notes: Set<String> = ["A-07.unusedLinks", "RANGE-003.brokenReferences"]
}
