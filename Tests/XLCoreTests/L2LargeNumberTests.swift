import Testing

@testable import XLCore
@testable import XLPackage

/// Two workbooks that say two numbers no list has differ: the last check may not take one for the other. Holds where
/// `Int` has 32 bits only if every number is kept as `FileInt` and cut by `Int(index:)` for a list alone.
@Suite struct L2LargeNumberTests {
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    /// Past 2³⁰, past 2³¹, past 2³².
    private static let pairs: [(FileInt, FileInt)] = [
        (1_073_741_830, 1_073_741_831), (3_000_000_000, 4_000_000_000), (9_999_999_998, 9_999_999_999),
    ]

    private func styles(rotation: FileInt = 0) throws -> L2Styles {
        let text =
            "<styleSheet xmlns=\"\(Self.main)\"><fonts><font><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
            + "<fills><fill><patternFill patternType=\"solid\"><fgColor rgb=\"FFFF0000\"/></patternFill></fill></fills>"
            + "<borders><border/></borders><cellStyleXfs><xf/></cellStyleXfs><cellXfs><xf/><xf fillId=\"0\">"
            + "<alignment textRotation=\"\(rotation)\"/></xf></cellXfs></styleSheet>"
        return try L2Styles.read(MemoryByteSource(Array(text.utf8)), limits: ReadLimits())
    }

    /// What two sheets are compared by.
    private struct Seen: Equatable {
        let groups: [Int: SheetForm.Group]
        let columns: [UInt8]
    }

    private func form(_ rows: String, columns: String = "") throws -> Seen {
        let text = "<worksheet xmlns=\"\(Self.main)\">\(columns)<sheetData>\(rows)</sheetData></worksheet>"
        let form = try SheetFormReader.read(
            MemoryByteSource(Array(text.utf8)), styles: styles(), options: .init(), limits: ReadLimits())
        return Seen(groups: form.groups, columns: form.columnLooks)
    }

    @Test func aStyleNobodyHasEqualsOnlyItself() throws {
        let styles = try styles()
        func bytes(_ number: FileInt) -> [UInt8] {
            var bytes: [UInt8] = []
            styles.append(styles.look(number), to: &bytes)
            return bytes
        }
        for (one, other) in Self.pairs {
            #expect(styles.look(one) == -1 - one)
            #expect(styles.line(one) == -1 - one)
            #expect(bytes(one) != bytes(other))
            #expect(
                styles.digest(ofFace: styles.face(of: styles.line(one)))
                    != styles.digest(ofFace: styles.face(of: styles.line(other))))
        }
    }

    @Test func formsOfTwoSheets() throws {
        let kinds: [(String, (FileInt) throws -> Seen)] = [
            ("an empty cell", { try form("<row r=\"1\"><c r=\"A1\"><v>1</v></c><c r=\"B1\" s=\"\($0)\"/></row>") }),
            ("a cell", { try form("<row r=\"1\"><c r=\"A1\" s=\"\($0)\"><v>1</v></c></row>") }),
            ("a row", { try form("<row r=\"1\" s=\"\($0)\" customFormat=\"1\"><c r=\"A1\"><v>1</v></c></row>") }),
            (
                "a column",
                {
                    try form(
                        "<row r=\"1\"><c r=\"A1\"><v>1</v></c></row>",
                        columns: "<cols><col min=\"3\" max=\"4\" width=\"9\" style=\"\($0)\"/></cols>")
                }
            ),
        ]
        for (name, form) in kinds {
            for (one, other) in Self.pairs {
                #expect(try form(one) == form(one), "\(name)")
                #expect(try form(one) != form(other), "\(name) \(one)")
            }
        }
    }

    @Test func rotation() throws {
        func look(_ rotation: FileInt) throws -> [UInt8] {
            let styles = try styles(rotation: rotation)
            var bytes: [UInt8] = []
            styles.append(styles.look(1), to: &bytes)
            return bytes + styles.digest(ofFace: styles.face(of: styles.line(1)))
        }
        for (one, other) in Self.pairs { #expect(try look(one) != look(other)) }
    }
}
