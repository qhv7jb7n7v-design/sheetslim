import Foundation
import XLReport

/// What of the changes is to be seen.
struct CompareFilter: Sendable, Equatable {
    /// nil: all.
    var group: CompareLine.Group?
    var search = ""

    var words: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isOn: Bool { group != nil || !words.isEmpty }
}

/// The changes the filter lets through, in the order of the sheets. Tens of thousands of lines: made off the main actor
/// and handed over as one object, which a screen compares at once.
final class CompareListing: Sendable, Equatable {
    struct Section: Sendable {
        let id: Int
        let title: String
        let summary: String
        let lines: [CompareLine]
        /// The changes the filter lets through: a line about several cells counts as those that the words are in.
        let found: Int
        /// Differences of this part of the page that the comparison did not list.
        let missing: Int
        /// Open until the person closes it.
        let startsOpen: Bool
    }

    /// Lines that are laid open without being asked for.
    private static let openLimit = 200

    let filter: CompareFilter
    /// With edits.
    let sections: [Section]
    /// Results that were only calculated again.
    let recalculated: [Section]
    let recalculatedCount: Int
    /// The kinds of changes there are, with their numbers, whatever the filter is.
    let groups: [(group: CompareLine.Group, count: Int)]

    init(_ all: [CompareSection], filter: CompareFilter) {
        self.filter = filter
        let words = filter.words
        /// How many changes of the line the words are in.
        func found(_ line: CompareLine) -> Int {
            if words.isEmpty { return line.changes }
            let isFound = [line.place, line.context, line.what, line.before, line.after].contains {
                $0?.localizedStandardContains(words) == true
            }
            return isFound ? line.changes : line.parts.reduce(0) { $0 + found($1) }
        }
        var counts: [CompareLine.Group: Int] = [:]
        var sections: [Section] = []
        var recalculated: [Section] = []
        var opened = 0
        for section in all {
            if Task.isCancelled { break }
            var edits: [CompareLine] = []
            var consequences: [CompareLine] = []
            var changes = 0
            let isFound = !words.isEmpty && section.title.localizedStandardContains(words)
            for line in section.lines {
                counts[line.group, default: 0] += line.changes
                let number = isFound ? line.changes : found(line)
                guard number > 0 else { continue }
                if line.group == .recalculated {
                    if filter.group == nil { consequences.append(line) }
                } else if filter.group == nil || filter.group == line.group {
                    edits.append(line)
                    changes += number
                }
            }
            let missing = filter.isOn ? .init() : section.missing
            if !consequences.isEmpty || missing.recalculated > 0 {
                recalculated.append(
                    Section(
                        id: section.id, title: section.title, summary: "", lines: consequences,
                        found: consequences.count,
                        missing: missing.recalculated, startsOpen: true))
            }
            // a sheet that only came or went may have no line of its own
            guard section.hasEdits, !edits.isEmpty || !filter.isOn || (isFound && filter.group == nil) else { continue }
            let startsOpen = opened == 0 || opened + edits.count <= Self.openLimit
            if startsOpen { opened += max(1, edits.count) }
            sections.append(
                Section(
                    id: section.id, title: section.title, summary: section.summary, lines: edits, found: changes,
                    missing: missing.edits, startsOpen: startsOpen))
        }
        self.sections = sections
        self.recalculated = recalculated
        recalculatedCount = recalculated.reduce(0) { $0 + $1.lines.count }
        groups = CompareLine.Group.allCases.compactMap { group in
            guard group != .recalculated, let count = counts[group] else { return nil }
            return (group, count)
        }
    }

    static func == (left: CompareListing, right: CompareListing) -> Bool { left === right }

    /// One line of the page: the places of the sections and of their lines, no texts.
    enum Row: Sendable, Hashable, Identifiable {
        case section(Int)
        case line(Int, Int)
        case cut(Int)
        case recalculated
        case recalculatedNote
        case recalculatedSheet(Int)
        case recalculatedLine(Int, Int)
        case recalculatedCut(Int)

        var id: Row { self }
    }

    /// `folds`: what the person opened or closed, by the section.
    func rows(folds: [Int: Bool], opensRecalculated: Bool) -> [Row] {
        var rows: [Row] = []
        for (place, section) in sections.enumerated() {
            rows.append(.section(place))
            guard !section.lines.isEmpty || section.missing > 0, folds[section.id] ?? section.startsOpen else {
                continue
            }
            rows.append(contentsOf: section.lines.indices.map { .line(place, $0) })
            if section.missing > 0 { rows.append(.cut(place)) }
        }
        guard !recalculated.isEmpty else { return rows }
        rows.append(.recalculated)
        guard opensRecalculated else { return rows }
        rows.append(.recalculatedNote)
        for (place, section) in recalculated.enumerated() {
            rows.append(.recalculatedSheet(place))
            rows.append(contentsOf: section.lines.indices.map { .recalculatedLine(place, $0) })
            if section.missing > 0 { rows.append(.recalculatedCut(place)) }
        }
        return rows
    }
}
