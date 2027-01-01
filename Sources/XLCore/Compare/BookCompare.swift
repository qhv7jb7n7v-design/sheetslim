import Synchronization
import XLPackage

/// Two versions of a workbook, compared (design 10.1). Both are only read.
public enum BookCompare {
    public static func run(
        old: PreflightResult, new: PreflightResult, options: BookCompareOptions = BookCompareOptions(),
        progress: some BookCompareProgress = NoBookCompareProgress()
    ) async throws(BookCompareError) -> BookDiff {
        // Both books at once, each into a pool of its own: reading is nearly all the time of a comparison.
        let own = ComparePool()
        let empty = own.contents
        let order = ReadingOrder(progress)
        async let first = read(old, into: empty, readsLooks: options.comparesFormats, order)
        let second = Result { () throws(BookCompareError) in
            try BookGridReader.read(new, side: .new, pool: own, readsLooks: options.comparesFormats) {
                order.report(.readingNew, $0)
            }
        }
        let (before, texts) = try await first.get()
        var after = try second.get()
        let pool = ComparePool(texts)
        after.renumber(pool.take(own))
        return try BookMatcher.match(old: before, new: after, pool: pool, options: options) {
            progress.report(.comparing, fraction: $0)
        }
    }

    private static func read(
        _ book: PreflightResult, into empty: ComparePool.Contents, readsLooks: Bool, _ order: ReadingOrder
    ) async -> Result<(BookGrid, ComparePool.Contents), BookCompareError> {
        let pool = ComparePool(like: empty)
        do throws(BookCompareError) {
            let grid = try BookGridReader.read(book, side: .old, pool: pool, readsLooks: readsLooks) {
                order.report(.readingOld, $0)
            }
            return .success((grid, pool.contents))
        } catch {
            return .failure(error)
        }
    }
}

/// The phases are told one after another although the books are read at once: what is said of the new book waits for
/// the end of the old one.
private final class ReadingOrder: Sendable {
    private struct State {
        var isOldRead = false
        var new: Double?
    }

    private let progress: any BookCompareProgress
    private let state = Mutex(State())

    init(_ progress: any BookCompareProgress) { self.progress = progress }

    func report(_ phase: BookComparePhase, _ fraction: Double) {
        state.withLock { state in
            if phase == .readingNew {
                state.new = fraction
                if state.isOldRead { progress.report(.readingNew, fraction: fraction) }
                return
            }
            progress.report(phase, fraction: fraction)
            guard fraction >= 1 else { return }
            state.isOldRead = true
            if let new = state.new { progress.report(.readingNew, fraction: new) }
        }
    }
}
