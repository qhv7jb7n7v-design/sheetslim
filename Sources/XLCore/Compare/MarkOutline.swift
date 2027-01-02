import XLPackage

/// One element of a small part, with the places a change may need.
struct MarkNode {
    struct Value {
        let text: String
        /// Between the quotes.
        let place: Range<Int64>
    }

    /// Nil: not in the vocabulary of the walk.
    let name: XMLNameID?
    let depth: Int
    fileprivate(set) var span: Range<Int64>
    /// The end of the start tag.
    let contentStart: Int64
    /// Of `<fonts/>`: the whole tag as it is written; nil for an element with an end tag.
    let emptyTag: [UInt8]?
    let values: [XMLNameID: Value]
    /// How many children of each name it has; those of unknown names are not counted.
    fileprivate(set) var children: [XMLNameID: Int] = [:]
    fileprivate(set) var lastChildEnd: Int64?
}

/// The children of the root of a part, and the deeper elements that `keeps` asks for, in document order.
struct MarkOutline {
    fileprivate(set) var prefix = ""
    fileprivate(set) var rootName: XMLNameID?
    fileprivate(set) var conformance: Conformance?
    /// Of the root.
    fileprivate(set) var contentStart: Int64 = 0
    fileprivate(set) var isRootEmpty = false
    /// `<Relationships/>` as it is written, and where.
    fileprivate(set) var emptyRoot: (span: Range<Int64>, tag: [UInt8])?
    fileprivate(set) var nodes: [MarkNode] = []

    /// - Parameters:
    ///   - elements: names whose `attributes` are looked up; `vocabulary` holds both.
    ///   - keeps: whether an element below the children of the root is wanted. It gets the name, the depth, and the
    ///     number (from 0) among the children of a child of the root that this element is or is in.
    static func read(
        _ part: PartName, from package: ZipPackage, limits: ReadLimits, vocabulary: XMLVocabulary,
        elements: [XMLName], attributes: [XMLName],
        keeps: @escaping (XMLNameID?, Int, Int) -> Bool = { _, _, _ in false }
    ) throws(ExecutionError) -> MarkOutline {
        let handler = Handler(vocabulary, elements, attributes, keeps)
        let stream: PartStream
        do throws(PartReadError) {
            stream = try package.stream(part)
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        do throws(SpliceError) {
            _ = try XMLTagWalk.run(
                handler, over: stream, vocabulary: vocabulary, tracked: elements, detailed: elements, limits: limits)
        } catch {
            throw unfit(error, part: part)
        }
        return handler.outline
    }

    /// Nothing is written yet, so an encoding or markup that cannot be followed is the book's, not an error of a plan.
    static func unfit(_ error: SpliceError, part: PartName) -> ExecutionError {
        if case .plan = PartTransformer.map(error, part: part) { return .sourcePartUnreadable(part) }
        return PartTransformer.map(error, part: part)
    }

    /// The prefix of a tag with its ":", "" if it has none.
    static func prefix(ofTag bytes: [UInt8]) -> String {
        let name = bytes.dropFirst().prefix { !SplicePatchBytes.endsName($0) }
        guard let colon = name.firstIndex(of: UInt8(ascii: ":")) else { return "" }
        return String(decoding: name[...colon], as: UTF8.self)
    }

    private final class Handler: XMLTagHandler {
        var outline = MarkOutline()
        private let elements: Set<XMLNameID>
        private let attributes: [XMLNameID]
        private let keeps: (XMLNameID?, Int, Int) -> Bool
        /// The child of the root that is open, and its children so far.
        private var top = 0
        private var childNumber = -1
        private var open: [(depth: Int, node: Int)] = []

        init(
            _ vocabulary: XMLVocabulary, _ elements: [XMLName], _ attributes: [XMLName],
            _ keeps: @escaping (XMLNameID?, Int, Int) -> Bool
        ) {
            self.elements = Set(elements.compactMap { vocabulary.id(of: $0) })
            self.attributes = attributes.compactMap { vocabulary.id(of: $0) }
            self.keeps = keeps
        }

        func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
            if element.depth == 0 {
                outline.rootName = element.name
                outline.conformance = element.conformance
                outline.contentStart = tag.end
                outline.isRootEmpty = tag.kind == .empty
                if tag.kind == .empty { outline.emptyRoot = window.bytes(tag.range).map { (tag.range, $0) } }
                outline.prefix = window.bytes(tag.range).map(MarkOutline.prefix(ofTag:)) ?? ""
                return .proceed
            }
            if element.depth == 1 {
                top = outline.nodes.count
                childNumber = -1
            } else if element.depth == 2 {
                childNumber += 1
                if let name = element.name { outline.nodes[top].children[name, default: 0] += 1 }
            }
            guard element.depth == 1 || keeps(element.name, element.depth, childNumber) else { return .proceed }
            var values: [XMLNameID: MarkNode.Value] = [:]
            if let name = element.name, elements.contains(name) {
                for attribute in attributes where element.hasAttribute(attribute) {
                    guard let text = element.attribute(attribute),
                        let place = window.attribute(attribute, of: element, tag)
                    else { continue }
                    values[attribute] = MarkNode.Value(text: text, place: place.value)
                }
            }
            open.append((element.depth, outline.nodes.count))
            outline.nodes.append(
                MarkNode(
                    name: element.name, depth: element.depth, span: tag.range, contentStart: tag.end,
                    emptyTag: tag.kind == .empty ? window.bytes(tag.range) : nil, values: values))
            return .proceed
        }

        func end(_ name: XMLNameID?, _ element: XMLElementSpan, _ window: XMLTagWindow) -> XMLDirective {
            if element.depth == 2 { outline.nodes[top].lastChildEnd = element.end }
            if let last = open.last, last.depth == element.depth {
                outline.nodes[last.node].span = element.range
                open.removeLast()
            }
            return .proceed
        }
    }
}

extension MarkNode {
    /// `<fonts/>` → `<fonts>content</fonts>`, with the tag as it was; nil: it is no empty tag.
    func opened(with content: String) -> [UInt8]? { emptyTag.map { Self.opened($0, with: content) } }

    static func opened(_ tag: [UInt8], with content: String) -> [UInt8] {
        let own = Array(tag.dropFirst().prefix { !SplicePatchBytes.endsName($0) })
        return Array(tag.dropLast(2)) + Array((">" + content + "</").utf8) + own + [UInt8(ascii: ">")]
    }
}

enum SplicePatchBytes {
    static func isQuote(_ byte: UInt8) -> Bool { byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") }

    static func endsName(_ byte: UInt8) -> Bool {
        byte <= 0x20 || byte == UInt8(ascii: "/") || byte == UInt8(ascii: ">")
    }
}

/// The changes of one part while they are made: what goes in at one place stays together, in the order it was given.
struct MarkPatches {
    private var changes: [SplicePatch] = []
    private var insertions: [Int64: [UInt8]] = [:]

    var isEmpty: Bool { changes.isEmpty && insertions.isEmpty }

    /// Whole elements, right after the ">" that ends at `offset`.
    mutating func insert(_ markup: String, at offset: Int64) {
        if !markup.isEmpty { insertions[offset, default: []] += Array(markup.utf8) }
    }

    mutating func set(_ value: MarkNode.Value, to number: Int) { set(value.place, to: number) }

    mutating func set(_ place: Range<Int64>, to number: Int) { set(place, to: String(number)) }

    /// Nothing that needs escaping.
    mutating func set(_ place: Range<Int64>, to value: String) {
        changes.append(SplicePatch(.value, place, replacement: Array(value.utf8)))
    }

    mutating func cut(_ element: Range<Int64>) { changes.append(SplicePatch(.element, element)) }

    mutating func replace(_ element: Range<Int64>, with markup: [UInt8]) {
        changes.append(SplicePatch(.element, element, replacement: markup))
    }

    func list(of part: PartName) throws(ExecutionError) -> SplicePatchList {
        var list = SplicePatchList()
        let all = changes + insertions.map { SplicePatch(.insertion, $0.key..<$0.key, replacement: $0.value) }
        do throws(SplicePatchError) {
            for patch in all.sorted(by: {
                ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound)
            }) {
                try list.add(patch)
            }
        } catch {
            throw .plan(.spliceFailed(part: part, .overlappingRanges))
        }
        return list
    }
}
