import XLCore

/// What one operation saves with nothing else selected but the recompression, if that is (`SeparateSaving`).
public struct PlanSeparate: Sendable, Equatable {
    public let bytes: Int64
    /// The dry run of this operation alone, not the figure of its module.
    public let isMeasured: Bool
    /// The dry run is still to come: "≈".
    public let isApproximate: Bool
    /// Of the removal of links: what would go too if the names that hold it did.
    public let waiting: WaitingLinks?
    /// What to multiply a figure of the module by: its parts may be smaller already.
    public let guessScale: Double

    public init(
        bytes: Int64, isMeasured: Bool, isApproximate: Bool, waiting: WaitingLinks? = nil, guessScale: Double = 1
    ) {
        self.guessScale = guessScale
        self.bytes = bytes
        self.isMeasured = isMeasured
        self.isApproximate = isApproximate
        self.waiting = waiting
    }

    /// The operations whose dry run alone takes no byte off: no checkbox, out of the selection. A tidy operation is
    /// never measured alone, so it is never among them.
    public static func notOffered(_ separate: [OpportunityID: PlanSeparate]) -> Set<OpportunityID> {
        // links that wait for names are not useless: they go with the names
        Set(separate.filter { $0.value.isMeasured && $0.value.bytes == 0 && $0.value.waiting == nil }.keys)
    }
}
