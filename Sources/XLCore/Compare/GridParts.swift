import XLPackage

/// The parts of one book for one reading, with how far it has come.
final class GridParts {
    let package: ZipPackage
    let graph: PackageGraph
    let mainPart: PartName
    let limits: ReadLimits
    private let report: (Double) -> Void
    private var total: Int64 = 1
    private var done: Int64 = 0
    private var said = -1

    init(
        _ package: ZipPackage, graph: PackageGraph, mainPart: PartName, limits: ReadLimits,
        report: @escaping (Double) -> Void
    ) {
        self.package = package
        self.graph = graph
        self.mainPart = mainPart
        self.limits = limits
        self.report = report
    }

    /// Only these parts move the progress on: the others take no time.
    func expect(_ parts: [PartName]) {
        total = max(1, parts.reduce(0) { $0 + (package.index.entry(for: $1)?.uncompressedSize ?? 0) })
    }

    fileprivate func advance(_ bytes: Int) {
        done += Int64(bytes)
        let percent = Int(min(99, done * 100 / total))
        guard percent > said else { return }
        said = percent
        report(Double(percent) / 100)
    }

    /// False: a handler stopped the parse, or the disk or the part failed.
    func parse(
        _ part: PartName, _ vocabulary: XMLVocabulary, _ handler: some XMLEventHandler, moves: Bool = false
    ) throws(GridStop) -> Bool {
        if Task.isCancelled { throw .cancelled }
        let summary: XMLParseSummary
        do throws(PartReadError) {
            let stream = try package.stream(part)
            let source: any ByteSource = moves ? GridSource(stream, self) : stream
            summary = try Self.run(source, XMLReader(vocabulary: vocabulary, limits: limits), handler)
        } catch {
            return false
        }
        if summary.cancelled { throw .cancelled }
        return !summary.stoppedEarly
    }

    private static func run(
        _ source: some ByteSource, _ reader: XMLReader, _ handler: some XMLEventHandler
    ) throws(PartReadError) -> XMLParseSummary {
        try reader.parse(source, handler: handler)
    }

    /// The parts that relationships of this kind lead to from `source`, each once, in the order of the file.
    func targets(_ kinds: [String], from source: PartName) -> (parts: [PartName], isComplete: Bool) {
        var seen: Set<String> = []
        var parts: [PartName] = []
        var isComplete = true
        for relationship in graph.relationships(from: source) where kinds.contains(relationship.kind.rawValue) {
            guard case .part(let part) = relationship.target else {
                isComplete = false
                continue
            }
            if seen.insert(part.asciiLowercased).inserted { parts.append(part) }
        }
        return (parts, isComplete)
    }

    /// The same from any part of the book that is in use.
    func targets(_ kinds: [String]) -> [PartName] {
        var seen: Set<String> = []
        return graph.relationships.compactMap { relationship in
            guard kinds.contains(relationship.kind.rawValue), case .part(let part) = relationship.target,
                relationship.source.map(graph.isReachable) ?? true, seen.insert(part.asciiLowercased).inserted
            else { return nil }
            return part
        }
    }
}

@available(*, unavailable)
extension GridParts: Sendable {}

private final class GridSource: ByteSource {
    private let source: PartStream
    private let parts: GridParts

    init(_ source: PartStream, _ parts: GridParts) {
        self.source = source
        self.parts = parts
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws(PartReadError) -> Int {
        let count = try source.read(into: buffer)
        parts.advance(count)
        return count
    }
}

@available(*, unavailable)
extension GridSource: Sendable {}
