import XLPackage

/// Another workbook this one reads, by where it leads and what is saved of it. Its number in formulas is its place in
/// `externalReferences`, and Excel moves the numbers when it drops a link nothing uses any more (probe A1 of
/// 27.12.2026): the number says nothing by itself.
struct HealExternal {
    let part: PartName
    let target: String?
    /// Which workbook, and all that is said about it.
    let key, content: UInt32
}

/// The numbers of links in one of the two workbooks, and what they stand for in both.
final class HealLinkNumbers {
    /// By number; the same for the same link in both workbooks.
    fileprivate(set) var links: [Int] = []
    /// A number may stand for another link than in the other workbook: formulas cannot be compared as they are written.
    fileprivate(set) var isShifted = false
    /// What a formula of this workbook leads to; known only when the numbers are shifted.
    private(set) var used: Set<Int> = []

    static let open = UInt8(ascii: "[")

    /// `[12]`: the digits in it, from `start` on.
    static func number(in bytes: some RandomAccessCollection<UInt8>, from start: Int) -> Range<Int>? {
        var index = start
        while index < bytes.count {
            func byte(_ place: Int) -> UInt8 { bytes[bytes.index(bytes.startIndex, offsetBy: place)] }
            guard byte(index) == open else {
                index += 1
                continue
            }
            var end = index + 1
            while end < bytes.count, 48...57 ~= byte(end) { end += 1 }
            if end > index + 1, end < bytes.count, byte(end) == UInt8(ascii: "]") { return (index + 1)..<end }
            index = end
        }
        return nil
    }

    static func mayHaveNumber(_ bytes: some RandomAccessCollection<UInt8>) -> Bool { number(in: bytes, from: 0) != nil }

    /// The formula with links instead of their numbers.
    func read(_ formula: [UInt8], marks: Bool = true) -> (said: [UInt8], links: Set<Int>) {
        let text = String(decoding: formula, as: UTF8.self)
        let tokens = FormulaLexer.tokens(of: text).filter { $0.kind == .externalIndex }.map(\.range)
        return replace(tokens, in: formula, marks: marks)
    }

    /// Every number in brackets, whatever the text is.
    func readAll(_ text: [UInt8]) -> [UInt8] {
        var ranges: [Range<Int>] = []
        while let next = Self.number(in: text, from: ranges.last?.upperBound ?? 0) { ranges.append(next) }
        return replace(ranges, in: text, marks: true).said
    }

    private func replace(_ ranges: [Range<Int>], in text: [UInt8], marks: Bool) -> (said: [UInt8], links: Set<Int>) {
        var out: [UInt8] = []
        var found: Set<Int> = []
        var place = 0
        for range in ranges {
            // 0 is this workbook, and a number past the last one stays as it is written
            guard range.count <= 6, let number = Int(String(decoding: text[range], as: UTF8.self)),
                links.indices.contains(number - 1)
            else { continue }
            let link = links[number - 1]
            found.insert(link)
            out += text[place..<range.lowerBound]
            // no text of XML has a zero
            out.append(0)
            out += Array(String(link).utf8)
            place = range.upperBound
        }
        out += text[place...]
        if marks { used.formUnion(found) }
        return (out, found)
    }
}

/// The links of both workbooks side by side.
struct HealLinkChanges {
    let old = HealLinkNumbers()
    let new = HealLinkNumbers()
    /// By the number both sides share.
    var gone: [Int: HealExternal] = [:]
    var added: [HealExternal] = []
    /// The same workbook, with other saved values.
    var changed: [HealExternal] = []

    init(_ before: [HealExternal], _ after: [HealExternal]) {
        var left = Array(after.indices)
        var twins = [Int](repeating: -1, count: after.count)
        var isFound = [Bool](repeating: false, count: before.count)
        for field in [\HealExternal.content, \.key] {
            for index in before.indices where !isFound[index] {
                guard let place = left.firstIndex(where: { after[$0][keyPath: field] == before[index][keyPath: field] })
                else { continue }
                let twin = left.remove(at: place)
                twins[twin] = index
                isFound[index] = true
                if after[twin].content != before[index].content { changed.append(before[index]) }
            }
        }
        for index in before.indices where !isFound[index] { gone[index] = before[index] }
        for index in left {
            twins[index] = before.count + index
            added.append(after[index])
        }
        old.links = Array(before.indices)
        new.links = twins
        let isShifted = old.links != new.links
        (old.isShifted, new.isShifted) = (isShifted, isShifted)
    }
}

extension HealBook {
    /// `externalReferences` in their order.
    func readExternals(_ numbers: HealNumbers) throws(HealFailure) -> [HealExternal] {
        let tree = try tree(of: workbook)
        var found: [HealExternal] = []
        let main = Self.mainNamespaces
        for list in tree.tops.flatMap(tree.children)
        where tree.local(list) == "externalReferences" && main.contains(tree.uri(list) ?? "") {
            for node in tree.children(list) {
                let id = tree.attributes(node)?.first { $0.local == "id" && !$0.uri.isEmpty }?.value
                let links = workbookLinks.filter { $0.id != nil && $0.id == id }
                guard links.count == 1, let part = links[0].part, let own = name(of: part) else {
                    throw failure(workbook, .unclear)
                }
                found.append(try readExternal(own, numbers))
            }
        }
        for external in found { setRole(.link, of: external.part) }
        return found
    }

    private func readExternal(_ part: PartName, _ numbers: HealNumbers) throws(HealFailure) -> HealExternal {
        let tree = try tree(of: part)
        let links = try links(of: part)
        let canonical = HealCanonical(relations: links)
        guard let content = canonical.bytes(of: 0, in: tree) else { throw failure(part, .unclear) }
        var key: [UInt8] = []
        var target: String?
        for node in tree.children(0) where tree.local(node) == "externalBook" {
            let id = tree.attributes(node)?.first { $0.local == "id" && !$0.uri.isEmpty }?.value
            target = links.first { $0.id != nil && $0.id == id }?.target
        }
        // DDE and OLE have no workbook behind them: they are what they say
        if let target { HealCanonical.append(target, to: &key) } else { key = content }
        var all = content
        for link in links.map(HealCanonical.said).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            HealCanonical.append(link, to: &all)
        }
        HealCanonical.append(contentType(of: part), to: &all)
        return HealExternal(
            part: part, target: target, key: numbers.number(of: key), content: numbers.number(of: all))
    }
}
