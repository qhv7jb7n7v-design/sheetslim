import Synchronization

/// How far a list of workbooks is, by the bytes of the files. It is told from any thread and asked by the model a few
/// times a second.
final class BatchLedger: Sendable {
    private struct State {
        var fractions: [Double]
        var running: Set<Int> = []
        var done = 0
        var shown = 0.0
        var isCancelling = false
    }

    private let names: [String]
    private let weights: [Double]
    private let total: Double
    private let state: Mutex<State>

    init(_ files: [(name: String, size: Int64?)]) {
        names = files.map(\.name)
        // a file of unknown size counts too
        weights = files.map { Double(max($0.size ?? 0, 1)) }
        total = weights.reduce(0, +)
        state = Mutex(State(fractions: Array(repeating: 0, count: files.count)))
    }

    func begin(_ index: Int) {
        state.withLock { _ = $0.running.insert(index) }
    }

    /// A step back, a late word or no number changes nothing.
    func advance(_ index: Int, to fraction: Double) {
        guard fraction > 0 else { return }
        state.withLock { $0.fractions[index] = max($0.fractions[index], min(fraction, 1)) }
    }

    func end(_ index: Int) {
        state.withLock {
            guard $0.running.remove(index) != nil else { return }
            $0.fractions[index] = 1
            $0.done += 1
        }
    }

    func cancel() {
        state.withLock { $0.isCancelling = true }
    }

    var progress: BatchProgress {
        state.withLock { state in
            if total > 0 {
                let sum = zip(weights, state.fractions).reduce(0) { $0 + $1.0 * $1.1 }
                state.shown = max(state.shown, min(sum / total, 1))
            }
            return BatchProgress(
                done: state.done, total: names.count, names: state.running.sorted().map { names[$0] },
                fraction: state.shown, isCancelling: state.isCancelling)
        }
    }
}

/// A few workbooks at once, begun in the order of the list.
enum BatchQueue {
    /// Returns when all that was begun has ended. Nothing more is begun once the task is cancelled or `ended` says no;
    /// in both cases those in work are cancelled and waited for, and `ended` hears of them too.
    @MainActor static func run<Outcome: Sendable>(
        count: Int, atOnce: Int, ledger: BatchLedger,
        work: @escaping @Sendable (Int, @escaping @Sendable (Double) -> Void) async -> Outcome,
        ended: (Int, Outcome) -> Bool
    ) async {
        await withTaskGroup(of: (Int, Outcome).self) { group in
            var next = 0
            var goesOn = true
            func begin() {
                guard goesOn, !Task.isCancelled, next < count else { return }
                let index = next
                next += 1
                ledger.begin(index)
                group.addTask { (index, await work(index) { ledger.advance(index, to: $0) }) }
            }
            for _ in 0..<max(atOnce, 1) { begin() }
            while let (index, outcome) = await group.next() {
                ledger.end(index)
                if !ended(index, outcome), goesOn {
                    goesOn = false
                    group.cancelAll()
                }
                begin()
            }
        }
    }
}
