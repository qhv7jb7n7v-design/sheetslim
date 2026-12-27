import Foundation
import Testing
import XLPackage

@testable import XLCore
@testable import XLModules

/// Numbers of a file past 2³¹ (`FileInt`): each is a number of its own, and no list has an entry there. A core with a
/// 32-bit `Int` has to give the same answers.
@Suite struct LargeNumberTests {
    private static let far = ["2147483648", "3000000000", "4294967295", "99999999999"]

    private func scan(_ rows: String, after: String = "") throws -> SheetScan {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let bytes = Array("<worksheet xmlns=\"\(main)\"><sheetData>\(rows)</sheetData>\(after)</worksheet>".utf8)
        return try SheetScanner.scan(limits: ReadLimits(), limit: .bookLimit) { MemoryByteSource(bytes) }
    }

    @Test func values() {
        #expect(XMLValues.int("3000000000") == 3_000_000_000)
        #expect(XMLValues.int("99999999999") == 99_999_999_999)
        #expect(RepairTexts.index("2147483647") == 2_147_483_647)
        for text in Self.far { #expect(RepairTexts.index(text) == FileInt(text)) }
    }

    /// The digits are put together before anybody knows that no character has such a number.
    @Test func aReferenceToNoCharacter() {
        let texts = [
            ("&#65;", true), ("&#x41;", true), ("&#999999999;", false), ("&#x9FFFFFFF;", false),
            // longer than what is looked at: a doubt
            ("&#9999999999;", true), ("&#2999999999", true), ("&#x9FFFFFFFF;", true), ("&#xFFFFFFFFF;", true),
        ]
        for (text, isDoubt) in texts {
            var scanner = StyleMentionScanner(StyleSearch(guids: []))
            Array("<a>\"\(text)\" and more</a>".utf8).withUnsafeBytes { scanner.feed($0) }
            #expect(scanner.hits.mayAskStyleName == isDoubt, "\(text)")
        }
    }

    /// Styles of columns past every list are two styles.
    @Test func columnsKeepTheirNumbers() throws {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let columns =
            "<cols><col min=\"1\" max=\"1\" style=\"3000000000\"/>"
            + "<col min=\"2\" max=\"2\" style=\"4000000000\"/></cols>"
        let bytes = Array("<worksheet xmlns=\"\(main)\">\(columns)<sheetData/></worksheet>".utf8)
        let scan = try SheetScanner.scan(limits: ReadLimits(), limit: .bookLimit) { MemoryByteSource(bytes) }
        #expect(scan.columns.map(\.style) == [3_000_000_000, 4_000_000_000])
    }

    @Test func aStyleNobodyHas() throws {
        for number in Self.far {
            let scan = try scan(
                "<row r=\"1\" s=\"\(number)\" customFormat=\"1\"><c r=\"A1\" s=\"\(number)\"><v>1</v></c></row>")
            #expect(scan.cellCount == 1)
            #expect((0..<StyleNumberSet.limit).allSatisfy { !scan.usedStyles.contains($0) })
        }
    }

    @Test func aRowNobodyHas() throws {
        for number in Self.far {
            let scan = try scan("<row r=\"\(number)\"><c><v>1</v></c></row>")
            #expect(scan.cellProblem != nil)
        }
    }

    /// Two priorities past 32 bits stay two priorities.
    @Test func priorities() throws {
        let rules = ["3000000000", "4000000000"].map {
            "<cfRule type=\"expression\" priority=\"\($0)\"><formula>A1&gt;1</formula></cfRule>"
        }
        let scan = try scan(
            "", after: "<conditionalFormatting sqref=\"A1\">\(rules.joined())</conditionalFormatting>")
        #expect(scan.formats.blocks.first?.rules.map(\.priority) == [3_000_000_000, 4_000_000_000])
    }

    @Test func picturesWithSidesOfTheirOwn() {
        func big(_ value: UInt32) -> [UInt8] { (0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        func png(_ width: UInt32, _ height: UInt32, length: UInt32 = 13) -> [UInt8] {
            [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + big(length) + Array("IHDR".utf8) + big(width)
                + big(height) + [8, 2, 0, 0, 0, 0, 0, 0, 0]
        }
        let measured = ImageHeader.measure(.png, png(3_000_000_000, 65_535))?.pixelSize
        #expect(measured == PixelSize(width: 3_000_000_000, height: 65_535))
        #expect(measured.map(ImageHeader.isHuge) == true)
        // 65 535² does not fit in 32 bits
        #expect(ImageHeader.isHuge(PixelSize(width: 65_535, height: 65_535)))
        // a chunk that says it is 4 GiB long: whatever is read, nothing breaks
        _ = ImageHeader.measure(.png, png(1, 1, length: .max))
        // the first directory of a TIFF past 2 GiB
        #expect(ImageHeader.measure(.tiff, Array("II".utf8) + [0x2A, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0]) == nil)
    }

    @Test func aWholeSheetOfCells() {
        let sheet = CellArea(
            firstRow: 1, firstColumn: 1, lastRow: XMLCellAddress.maxRow, lastColumn: XMLCellAddress.maxColumn)
        #expect(sheet.cellCount == 1 << 34)
        #expect(CellArea(firstRow: 2, firstColumn: 3, lastRow: 2, lastColumn: 3).cellCount == 1)
    }
}
