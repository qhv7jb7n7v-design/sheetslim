/// Texts of both books: equal bytes are one number. Not thread safe: each book is read into a pool of its own, and the
/// second one is then taken into the first.
final class ComparePool {
    /// Texts lie one after another in blocks, so that a book with a million of them is not a million allocations.
    fileprivate struct Entry {
        var hash: UInt64
        var block: Int32
        var offset: Int32
        var length: Int32
    }

    struct Contents: Sendable {
        fileprivate var blocks: [[UInt8]] = [[]]
        fileprivate var entries: [Entry] = []
        /// Open addressing; -1: free. Always a power of two and at most two thirds full.
        fileprivate var slots = [Int32](repeating: -1, count: 256)
        /// Against a book made so that all its texts fall on one slot; the same for both pools of a comparison.
        fileprivate let seed: UInt64
    }

    private static let blockSize = 1 << 20

    private(set) var contents: Contents
    private var slotMask: Int

    init() {
        contents = Contents(seed: UInt64.random(in: 0...UInt64.max))
        slotMask = contents.slots.count - 1
    }

    /// Another empty pool whose contents this one can take in without hashing them again.
    init(like contents: Contents) {
        self.contents = Contents(seed: contents.seed)
        slotMask = self.contents.slots.count - 1
    }

    init(_ contents: Contents) {
        self.contents = contents
        slotMask = contents.slots.count - 1
    }

    var count: Int { contents.entries.count }

    func text(_ number: Int32) -> String {
        bytes(number) { String(decoding: $0, as: UTF8.self) }
    }

    func bytes<Result>(_ number: Int32, _ body: (UnsafeBufferPointer<UInt8>) -> Result) -> Result {
        let entry = contents.entries[Int(number)]
        return contents.blocks[Int(entry.block)].withUnsafeBufferPointer {
            body(UnsafeBufferPointer(rebasing: $0[Int(entry.offset)..<Int(entry.offset + entry.length)]))
        }
    }

    func number(_ text: String) -> Int32 {
        var text = text
        return text.withUTF8(number)
    }

    func number(_ bytes: [UInt8]) -> Int32 { bytes.withUnsafeBufferPointer(number) }

    func number(_ bytes: UnsafeBufferPointer<UInt8>) -> Int32 {
        number(bytes, hash: Self.hash(UnsafeRawBufferPointer(bytes), seed: contents.seed))
    }

    private func number(_ bytes: UnsafeBufferPointer<UInt8>, hash: UInt64) -> Int32 {
        var slot = Int(truncatingIfNeeded: hash) & slotMask
        while contents.slots[slot] >= 0 {
            let known = contents.slots[slot]
            let entry = contents.entries[Int(known)]
            if entry.hash == hash, Int(entry.length) == bytes.count,
                self.bytes(known, { Self.isSame(UnsafeRawBufferPointer($0), UnsafeRawBufferPointer(bytes)) })
            {
                return known
            }
            slot = (slot + 1) & slotMask
        }
        let number = Int32(contents.entries.count)
        contents.slots[slot] = number
        store(bytes, hash: hash)
        if contents.entries.count * 3 > contents.slots.count * 2 { grow() }
        return number
    }

    /// The numbers here of the texts there, in their order. `other` was made by `init(like:)`.
    func take(_ other: ComparePool) -> [Int32] {
        let isAlike = other.contents.seed == contents.seed
        return other.contents.entries.indices.map { index in
            other.bytes(Int32(index)) { isAlike ? number($0, hash: other.contents.entries[index].hash) : number($0) }
        }
    }

    private func store(_ bytes: UnsafeBufferPointer<UInt8>, hash: UInt64) {
        var block = contents.blocks.count - 1
        if contents.blocks[block].count + bytes.count > Self.blockSize, !contents.blocks[block].isEmpty {
            contents.blocks.append([])
            block += 1
            contents.blocks[block].reserveCapacity(max(Self.blockSize, bytes.count))
        }
        contents.entries.append(
            Entry(
                hash: hash, block: Int32(block), offset: Int32(contents.blocks[block].count),
                length: Int32(bytes.count)))
        contents.blocks[block].append(contentsOf: bytes)
    }

    private func grow() {
        let size = contents.slots.count * 2
        slotMask = size - 1
        var slots = [Int32](repeating: -1, count: size)
        for (number, entry) in contents.entries.enumerated() {
            var slot = Int(truncatingIfNeeded: entry.hash) & slotMask
            while slots[slot] >= 0 { slot = (slot + 1) & slotMask }
            slots[slot] = Int32(number)
        }
        contents.slots = slots
    }

    // MARK: bytes

    /// Eight bytes a step: most texts are formulas and names of some tens of bytes.
    private static func hash(_ bytes: UnsafeRawBufferPointer, seed: UInt64) -> UInt64 {
        func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let product = a.multipliedFullWidth(by: b)
            return product.high ^ product.low
        }
        var hash = seed ^ UInt64(bytes.count)
        var index = 0
        while index + 8 <= bytes.count {
            hash = mix(hash ^ bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self), 0x9E37_79B9_7F4A_7C15 | 1)
            index += 8
        }
        var rest: UInt64 = 0
        while index < bytes.count {
            rest = rest << 8 | UInt64(bytes[index])
            index += 1
        }
        return mix(mix(hash ^ rest, 0xA076_1D64_78BD_642F), seed | 1)
    }

    /// Of equal length.
    private static func isSame(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
        var index = 0
        while index + 8 <= a.count {
            guard
                a.loadUnaligned(fromByteOffset: index, as: UInt64.self)
                    == b.loadUnaligned(fromByteOffset: index, as: UInt64.self)
            else { return false }
            index += 8
        }
        while index < a.count {
            guard a[index] == b[index] else { return false }
            index += 1
        }
        return true
    }
}

@available(*, unavailable)
extension ComparePool: Sendable {}
