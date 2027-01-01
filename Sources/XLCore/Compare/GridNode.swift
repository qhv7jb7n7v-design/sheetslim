import XLPackage

/// A small piece of a part in memory: a font, a rule of formatting. Names without their namespaces; attributes of
/// foreign namespaces are marks of Excel for itself (`xr:uid`) and are left out.
final class GridNode {
    let name: String
    let attributes: [String: String]
    private(set) var children: [GridNode] = []
    var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func child(_ name: String) -> GridNode? { children.first { $0.name == name } }

    fileprivate func add(_ child: GridNode) { children.append(child) }

    /// What `xsd:boolean` says; nil: there is no such attribute.
    func flag(_ name: String) -> Bool? { attributes[name].map { $0 == "1" || $0 == "true" } }

    /// Everything in it, the same for every order of the attributes.
    func write(to out: inout [UInt8], skips: Set<String> = []) {
        out.append(UInt8(ascii: "<"))
        out.append(contentsOf: name.utf8)
        for (name, value) in attributes.sorted(by: { $0.key < $1.key }) {
            out.append(0)
            out.append(contentsOf: name.utf8)
            out.append(1)
            out.append(contentsOf: value.utf8)
        }
        out.append(2)
        out.append(contentsOf: text.utf8)
        for child in children where !skips.contains(child.name) { child.write(to: &out, skips: skips) }
        out.append(UInt8(ascii: ">"))
    }
}

/// Builds `GridNode`s from the events of a handler that hands a subtree over.
struct GridNodeBuilder {
    /// A node takes many times the bytes it has in the file, and nothing Excel writes in one piece is near this.
    static let maxNodes = 1_000_000

    /// The elements it can tell apart; any other is "?".
    private let names: [XMLNameID: String]
    private var open: [GridNode] = []
    private var count = 0
    private var text: [UInt8] = []

    init(_ names: [String], in vocabulary: XMLVocabulary) {
        var known: [XMLNameID: String] = [:]
        for name in names {
            for namespace in [XMLNamespace.spreadsheetML, .spreadsheetML2009, .excel2006] {
                if let id = vocabulary.id(of: XMLName(namespace, name)) { known[id] = name }
            }
        }
        self.names = known
    }

    var isEmpty: Bool { open.isEmpty }

    /// False: too much of it.
    mutating func start(_ element: borrowing XMLStartElement) -> Bool {
        count += 1
        guard count <= Self.maxNodes else { return false }
        text.removeAll(keepingCapacity: true)
        var attributes: [String: String] = [:]
        element.forEachNamedAttribute { name, namespace, value in
            if namespace == nil { attributes[name] = value }
        }
        let node = GridNode(name: element.name.flatMap { names[$0] } ?? "?", attributes: attributes)
        open.last?.add(node)
        open.append(node)
        return true
    }

    /// False: a text longer than the limit.
    mutating func add(_ bytes: UnsafeBufferPointer<UInt8>, limit: Int) -> Bool {
        guard bytes.count <= limit - text.count else { return false }
        text.append(contentsOf: bytes)
        return true
    }

    /// The whole piece when its first element ends.
    mutating func end() -> GridNode? {
        guard let node = open.popLast() else { return nil }
        // the spaces between elements are no text
        if node.children.isEmpty { node.text = String(decoding: text, as: UTF8.self) }
        text.removeAll(keepingCapacity: true)
        guard open.isEmpty else { return nil }
        count = 0
        return node
    }
}
