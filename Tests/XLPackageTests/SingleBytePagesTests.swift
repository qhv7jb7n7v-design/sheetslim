import Testing

@testable import XLPackage

/// The pages WebAssembly reads by a table (design 9.1, section 2).
struct SingleBytePagesTests {
    #if os(macOS)
        @Test func `the table says what Foundation says`() throws {
            #expect(
                SingleBytePages.upper.keys.sorted() == [
                    874, 1250, 1251, 1252, 1253, 1254, 1255, 1256, 1257, 1258, 10000, 10006, 10007, 10029, 10081,
                ])
            let bytes = Array(UInt8.min...UInt8.max)
            for page in SingleBytePages.upper.keys {
                let known = try #require(VBACodePage(page))
                let table = try #require(VBACodePage(byTable: page))
                #expect(table.decode(bytes) == known.decode(bytes), "\(page)")
            }
        }
    #endif

    @Test(arguments: [932, 936, 949, 950, 0, 437, 1200]) func `a page without a table is not read`(_ page: Int) {
        #expect(VBACodePage(byTable: page) == nil)
    }

    @Test func `UTF-8 needs no table`() throws {
        let page = try #require(VBACodePage(byTable: 65001))
        #expect(page.decode(Array("Модуль".utf8)) == "Модуль")
        #expect(page.decode([0xFF]) == nil)
    }
}
