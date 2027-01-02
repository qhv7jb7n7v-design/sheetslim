import XLCore

// What the rules of the simple view give (design 6.1): codes and numbers, no words. Shared by the app and the pane in
// Excel (design 9.1, section 3).

/// One checkbox of the step "Permissions": the operations it selects and the consent it gives.
public struct SimpleQuestion: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable, CaseIterable {
        case signature, names, plainNames, futureFormat, blankSheets, rules, styleMerge, printer, macros, fromAdvanced
    }

    /// Stable: "signature", "names", "plainNames", "futureFormat", "blankSheets", "rules", "styleMerge", "printer", "macros",
    /// "adv.<OpportunityID>".
    public let id: String
    public let kind: Kind
    /// What the tick selects; empty for the signature.
    public let opportunities: Set<OpportunityID>
    /// What the tick consents to: all the confirmations of `opportunities`, whichever of them end up selected.
    public let grants: Set<WriteConfirmation>
    /// nil: not known, or not worth a figure.
    public let savedBytes: Int64?
    /// Without it nothing can be saved: the signature.
    public let isRequired: Bool
    /// It removes every reason why Excel may not open the workbook. Only when that is certain.
    public var fixesOpening: Bool
    /// All the reasons are in names, but whether those that go are the ones is not known: no promise.
    public var mightFixOpening = false
    /// `.names`, `.plainNames`: the names that go (0: only links are offered). `.printer`: the sheets. 0 for the others.
    public var count = 0
    /// `.names`, `.plainNames`: the links that go with the names; 0 for the others.
    public var links = 0
    /// Which names and links those are; empty when they were not counted.
    public var nameIndexes: [UInt32] = []
    public var linkNumbers: [UInt32] = []
    /// What the modules of `opportunities` could not see in the workbook, by the codes of their findings.
    public var warnings: Set<String> = []
    /// So many styles go that Excel saves the copy faster.
    public var savesFaster = false
    /// The same question for the operations that were selected when the plan was made; empty unless they were only
    /// some of `opportunities`.
    public var parts: [SimpleQuestion] = []

    /// What goes with the names of a ticked question.
    public struct Removal: Sendable, Equatable {
        public var names: Int
        public var links: Int
        public var fixesOpening: Bool
        public var mightFixOpening: Bool
        /// Which names, by their places in the workbook, and which links, by their numbers.
        public var nameIndexes: [UInt32] = []
        public var linkNumbers: [UInt32] = []

        public init(names: Int, links: Int, fixesOpening: Bool, mightFixOpening: Bool) {
            self.names = names
            self.links = links
            self.fixesOpening = fixesOpening
            self.mightFixOpening = mightFixOpening
        }
    }

    /// `.names`, `.plainNames`: what goes with every selection that the ticks can make. The keys have all the selected
    /// operations on names and links, those of the other question too: together they free more names than one by one.
    public var removals: [Set<OpportunityID>: Removal] = [:]

    public init(
        id: String, kind: Kind, opportunities: Set<OpportunityID>, grants: Set<WriteConfirmation>, savedBytes: Int64?,
        isRequired: Bool, fixesOpening: Bool, mightFixOpening: Bool = false, count: Int = 0, links: Int = 0,
        warnings: Set<String> = [], savesFaster: Bool = false, parts: [SimpleQuestion] = [],
        removals: [Set<OpportunityID>: Removal] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.opportunities = opportunities
        self.grants = grants
        self.savedBytes = savedBytes
        self.isRequired = isRequired
        self.fixesOpening = fixesOpening
        self.mightFixOpening = mightFixOpening
        self.count = count
        self.links = links
        self.warnings = warnings
        self.savesFaster = savesFaster
        self.parts = parts
        self.removals = removals
    }

    /// What the row has to say with this selection: about the selected operations when only some of them are, about
    /// all that the tick gives otherwise. The numbers of the names and links are those with what else is selected now;
    /// in the ticked rows they add up to what the write removes.
    public func shown(for selection: Set<OpportunityID>) -> SimpleQuestion {
        var question = shownAlone(for: selection)
        guard !removals.isEmpty else { return question }
        var state = selection.intersection(removals.keys.reduce(into: []) { $0.formUnion($1) })
        if state.isDisjoint(with: opportunities) { state.formUnion(opportunities) }
        // not counted: no number, as below
        let removal = removals[state]
        question.count = removal?.names ?? 0
        question.links = removal?.links ?? 0
        question.nameIndexes = removal?.nameIndexes ?? []
        question.linkNumbers = removal?.linkNumbers ?? []
        question.fixesOpening = removal?.fixesOpening ?? false
        question.mightFixOpening = removal?.mightFixOpening ?? false
        return question
    }

    private func shownAlone(for selection: Set<OpportunityID>) -> SimpleQuestion {
        let chosen = opportunities.intersection(selection)
        if chosen.isEmpty || chosen == opportunities { return self }
        if let part = parts.first(where: { $0.opportunities == chosen }) { return part }
        // not counted (an operation was left out after an error): no number and no promise rather than a wrong one
        return SimpleQuestion(
            id: id, kind: kind, opportunities: chosen, grants: grants, savedBytes: nil, isRequired: isRequired,
            fixesOpening: false, warnings: warnings)
    }
}

/// What the app takes by itself, what it asks about and what it leaves to the advanced view.
public struct SimplePlan: Sendable, Equatable {
    /// LOW only (НФТ-5).
    public let automatic: Set<OpportunityID>
    /// The signature first, then its own, then those of `.fromAdvanced`.
    public let questions: [SimpleQuestion]
    /// What the simple view does not ask about and nobody has selected.
    public let advancedOnly: Set<OpportunityID>
    public let advancedOnlyBytes: Int64
    /// `advancedOnlyBytes` are as many as would be worth a question.
    public var hasMoreInAdvanced = false
    /// The automatic ones take away so many styles that Excel saves the copy faster: a reason for it of its own.
    public var savesFaster = false

    public init(
        automatic: Set<OpportunityID>, questions: [SimpleQuestion], advancedOnly: Set<OpportunityID>,
        advancedOnlyBytes: Int64, hasMoreInAdvanced: Bool = false, savesFaster: Bool = false
    ) {
        self.automatic = automatic
        self.questions = questions
        self.advancedOnly = advancedOnly
        self.advancedOnlyBytes = advancedOnlyBytes
        self.hasMoreInAdvanced = hasMoreInAdvanced
        self.savesFaster = savesFaster
    }

    /// The one condition of the step "Permissions": macros alone do not make it.
    public var needsPermissions: Bool { !questions.isEmpty }
}
