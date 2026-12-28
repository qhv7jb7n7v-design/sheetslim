import Foundation
import Testing

@testable import XLReport

/// Tools/strings.py on a small tree of its own: it takes the root from the place of the script.
private struct Tree {
    let root: URL

    init(ui: [String] = ["ui.a.open"], other: [String] = ["md.title"], infoPlist: String? = nil) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "strings-\(UUID().uuidString)")
        for directory in ["Tools", "Localization", "App/Sources"] {
            try FileManager.default.createDirectory(
                at: root.appending(path: directory), withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(
            at: Self.repository.appending(path: "Tools/strings.py"), to: root.appending(path: "Tools/strings.py"))
        try write(Self.catalog(ui), to: "Localization/App-Test.xcstrings")
        try write(Self.catalog(other), to: "Localization/Report.xcstrings")
        try write(infoPlist ?? Self.catalog(["CFBundleDisplayName"]), to: "App/Sources/InfoPlist.xcstrings")
    }

    static func record(_ key: String, languages: [String] = ["en", "ru"], state: String = "translated") -> String {
        let units = languages.map { #""\#($0)": {"stringUnit": {"state": "\#(state)", "value": "x"}}"# }
        return #""\#(key)": {"localizations": {\#(units.joined(separator: ", "))}}"#
    }

    static func document(_ records: [String]) -> String {
        #"{"sourceLanguage": "en", "strings": {\#(records.joined(separator: ", "))}}"#
    }

    static func catalog(_ keys: [String]) -> String {
        document(keys.map { record($0) })
    }

    func write(_ text: String, to path: String) throws {
        try Data(text.utf8).write(to: root.appending(path: path))
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    func run(_ command: String) throws -> (status: Int32, errors: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["python3", "-I", root.appending(path: "Tools/strings.py").path, command]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let data = try errors.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

extension Tree {
    static let repository = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// With all catalogs of the repository; `change` edits the strings of one of them.
    init(
        changing catalog: String, _ change: (inout [String: [String: Any]]) throws -> Void = { _ in }
    ) throws {
        try self.init()
        let folder = root.appending(path: "Localization")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.copyItem(at: Self.repository.appending(path: "Localization"), to: folder)
        let file = folder.appending(path: catalog)
        var document = try #require(
            try JSONSerialization.jsonObject(with: try Data(contentsOf: file)) as? [String: Any])
        var strings = try #require(document["strings"] as? [String: [String: Any]])
        try change(&strings)
        document["strings"] = strings
        try JSONSerialization.data(withJSONObject: document).write(to: file)
    }

    static func words(_ text: String, comment: String? = nil) -> [String: Any] {
        let unit = ["stringUnit": ["state": "translated", "value": text]]
        var record: [String: Any] = ["localizations": ["en": unit, "ru": unit]]
        record["comment"] = comment
        return record
    }
}

/// `check` must fail with a word about the cause.
private func expectFailure(_ tree: Tree, _ cause: String) throws {
    defer { tree.remove() }
    let result = try tree.run("check")
    #expect(result.status == 1)
    #expect(result.errors.contains(cause), "\(result.errors)")
}

@Suite struct StringsToolTests {
    @Test func generatedFilesPassTheCheckUntilACatalogChanges() throws {
        let tree = try Tree(ui: ["ui.a.open", "ui.default", "ui.weightMap.part"])
        defer { tree.remove() }
        #expect(try tree.run("generate").status == 0)
        #expect(try tree.run("check").status == 0)

        let keys = try tree.read("Sources/XLApp/Generated/UIKey.swift")
        #expect(keys.contains(#"case aOpen = "ui.a.open""#))
        #expect(keys.contains(#"case `default` = "ui.default""#))
        #expect(keys.contains(#"case weightMapPart = "ui.weightMap.part""#))
        #expect(!keys.contains("md.title"))

        try tree.write(Tree.catalog(["ui.a.close"]), to: "Localization/App-Test.xcstrings")
        let stale = try tree.run("check")
        #expect(stale.status == 1)
        #expect(stale.errors.contains("Strings.swift, UIKey.swift is stale"), "\(stale.errors)")
    }

    @Test func aKeyInTwoCatalogsFails() throws {
        try expectFailure(try Tree(ui: ["ui.a.open", "md.title"]), "md.title: the key is in two catalogs")
    }

    @Test func aKeyWrittenTwiceInOneCatalogFails() throws {
        let tree = try Tree()
        try tree.write(
            Tree.document([Tree.record("ui.a.open"), Tree.record("ui.a.open")]),
            to: "Localization/App-Test.xcstrings")
        try expectFailure(tree, "'ui.a.open' is written twice")
    }

    @Test(
        arguments: [
            (Tree.record("CFBundleDisplayName", languages: ["en"]), "needs exactly"),
            (Tree.record("CFBundleDisplayName", state: "new"), "state is not 'translated'"),
        ])
    func anUntranslatedInfoPlistFails(record: String, cause: String) throws {
        try expectFailure(try Tree(infoPlist: Tree.document([record])), cause)
    }

    @Test(
        arguments: [
            (["ui.a.bC", "ui.a.b.c"], "both give the case aBC"),
            (["ui.a-b"], "a UI key is"),
            (["md.other"], "UIKey would have no cases"),
        ])
    func keysThatMakeNoEnumFail(ui: [String], cause: String) throws {
        try expectFailure(try Tree(ui: ui), cause)
    }
}

/// The words of the pane in Excel (designs 9.1 and 9.2): `Panel.xcstrings` and `Report-Panel.xcstrings`.
@Suite struct PanelStringsTests {
    @Test func theWordsOfThePaneStayOutOfTheTablesOfTheApp() throws {
        let tree = try Tree(changing: "Panel.xcstrings")
        defer { tree.remove() }
        #expect(try tree.run("generate").status == 0)
        for path in ["Sources/XLReport/Generated/Strings.swift", "Sources/XLApp/Generated/UIKey.swift"] {
            let table = try tree.read(path)
            #expect(!table.contains(#""panel."#))
            #expect(try String(contentsOf: Tree.repository.appending(path: path), encoding: .utf8) == table)
        }
        let core = try tree.read("Sources/XLReport/Generated/PanelStrings.swift")
        #expect(core.contains(#""panel.heal": .text("Вылечить"),"#))
        #expect(core.contains(#""panel.problem.A-02.hiddenSheets.title": .text("Скрытые листы"),"#))

        // the page gets names instead of numbers, the words of the app it uses, and nothing the core says itself
        let page = try tree.read("Addin/src/pane/strings.js")
        #expect(page.contains(#""panel.problems.more": "Ещё мест: {count}","#))
        #expect(
            page.contains(#""ui.simple.cleaned.spoken": "{name}: было {before}, стало {after}, убрано {removed}","#))
        #expect(page.contains(#""panel.healing.time": Object.freeze({by: "seconds", one: "Книга на {size}"#))
        #expect(!page.contains("panel.problem.") && !page.contains("%1$"))
    }

    @Test(
        arguments: [
            ("Panel.xcstrings", "panel.opening.names"), ("Panel.xcstrings", "panel.keys.undo.other"),
            ("Panel.xcstrings", "panel.no.memory.title"), ("Report-Panel.xcstrings", "panel.refused.stylesInUse"),
            ("Report-Panel.xcstrings", "panel.problem.A-08.brokenReferences.title"),
            ("Report-Panel.xcstrings", "panel.problem.F-02.crcMismatch.advice"),
            ("Report-Panel.xcstrings", "panel.problem.A-02.sheetPartMissing.titleMinor"),
            ("Report-Panel.xcstrings", "panel.problem.A-09.emptyName.adviceNames"),
            ("Report-Panel.xcstrings", "panel.unchecked.A-08.partUnreadable"),
            ("Report-Panel.xcstrings", "panel.unchecked.module.A-08"),
            ("Report-Panel.xcstrings", "panel.rejected.encrypted"),
            ("Report-Panel.xcstrings", "panel.difference.rowHeight"),
        ])
    func aCodeWithoutWordsFails(catalog: String, key: String) throws {
        try expectFailure(try Tree(changing: catalog) { #expect($0.removeValue(forKey: key) != nil) }, key)
    }

    @Test(
        arguments: [
            ("finding.A-08.somethingNew", "panel.problem.A-08.somethingNew.title"),
            ("finding.A-08.newPartUnreadable", "panel.unchecked.A-08.newPartUnreadable"),
            ("finding.A-99.limitExceeded", "panel.unchecked.module.A-99"),
            ("problem.A-08.somethingNew.why", "panel.problem.A-08.somethingNew.title"),
            ("md.rejection.somethingNew", "panel.rejected.somethingNew"),
        ])
    func aNewCodeOfTheCoreNeedsWordsForThePane(key: String, missing: String) throws {
        try expectFailure(try Tree(changing: "Report.xcstrings") { $0[key] = Tree.words("x") }, missing)
    }

    @Test(
        arguments: [
            ("Panel.xcstrings", "panel.heal", "<b>x</b>", nil, "plain text"),
            ("Panel.xcstrings", "panel.heal", "press Ctrl+Z", nil, "one system only"),
            ("Panel.xcstrings", "panel.problems.more", "x: %1$lld", nil, "the comment must name each argument"),
            ("Panel.xcstrings", "panel.problems.more", "x: %1$lld", "Arguments: a, b", "the comment must name each"),
            ("Panel.xcstrings", "ui.somethingNew", "x", nil, "a key of the pane begins with"),
            ("Report-Panel.xcstrings", "panel.heal", "x", nil, "the key is in two catalogs"),
            ("Report-Panel.xcstrings", "panel.unchecked.A-08.gone", "x", nil, "words for codes nobody knows"),
            (
                "Report-Panel.xcstrings", "panel.problem.A-08.lostLinks.advice", "Open the workbook in Excel", nil,
                "speak of a file on a disk"
            ),
        ] as [(String, String, String, String?, String)])
    func wordsThePaneCannotShowFail(
        catalog: String, key: String, text: String, comment: String?, cause: String
    ) throws {
        try expectFailure(
            try Tree(changing: catalog) { $0[key] = Tree.words(text, comment: comment) }, cause)
    }

    /// The script reads the codes from the catalogs; here they come from the core itself.
    @Test func everyProblemOfTheCoreHasATitleWithoutAddresses() {
        for table in [GeneratedPanelStrings.en, GeneratedPanelStrings.ru] {
            for kind in ProblemCatalog.kinds {
                let key = "panel.problem.\(kind.code.rawValue).title"
                guard case .text(let title)? = table[key] else {
                    Issue.record("no text: \(key)")
                    continue
                }
                #expect(!title.contains("%"), "\(key)")
            }
        }
    }

    /// Without Node there is nobody to ask; the pane has tests of its own in CI.
    @Test(.enabled(if: Self.hasNode))
    func thePageWritesNumbersAsTheAppDoes() throws {
        let script = Tree.repository.appending(path: "Addin/src/pane/strings.js").absoluteString
        let numbers: [Int64] = [0, 1, 2, 5, 11, 12, 21, 22, 111, 999, 1_000, 18_400, 1_253_000]
        let program = """
            import { wording } from '\(script)';
            for (const language of ['en', 'ru']) {
              const { text, number, size } = wording(language);
              for (const n of \(numbers)) console.log(number(n));
              for (const n of [999, 3100000, 999950, 34600000]) console.log(size(n));
              for (const n of [1, 40]) console.log(text('panel.healing.time', { size: size(20e6), seconds: n }));
              for (const values of [{}, { count: 1, more: 2 }, { count: 1.5 }]) {
                try { text('panel.problems.more', values); console.log('no error'); } catch { console.log('error'); }
              }
            }
            """
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["node", "--input-type=module", "-e", program]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let expected = [ReportLanguage.en, .ru].flatMap { language in
            let localizer = Localizer(language: language)
            let times =
                language == .en
                ? [
                    "Cleaning up a 20 MB workbook may take 1 second or longer.",
                    "Cleaning up a 20 MB workbook may take 40 seconds or longer.",
                ]
                : [
                    "Книга на 20 МБ может лечиться 1 секунду и дольше.",
                    "Книга на 20 МБ может лечиться 40 секунд и дольше.",
                ]
            return numbers.map(localizer.integer)
                + [999, 3_100_000, 999_950, 34_600_000].map {
                    // a whole number of units loses its zero on the page
                    localizer.byteCount($0).replacing(".0", with: "").replacing(",0", with: "")
                } + times.map { $0.replacing("20 ", with: "20\u{A0}") } + ["error", "error", "error"]
        }
        #expect(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init) == expected)
    }

    private static let hasNode: Bool = {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["node", "--version"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }()
}
