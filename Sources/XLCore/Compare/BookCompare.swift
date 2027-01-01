import XLPackage

/// Two versions of a workbook, compared (design 10.1). Both are only read.
public enum BookCompare {
    public static func run(
        old: PreflightResult, new: PreflightResult, options: BookCompareOptions = BookCompareOptions(),
        progress: some BookCompareProgress = NoBookCompareProgress()
    ) async throws(BookCompareError) -> BookDiff {
        let pool = ComparePool()
        let before = try await BookGridReader.read(
            old, side: .old, pool: pool, readsLooks: options.comparesFormats
        ) { progress.report(.readingOld, fraction: $0) }
        let after = try await BookGridReader.read(
            new, side: .new, pool: pool, readsLooks: options.comparesFormats
        ) { progress.report(.readingNew, fraction: $0) }
        return try BookMatcher.match(old: before, new: after, pool: pool, options: options) {
            progress.report(.comparing, fraction: $0)
        }
    }
}
