import Foundation
import Testing
import XLCore
import XLReport

@testable import XLApp

@Suite struct BatchFolderTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "batchfolder-\(UUID().uuidString)")
    private let date = Date(timeIntervalSince1970: 1_798_368_300)  // 27.12.2026 10:45 UTC

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func remove() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func book(_ path: String, size: Int64 = 4) -> BatchBook {
        BatchBook(
            id: UUID(), url: folder.appending(path: path), size: size, sha256: "", verdict: .skipped(.noPlan),
            automaticBytes: 0, hasMacros: false, looksLikeCopy: false)
    }

    /// The names in the order of the books.
    private func names(_ paths: [String], _ language: ReportLanguage = .en) -> [String] {
        let books = paths.map { book($0) }
        let names = BatchFolder(language: language).names(for: books)
        return books.compactMap { names[$0.id] }
    }

    @Test func theNameHasNeitherColonNorSlash() throws {
        defer { remove() }
        let utc = try #require(TimeZone(identifier: "UTC"))

        #expect(BatchFolder.name(date: date, language: .ru, timeZone: utc) == "Оптимизировано 27.12.2026 10.45")
        #expect(BatchFolder.name(date: date, language: .en, timeZone: utc) == "Optimized 2026-12-27 10.45")
    }

    @Test func aTakenNameGetsANumber() async throws {
        defer { remove() }
        let name = BatchFolder.name(date: date, language: .en)

        let first = try await BatchFolder.create(in: folder, date: date, language: .en)
        let second = try await BatchFolder.create(in: folder, date: date, language: .en)
        // a file of the name is taken too
        try Data().write(to: folder.appending(path: "\(name) 3"))
        let fourth = try await BatchFolder.create(in: folder, date: date, language: .en)

        #expect([first, second, fourth].map(\.lastPathComponent) == [name, "\(name) 2", "\(name) 4"])
        #expect(FileManager.default.fileExists(atPath: fourth.path))
    }

    @Test func aClosedFolderIsNotWritable() async throws {
        defer { remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        await #expect(throws: BatchFolderFailure.notWritable) {
            try await BatchFolder.create(in: folder, date: date, language: .en)
        }
    }

    @Test func aMissingParentIsNotMade() async throws {
        defer { remove() }
        let missing = folder.appending(path: "gone")

        await #expect(throws: BatchFolderFailure.other) {
            try await BatchFolder.create(in: missing, date: date, language: .en)
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func spaceIsAsForTheBooksAndTheReserve() throws {
        defer { remove() }
        #expect(
            BatchFolder.needed(for: [book("a.xlsx", size: 10), book("b.xlsx", size: 5)]) == Executor.spareBytes + 15)

        try BatchFolder.checkSpace(in: folder, needed: 1)
        let error = #expect(throws: BatchFolderFailure.self) {
            try BatchFolder.checkSpace(in: folder, needed: .max)
        }
        guard case .noSpace(let needed, let free) = error else {
            Issue.record("expected noSpace")
            return
        }
        #expect(needed == .max)
        #expect(free > 0)
        // the system does not say how much is free there: no refusal
        try BatchFolder.checkSpace(in: folder.appending(path: "gone"), needed: .max)
    }

    @Test func namesAreThoseOfOneWorkbook() {
        defer { remove() }
        #expect(names(["Budget.xlsx", "Macro.XLSM"]) == ["Budget (optimized).xlsx", "Macro (optimized).xlsm"])
        #expect(names(["Бюджет.xlsx"], .ru) == ["Бюджет (оптимизировано).xlsx"])
    }

    @Test func theExtensionIsOfTheRealFile() throws {
        defer { remove() }
        let real = folder.appending(path: "real.xlsm")
        try Data().write(to: real)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Link.xlsx"), withDestinationURL: real)

        #expect(names(["Link.xlsx"]) == ["Link (optimized).xlsm"])
    }

    @Test func equalNamesAreNumberedWhateverTheirCaseAndForm() {
        defer { remove() }
        #expect(
            names(["a/Book.xlsx", "b/book.xlsx", "c/BOOK.xlsx"])
                == ["Book (optimized).xlsx", "book (optimized) 2.xlsx", "BOOK (optimized) 3.xlsx"])
        let composed = "Май.xlsx".precomposedStringWithCanonicalMapping
        let result = names(["a/\(composed)", "b/\(composed.decomposedStringWithCanonicalMapping)"])
        #expect(result.count == 2)
        #expect(result.last?.hasSuffix(" (optimized) 2.xlsx") == true)
    }

    @Test func aNumberedNameDoesNotTakeThatOfAnother() {
        defer { remove() }
        let result = names(["a/Book.xlsx", "b/Book.xlsx", "c/Book (optimized) 2.xlsx"])

        #expect(Set(result).count == 3)
        #expect(result[2] == "Book (optimized) 2 (optimized).xlsx")
    }

    @Test func aLongNameFitsWithItsNumber() {
        defer { remove() }
        let long = String(repeating: "Ж", count: 125) + ".xlsx"

        let result = names(["a/\(long)", "b/\(long)", "c/\(long)"])

        #expect(Set(result).count == 3)
        #expect(result.allSatisfy { $0.utf8.count <= 255 })
        #expect(result[2].hasSuffix(" (optimized) 3.xlsx"))
    }

    @Test func onlyAnEmptyFolderIsRemoved() throws {
        defer { remove() }
        let empty = folder.appending(path: "empty")
        let full = folder.appending(path: "full")
        for url in [empty, full] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        try Data().write(to: full.appending(path: "a.xlsx"))

        BatchFolder.removeIfEmpty(empty)
        BatchFolder.removeIfEmpty(full)

        #expect(!FileManager.default.fileExists(atPath: empty.path))
        #expect(FileManager.default.fileExists(atPath: full.appending(path: "a.xlsx").path))
    }
}
