import Foundation
import Testing

@testable import XLPackage

/// New parts behind those of the source (design 10.1, section 6).
@Suite struct ZipAppendTests {
    private static func part(_ name: String, _ text: String) -> ZipAppendedPart {
        let content = Array(text.utf8)
        return ZipAppendedPart(
            part: PartName(rawValue: name), data: content.withUnsafeBytes { Deflater.compress($0) },
            crc32: checksum(content), uncompressedSize: UInt64(content.count))
    }

    private static func write(
        _ bytes: [UInt8], _ parts: [ZipAppendedPart], actions: [Int: ZipEntryAction] = [:]
    ) async throws -> [UInt8] {
        try await WriterSupport.withFile(bytes) { url in
            var writer = try WriterSupport.open(url).writer
            writer.appended = parts
            let sink = MemorySink()
            let result = try await writer.write(to: sink, actions: actions) { _ in throw CancellationError() }
            #expect(result.size == Int64(sink.bytes.count))
            return sink.bytes
        }
    }

    private static let source = ZipBuilder([
        ZipBuilder.Entry("[Content_Types].xml", Array("<Types/>".utf8)), ZipBuilder.Entry("xl/a.xml", [1, 2, 3]),
    ])

    @Test func nothingToAppendChangesNoByte() async throws {
        let bytes = Self.source.build()
        #expect(try await Self.write(bytes, []) == bytes)
    }

    @Test func newPartsStandLast() async throws {
        let bytes = Self.source.build()
        let parts = [
            Self.part("/xl/новый.xml", "<new/>"), Self.part("/xl/b.xml", String(repeating: "b", count: 9_999)),
        ]
        let copy = try await Self.write(bytes, parts, actions: [1: .delete])
        let index = try WriterSupport.readBack(copy)
        #expect(index.entries.map(\.entryName) == ["[Content_Types].xml", "xl/новый.xml", "xl/b.xml"])
        #expect(index.physicalOrder == [0, 1, 2])
        #expect(index.unaccounted.isEmpty && !index.hasLocalHeaderMismatch)
        #expect(index.entries.map(\.flags) == [0, 0x800, 0])
        let whole = try await Self.write(bytes, parts)
        let first = try WriterSupport.readBack(bytes)
        // the data of the source is where it was
        let end = Int(first.raw.centralDirectoryOffset)
        #expect(whole.prefix(end) == bytes.prefix(end))
        #expect(try await Self.write(bytes, parts) == whole)
    }

    @Test func pythonReadsThem() async throws {
        try #require(WriterSupport.pythonAvailable)
        let copy = try await Self.write(Self.source.build(), [Self.part("/xl/b.xml", "<b/>")])
        let script =
            "import sys,io,zipfile;z=zipfile.ZipFile(io.BytesIO(sys.stdin.buffer.read()));assert z.testzip() is None;"
            + "sys.stdout.write(z.read('xl/b.xml').decode()+z.namelist()[-1])"
        let run = WriterSupport.run(["python3", "-I", "-c", script], input: Data(copy))
        #expect(run.status == 0)
        #expect(String(decoding: run.output, as: UTF8.self) == "<b/>xl/b.xml")
    }

    @Test func zip64StaysAndCounts() async throws {
        var source = Self.source
        source.zip64End = .recordAndLocator
        let index = try WriterSupport.readBack(try await Self.write(source.build(), [Self.part("/b.xml", "b")]))
        #expect(index.raw.zip64End?.entries == 3)
        #expect(index.entries.count == 3)
    }

    @Test(arguments: [["/XL/A.xml"], ["/b.xml", "/B.xml"], ["b.xml"], ["/"], ["/xl/"], ["/x\\y.xml"]])
    func namesThatAreRefused(_ names: [String]) async throws {
        await #expect(throws: ZipWriterError.self) {
            try await Self.write(Self.source.build(), names.map { Self.part($0, "x") })
        }
    }
}
