/// Where two long texts that stand side by side differ: what is between their equal beginning and their equal end.
/// Only for the screen (design 10.1, section 8).
public struct CompareDifference: Sendable, Hashable {
    /// Shorter ones are read at a glance.
    static let least = 40

    /// Of `CompareLine.before` and of `CompareLine.after`, by whole characters. One of them is empty when something was
    /// only added or only removed.
    public let before: Range<String.Index>
    public let after: Range<String.Index>

    /// nil: both are short, or they look the same.
    public init?(_ before: String, _ after: String) {
        guard before.count > Self.least || after.count > Self.least else { return nil }
        var (start, newStart) = (before.startIndex, after.startIndex)
        while start < before.endIndex, newStart < after.endIndex, before[start] == after[newStart] {
            before.formIndex(after: &start)
            after.formIndex(after: &newStart)
        }
        var (end, newEnd) = (before.endIndex, after.endIndex)
        while end > start, newEnd > newStart {
            let (last, newLast) = (before.index(before: end), after.index(before: newEnd))
            guard before[last] == after[newLast] else { break }
            (end, newEnd) = (last, newLast)
        }
        guard start < end || newStart < newEnd else { return nil }
        self.before = start..<end
        self.after = newStart..<newEnd
    }
}

extension CompareWords {
    /// The same lines, and in each where its two long texts differ. Once for a comparison: there may be tens of
    /// thousands of them.
    public func withDifferences() -> CompareWords {
        var words = self
        for section in words.sections.indices {
            for line in words.sections[section].lines.indices {
                let shown = words.sections[section].lines[line]
                guard let before = shown.before, let after = shown.after else { continue }
                words.sections[section].lines[line].difference = CompareDifference(before, after)
            }
        }
        return words
    }
}
