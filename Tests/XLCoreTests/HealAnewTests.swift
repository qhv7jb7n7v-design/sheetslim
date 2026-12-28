import Foundation
import Testing
import XLPackage

@testable import XLCore

/// What Excel writes anew with every export although nobody touched it: macros, colours of a chart, pictures of cells.
@Suite struct HealAnewTests {
    // MARK: macros

    private static let macros = "xl/vbaProject.bin"

    private func macros(_ name: String) async throws -> HealPair {
        var pair = try await HealPair("\(name)-0", "\(name)-healed", "xlsm")
        pair.ticked.names = [.init("zzA"), .init("zzB")]
        if name == "macros-styles" {
            pair.ticked.styles = ["Normal 2", "Normal 2 2", "Normal 3", "Normal 4", "Normal 6"]
        }
        return pair
    }

    @Test(arguments: ["macros", "macros-styles"]) func excelWritesMacrosAnew(_ name: String) async throws {
        let pair = try await macros(name)
        #expect(pair.oldBytes[Self.macros] != pair.newBytes[Self.macros])
        let report = try await pair.report()
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
        #expect(report.removed.names == 2 && report.removed.styles == pair.ticked.styles.count)
    }

    /// Of the same length in the same place, as long as the stream is in one piece.
    private func replace(_ text: String, _ other: String, in bytes: inout [UInt8]) throws {
        let range = try #require(Data(bytes).firstRange(of: Data(text.utf8)))
        bytes.replaceSubrange(range, with: other.utf8)
    }

    @Test(arguments: [
        // a kind of a module, a line of the project, the name of a compiled module in the list for the editor
        ("Module=Module1", "Class==Module1"), ("HelpContextID=\"0\"", "HelpContextID=\"1\""),
        ("VersionCompatible32", "VersionCompatible33"),
    ])
    func anotherLineOfTheProject(_ text: String, _ other: String) async throws {
        var pair = try await macros("macros")
        try replace(text, other, in: &pair.newBytes[Self.macros, default: []])
        #expect(try await pair.report().lines == ["partChanged"])
    }

    @Test func protectionCounts() async throws {
        var pair = try await macros("macros")
        let bytes = pair.newBytes[Self.macros] ?? []
        for name in ["CMG", "DPB", "GC"] {
            // the last byte is one of the data, and the key stays right
            let start = try #require(Data(bytes).firstRange(of: Data("\(name)=\"".utf8))).upperBound
            let end = try #require(bytes[start...].firstIndex(of: UInt8(ascii: "\"")))
            pair.newBytes[Self.macros] = bytes
            pair.newBytes[Self.macros]?[end - 1] = bytes[end - 1] == 0x31 ? 0x32 : 0x31
            #expect(try await pair.report().lines == ["partChanged"], "\(name)")
        }
    }

    /// Every byte that is not compiled code, the number of the project or empty space.
    @Test func aDamagedProjectIsNeverTheSame() async throws {
        let pair = try await macros("macros-styles")
        let own = try #require(pair.newBytes[Self.macros])
        let limit = ReadLimits().maxVBATextBytes
        let project = try #require(HealMacros(own, textLimit: limit))
        // sources and `dir` are compressed: each begins with 1 and the header of a chunk
        var damaged = 0
        for start in own.indices.dropLast(40) where own[start] == 1 && own[start + 2] & 0xF0 == 0xB0 {
            guard String(decoding: own[(start + 4)..<(start + 12)], as: UTF8.self) == "Attribut" else { continue }
            // as long as the chunk is
            let size = (Int(own[start + 2]) << 8 | Int(own[start + 1])) & 0xFFF + 3
            for offset in 4..<min(size, 40) {
                var copy = own
                copy[start + offset] ^= 0x01
                let isAlike = HealMacros(copy, textLimit: limit) == project
                #expect(!isAlike, "\(start) \(offset)")
                damaged += 1
            }
        }
        #expect(damaged > 36)
        let isRead = HealMacros(own, textLimit: 100) != nil
        #expect(!isRead)
        for length in stride(from: 0, to: own.count, by: 613) {
            let isAlike = HealMacros(Array(own.prefix(length)), textLimit: limit) == project
            #expect(!isAlike, "\(length)")
        }
    }

    /// No damage may stop the program; what is not read is another project.
    @Test func anyBytes() async throws {
        let own = try #require(try await macros("macros").newBytes[Self.macros])
        for index in stride(from: 0, to: own.count, by: 5) {
            var copy = own
            copy[index] = copy[index] ^ 0xFF
            _ = HealMacros(copy, textLimit: 1 << 20)
        }
    }

    /// A compound file with so many streams, all of them the same fifty sectors.
    private static func container(streams: Int) -> [UInt8] {
        func bytes(_ number: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: number >> (8 * $0)) } }
        let (none, end): (UInt32, UInt32) = (0xFFFF_FFFF, 0xFFFF_FFFE)
        var header: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + [UInt8](repeating: 0, count: 16)
        header += [0x3E, 0, 3, 0, 0xFE, 0xFF, 9, 0, 6, 0] + [UInt8](repeating: 0, count: 6)
        header += [0, 1, 1, 0, 4_096, end, 0, end, 0, 0].flatMap(bytes)
        header += (header.count..<512).filter { $0 % 4 == 0 }.flatMap { _ in bytes(none) }
        // one sector of the table, ten of the directory, fifty of the stream
        header.replaceSubrange(48..<52, with: bytes(1))
        let table = (0..<128).map { (sector: Int) -> UInt32 in
            sector == 0 ? 0xFFFF_FFFD : sector == 10 || sector == 60 ? end : sector > 60 ? none : UInt32(sector + 1)
        }
        func entry(
            _ name: String, _ kind: UInt8, right: UInt32 = 0xFFFF_FFFF, child: UInt32 = 0xFFFF_FFFF, size: UInt32 = 0
        )
            -> [UInt8]
        {
            let units = Array(name.utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
            return units + [UInt8](repeating: 0, count: 64 - units.count) + [UInt8(units.count + 2), 0, kind, 1]
                + bytes(none) + bytes(right) + bytes(child) + [UInt8](repeating: 0, count: 36)
                + bytes(kind == 5 ? end : 11)
                + bytes(size) + bytes(0)
        }
        var list = entry("Root Entry", 5, child: 1)
        for number in 1...streams {
            list += entry("S\(number)", 2, right: number < streams ? UInt32(number + 1) : none, size: 25_600)
        }
        list += [UInt8](repeating: 0, count: 5_120 - list.count)
        return header + table.flatMap(bytes) + list + [UInt8](repeating: 7, count: 25_600)
    }

    /// Each of them would be another copy.
    @Test func manyStreamsOfOneChain() {
        #expect(CompoundStreams.read(Self.container(streams: 1))?["S1"]?.count == 25_600)
        #expect(CompoundStreams.read(Self.container(streams: 2)) == nil)
        #expect(CompoundStreams.read(Self.container(streams: 39)) == nil)
    }

    @Test func macrosThatCannotBeRead() async throws {
        for path in [\HealPair.oldBytes, \.newBytes] {
            var pair = try await macros("macros")
            pair[keyPath: path][Self.macros]?.removeLast(6_000)
            let report = try await pair.report()
            #expect(report.outcome == .different, "\(report.unreadable)")
        }
    }

    // MARK: colours

    @Test func aColourOfTheThemeByItsNumber() async throws {
        let chart = "xl/charts/chart1.xml"
        var pair = try await HealPair("colors-0", "colors-healed")
        pair.ticked.names = [.init("zzA"), .init("zzB")]
        #expect(try await pair.report().outcome == .same)
        for (text, other) in [("4285F4", "4285F5"), ("D3E2FC", "D3E2FD"), ("F8C4C0", "4285F4")] {
            var other = (pair, other)
            other.0.new(chart, text, other.1)
            #expect(try await other.0.report().lines == ["partChanged"])
        }
        // the name stands for another colour
        pair.both("xl/theme/theme1.xml", #"<a:accent1><a:srgbClr val="4285F4""#, #"<a:accent1><a:srgbClr val="4285F5""#)
        #expect(try await pair.report().lines == ["partChanged"])
    }

    // MARK: pictures of cells

    private static let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    /// A header, `records` of the drawing and the end; `number`: what is up to the moment.
    private static func metafile(_ number: UInt8, records: UInt8 = 1) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 108)
        (bytes[0], bytes[4]) = (1, 108)
        (bytes[48], bytes[52]) = (108 + records * 16 + 20, records + 2)
        bytes.replaceSubrange(40..<44, with: Array(" EMF".utf8))
        for _ in 0..<records { bytes += [70, 0, 0, 0, 16, 0, 0, 0] + [UInt8](repeating: number, count: 8) }
        return bytes + [14, 0, 0, 0, 20, 0, 0, 0] + [UInt8](repeating: 0, count: 12)
    }

    private static func list(_ lines: [(id: String, type: String, target: String)]) -> String {
        #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#
            + lines.map {
                #"<Relationship Id="\#($0.id)" Type="\#(relationships)/\#($0.type)" Target="\#($0.target)"/>"#
            }
            .joined() + "</Relationships>"
    }

    /// Two pictures of cells in a drawing and in the VML of the sheet, with new numbers and drawn anew.
    private func cameras() async throws -> HealPair {
        var pair = try await HealPair.healthy()
        let rels = "application/vnd.openxmlformats-package.relationships+xml"
        func drawing(_ first: Int) -> String {
            #"<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="\#(Self.relationships)">"#
                + (0..<2).map {
                    #"<xdr:pic><a:ext><a14:cameraTool xmlns:a14="http://schemas.microsoft.com/office/drawing/2010/main" cellRange="$A$\#($0 + 1)" spid="_x0000_s\#(first + $0)"/></a:ext><a:blip r:embed="rId\#($0 + 1)"/></xdr:pic>"#
                }.joined() + "</xdr:wsDr>"
        }
        func shapes(_ first: Int) -> String {
            #"<xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:x="urn:schemas-microsoft-com:office:excel">"#
                + (0..<2).map {
                    #"<v:shape id="Picture_\#($0)" o:spid="_x0000_s\#(first + $0)"><v:imagedata o:relid="rId\#($0 + 1)"/><x:ClientData ObjectType="Pict"><x:FmlaPict>$A$\#($0 + 1)</x:FmlaPict><x:Camera/></x:ClientData></v:shape>"#
                }.joined() + "</xml>"
        }
        pair.add(
            "xl/worksheets/_rels/sheet1.xml.rels",
            Self.list([("d1", "drawing", "../drawings/drawing1.xml"), ("d2", "vmlDrawing", "../drawings/v1.vml")]),
            type: rels)
        pair.add("xl/drawings/drawing1.xml", drawing(100))
        pair.add("xl/drawings/v1.vml", shapes(100), type: "application/vnd.openxmlformats-officedocument.vmlDrawing")
        let images = Self.list([("rId1", "image", "../media/image1.emf"), ("rId2", "image", "../media/image2.emf")])
        pair.add("xl/drawings/_rels/drawing1.xml.rels", images, type: rels)
        pair.add("xl/drawings/_rels/v1.vml.rels", images, type: rels)
        pair.after["xl/drawings/drawing1.xml"] = drawing(107)
        pair.after["xl/drawings/v1.vml"] = shapes(107)
        for image in ["xl/media/image1.emf", "xl/media/image2.emf"] {
            pair.oldBytes[image] = Self.metafile(200)
            pair.newBytes[image] = Self.metafile(201)
        }
        // a value in it is longer now
        pair.newBytes["xl/media/image2.emf"] = Self.metafile(201, records: 3)
        return pair
    }

    @Test func picturesOfCellsAreDrawnAnew() async throws {
        let report = try await cameras().report()
        #expect(report.outcome == .same, "\(report.lines) \(report.unreadable)")
    }

    @Test(arguments: [
        "other shape", "other place", "other place in the VML", "other cells", "other cells everywhere", "other size",
        "other header", "cut short",
        "more behind the end", "another picture", "other picture, longer, used elsewhere", "no camera",
        "no camera in the VML",
        "used elsewhere",
        "shape in no VML", "same drawing", "same drawing and a header",
    ])
    func aPictureThatIsNotProven(_ damage: String) async throws {
        var pair = try await cameras()
        let (drawing, shapes) = ("xl/drawings/drawing1.xml", "xl/drawings/v1.vml")
        var count = 1
        switch damage {
        case "other shape":
            pair.new(drawing, "_x0000_s107", "_x0000_s1")
            pair.new(drawing, "_x0000_s108", "_x0000_s107")
            pair.new(drawing, "_x0000_s1\"", "_x0000_s108\"")
        case "other place": pair.new(drawing, "<a:ext>", #"<a:ext cx="9">"#)
        case "other place in the VML": pair.new(shapes, "<v:shape ", #"<v:shape style="width:9pt" "#)
        case "other cells": pair.new(drawing, "$A$1", "$A$9")
        case "other cells everywhere":
            pair.new(drawing, "$A$2", "$A$9")
            pair.new(shapes, "$A$2", "$A$9")
            count = 2
        case "other size": pair.newBytes["xl/media/image2.emf"]?[32] = 1
        case "cut short": pair.newBytes["xl/media/image2.emf"]?.removeLast(20)
        case "more behind the end": pair.newBytes["xl/media/image2.emf"]? += [14, 0, 0, 0, 8, 0, 0, 0]
        case "another picture": pair.newBytes["xl/media/image2.emf"] = [0x89] + Array("PNG".utf8) + [1, 2, 3]
        case "other picture, longer, used elsewhere":
            pair.both(drawing, "</xdr:wsDr>", #"<xdr:pic><a:blip r:embed="rId2"/></xdr:pic></xdr:wsDr>"#)
        case "other header": pair.newBytes["xl/media/image1.emf"]?[72] = 1
        case "same drawing":
            // the drawing itself, and nobody knows which cells the pictures show
            pair.after[drawing] = pair.before[drawing]
            count = 3
        case "same drawing and a header":
            // the cameras are found among two parts too
            pair.after[drawing] = pair.before[drawing]
            count = 3
            pair.add("xl/drawings/v2.vml", "<xml/>", type: "application/vnd.openxmlformats-officedocument.vmlDrawing")
            for path in [\HealPair.before, \.after] {
                let rels = "xl/worksheets/_rels/sheet1.xml.rels"
                pair[keyPath: path][rels] = pair[keyPath: path][rels]?.replacing(
                    "</Relationships>",
                    with:
                        #"<Relationship Id="d3" Type="\#(Self.relationships)/vmlDrawing" Target="../drawings/v2.vml"/>"#
                        + "</Relationships>")
            }
        case "no camera": pair.both(drawing, "a14:cameraTool ", "a14:other ")
        case "no camera in the VML":
            pair.both(shapes, "<x:Camera/>", "")
            count = 3
        case "used elsewhere":
            pair.both(drawing, "</xdr:wsDr>", #"<xdr:pic><a:blip r:embed="rId1"/></xdr:pic></xdr:wsDr>"#)
        default:
            // both pictures, and the drawing itself: nobody knows which shape the numbers mean
            for path in [\HealPair.before, \.after] {
                pair[keyPath: path][shapes] = pair[keyPath: path][shapes]?.replacing("_x0000_s", with: "_x0001_s")
            }
            count = 4
        }
        let report = try await pair.report()
        #expect(Set(report.lines) == ["partChanged"], "\(report.unreadable)")
        #expect(report.differenceCount == count)
    }

    /// Controls and notes are found by the number of their shape: another one is another button.
    @Test func numbersOfOtherShapesStay() async throws {
        let shapes = "xl/drawings/v1.vml"
        func text(_ numbers: [Int], _ last: String = "") -> String {
            #"<xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:x="urn:schemas-microsoft-com:office:excel">"#
                + numbers.enumerated().map {
                    #"<v:shape id="B\#($0)" o:spid="_x0000_s\#($1)"><x:ClientData ObjectType="Button"><x:FmlaMacro>M\#($0)</x:FmlaMacro></x:ClientData></v:shape>"#
                }.joined() + last + "</xml>"
        }
        for (numbers, count) in [([1025, 1026], 0), ([1026, 1025], 1), ([1026, 1027], 1)] {
            var pair = try await HealPair.healthy()
            pair.add(
                "xl/worksheets/_rels/sheet1.xml.rels", Self.list([("d2", "vmlDrawing", "../drawings/v1.vml")]),
                type: "application/vnd.openxmlformats-package.relationships+xml")
            pair.add(shapes, text([1025, 1026]), type: "application/vnd.openxmlformats-officedocument.vmlDrawing")
            pair.after[shapes] = text(numbers)
            pair.both(
                HealPair.sheet, "</worksheet>",
                #"<controls><control shapeId="1025" name="a"/><control shapeId="1026" name="b"/></controls></worksheet>"#
            )
            #expect(try await pair.report().differenceCount == count, "\(numbers)")
            // a control that says the number of a camera, which has another one now
            let camera = { (number: Int) in
                #"<v:shape id="C" o:spid="_x0000_s\#(number)"><x:ClientData ObjectType="Pict"><x:FmlaPict>$A$1</x:FmlaPict><x:Camera/></x:ClientData></v:shape>"#
            }
            pair.before[shapes] = text([1030], camera(1025))
            pair.after[shapes] = text([1030], camera(1040))
            #expect(try await pair.report().lines == ["sheetOther controls"])
            pair.new(HealPair.sheet, #"shapeId="1025""#, #"shapeId="1040""#)
            #expect(try await pair.report().outcome == .same)
        }
    }

    // MARK: files that end too early

    @Test func limitsAreNeverTheSame() async throws {
        let (old, new) = (Fixtures.url("heal/small-0.xlsx"), Fixtures.url("heal/small-undo-names.xlsx"))
        let changes: [(inout ReadLimits) -> Void] = [
            { $0.maxPartUncompressedBytes = 20_000 }, { $0.maxTotalUncompressedBytes = 60_000 }, { $0.maxXMLDepth = 3 },
            { $0.maxXMLTagBytes = 100 }, { $0.maxXMLTagAttributes = 3 },
        ]
        for change in changes {
            var limits = ReadLimits()
            change(&limits)
            #expect(try await HealPair.compare(old, new, .init(), limits: limits).outcome == .unreadable)
        }
    }

    @Test func aFileThatEndsTooEarly() async throws {
        let old = Fixtures.url("heal/small-0.xlsx")
        let data = try Data(contentsOf: Fixtures.url("heal/small-undo-names.xlsx"))
        let url = FileManager.default.temporaryDirectory.appending(path: "heal-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        for left in [data.count - 10, data.count - 500, data.count / 2, 100] {
            try data.prefix(left).write(to: url)
            #expect(try await HealPair.compare(old, url, .init()).outcome == .unreadable)
        }
    }

    @Test func aTaskCancelledOnTheWayHasNoAnswer() async throws {
        let (old, new) = (Fixtures.url("heal/small-0.xlsx"), Fixtures.url("heal/small-healed.xlsx"))
        for delay in stride(from: 0, to: 30_000, by: 3_000) {
            let task = Task { try await HealPair.compare(old, new, .init()) }
            try await Task.sleep(for: .microseconds(delay))
            task.cancel()
            // done before that, or no answer at all: never one for a half
            guard case .success(let report) = await task.result else { continue }
            #expect(report.outcome == .different && report.differenceCount == 113)
        }
    }
}
