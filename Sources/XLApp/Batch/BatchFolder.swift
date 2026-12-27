import Darwin
import Foundation
import XLCore
import XLPackage
import XLReport

/// The folder of the copies: its name, its making, the names in it and the place on the disk (design 8.1 §2.8).
struct BatchFolder: Sendable {
    // the words of the name of the folder; to move to the catalog of the texts
    static let wordRussian = "Оптимизировано"
    static let wordEnglish = "Optimized"
    /// So many folders of one minute are not made by a person.
    private static let attempts = 100

    let language: ReportLanguage

    /// "Оптимизировано 27.12.2026 10.45" / "Optimized 2026-12-27 10.45": no colon and no slash.
    static func name(date: Date, language: ReportLanguage, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 0
        let day = parts.day ?? 0
        let time = String(format: "%02d.%02d", parts.hour ?? 0, parts.minute ?? 0)
        return switch language {
        case .ru: "\(wordRussian) \(String(format: "%02d.%02d.%04d", day, month, year)) \(time)"
        case .en: "\(wordEnglish) \(String(format: "%04d-%02d-%02d", year, month, day)) \(time)"
        }
    }

    /// Makes a new folder in `parent`, never takes one that is there: " 2", " 3" when the name is taken. Off the
    /// main actor: the volume may be slow.
    nonisolated static func create(
        in parent: URL, date: Date, language: ReportLanguage
    ) async throws(BatchFolderFailure) -> URL {
        let name = name(date: date, language: language)
        for number in 1...attempts {
            let folder = parent.appending(
                path: number == 1 ? name : "\(name) \(number)", directoryHint: .isDirectory)
            if mkdir(folder.path, 0o777) == 0 { return folder }
            switch errno {
            case EEXIST: continue
            case EACCES, EPERM, EROFS: throw .notWritable
            default: throw .other
            }
        }
        throw .other
    }

    /// What the disk must have for the copies of `books`: as much as they weigh, and the reserve of a write.
    static func needed(for books: [BatchBook]) -> Int64 {
        books.reduce(Executor.spareBytes) { $0 + $1.size }
    }

    /// Refuses only when the system has told that there is not enough.
    static func checkSpace(in folder: URL, needed: Int64) throws(BatchFolderFailure) {
        guard let free = try? OutputFile.availableSpace(at: folder), free < needed else { return }
        throw .noSpace(needed: needed, free: free)
    }

    /// The names of the copies, in the order of `books`: as of one workbook, and numbered where two would be one
    /// file of the disk. Asks the disk for the real extension of each source, so not for the main actor.
    func names(for books: [BatchBook]) -> [UUID: String] {
        var taken: Set<String> = []
        var names: [UUID: String] = [:]
        for book in books {
            let fileExtension = SourceMark(book.url).copyExtension
            var number = 1
            var name: String
            repeat {
                name = CopyTarget.name(
                    for: book.name, extension: fileExtension, language: language,
                    number: number == 1 ? nil : number)
                number += 1
            } while !taken.insert(Self.key(name)).inserted
            names[book.id] = name
        }
        return names
    }

    /// Takes away the folder of a batch that wrote nothing: `rmdir`, which leaves a folder with anything in it.
    static func removeIfEmpty(_ folder: URL) {
        _ = rmdir(folder.path)
    }

    /// The names a disk takes for one: neither case nor the form of Unicode tells them apart.
    private static func key(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }
}
