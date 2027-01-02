/// Formulas apart from the cells they stand in: what `=B2+1` in A2 and `=B3+1` in A3 have in common.
public enum CompareFormulaShape {
    /// The formula with its moving references as distances from `cell`, everything else byte for byte: two formulas are
    /// one formula copied from cell to cell if their shapes are equal.
    public static func bytes(_ formula: String, at cell: CompareAddress) -> [UInt8] {
        var out: [UInt8] = []
        GridFormula(formula).writeRelative(
            row: Int32(clamping: cell.row), column: Int32(clamping: cell.column), to: &out)
        return out
    }
}
