/// Which sheet, column, row and cell is which, and what is different in them (design 10.1, section 5).
enum BookMatcher {
    static func match(
        old: BookGrid, new: BookGrid, pool: ComparePool, options: BookCompareOptions, progress: (Double) -> Void
    ) throws(BookCompareError) -> BookDiff {
        BookDiff(sheets: [], comparesFormats: options.comparesFormats)
    }
}
