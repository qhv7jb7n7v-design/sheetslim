// Small tools of `BookMatcher`: hashes that are the same at every run, a table of them, the longest rising chain.
// A hash only helps to find the partner of a line; what is different is always decided on the values themselves.

enum MatchHash {
    /// The finalizer of splitmix64. Never 0, which stands for "nothing".
    @inline(__always)
    static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return z == 0 ? 1 : z
    }

    @inline(__always)
    static func join(_ a: UInt64, _ b: UInt64) -> UInt64 { mix(a ^ (b &* 0xD6E8_FEB8_6659_FD93)) }

    /// Numbers that differ in the last digits only are one value here, as they are in the comparison.
    @inline(__always)
    static func value(_ value: GridValue) -> UInt64 {
        switch value {
        case .empty: return 1
        case .number(let number): return mix(number == 0 ? 2 : ((number.bitPattern &+ 0x80) >> 8) | 1 << 58)
        case .text(let text): return mix(UInt64(UInt32(bitPattern: text)) | 1 << 59)
        case .boolean(let flag): return mix(flag ? 3 : 4)
        case .error(let text): return mix(UInt64(UInt32(bitPattern: text)) | 1 << 60)
        }
    }

    @inline(__always)
    static func placed(_ value: UInt64, column: Int32) -> UInt64 { join(value, UInt64(UInt32(bitPattern: column))) }
}

/// Numbers hashes in the order they come. Unlike a dictionary it has one order at every run, and it is flat.
struct TokenTable {
    private(set) var count = 0
    private var keys: [UInt64]
    private var numbers: [Int32]
    private var mask: Int

    init(capacity: Int) {
        var size = 16
        while size < capacity * 2 { size *= 2 }
        keys = [UInt64](repeating: 0, count: size)
        numbers = [Int32](repeating: 0, count: size)
        mask = size - 1
    }

    /// `key` is not 0.
    @inline(__always)
    func find(_ key: UInt64) -> Int? {
        var slot = Int(truncatingIfNeeded: key) & mask
        while keys[slot] != 0 {
            if keys[slot] == key { return Int(numbers[slot]) }
            slot = (slot + 1) & mask
        }
        return nil
    }

    mutating func insert(_ key: UInt64) -> Int {
        if count * 2 >= keys.count { grow() }
        var slot = Int(truncatingIfNeeded: key) & mask
        while keys[slot] != 0 {
            if keys[slot] == key { return Int(numbers[slot]) }
            slot = (slot + 1) & mask
        }
        keys[slot] = key
        numbers[slot] = Int32(count)
        count += 1
        return count - 1
    }

    private mutating func grow() {
        let oldKeys = keys
        let oldNumbers = numbers
        keys = [UInt64](repeating: 0, count: oldKeys.count * 2)
        numbers = [Int32](repeating: 0, count: oldKeys.count * 2)
        mask = keys.count - 1
        for index in oldKeys.indices where oldKeys[index] != 0 {
            var slot = Int(truncatingIfNeeded: oldKeys[index]) & mask
            while keys[slot] != 0 { slot = (slot + 1) & mask }
            keys[slot] = oldKeys[index]
            numbers[slot] = oldNumbers[index]
        }
    }
}

/// Lists of whole numbers, one behind another: list `i` is `items[starts[i]..<starts[i + 1]]`.
struct FlatLists {
    private(set) var starts: [Int] = [0]
    private(set) var items: [Int32] = []

    mutating func append(_ list: some Sequence<Int32>) {
        items.append(contentsOf: list)
        starts.append(items.count)
    }

    subscript(_ index: Int) -> ArraySlice<Int32> { items[starts[index]..<starts[index + 1]] }

    /// Of `pairs`, the second numbers by the first; in the order of `pairs` within a list.
    static func grouped(_ count: Int, _ pairs: [(list: Int32, item: Int32)]) -> FlatLists {
        var starts = [Int](repeating: 0, count: count + 1)
        for pair in pairs { starts[Int(pair.list) + 1] += 1 }
        for index in 0..<count { starts[index + 1] += starts[index] }
        var next = starts
        var items = [Int32](repeating: 0, count: pairs.count)
        for pair in pairs {
            items[next[Int(pair.list)]] = pair.item
            next[Int(pair.list)] += 1
        }
        var lists = FlatLists()
        lists.starts = starts
        lists.items = items
        return lists
    }
}

extension Int {
    /// Whether `self * other` is at most `limit`; the product itself may be too large for the 32 bits of WebAssembly.
    func times(_ other: Int, isAtMost limit: Int) -> Bool { Int64(self) * Int64(other) <= Int64(limit) }
}

enum MatchOrder {
    /// Which of `values` stand in the longest rising chain.
    static func rising(_ values: [Int32]) -> [Bool] {
        var ends: [Int32] = []
        var endAt: [Int32] = []
        var previous = [Int32](repeating: -1, count: values.count)
        for (index, value) in values.enumerated() {
            var low = 0
            var high = ends.count
            if let last = ends.last, last < value { low = high }  // the usual case: nothing was moved
            while low < high {
                let middle = (low + high) / 2
                if ends[middle] < value { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = endAt[low - 1] }
            if low == ends.count {
                ends.append(value)
                endAt.append(Int32(index))
            } else {
                ends[low] = value
                endAt[low] = Int32(index)
            }
        }
        var keeps = [Bool](repeating: false, count: values.count)
        var at = endAt.last ?? -1
        while at >= 0 {
            keeps[Int(at)] = true
            at = previous[Int(at)]
        }
        return keeps
    }
}

enum MatchCancel {
    @inline(__always)
    static func check() throws(BookCompareError) {
        if Task.isCancelled { throw .cancelled }
    }

    /// Cheap enough for the inside of a loop.
    @inline(__always)
    static func check(every index: Int) throws(BookCompareError) {
        if index & 0xFFF == 0, Task.isCancelled { throw .cancelled }
    }
}

/// How alike two texts are, from 0 to 1: the pairs of neighbouring characters that both have.
enum TextLikeness {
    static let lengthLimit = 160

    static func pairs(_ text: String) -> [UInt64] {
        var pairs: [UInt64] = []
        var last: UInt64 = 32
        for scalar in text.unicodeScalars.prefix(lengthLimit) {
            pairs.append(last << 32 | UInt64(scalar.value))
            last = UInt64(scalar.value)
        }
        pairs.append(last << 32 | 32)
        pairs.sort()
        return pairs
    }

    static func share(_ a: [UInt64], _ b: [UInt64]) -> Double {
        var i = 0
        var j = 0
        var common = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                common += 1
                i += 1
                j += 1
            } else if a[i] < b[j] {
                i += 1
            } else {
                j += 1
            }
        }
        return Double(2 * common) / Double(max(1, a.count + b.count))
    }
}
