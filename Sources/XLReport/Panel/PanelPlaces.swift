import XLCore
import XLModules

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The sheets of a workbook as the person sees them.
struct PanelPlaces {
    private struct Sheet {
        let title: String?
        let state: SheetState?
    }

    private let localizer: Localizer
    private var byPart: [PartName: Sheet] = [:]
    private var byTab: [Int: Sheet] = [:]
    private var byTitle: [String: SheetState] = [:]

    init(_ directory: SheetDirectory?, _ localizer: Localizer) {
        self.localizer = localizer
        for (position, entry) in (directory?.entries ?? []).enumerated() {
            var title: String?
            var state: SheetState?
            if case .value(let name) = entry.name, !name.value.isEmpty { title = name.value }
            if case .value(let value) = entry.state { state = value }
            let sheet = Sheet(title: title, state: state)
            if let part = entry.part, byPart[part] == nil { byPart[part] = sheet }
            byTab[entry.index ?? position] = sheet
            if let title, let state { byTitle[title] = state }
        }
    }

    func title(of part: PartName) -> String? { byPart[part]?.title }

    /// nil when the sheet has no title: without it neither a person nor Excel finds the place.
    func place(_ sheet: SheetKey, _ address: String?) -> Place? {
        let found: Sheet? =
            switch sheet {
            case .part(let part): byPart[part]
            case .tabIndex(let index): byTab[index]
            }
        return found?.title.map { place($0, address, found?.state) }
    }

    /// By the title, as `HealReport` names a sheet.
    func place(titled title: String, _ address: String?) -> Place { place(title, address, byTitle[title]) }

    private func place(_ title: String, _ address: String?, _ state: SheetState?) -> Place {
        let text =
            address.map { localizer.string("panel.problems.place", [.literal(title), .literal($0)]) } ?? title
        return Place(text: text, sheet: title, address: address, visibility: state)
    }

    // MARK: of a finding

    /// Where the finding is, and how many more places there are.
    func places(of finding: Finding) -> (places: [Place], more: Int64) {
        var places: [Place] = []
        var more: Int64 = 0
        let addresses = Self.addresses(in: finding)
        var count: Int64 = 0
        for case .integer(let value) in finding.message.arguments.prefix(2) { count = max(count, value) }
        for subject in finding.subjects {
            switch subject {
            case .cellRange(let sheet, let ref):
                if let place = place(sheet, Self.isAddress(ref) ? ref : nil) { places.append(place) } else { more += 1 }
            case .sheet(let sheet):
                guard let whole = place(sheet, nil) else {
                    more += 1
                    continue
                }
                // the addresses belong to the one sheet the finding is about
                guard finding.subjects.count == 1, !addresses.isEmpty else {
                    places.append(whole)
                    continue
                }
                places += addresses.compactMap { place(sheet, $0) }
                more += max(0, count - Int64(addresses.count))
            case .part, .relationship, .imageUsage: break  // the file inside, nothing a person can go to
            }
        }
        return (places, more)
    }

    /// The addresses a finding ends with: «B7, D14». Only of findings with a wording for cells: the last argument of the
    /// others may be a list of functions, and `LOG10` looks like a cell.
    static func addresses(in finding: Finding) -> [String] {
        guard !finding.message.key.hasSuffix("InPlaces"), !finding.message.key.hasSuffix("Places"),
            case .literal(let text) = finding.message.arguments.last
        else { return [] }
        let items = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return !items.isEmpty && items.allSatisfy(isAddress) ? items : []
    }

    /// `B7`, `B7:C9`, `C:D`, `201:500`: what `Worksheet.getRange` takes.
    static func isAddress(_ text: String) -> Bool {
        let ends = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(ends.count) else { return false }
        let forms = ends.map(form)
        guard let first = forms[0], forms.allSatisfy({ $0 == first }) else { return false }
        return first == .cell || forms.count == 2
    }

    private enum Form { case cell, column, row }

    private static func form(_ text: Substring) -> Form? {
        let letters = text.prefix { ("A"..."Z").contains($0) }
        let digits = text.dropFirst(letters.count)
        guard letters.count <= 3, digits.count <= 7, digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        let column = letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
        guard column <= 16_384 else { return nil }
        if digits.isEmpty { return letters.isEmpty ? nil : .column }
        guard let row = Int(digits), (1...1_048_576).contains(row) else { return nil }
        return letters.isEmpty ? .row : .cell
    }

    // MARK: links

    /// The name of the file an external link leads to. The folder is nobody's business on a screen that may be shared.
    static func bookName(_ address: String) -> String? {
        var path = address
        if path.contains("://"), let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }), !path.hasPrefix("file:")
        {
            path = String(path[..<end])
        }
        func last(_ text: String) -> String? {
            text.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        }
        guard let file = last(path), let name = last(file.removingPercentEncoding ?? file) else { return nil }
        return name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name
    }
}
