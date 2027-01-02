import XLPackage

// The drawing of the notes (ECMA-376 Part 4, VML; 18.3.1.54 of Part 1): Excel shows a note only if it has a shape here,
// told apart by the row and the column in its `x:ClientData` (Part 4, 20.4.2).

/// What a drawing of the book says that a new note must know.
final class MarkVMLScan: XMLTagHandler {
    private enum Names {
        static let root = XMLName(nil, "xml")
        static let shapeType = XMLName(.vml, "shapetype")
        static let shape = XMLName(.vml, "shape")
        static let map = XMLName(.vmlOffice, "idmap")
        static let client = XMLName(.vmlExcel, "ClientData")
        static let row = XMLName(.vmlExcel, "Row")
        static let column = XMLName(.vmlExcel, "Column")
        static let id = XMLName(nil, "id")
        static let data = XMLName(nil, "data")
        static let object = XMLName(nil, "ObjectType")
        static let vocabulary = XMLVocabulary([root, shapeType, shape, map, client, row, column, id, data, object])
    }

    private let root = Names.vocabulary.id(of: Names.root)
    private let shapeType = Names.vocabulary.id(of: Names.shapeType)
    private let shape = Names.vocabulary.id(of: Names.shape)
    private let map = Names.vocabulary.id(of: Names.map)
    private let client = Names.vocabulary.id(of: Names.client)
    private let row = Names.vocabulary.id(of: Names.row)
    private let column = Names.vocabulary.id(of: Names.column)
    private let id = Names.vocabulary.id(of: Names.id)
    private let data = Names.vocabulary.id(of: Names.data)
    private let object = Names.vocabulary.id(of: Names.object)

    private(set) var isDrawing = false
    /// Where a new shape goes: behind all that is there.
    private(set) var end: Int64 = 0
    private(set) var childCount = 0
    /// `data` of `o:idmap`: blocks of 1 024 numbers that belong to this drawing.
    private(set) var blocks: (text: String, place: Range<Int64>)?
    private(set) var hasNoteType = false
    /// Cells that have a shape, with a text or without.
    private(set) var cells: Set<MarkAreas.Cell> = []
    /// Those whose shape is one that Excel makes: a child of the root, not of a group.
    private(set) var shown: Set<MarkAreas.Cell> = []
    /// The prefixes of the markup of `MarkVML` mean here what they mean there.
    private(set) var hasPrefixes = false

    private var isInShape = false
    private var note: (row: Int?, column: Int?)?

    /// Nil: no drawing that can surely be added to.
    static func read(
        _ part: PartName, from package: ZipPackage, limits: ReadLimits
    ) throws(ExecutionError) -> MarkVMLScan? {
        let scan = MarkVMLScan()
        let stream: PartStream
        do throws(PartReadError) {
            stream = try package.stream(part)
        } catch {
            throw PartTransformer.map(error, part: part)
        }
        do throws(SpliceError) {
            _ = try XMLTagWalk.run(
                scan, over: stream, vocabulary: Names.vocabulary, tracked: [Names.map],
                detailed: [Names.map], limits: limits)
        } catch {
            throw MarkOutline.unfit(error, part: part)
        }
        return scan.isDrawing ? scan : nil
    }

    func start(_ element: borrowing XMLStartElement, _ tag: XMLTagSpan, _ window: XMLTagWindow) -> XMLDirective {
        if element.depth == 0 {
            isDrawing = element.name != nil && element.name == root && tag.kind != .empty
            end = tag.end
            hasPrefixes = window.bytes(tag.range).map(MarkVML.declaresPrefixes) ?? false
            return isDrawing ? .proceed : .stop
        }
        if element.depth == 1 {
            childCount += 1
            isInShape = element.name != nil && element.name == shape
        }
        switch element.name {
        case nil: break
        case shapeType: hasNoteType = hasNoteType || id.flatMap { element.attribute($0) } == MarkVML.noteType
        case map:
            if blocks == nil, let data, let text = element.attribute(data),
                let place = window.attribute(data, of: element, tag)
            {
                blocks = (text, place.value)
            }
        case client: if object.flatMap({ element.attribute($0) }) == "Note" { note = (nil, nil) }
        case row, column: return note == nil ? .proceed : .collectText
        default: break
        }
        return .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        if name == row { note?.row = Int(value.trimmed) } else { note?.column = Int(value.trimmed) }
        return .proceed
    }

    func end(_ name: XMLNameID?, _ element: XMLElementSpan, _ window: XMLTagWindow) -> XMLDirective {
        if element.depth == 1 { end = element.end }
        if name != nil, name == client, let found = note {
            note = nil
            if let row = found.row, let column = found.column, 0..<XMLCellAddress.maxRow ~= row,
                0..<XMLCellAddress.maxColumn ~= column
            {
                let cell = MarkAreas.Cell(row: Int32(row + 1), column: Int32(column + 1))
                cells.insert(cell)
                if isInShape, element.depth == 2 { shown.insert(cell) }
            }
        }
        return .proceed
    }
}

/// The numbers of shapes that the book uses, in blocks of 1 024 (`o:idmap`, Part 4, 19.2.2.14). Each drawing has blocks
/// of its own, so one that is used anywhere is not taken.
struct MarkShapeBlocks {
    private var used: Set<Int> = []
    private var next = 1

    /// All drawings, by their bytes: one that is no XML, which Excel may read all the same, uses numbers too.
    init(_ package: ZipPackage, _ graph: PackageGraph) throws(ExecutionError) {
        for part in package.index.parts {
            let type = graph.contentTypes.contentType(of: part) ?? ""
            guard part.opcExtension == "vml" || type == MarkVML.contentType || type.hasSuffix(".drawing+xml") else {
                continue
            }
            try Executor.checkCancellation()
            try add(part, package)
        }
    }

    private mutating func add(_ part: PartName, _ package: ZipPackage) throws(ExecutionError) {
        var found = Numbers()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        do throws(PartReadError) {
            let stream = try package.stream(part)
            while true {
                var outcome: Result<Int, PartReadError> = .success(0)
                buffer.withUnsafeMutableBytes { bytes in
                    do throws(PartReadError) {
                        let count = try stream.read(into: bytes)
                        for byte in bytes[..<count] { found.take(byte) }
                        outcome = .success(count)
                    } catch {
                        outcome = .failure(error)
                    }
                }
                if try outcome.get() == 0 { break }
            }
        } catch {
            // what cannot be read is not looked at by Excel either; the disk and a cancellation are another matter
            switch PartTransformer.map(error, part: part) {
            case .sourcePartUnreadable, .partNotInSource: break
            case let other: throw other
            }
        }
        found.take(0x20)
        used.formUnion(found.blocks)
    }

    mutating func takeBlock() -> Int {
        while used.contains(next) { next += 1 }
        used.insert(next)
        return next
    }

    /// `_x0000_s1025` and the numbers in the tag `<o:idmap … data="1,99">`.
    private struct Numbers {
        var blocks: Set<Int> = []
        private static let word = Array("idmap".utf8)
        private var matched = 0
        private var isInMap = false
        private var previous: UInt8 = 0
        private var beforeThat: UInt8 = 0
        private var number: Int?
        private var isShape = false

        mutating func take(_ byte: UInt8) {
            // UTF-16 without its zeros
            guard byte != 0 else { return }
            defer { (beforeThat, previous) = (previous, byte) }
            if 0x30...0x39 ~= byte {
                if let known = number {
                    number = min(known * 10 + Int(byte - 0x30), 200_000_000)
                } else if isInMap {
                    (number, isShape) = (Int(byte - 0x30), false)
                } else if previous == UInt8(ascii: "s"), beforeThat == UInt8(ascii: "_") {
                    (number, isShape) = (Int(byte - 0x30), true)
                }
                matched = 0
                return
            }
            if let known = number {
                blocks.insert(isShape ? known / 1_024 : known)
                number = nil
            }
            if byte == UInt8(ascii: ">") { isInMap = false }
            matched = byte == Self.word[matched] ? matched + 1 : byte == Self.word[0] ? 1 : 0
            if matched == Self.word.count { (isInMap, matched) = (true, 0) }
        }
    }
}

enum MarkVML {
    static let contentType = "application/vnd.openxmlformats-officedocument.vmlDrawing"
    static let noteType = "_x0000_t202"
    /// Numbers of one block that a shape may have: the first is the drawing itself.
    static let perBlock = 1_023

    private static let spaces = [
        ("v", "urn:schemas-microsoft-com:vml"), ("o", "urn:schemas-microsoft-com:office:office"),
        ("x", "urn:schemas-microsoft-com:office:excel"),
    ]
    private static let declarations = spaces.map { " xmlns:\($0.0)=\"\($0.1)\"" }.joined()

    /// Whether a start tag binds `v`, `o` and `x` as `declarations` do.
    static func declaresPrefixes(_ tag: [UInt8]) -> Bool {
        var found: [String: String] = [:]
        // between quotes stand the values, before each of them its name
        var name: ArraySlice<UInt8> = []
        var rest = tag[...]
        while let quote = rest.first(where: SplicePatchBytes.isQuote), let start = rest.firstIndex(of: quote),
            let end = rest[(start + 1)...].firstIndex(of: quote)
        {
            name = rest[..<start].filter { $0 > 0x20 && $0 != UInt8(ascii: "=") }[...]
            found[String(decoding: name, as: UTF8.self)] = String(decoding: rest[(start + 1)..<end], as: UTF8.self)
            rest = rest[(end + 1)...]
        }
        // the first name has that of the element before it: `<xmlxmlns:v`
        return spaces.allSatisfy { prefix, uri in
            found["xmlns:" + prefix] == uri || found["<xmlxmlns:" + prefix] == uri
        }
    }

    /// The start of a new drawing, up to its shapes.
    static func head(blocks: [Int]) -> String {
        "<xml\(declarations)><o:shapelayout v:ext=\"edit\"><o:idmap v:ext=\"edit\" data=\""
            + blocks.map(String.init).joined(separator: ",") + "\"/></o:shapelayout>"
    }

    static let tail = "</xml>"

    /// The kind of shape a note is: a box of text.
    static func shapeType(hasPrefixes: Bool) -> String {
        """
        <v:shapetype\(hasPrefixes ? "" : declarations) id="\(noteType)" coordsize="21600,21600" o:spt="202" \
        path="m,l,21600r21600,l21600,xe"><v:stroke joinstyle="miter"/><v:path gradientshapeok="t" \
        o:connecttype="rect"/></v:shapetype>
        """
    }

    /// As Excel writes it. Hidden: seen while the mouse is over the cell.
    static func shape(
        number: Int, order: Int, row: Int, column: Int, box: MarkLayout.Box, hasPrefixes: Bool
    ) -> String {
        func points(_ pixels: Int) -> String { String(Double(pixels) * 0.75) + "pt" }
        let (first, last) = (box.first, box.last)
        let anchor = [
            first.column, first.columnOffset, first.row, first.rowOffset, last.column, last.columnOffset, last.row,
            last.rowOffset,
        ]
        return """
            <v:shape\(hasPrefixes ? "" : declarations) id="_x0000_s\(number)" type="#\(noteType)" \
            style="position:absolute;margin-left:\(points(box.left));margin-top:\(points(box.top));\
            width:\(points(box.width));height:\(points(box.height));z-index:\(order);visibility:hidden" \
            fillcolor="#ffffe1" o:insetmode="auto"><v:fill color2="#ffffe1"/><v:shadow on="t" color="black" \
            obscured="t"/><v:path o:connecttype="none"/><v:textbox style="mso-direction-alt:auto">\
            <div style="text-align:left"></div></v:textbox><x:ClientData ObjectType="Note"><x:MoveWithCells/>\
            <x:SizeWithCells/><x:Anchor>\(anchor.map(String.init).joined(separator: ", "))</x:Anchor>\
            <x:AutoFill>False</x:AutoFill><x:Row>\(row)</x:Row><x:Column>\(column)</x:Column></x:ClientData></v:shape>
            """
    }

    /// The pixels a text in Tahoma 9 needs, with some to spare: nobody can scroll in a note. A very long one is cut off
    /// at the height of a screen; its box can still be pulled larger.
    static func size(of text: String) -> (width: Int, height: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.unicodeScalars.reduce(0) { length, scalar in
                switch scalar.value {
                case 0x20...0x2F, 0x3A, 0x3B, 0x49, 0x69, 0x6A, 0x6C: length + 5
                case ..<0x80: length + 7
                case ..<0x1100: length + 8
                default: length + 13
                }
            }
        }
        let (insetX, insetY, lineHeight) = (16, 12, 15)
        var size = (width: 0, height: 0)
        for width in [160, 240, 340, 480] {
            // words do not fill a line to its end
            let room = (width - insetX) * 9 / 10
            let count = lines.reduce(0) { $0 + max(1, ($1 + room - 1) / room) }
            size = (width, max(40, count * lineHeight + insetY))
            if size.height * 4 <= width * 3 { break }
        }
        return (size.width, min(size.height, 600))
    }
}
