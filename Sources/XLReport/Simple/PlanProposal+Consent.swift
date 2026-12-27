import XLCore

extension PlanProposal {
    /// What the write of `selection` needs: the confirmations of the format (a signature, whatever is selected)
    /// and those of the selected opportunities. Sorted. Passed to `execute(granted:)` when all are given.
    public func requiredConfirmations(for selection: Set<OpportunityID>) -> [WriteConfirmation] {
        var required = Set(confirmations)
        for opportunity in opportunities where selection.contains(opportunity.id) {
            required.formUnion(opportunity.confirmations)
        }
        return required.sorted()
    }

    /// The printer-settings parts the selection deletes: one part is one sheet (a shared target is refused by
    /// the module), so this is the "N sheets" of the warning.
    public func printerSheetCount(for selection: Set<OpportunityID>) -> Int {
        opportunities.filter { selection.contains($0.id) && $0.confirmations.contains(.printerSettingsReset) }
            .reduce(0) { $0 + $1.changeSet.changes.count { $0.action == .delete } }
    }
}
