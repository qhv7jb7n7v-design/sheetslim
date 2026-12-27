/// A whole number that a file states (a count, a size, a number of a row, of a style, of a rule) or that is made of
/// such numbers. Files may state more than 2³¹, and `Int` has 32 bits in WebAssembly: there the conversion traps and
/// two different numbers can become one. `FileInt` has 64 bits everywhere; where `Int` has them too, it is `Int`.
#if _pointerBitWidth(_64)
    public typealias FileInt = Int
#else
    public typealias FileInt = Int64
#endif

extension Int {
    /// Longer than any list that fits in the memory of a 32-bit platform. Not `Int.max`, so that the next number can
    /// be counted from it.
    @usableFromInline package static let farIndex = 1 << 30

    /// A number of a file as a place in a list, or as a length to compare with one. Where `Int` has 32 bits, every
    /// number past `farIndex` (2³⁰) becomes `farIndex`, those that would fit too: there is nothing at that place either.
    ///
    /// So two numbers may give one result. It is good for `indices.contains`, a subscript and a comparison with what is
    /// in memory or on a sheet, and for nothing else: do not compare two results with each other, and do not put one
    /// into a key, a set, a sum, a digest or a text. What is kept is the `FileInt`.
    @inlinable package init(index number: FileInt) {
        #if _pointerBitWidth(_64)
            self = number
        #else
            self = Int(Swift.min(Swift.max(number, -Int64(Int.farIndex)), Int64(Int.farIndex)))
        #endif
    }

    @inlinable package init(index number: UInt32) {
        self.init(index: FileInt(number))
    }
}
