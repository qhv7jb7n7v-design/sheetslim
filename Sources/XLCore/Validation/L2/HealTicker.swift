import Synchronization

/// How far a comparison is. The same step comes again and again while one sheet takes long.
public struct HealProgress: Sendable, Equatable {
    public let doneSheets, sheets: Int
}

/// Shows that a comparison lives. The page ends a core that says nothing for a minute, and one sheet can take most of
/// that in a window nobody sees, so whatever reads calls `tick`, piece by piece.
final class HealTicker: Sendable {
    private let progress: (@Sendable (HealProgress) -> Void)?
    private let interval: Duration
    private let state = Mutex((last: ContinuousClock.now, now: HealProgress(doneSheets: 0, sheets: 0)))

    init(_ progress: (@Sendable (HealProgress) -> Void)?, every interval: Duration = .seconds(1)) {
        self.progress = progress
        self.interval = interval
    }

    func stand(at sheet: Int, of sheets: Int) {
        state.withLock { $0.now = HealProgress(doneSheets: sheet, sheets: sheets) }
        tick()
    }

    func tick() {
        guard let progress else { return }
        // said under the lock: two readers must not say their steps the wrong way round
        state.withLock { state in
            let time = ContinuousClock.now
            guard time - state.last >= interval else { return }
            state.last = time
            progress(state.now)
        }
    }
}
