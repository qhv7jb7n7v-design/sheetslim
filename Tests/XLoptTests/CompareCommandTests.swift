import Foundation
import Synchronization
import Testing
import XLPackage
import XLReport

@testable import xlopt

// `xlopt compare` (design 10.1, section 8): the options, the refusals and the codes. The answer and the writing are
// stubs here, so that the tests say what the command does with them.

private let fixtures = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Fixtures")

private func fixture(_ path: String) -> String { fixtures.appending(path: path).path }

private let oldBook = fixture("RANGE-001/pos_visible_kept.xlsx")
private let newBook = fixture("RANGE-002/pos_column_style.xlsx")

private final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: "xlopt-compare-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    func path(_ name: String) -> String { url.appending(path: name).path }
    func copy(_ source: String, _ name: String) throws -> String {
        try FileManager.default.copyItem(atPath: source, toPath: path(name))
        return path(name)
    }
    func text(_ name: String) -> String {
        (try? Data(contentsOf: url.appending(path: name))).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
}

private func diff(_ kind: CellDiff.Kind?, _ cautions: [CompareCaution] = []) -> BookDiff {
    var sheet = SheetDiff(kind: .matched, oldName: "S", newName: "S", oldIndex: 0, newIndex: 0)
    if let kind {
        let place = CompareAddress(row: 2, column: 2)
        sheet.cells = [
            CellDiff(
                kind: kind, old: place, new: place, before: CompareCell(value: .number(1)),
                after: CompareCell(value: .number(2)))
        ]
        sheet.counts.cells[kind.rawValue] = 1
    }
    return BookDiff(sheets: [sheet], cautions: cautions)
}

/// What the stubs were asked.
private final class Asked: Sendable {
    let options = Mutex<BookCompareOptions?>(nil)
    let sheet = Mutex<MarkedSheet?>(nil)
    let lines = Mutex<[String]>([])
}

private func run(
    _ arguments: [String], answer: Result<BookDiff, BookCompareError> = .success(diff(.value)),
    blocker: ExecutionError? = nil, copy: CompareCommand.Copy = .init(losses: [.quarantine]),
    writing: ExecutionError? = nil, language: ReportLanguage = .ru,
    asked: Asked = Asked()
) async throws -> Outcome {
    guard case .run(let options) = try ArgumentParser.compare(arguments) else {
        throw UsageError("help")
    }
    var command = CompareCommand(
        options: options, messages: Messages(language),
        diagnostics: { line in asked.lines.withLock { $0.append(line) } })
    command.compare = { _, _, options, progress async throws(BookCompareError) in
        asked.options.withLock { $0 = options }
        for phase in BookComparePhase.allCases {
            progress.report(phase, fraction: 0)
            progress.report(phase, fraction: 1)
        }
        return try answer.get()
    }
    command.blocker = { _ in blocker }
    command.write = { _, sheet, _, _, destination, _ async throws(ExecutionError) in
        asked.sheet.withLock { $0 = sheet }
        if let writing { throw writing }
        do {
            try Data("copy".utf8).write(to: destination.target)
        } catch {
            throw .io(errno: 5)
        }
        return copy
    }
    return await command.run()
}

private func text(_ outcome: Outcome) -> String { String(decoding: outcome.output, as: UTF8.self) }

@Suite struct CompareArgumentTests {
    private func options(_ arguments: String...) throws -> CompareOptions {
        guard case .run(let options) = try ArgumentParser.compare(arguments) else { throw UsageError("help") }
        return options
    }

    @Test func everyOption() throws {
        let plain = try options("a.xlsx", "b.xlsx")
        #expect(plain == CompareOptions(old: "a.xlsx", new: "b.xlsx"))
        let all = try options(
            "a.xlsx", "--out", "m.xlsx", "b.xlsx", "--report=r.json", "--format", "json", "--formats", "--overwrite",
            "--verbose", "--no-notes", "--lang", "ru", "--key", "Смета!b", "--key=Прайс!$AA")
        #expect(
            all
                == CompareOptions(
                    old: "a.xlsx", new: "b.xlsx", out: "m.xlsx", report: "r.json", format: .json, comparesFormats: true,
                    keys: [.init(sheet: "Смета", column: 2), .init(sheet: "Прайс", column: 27)], writesNotes: false,
                    overwrite: true, verbose: true))
        #expect(plain.writesNotes)
    }

    @Test(arguments: [
        ("'Мой лист'!C", "Мой лист", 3), ("It's!C", "It's", 3), ("'It''s'!C", "It's", 3), ("a!b!XFD", "a!b", 16_384),
    ])
    func keys(text: String, sheet: String, column: Int) throws {
        #expect(try options("a", "b", "--key", text).keys == [.init(sheet: sheet, column: column)])
    }

    @Test(
        arguments: [
            ([], "cli.error.missingFile"), (["a"], "cli.compare.error.missingNew"),
            (["a", ""], "cli.compare.error.missingNew"),
            (["a", "b", "c"], "cli.error.extraArgument"), (["a", "b", "--key", "B"], "cli.compare.error.badKey"),
            (["a", "b", "--key", "S!"], "cli.compare.error.badKey"),
            (["a", "b", "--key", "S!B2"], "cli.compare.error.badKey"),
            (["a", "b", "--key", "S!XFE"], "cli.compare.error.badKey"),
            (["a", "b", "--key", "!B"], "cli.compare.error.badKey"),
            (["a", "b", "--key", "S!B", "--key", "s!C"], "cli.compare.error.keyTwice"),
            (["a", "b", "--format", "csv"], "cli.error.badFormat"),
            (["a", "b", "--accept", "x"], "cli.error.unknownOption"),
            (["a", "b", "--out"], "cli.error.missingValue"),
            (["a", "b", "--no-notes"], "cli.compare.error.notesWithoutOut"),
            (["a", "b", "--no-notes", "--report", "r.md"], "cli.compare.error.notesWithoutOut"),
        ] as [([String], String)])
    func usage(arguments: [String], key: String) {
        #expect(throws: UsageError.self) { try ArgumentParser.compare(arguments) }
        do { _ = try ArgumentParser.compare(arguments) } catch { #expect(error.key == key) }
    }

    @Test(arguments: ["ru", "en"])
    func help(language: String) async {
        let help = await CommandLineInterface.run(
            arguments: ["compare", "--help", "--lang", language], environment: [:])
        #expect(help.exitCode == 0 && text(help).contains("--key \""))
        #expect(text(help).split(separator: "\n").allSatisfy { $0.count <= 80 })
        let wrong = await CommandLineInterface.run(arguments: ["compare", "a", "--lang", language], environment: [:])
        #expect(wrong.exitCode == 64 && wrong.errors.count == 2 && wrong.errors[1] + "\n" == text(help))
        let general = await CommandLineInterface.run(arguments: ["--help", "--lang", language], environment: [:])
        #expect(text(general).contains("\n  compare <"))
    }
}

@Suite struct CompareCommandTests {
    @Test func theCodeTellsWhetherThereAreEdits() async throws {
        let changed = try await run([oldBook, newBook])
        #expect(changed.exitCode == 6 && changed.errors == [])
        #expect(text(changed).contains("| B2 | Изменено значение | 1 | 2 |  |"))
        #expect(text(changed).contains("Старая версия: pos\\_visible\\_kept.xlsx ("))
        #expect(try await run([oldBook, newBook], answer: .success(diff(nil))).exitCode == 0)
        #expect(try await run([oldBook, newBook], answer: .success(diff(.recalculated))).exitCode == 0)
        #expect(try await run([oldBook, newBook], answer: .success(diff(nil, [.sheetUnread]))).exitCode == 2)
        #expect(try await run([oldBook, newBook], answer: .success(diff(.value, [.sheetUnread]))).exitCode == 6)
    }

    @Test func jsonAndTheReportFile() async throws {
        let folder = try Folder()
        let outcome = try await run([oldBook, newBook, "--format", "json", "--report", folder.path("r.json")])
        #expect(outcome.exitCode == 6 && outcome.output.isEmpty && outcome.errors == [])
        #expect(folder.text("r.json").contains("\"containsWorkbookData\" : true"))
        let again = try await run([oldBook, newBook, "--report", folder.path("r.json")])
        #expect(again.exitCode == 73 && again.errors.first?.contains("--overwrite") == true)
        let replaced = try await run([oldBook, newBook, "--report", folder.path("r.json"), "--overwrite"])
        #expect(replaced.exitCode == 6 && folder.text("r.json").hasPrefix("# Сравнение"))
    }

    @Test func theOptionsReachTheComparison() async throws {
        let asked = Asked()
        _ = try await run([oldBook, newBook, "--formats", "--verbose"], asked: asked)
        #expect(asked.options.withLock { $0?.comparesFormats } == true)
        let lines = asked.lines.withLock { $0 }
        #expect(lines.filter { $0 == "xlopt: читаем старую версию" }.count == 1)
        #expect(lines.contains("xlopt: сравниваем") && lines.last?.hasPrefix("xlopt: готово за ") == true)
        // the key goes by the name of the sheet as the workbook spells it
        let old = await preflight(URL(filePath: oldBook), limits: ReadLimits(), log: SilentLog())
        guard case .value(let name)? = old.context?.sheets.entries.first?.name else {
            Issue.record("no sheet")
            return
        }
        _ = try await run([oldBook, newBook, "--key", name.value.uppercased() + "!C"], asked: asked)
        #expect(asked.options.withLock { $0?.keyColumns } == [name.value: 3])
        let unknown = try await run([oldBook, newBook, "--key", "Нет такого!C"])
        #expect(
            unknown.exitCode == 64
                && unknown.errors == ["xlopt: в старой версии нет листа «Нет такого», названного в --key"])
    }

    // MARK: the copy

    @Test func aCopyIsWrittenAndSaid() async throws {
        let folder = try Folder()
        let asked = Asked()
        let outcome = try await run([oldBook, newBook, "--out", folder.path("m.xlsx")], asked: asked)
        #expect(outcome.exitCode == 6 && folder.names == ["m.xlsx"])
        let lines = text(outcome).split(separator: "\n")
        #expect(lines.count == 3 && lines[0] == "Найдено 1 изменение: 1 ячейка")
        #expect(lines[1].hasPrefix("Не сравнивали: ") && lines[2] == "Копия с отметками: \(folder.path("m.xlsx"))")
        #expect(outcome.errors.count == 1 && outcome.errors[0].contains("из интернета"))
        #expect(outcome.outputErrors.count == 2)
        #expect(asked.sheet.withLock { $0?.intro.first } == "Сравнение двух версий книги")
        // a format was asked for, so the report goes out
        let report = try await run([oldBook, newBook, "--out", folder.path("n.xlsx"), "--format", "md"])
        #expect(text(report).hasPrefix("# Сравнение"))
        let both = try await run([oldBook, newBook, "--out", folder.path("p.xlsx"), "--report", folder.path("p.md")])
        #expect(both.exitCode == 6 && text(both).contains("Копия с отметками") && folder.text("p.md").hasPrefix("# "))
    }

    @Test func theNotesOfTheCopyAreSaid() async throws {
        let folder = try Folder()
        let asked = Asked()
        let arguments = [oldBook, newBook, "--overwrite", "--out", folder.path("m.xlsx")]
        let copy = CompareCommand.Copy(notes: 2, notesSkipped: 5)
        let outcome = try await run(arguments, copy: copy, asked: asked)
        #expect(
            text(outcome).split(separator: "\n").suffix(2) == [
                "Примечаний в ней: 2 – у изменённых ячеек и у добавленных или переставленных строк и столбцов; "
                    + "на группу соседних одинаковых изменений – одно",
                "У 5 изменений нет примечаний: они есть в списке на первом листе и выделены цветом.",
            ])
        #expect(asked.sheet.withLock { $0?.notes.map(\.text) } == ["Изменено значение\nБыло: 1\nСтало: 2"])
        let plain = try await run(arguments + ["--no-notes"], asked: asked)
        #expect(plain.exitCode == 6 && !text(plain).contains("римечани"))
        #expect(asked.sheet.withLock { $0?.notes } == [])
        #expect(asked.sheet.withLock { $0?.intro.contains { $0.contains("Рецензирование") } } == false)
    }

    @Test(arguments: [nil, CellDiff.Kind.recalculated])
    func noEditsNoCopy(kind: CellDiff.Kind?) async throws {
        let folder = try Folder()
        let outcome = try await run([oldBook, newBook, "--out", folder.path("m.xlsx")], answer: .success(diff(kind)))
        #expect(outcome.exitCode == 0 && folder.names == [])
        #expect(outcome.errors == ["xlopt: правок нет, поэтому копия с отметками не записана"])
        #expect(text(outcome).hasPrefix("# "))
    }

    @Test func noneOfTheTwoWorkbooksIsATarget() async throws {
        let folder = try Folder()
        let (old, new) = (try folder.copy(oldBook, "old.xlsx"), try folder.copy(newBook, "new.xlsx"))
        try FileManager.default.linkItem(atPath: old, toPath: folder.path("link.xlsx"))
        let bytes = [folder.text("old.xlsx"), folder.text("new.xlsx")]
        for target in [old, new, folder.path("link.xlsx")] {
            for option in ["--out", "--report"] {
                for overwrite in [[], ["--overwrite"]] {
                    let outcome = try await run([old, new, option, target] + overwrite)
                    #expect(outcome.exitCode == 73)
                    #expect(
                        outcome.errors.count == 1 && outcome.errors[0].hasPrefix("xlopt: \(option) указывает на од"))
                    #expect(outcome.errors[0].hasSuffix("они не изменяются"))
                }
            }
        }
        #expect(bytes == [folder.text("old.xlsx"), folder.text("new.xlsx")])
        let same = try await run([old, new, "--out", folder.path("m.xlsx"), "--report", folder.path("m.xlsx")])
        #expect(same.exitCode == 73 && same.errors == ["xlopt: --report указывает на книгу, которую пишет --out"])
        #expect(folder.names == ["link.xlsx", "new.xlsx", "old.xlsx"])
    }

    @Test func badTargets() async throws {
        let folder = try Folder()
        let wrong = try await run([oldBook, newBook, "--out", folder.path("m.xlsm")])
        #expect(wrong.exitCode == 73 && wrong.errors.first?.contains("оканчиваться на .xlsx, как новая версия") == true)
        #expect(try await run([oldBook, newBook, "--out", folder.path("no/m.xlsx")]).exitCode == 73)
        #expect(try await run([oldBook, newBook, "--out", folder.url.path]).exitCode == 73)
        #expect(folder.names == [])
    }

    @Test(arguments: [
        (ExecutionError.sourceNotWritable, 73, "сделать нельзя: такие книги программа только читает"),
        (.blocked([.brokenRelationship]), 73, "сделать нельзя: "), (.targetExists, 73, "--overwrite"),
        (.targetIsSource, 73, "они не изменяются"), (.diskFull(needed: 2_000, available: -1), 73, "нужно 2,0"),
        (.sourcePartUnreadable(.contentTypes), 73, "сделать нельзя: эту книгу нельзя безопасно изменить."),
        (.io(errno: 5), 73, "ошибка диска 5"), (.sourceChanged, 70, "изменилась во время сравнения"),
        (.unwritable(reason: "секрет"), 70, "Это ошибка SheetSlim"), (.cancelled, 130, "прервано, файл не записан"),
    ])
    func aFailedCopy(error: ExecutionError, code: Int32, words: String) async throws {
        let folder = try Folder()
        let outcome = try await run([oldBook, newBook, "--out", folder.path("m.xlsx")], writing: error)
        #expect(outcome.exitCode == code && outcome.errors.first?.contains(words) == true, "\(outcome.errors)")
        #expect(!outcome.errors.contains { $0.contains("секрет") || $0.contains("cli.") })
        #expect(folder.names == [] && outcome.output.isEmpty)
    }

    @Test func aBookThatCannotBeMarkedIsRefusedBeforeTheWork() async throws {
        let folder = try Folder()
        let asked = Asked()
        let arguments = [oldBook, newBook, "--out", folder.path("m.xlsx")]
        let outcome = try await run(arguments, blocker: .blocked([.brokenRelationship]), asked: asked)
        #expect(outcome.exitCode == 73 && asked.options.withLock { $0 } == nil)
        #expect(outcome.errors.first?.hasSuffix("Без --out изменения будут в отчёте") == true)
        #expect(try await run([oldBook, newBook], blocker: .sourceNotWritable).exitCode == 6)
    }

    /// What is unusual in the book itself is not called an error of the program.
    @Test(arguments: [
        "A-02/neg_vba_not_cfb.xlsm", "RANGE-001/neg_styles_utf16.xlsx", "RANGE-003-unreadable/styles_dxfs_twice.xlsx",
        "REPAIR-001/neg_links_other_namespace.xlsx",
    ])
    func anUnusualBookIsNotAnErrorOfTheProgram(name: String) async throws {
        let folder = try Folder()
        let target = folder.path("m." + URL(filePath: name).pathExtension)
        guard case .run(let options) = try ArgumentParser.compare([oldBook, fixture(name), "--out", target]) else {
            return
        }
        let outcome = await CompareCommand(options: options, messages: Messages(.ru), diagnostics: { _ in }).run()
        #expect(outcome.exitCode == 73 && folder.names == [], "\(outcome.errors)")
        #expect(outcome.errors.first?.contains("эту книгу нельзя безопасно изменить. Без --out") == true)
    }

    @Test func theSignatureOfACopyIsSaidToBeVoid() async throws {
        let folder = try Folder()
        let signed = fixture("A-01/pos_signed.xlsx")
        let outcome = try await run([oldBook, signed, "--out", folder.path("m.xlsx")])
        #expect(outcome.exitCode == 6 && outcome.errors.first?.contains("подпись недействительна") == true)
        // no copy, no word about it
        #expect(try await run([oldBook, signed]).errors == [])
    }

    @Test func anotherDateSystemIsAnEdit() async throws {
        let dates = BookDiff(
            sheets: [], objects: [ObjectChange(object: .dateSystem, kind: .changed)], cautions: [.dateSystems])
        #expect(try await run([oldBook, newBook], answer: .success(dates)).exitCode == 6)
    }

    @Test func theCopyIsSaidWhenTheReportIsLost() async throws {
        let folder = try Folder()
        // the folder goes while the copy is written
        try FileManager.default.createDirectory(atPath: folder.path("sub"), withIntermediateDirectories: true)
        guard
            case .run(let options) = try ArgumentParser.compare([
                oldBook, newBook, "--out", folder.path("m.xlsx"), "--report", folder.path("sub/r.md"),
            ])
        else { return }
        var command = CompareCommand(options: options, messages: Messages(.ru), diagnostics: { _ in })
        command.compare = { _, _, _, _ async throws(BookCompareError) in diff(.value) }
        command.blocker = { _ in nil }
        let sub = folder.path("sub")
        command.write = { _, _, _, _, _, _ async throws(ExecutionError) in
            try? FileManager.default.removeItem(atPath: sub)
            return .init()
        }
        let outcome = await command.run()
        #expect(outcome.exitCode == 74 && outcome.errors.last == "xlopt: копия записана: \(folder.path("m.xlsx"))")
    }

    // MARK: refusals

    @Test func aBookThatCannotBeComparedIsNamedWithAdvice() async throws {
        let folder = try Folder()
        let binary = try #require(
            try FileManager.default.contentsOfDirectory(atPath: fixture("PKG-003")).first { $0.hasSuffix(".xlsb") })
        try Data("not a book".utf8).write(to: folder.url.appending(path: "text.xlsx"))
        let outcome = try await run([fixture("PKG-003/\(binary)"), folder.path("text.xlsx")])
        #expect(outcome.exitCode == 2 && outcome.errors.count == 2)
        #expect(
            outcome.errors[0].hasPrefix("xlopt: старая версия – книга .xlsb") && outcome.errors[0].contains("как .xlsx")
        )
        #expect(outcome.errors[1].hasPrefix("xlopt: новая версия "))
        let missing = try await run([oldBook, folder.path("no.xlsx")], language: .en)
        #expect(missing.exitCode == 2 && missing.errors.first?.contains("the new version cannot be opened") == true)
        #expect(try await run([oldBook, oldBook]).exitCode == 64)
    }

    @Test(arguments: [
        (BookCompareError.unreadable(.old), 2, "старая версия не прочиталась до конца"),
        (.tooLarge(.new), 2, "новая версия слишком велика"), (.unsupported(.new), 2, "новая версия не сравнивается"),
        (.cancelled, 130, "прервано, отчёт не создан"),
    ])
    func aFailedComparison(error: BookCompareError, code: Int32, words: String) async throws {
        let outcome = try await run([oldBook, newBook], answer: .failure(error))
        #expect(outcome.exitCode == code && outcome.errors.count == 1 && outcome.errors[0].contains(words))
        #expect(outcome.output.isEmpty)
    }

    /// Cancelled while the copy is written: what is there stays, and so does the report.
    @Test func aSignalAfterTheCopyDoesNotLoseTheReport() async throws {
        let folder = try Folder()
        guard
            case .run(let options) = try ArgumentParser.compare([
                oldBook, newBook, "--out", folder.path("m.xlsx"), "--report", folder.path("r.md"),
            ])
        else { return }
        var command = CompareCommand(options: options, messages: Messages(.ru), diagnostics: { _ in })
        command.compare = { _, _, _, _ async throws(BookCompareError) in diff(.value) }
        command.blocker = { _ in nil }
        command.write = { _, _, _, _, _, _ async throws(ExecutionError) in
            withUnsafeCurrentTask { $0?.cancel() }
            return .init()
        }
        let work = command
        let outcome = await Task { await work.run() }.value
        #expect(outcome.exitCode == 6 && folder.names == ["r.md"])
    }
}

private struct SilentLog: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}
