import XLCore

/// The heading of a problem on a screen: what is wrong and in how many places, whatever the findings say one by one:
/// "Empty cells past the data: 2,838 – on 5 sheets". The Markdown report keeps the whole words of the findings.
struct ProblemHeading {
    /// How many things are meant; nil when the findings do not tell.
    let count: Int64?
    /// Of the findings about the content of one sheet each; 0 when some are about the workbook.
    let sheets: Int
    private let sheetName: TextArgument?
    private let findings: [Finding]

    init(_ findings: [Finding]) {
        self.findings = findings
        let code = findings.first?.code.rawValue ?? ""
        let counts = findings.map { Self.count($0, code) }
        let named = Self.named(findings)
        if Self.sheetsThemselves.contains(code), let named {
            count = named.count > 1 ? Int64(named.count) : nil
        } else if counts.contains(nil) {
            count = named == nil && findings.count > 1 ? Int64(findings.count) : nil
        } else {
            count = counts.reduce(0) { $0 + ($1 ?? 0) }
        }
        sheets = named?.count ?? 0
        sheetName = named?.count == 1 ? named?.first?.value : nil
    }

    /// Every code of the catalog has a title; the pane of Excel says the same. An unknown one has the words of its
    /// first finding.
    func words(_ localizer: Localizer, _ redaction: Redaction) -> String {
        guard let first = findings.first else { return "" }
        let form = findings.allSatisfy(ProblemCatalog.isMinor) ? "Minor" : ""
        let key = Self.titleKey(first.code, form: form)
        guard localizer.hasText(for: key) else {
            var said = Set<String>()
            for finding in findings { said.insert(localizer.text(finding.message, redaction: redaction)) }
            let words = localizer.text(first.message, redaction: redaction)
            return said.count == 1
                ? words
                : localizer.string(
                    "problem.heading.more", [.literal(words), .literal(localizer.integer(Int64(said.count - 1)))])
        }
        var words = localizer.string(key)
        func add(_ key: String, _ argument: TextArgument) {
            words = localizer.text(
                LocalizedText(key: "problem.heading.\(key)", arguments: [.literal(words), argument]),
                redaction: redaction)
        }
        if let count { add("count", .literal(localizer.integer(count))) }
        if let sheetName {
            add("sheet", sheetName)
        } else if sheets > 1, !Self.sheetsThemselves.contains(first.code.rawValue) {
            add("sheets", .integer(Int64(sheets)))
        }
        return words
    }

    static func titleKey(_ code: FindingCode, form: String = "") -> String {
        "panel.problem.\(code.rawValue).title\(form)"
    }

    /// The problem is the sheet, not something on it.
    private static let sheetsThemselves: Set<String> = [
        "A-02.largeDimension", "A-02.sheetPartMissing", "A-02.sheetRelationshipUnexpected",
    ]

    /// The names of the sheets, each once; nil when some finding is not about one sheet by its name.
    private static func named(_ findings: [Finding]) -> [ObjectRef: TextArgument]? {
        var found: [ObjectRef: TextArgument] = [:]
        for finding in findings {
            guard finding.subjects.count == 1, case .sheet? = finding.subjects.first,
                case .sensitive? = finding.message.arguments.first
            else { return nil }
            found[finding.subjects[0]] = finding.message.arguments[0]
        }
        return found.isEmpty ? nil : found
    }

    private static func count(_ finding: Finding, _ code: String) -> Int64? {
        let numbers = finding.message.arguments.compactMap { argument -> Int64? in
            if case .integer(let value) = argument { value } else { nil }
        }
        switch code {
        // rows and ranges of columns do not add up
        case "RANGE-002.rowColumnStyles": return nil
        // "rules: 650; can be merged: 129"
        case "RANGE-003.duplicateRules": return numbers.count > 1 ? numbers[1] : nil
        default: return numbers.first
        }
    }
}
