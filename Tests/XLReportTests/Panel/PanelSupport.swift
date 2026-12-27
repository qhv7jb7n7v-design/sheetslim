import Foundation
import Testing

@testable import XLCore
@testable import XLModules
@testable import XLReport

/// A workbook read as the pane reads it.
struct PanelBook {
    let url: URL
    let result: AnalysisResult
    let source: PreflightResult
    let proposal: PlanProposal

    init(_ url: URL, analyzers: [any Analyzer] = ModuleCatalog.release01) async throws {
        self.url = url
        result = try await AnalysisRunner(analyzers: analyzers, limits: ReadLimits(), log: QuietLog()).run(url)
        source = try #require(result.preflight)
        proposal = await OptimizationSession(
            preflight: source, optimizers: ModuleCatalog.optimizers05, sourceURL: url
        ).proposals()
    }

    init(_ fixture: String) async throws { try await self.init(Fixtures.url(fixture)) }

    func report(_ language: ReportLanguage = .ru) async throws -> PanelReport {
        guard source.context != nil else { return try await PanelReport.make(result, file: url, language: language) }
        return try await PanelReport.make(result, source, proposal, language: language)
    }

    /// Everything selected of `ids`, as a write would do it and as the pane would be told.
    func list(_ ids: Set<String>) async throws -> HealList {
        let offered = proposal.opportunities.filter {
            PanelLists.Line.allCases.flatMap(\.operations).contains($0.id.rawValue)
        }
        let plan = try Planner(policy: source.policy, opportunities: offered)
            .plan(selection: Set(offered.map(\.id).filter { ids.contains($0.rawValue) }))
        return try await HealList.read(plan, from: source)
    }
}

/// A fixture with other text in its parts.
func edited(_ fixture: String, _ edit: (inout [String: String]) -> Void) async throws -> URL {
    let source = Fixtures.url(fixture)
    let package = try #require(
        await preflight(source, limits: ReadLimits(), log: QuietLog()).package as? ZipPackage)
    var texts: [String: String] = [:]
    var bytes: [String: [UInt8]] = [:]
    for part in package.index.parts {
        let data = Array(try package.stream(part).readAll(maxBytes: 4 << 20))
        let name = String(part.rawValue.drop { $0 == "/" })
        bytes[name] = data
        if let text = String(bytes: data, encoding: .utf8) { texts[name] = text }
    }
    let old = texts
    edit(&texts)
    #expect(texts != old, "nothing was replaced")
    for (name, text) in texts { bytes[name] = Array(text.utf8) }
    let url = FileManager.default.temporaryDirectory.appending(path: "panel-\(UUID().uuidString).xlsx")
    // `[Content_Types].xml` goes first, as in every package
    try Data(stored(bytes.sorted { ($0.key.first == "[" ? 0 : 1, $0.key) < ($1.key.first == "[" ? 0 : 1, $1.key) }))
        .write(to: url)
    return url
}

private func stored(_ parts: [(key: String, value: [UInt8])]) -> [UInt8] {
    func little(_ value: Int, _ width: Int) -> [UInt8] {
        (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
    func crc(_ bytes: [UInt8]) -> Int {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
        return Int(~crc)
    }
    var out: [UInt8] = []
    var central: [UInt8] = []
    for part in parts {
        let name = Array(part.key.utf8)
        let fields =
            little(20, 2) + little(0, 8) + little(crc(part.value), 4) + little(part.value.count, 4)
            + little(part.value.count, 4) + little(name.count, 2) + little(0, 2)
        central += little(0x0201_4b50, 4) + little(20, 2) + fields + little(0, 10) + little(out.count, 4) + name
        out += little(0x0403_4b50, 4) + fields + name + part.value
    }
    let offset = out.count
    out += central + little(0x0605_4b50, 4) + little(0, 4) + little(parts.count, 2) + little(parts.count, 2)
    return out + little(central.count, 4) + little(offset, 4) + little(0, 2)
}

/// As the module writes it, for people to read.
func panelJSON(_ report: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(report), as: UTF8.self) + "\n"
}

extension PanelReport {
    /// Our own words: everything a person reads that is not a name out of the workbook.
    var words: [String] {
        [health.title, health.text] + onlyApp + unchecked
            + problems.flatMap { [$0.title, $0.why, $0.advice] }.compactMap(\.self)
            + treatments.flatMap { [$0.title] + $0.warnings }
    }
}

/// Words of ours must not show the inside: keys, codes, parts, and in Russian no English but names of products.
func expectClean(
    _ words: [String], _ language: ReportLanguage, _ comment: String, _ at: SourceLocation = #_sourceLocation
) {
    let known: Set<String> = [
        "Excel", "SheetSlim", "ActiveX", "Power", "Query", "Google", "xlsx", "xlsm", "xls", "xlsb", "VBA", "INDIRECT",
        "REF", "NAME", "N", "A", "DIV", "Mac", "Finder", "Apple", "Ctrl", "F", "EVALUATE", "CELL",
        "T", "Table", "B",
    ]
    for word in words {
        #expect(!word.isEmpty, "\(comment)", sourceLocation: at)
        #expect(
            word.firstMatch(of: /panel\.|problem\.|finding\.|\/xl\/|\.xml|\b[A-Z]+-\d{2,3}\b|%\d/) == nil,
            "\(comment): \(word)", sourceLocation: at)
        guard language == .ru else { continue }
        for latin in word.matches(of: /[A-Za-z]+/) where !known.contains(String(latin.output)) {
            Issue.record("\(comment): «\(latin.output)» in «\(word)»", sourceLocation: at)
        }
    }
}
