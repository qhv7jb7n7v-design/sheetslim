import XLPackage

/// Another workbook this one reads, by where it leads and what is saved of it. Its number in formulas is its place in
/// `externalReferences`, and Excel moves the numbers when it drops a link nothing uses any more (probe A1 of
/// 27.12.2026): the number says nothing by itself.
struct HealExternal {
    let part: PartName
    let target: String?
    /// Of the line in the list of the workbook.
    let type: String
    /// Which workbook, and the part as it is written.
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

    /// Of markup as it is written: a character by its number may be a bracket.
    static func mayLead(_ bytes: some RandomAccessCollection<UInt8>) -> Bool {
        zip(bytes, bytes.dropFirst()).contains { $0 == UInt8(ascii: "&") && $1 == UInt8(ascii: "#") }
            || mayHaveNumber(bytes)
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
    /// The same workbook, and the part is written in another way.
    var changed: [(number: Int, old: HealExternal, new: HealExternal)] = []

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
                if after[twin].content != before[index].content {
                    changed.append((index, before[index], after[twin]))
                }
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
                found.append(try readExternal(own, links[0], numbers))
            }
        }
        for external in found { setRole(.link, of: external.part) }
        return found
    }

    /// The saved values may be long: their bytes are compared first, and what they say only if they are others.
    private func readExternal(
        _ part: PartName, _ line: HealLink, _ numbers: HealNumbers
    ) throws(HealFailure) -> HealExternal {
        let links = try links(of: part)
        // `externalBook`, `ddeLink` or `oleLink` says what is behind the link
        let tags = try firstTags(2, of: part)
        guard tags.count == 2, let tree = ElementTree(tags[1], around: [tags[0]], isOpen: true),
            let key = HealCanonical(relations: links).bytes(of: 0, in: tree)
        else { throw failure(part, .unclear) }
        let id = tree.attributes(0)?.first { $0.local == "id" && !$0.uri.isEmpty }?.value
        var content = Array(try digest(of: part).sum)
        for link in links {
            HealCanonical.append(link.id ?? "", to: &content)
            HealCanonical.append(link.target ?? "", to: &content)
            HealCanonical.append(HealCanonical.said(link), to: &content)
        }
        HealCanonical.append(contentType(of: part), to: &content)
        HealCanonical.append(line.type, to: &content)
        return HealExternal(
            part: part, target: links.first { $0.id != nil && $0.id == id }?.target, type: line.type,
            key: numbers.number(of: key),
            content: numbers.number(of: content))
    }

    /// All a link says, whatever the numbers in its own list are.
    func meaning(of external: HealExternal) throws(HealFailure) -> [UInt8] {
        let links = try links(of: external.part)
        guard var all = HealCanonical(relations: links).bytes(of: 0, in: try tree(of: external.part)) else {
            throw failure(external.part, .unclear)
        }
        for link in links.map(HealCanonical.said).sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            HealCanonical.append(link, to: &all)
        }
        HealCanonical.append(contentType(of: external.part), to: &all)
        HealCanonical.append(external.type, to: &all)
        return all
    }
}
