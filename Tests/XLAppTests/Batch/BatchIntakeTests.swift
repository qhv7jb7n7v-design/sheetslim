import Foundation
import Testing

@testable import XLApp

@Suite struct BatchIntakeTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "intake-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @discardableResult
    private func file(_ path: String, _ text: String = "book") throws -> URL {
        let url = folder.appending(path: path)
        try Data(text.utf8).write(to: url)
        return url
    }

    @discardableResult
    private func directory(_ path: String) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aFolderGivesTheWorkbooksOfItsTopLevel() throws {
        defer { remove() }
        for name in ["a.xlsx", "b.XLSM", "c.xltx", "d.xltm", "e.xlsb", "f.xls", "g.xlam"] { try file(name) }
        for name in ["h.csv", "i.txt", "~$a.xlsx", "._a.xlsx", ".hidden.xlsx", "noextension"] { try file(name) }
        var hidden = try file("flagged.xlsx")
        var values = URLResourceValues()
        values.isHidden = true
        try hidden.setResourceValues(values)
        try directory("inner")
        try file("inner/deep.xlsx")
        try directory("Package.xlsx")
        try directory(".git")

        let result = BatchIntake.look([folder])

        #expect(result.files.map(\.name) == ["a.xlsx", "b.XLSM", "c.xltx", "d.xltm", "e.xlsb", "f.xls", "g.xlam"])
        #expect(result.files.allSatisfy { $0.size == 4 })
        #expect(result.files.first?.url.path == folder.appending(path: "a.xlsx").path)
        #expect(result.innerFolders == 2)
        #expect(result.unreadableFolders == 0)
    }

    @Test func filesGivenByThemselvesAreTakenWhateverTheyAre() throws {
        defer { remove() }
        let text = try file("notes.txt")
        let lock = try file("~$a.xlsx")
        let missing = folder.appending(path: "gone.xlsx")

        let result = BatchIntake.look([text, lock, missing])

        #expect(Set(result.files.map(\.name)) == ["notes.txt", "~$a.xlsx", "gone.xlsx"])
        #expect(result.files.first { $0.name == "gone.xlsx" }?.size == nil)
    }

    @Test func theSameFileIsThereOnce() throws {
        defer { remove() }
        let source = try file("a.xlsx")
        try FileManager.default.linkItem(at: source, to: folder.appending(path: "hard.xlsx"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "soft.xlsx"), withDestinationURL: source)

        #expect(BatchIntake.look([folder, source, source]).files.map(\.name) == ["a.xlsx"])
    }

    @Test func theOrderIsThatOfFinder() throws {
        defer { remove() }
        let urls = try ["Report 10.xlsx", "report 9.xlsx", "Alpha.xlsx"].map { try file($0) }

        #expect(BatchIntake.look(urls).files.map(\.name) == ["Alpha.xlsx", "report 9.xlsx", "Report 10.xlsx"])
    }

    @Test func brokenLinksDoNotBreakTheList() throws {
        defer { remove() }
        for name in ["broken.xlsx", "broken.txt"] {
            try FileManager.default.createSymbolicLink(
                at: folder.appending(path: name), withDestinationURL: folder.appending(path: "nowhere"))
        }

        let result = BatchIntake.look([folder])

        #expect(result.files.map(\.name) == ["broken.xlsx"])
        #expect(result.files.first?.size == nil)
    }

    @Test func aLinkToAFolderIsReadThrough() throws {
        defer { remove() }
        let books = try directory("books")
        try file("books/a.xlsx")
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: books)

        #expect(BatchIntake.look([link]).files.map(\.name) == ["a.xlsx"])
        #expect(BatchIntake.isBatch([link]))
    }

    @Test func aFolderThatCannotBeReadIsCounted() throws {
        defer { remove() }
        let closed = try directory("closed")
        try file("closed/a.xlsx")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }

        let result = BatchIntake.look([closed])

        #expect(result.files.isEmpty)
        #expect(result.unreadableFolders == 1)
    }

    @Test func aCancelledTaskGetsNothing() async throws {
        defer { remove() }
        try file("a.xlsx")
        let folder = folder

        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return BatchIntake.look([folder])
        }.value

        #expect(result.files.isEmpty)
    }

    @Test func aBatchIsManyOrAFolder() throws {
        defer { remove() }
        let one = try file("a.xlsx")

        #expect(!BatchIntake.isBatch([]))
        #expect(!BatchIntake.isBatch([one]))
        #expect(!BatchIntake.isBatch([folder.appending(path: "gone.xlsx")]))
        #expect(BatchIntake.isBatch([one, one]))
        #expect(BatchIntake.isBatch([folder]))
    }

    @Test(arguments: [
        "Book (optimized).xlsx", "Бюджет (оптимизировано).xlsm", "Book (fixed).xlsx", "Book (optimized) 2.xlsx",
        "Book (fixed) 13.xlsx", "Book (optimized)", "(optimized).xlsx",
    ])
    func ourCopiesAreKnown(name: String) {
        #expect(BatchIntake.looksLikeCopy(name))
        #expect(BatchIntake.looksLikeCopy(name.decomposedStringWithCanonicalMapping))
        #expect(BatchIntake.looksLikeCopy(name.precomposedStringWithCanonicalMapping))
    }

    @Test(arguments: [
        "Book.xlsx", "optimized.xlsx", "Book (optimized) final.xlsx", "Book (optimized)2.xlsx", "Book (2).xlsx",
        "Book 2.xlsx", "2024.xlsx", "Book (optimized) .xlsx",
    ])
    func otherNamesAreNot(name: String) {
        #expect(!BatchIntake.looksLikeCopy(name))
    }

    @Test func aCopyIsMarkedInTheList() throws {
        defer { remove() }
        try file("a.xlsx")
        try file("a (optimized).xlsx")

        #expect(BatchIntake.look([folder]).files.map(\.looksLikeCopy).sorted { !$0 && $1 } == [false, true])
    }
}
