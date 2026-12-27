import Testing
import XLPackage

/// Numbers of a file that do not fit in 32 bits (`FileInt`). The same expectations hold where `Int` has 32 bits.
@Suite struct FileIntTests {
    @Test func hasRoomForEveryNumberOfAFile() {
        #expect(FileInt.bitWidth == 64)
    }

    /// Where `Int` has 64 bits nothing changes on the way; elsewhere a far place stays far, on its side of the list.
    @Test func placeOfANumber() {
        for number: FileInt in [-1, 0, 1, 65_535, 1 << 30] { #expect(FileInt(Int(index: number)) == number) }
        for number: FileInt in [1 << 31, 3_000_000_000, 99_999_999_999] {
            #expect(Int(index: number) >= 1 << 30)
            #expect(Int(index: -number) <= -(1 << 30))
            if Int.bitWidth == 64 { #expect(FileInt(Int(index: number)) == number) }
        }
        #expect(Int(index: UInt32(7)) == 7)
        #expect(Int(index: UInt32.max) >= 1 << 30)
    }

    private final class Reader: XMLEventHandler {
        static let vocabulary = XMLVocabulary([XMLName(nil, "a")])
        var numbers: [XMLAttributeValueOf<FileInt>] = []

        func start(_ element: borrowing XMLStartElement) -> XMLDirective {
            if let name = Self.vocabulary.id(of: XMLName(nil, "a")) { numbers.append(element.integer(name)) }
            return .proceed
        }
    }

    @Test func attributesAreReadWithAllTheirDigits() throws {
        let reader = Reader()
        let text =
            "<w a=\"2147483648\"><c a=\"3000000000\"/><c a=\"99999999999\"/><c a=\"-3000000000\"/><c a=\"x\"/></w>"
        _ = try XMLReader(vocabulary: Reader.vocabulary, limits: ReadLimits())
            .parse(MemoryByteSource(Array(text.utf8)), handler: reader)
        #expect(
            reader.numbers == [
                .value(2_147_483_648), .value(3_000_000_000), .value(99_999_999_999), .invalid, .invalid,
            ])
    }
}
