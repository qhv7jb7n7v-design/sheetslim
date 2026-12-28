/// What a project of macros says ([MS-OVBA]). Excel writes `vbaProject.bin` anew with every export: the compiled code,
/// where the source begins behind it, the number of the project and what is enciphered with that number are others each
/// time. Here the enciphered is read, and everything but the compiled code is compared: whatever stream this code does
/// not know, by its bytes.
struct HealMacros: Equatable {
    /// By the path in the compound file, in capitals.
    private var streams: [String: [UInt8]] = [:]
    /// `VBA/dir` without the places of the sources: the modules, their kinds and names, and the references.
    private var directory: [[UInt8]] = []
    private var sources: [[UInt8]] = []
    /// `PROJECT` line by line, with what `CMG`, `DPB` and `GC` stand for: protection, the password, whether it is shown.
    private var project: [[UInt8]] = []

    /// nil: no project, or something in it is not understood.
    init?(_ bytes: [UInt8], textLimit: Int) {
        guard var streams = CompoundStreams.read(bytes), let packed = streams.removeValue(forKey: "VBA/DIR"),
            let project = streams.removeValue(forKey: "PROJECT")
        else { return nil }
        var left = textLimit
        guard let directory = Self.unpack(packed[...], &left), let records = Self.records(of: directory) else {
            return nil
        }
        var (stream, offset): (String?, Int?) = (nil, nil)
        for (kind, content) in records {
            switch kind {
            // MODULESTREAMNAME, the Unicode form
            case 0x0032: stream = String(decoding: Self.units(content), as: UTF16.self)
            // MODULEOFFSET
            case 0x0031 where content.count == 4: offset = Self.number(content)
            // the end of a module
            case 0x002B:
                guard let name = stream, let start = offset,
                    let code = streams.removeValue(forKey: "VBA/" + CompoundStreams.key(name)), start < code.count,
                    let source = Self.unpack(code[start...], &left)
                else { return nil }
                sources.append(source)
                (stream, offset) = (nil, nil)
            default: break
            }
            if kind != 0x0031 { self.directory.append([UInt8(kind & 0xFF), UInt8(kind >> 8)] + content) }
        }
        guard !sources.isEmpty, stream == nil, offset == nil, let lines = Self.lines(of: project) else { return nil }
        self.project = lines
        // compiled code: Excel makes it from the sources
        streams = streams.filter { !$0.key.hasPrefix("VBA/__SRP_") && $0.key != "VBA/_VBA_PROJECT" }
        self.streams = streams
    }

    // MARK: the project

    /// At most four bytes. More than `Int` holds where it has 32 bits is past the end of any stream too.
    private static func number(_ bytes: some Collection<UInt8>) -> Int {
        Int(clamping: bytes.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }

    private static func units(_ bytes: [UInt8]) -> [UInt16] {
        stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
    }

    /// An id, a size and that many bytes; PROJECTVERSION (2.3.4.2.1.11) has six whatever its size says.
    private static func records(of data: [UInt8]) -> [(kind: Int, content: [UInt8])]? {
        var records: [(Int, [UInt8])] = []
        var index = 0
        while index < data.count {
            guard data.count - index >= 6, data[index + 5] < 0x40 else { return nil }
            let kind = number(data[index..<(index + 2)])
            let size = kind == 0x0009 ? 6 : number(data[(index + 2)..<(index + 6)])
            index += 6
            guard size <= data.count - index else { return nil }
            records.append((kind, Array(data[index..<(index + size)])))
            index += size
        }
        return records
    }

    /// 2.3.1: `ID` is a new one every time, and the three others are enciphered with it (2.4.3).
    private static func lines(of project: [UInt8]) -> [[UInt8]]? {
        var id: [UInt8]?
        let lines = project.split(omittingEmptySubsequences: false) { $0 == 0x0A }.map { line in
            line.last == 0x0D ? Array(line.dropLast()) : Array(line)
        }
        func value(_ line: [UInt8], _ name: String) -> [UInt8]? {
            guard line.starts(with: Array((name + "=\"").utf8)), line.last == UInt8(ascii: "\"") else { return nil }
            let value = line.dropFirst(name.utf8.count + 2).dropLast()
            return Array(value)
        }
        for line in lines {
            guard let own = value(line, "ID") else { continue }
            guard id == nil else { return nil }
            id = own
        }
        guard let id else { return nil }
        let key = id.reduce(UInt8(0)) { $0 &+ $1 }
        var said: [[UInt8]] = []
        for line in lines where value(line, "ID") == nil {
            guard let name = ["CMG", "DPB", "GC"].first(where: { value(line, $0) != nil }) else {
                said.append(line)
                continue
            }
            guard let hidden = value(line, name), let plain = decipher(hidden, key) else { return nil }
            said.append([0] + Array(name.utf8) + plain)
        }
        return said
    }

    /// Data Decryption, 2.4.3.3. The key of the project is in it too, and has to be the right one.
    private static func decipher(_ text: [UInt8], _ key: UInt8) -> [UInt8]? {
        guard text.count.isMultiple(of: 2), text.count >= 6 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: text.count, by: 2) {
            guard let byte = UInt8(String(decoding: text[index..<(index + 2)], as: UTF8.self), radix: 16) else {
                return nil
            }
            bytes.append(byte)
        }
        let seed = bytes[0]
        guard seed ^ bytes[1] == 2, seed ^ bytes[2] == key else { return nil }
        var (last, first, second) = (key, bytes[2], bytes[1])
        var plain: [UInt8] = []
        for byte in bytes.dropFirst(3) {
            let own = byte ^ (second &+ last)
            (second, first, last) = (first, byte, own)
            plain.append(own)
        }
        // some bytes of no meaning, then the length, then the data
        plain.removeFirst(min(Int(seed & 6) / 2, plain.count))
        guard plain.count >= 4, plain[3] < 0x40, number(plain[..<4]) == plain.count - 4 else { return nil }
        return Array(plain[4...])
    }

    /// 2.4.1.3. A chunk gives 4096 bytes at most and copies only from itself.
    private static func unpack(_ data: ArraySlice<UInt8>, _ left: inout Int) -> [UInt8]? {
        guard data.first == 1 else { return nil }
        var out: [UInt8] = []
        var index = data.startIndex + 1
        while index < data.endIndex {
            guard data.endIndex - index >= 2 else { return nil }
            let header = Int(data[index]) | Int(data[index + 1]) << 8
            let end = index + header & 0x0FFF + 3
            index += 2
            guard header & 0x7000 == 0x3000, end <= data.endIndex, !Task.isCancelled else { return nil }
            let start = out.count
            if header & 0x8000 == 0 {
                guard end - index == 4096 else { return nil }
                out += data[index..<end]
                index = end
            }
            while index < end {
                let flags = data[index]
                index += 1
                for bit in 0..<8 where index < end {
                    let count = out.count - start
                    guard flags >> bit & 1 == 1 else {
                        guard count < 4096 else { return nil }
                        out.append(data[index])
                        index += 1
                        continue
                    }
                    guard end - index >= 2, count > 0 else { return nil }
                    let token = Int(data[index]) | Int(data[index + 1]) << 8
                    index += 2
                    let bits = max(4, Int.bitWidth - (count - 1).leadingZeroBitCount)
                    let (distance, length) = (token >> (16 - bits) + 1, token & (0xFFFF >> bits) + 3)
                    guard distance <= count, length <= 4096 - count else { return nil }
                    for _ in 0..<length { out.append(out[out.count - distance]) }
                }
            }
            left -= out.count - start
            guard left >= 0 else { return nil }
        }
        return out
    }
}

/// Every stream of a compound file ([MS-CFB]). nil for whatever is not in order: the caller then has the bytes only.
struct CompoundStreams {
    private let bytes: [UInt8]
    private let sectorSize: Int
    private var table: [UInt32] = []
    private var miniTable: [UInt32] = []
    private var miniStream: [UInt8] = []

    private static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    private static let lastSector: UInt32 = 0xFFFF_FFF9
    /// What the chains may still take.
    private var left: Int
    private var miniLeft = 0

    private static let none: UInt32 = 0xFFFF_FFFF
    private static let endOfChain: UInt32 = 0xFFFF_FFFE

    static func key(_ name: String) -> String { name.uppercased() }

    static func read(_ bytes: [UInt8]) -> [String: [UInt8]]? {
        guard var file = CompoundStreams(bytes) else { return nil }
        return file.streams()
    }

    private static func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << UInt32(8 * $1) }
    }

    private init?(_ bytes: [UInt8]) {
        guard bytes.count >= 512, bytes.starts(with: Self.signature), bytes[31] == 0, [9, 12].contains(bytes[30]) else {
            return nil
        }
        self.bytes = bytes
        left = bytes.count
        sectorSize = 1 << Int(bytes[30])
        var places = (0..<109).map { Self.u32(bytes, 76 + $0 * 4) }
        var next = Self.u32(bytes, 68)
        var seen = 0
        while next <= Self.lastSector {
            guard let sector = sector(next), seen < bytes.count / sectorSize else { return nil }
            seen += 1
            let numbers = stride(from: 0, to: sectorSize, by: 4).map { Self.u32(sector, $0) }
            places += numbers.dropLast()
            next = numbers.last ?? Self.none
        }
        for place in places where place <= Self.lastSector {
            // each sector of the table is one of the file
            guard let sector = sector(place), table.count < bytes.count / 4 else { return nil }
            table += stride(from: 0, to: sectorSize, by: 4).map { Self.u32(sector, $0) }
        }
    }

    private func sector(_ number: UInt32) -> [UInt8]? {
        guard number <= Self.lastSector, Int64(number) < Int64(bytes.count) else { return nil }
        let end = (Int64(number) + 2) * Int64(sectorSize)
        guard end <= Int64(bytes.count) else { return nil }
        let start = Int(end) - sectorSize
        return Array(bytes[start..<(start + sectorSize)])
    }

    /// No two chains share a sector, so all of them together are not longer than the file: otherwise many entries of the
    /// directory could ask for the same bytes, each time in a new copy.
    private mutating func chain(_ first: UInt32) -> [UInt8]? {
        var (out, next): ([UInt8], UInt32) = ([], first)
        while next != Self.endOfChain {
            guard let sector = sector(next), left >= sectorSize, table.indices.contains(Int(next)) else { return nil }
            left -= sectorSize
            out += sector
            next = table[Int(next)]
        }
        return out
    }

    private mutating func miniChain(_ first: UInt32) -> [UInt8]? {
        var (out, next): ([UInt8], UInt32) = ([], first)
        while next != Self.endOfChain {
            guard Int64(next) < Int64(min(miniTable.count, miniStream.count / 64)), miniLeft >= 64 else { return nil }
            miniLeft -= 64
            let start = Int(next) * 64
            out += miniStream[start..<(start + 64)]
            next = miniTable[Int(next)]
        }
        return out
    }

    private struct Entry {
        let name: String
        let kind: UInt8
        let left, right, child, start: UInt32
        let size: Int
    }

    private mutating func streams() -> [String: [UInt8]]? {
        guard let list = chain(Self.u32(bytes, 48)) else { return nil }
        var entries: [Entry] = []
        for at in stride(from: 0, to: list.count, by: 128) {
            let length = Int(list[at + 64]) | Int(list[at + 65]) << 8
            // what a file of version 3 has in the upper half of the size says nothing
            let size = Self.u32(list, at + 120)
            guard length <= 64, length.isMultiple(of: 2), Int64(size) <= Int64(bytes.count) || list[at + 66] == 0 else {
                return nil
            }
            let units = stride(from: at, to: at + max(0, length - 2), by: 2).map {
                UInt16(list[$0]) | UInt16(list[$0 + 1]) << 8
            }
            entries.append(
                Entry(
                    name: String(decoding: units, as: UTF16.self), kind: list[at + 66], left: Self.u32(list, at + 68),
                    right: Self.u32(list, at + 72), child: Self.u32(list, at + 76), start: Self.u32(list, at + 116),
                    size: list[at + 66] == 0 ? 0 : Int(size)))
        }
        guard let root = entries.first, root.kind == 5 else { return nil }
        if root.size > 0 {
            guard let own = chain(root.start) else { return nil }
            miniStream = own
            miniLeft = own.count
        }
        let first = Self.u32(bytes, 60)
        if first <= Self.lastSector {
            guard let own = chain(first) else { return nil }
            miniTable = stride(from: 0, to: own.count, by: 4).map { Self.u32(own, $0) }
        }

        var found: [String: [UInt8]] = [:]
        var seen: Set<UInt32> = []
        var open: [(entry: UInt32, path: String)] = [(root.child, "")]
        while let (number, path) = open.popLast() {
            if number == Self.none { continue }
            guard Int64(number) < Int64(entries.count), seen.insert(number).inserted else { return nil }
            let entry = entries[Int(number)]
            let name = path + Self.key(entry.name)
            open += [(entry.left, path), (entry.right, path)]
            switch entry.kind {
            // a storage: an empty one is told too
            case 1:
                guard found.updateValue([], forKey: name + "/") == nil else { return nil }
                open.append((entry.child, name + "/"))
            case 2:
                let isSmall = entry.size < Int(Self.u32(bytes, 56) & 0xFFFF)
                let content = entry.size == 0 ? [] : isSmall ? miniChain(entry.start) : chain(entry.start)
                guard let content, content.count >= entry.size,
                    found.updateValue(Array(content[..<entry.size]), forKey: name) == nil
                else { return nil }
            default: return nil
            }
        }
        return found
    }
}
