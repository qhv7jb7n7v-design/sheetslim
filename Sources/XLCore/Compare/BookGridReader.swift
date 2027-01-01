import XLPackage

/// A workbook as a grid of values (design 10.1, section 4).
enum BookGridReader {
    static func read(
        _ book: PreflightResult, side: CompareSide, pool: ComparePool, readsLooks: Bool,
        progress: (Double) -> Void
    ) async throws(BookCompareError) -> BookGrid {
        throw .unsupported(side)
    }
}
