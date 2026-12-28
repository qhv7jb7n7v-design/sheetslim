import Foundation
import Testing
import XLPackage

@testable import XLCore

/// Two exports of Excel for Mac (Tests/Fixtures/heal), as parts a test may damage. Only the folder of the file and the
/// name of its last author are not the ones Excel wrote.
struct HealPair {
    var before: [String: String]
    var after: [String: String]
    /// Parts that are no text.
    var oldBytes: [String: [UInt8]]
    var newBytes: [String: [UInt8]]
    var ticked = HealRemoval()

    init(_ before: String, _ after: String, _ type: String = "xlsx") async throws {
        (self.before, oldBytes) = try await Self.parts(Fixtures.url("heal/\(before).\(type)"))
        (self.after, newBytes) = try await Self.parts(Fixtures.url("heal/\(after).\(type)"))
    }

    /// The healed pair without what the probe of the experiment got wrong itself: the cells it cleared had a white fill,
    /// and it wrote another range into the rule. Everything ticked is gone, nothing else is different.
    static func healthy() async throws -> HealPair {
        var pair = try await HealPair("small-0", "small-healed")
        pair.ticked = pair.allTicked
        pair.old(
            "xl/styles.xml", #"<xf numFmtId="0" fontId="0" fillId="3" borderId="0" xfId="0" applyFill="1"/>"#,
            #"<xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>"#)
        pair.new(sheet, #"sqref="A2:A200""#, #"sqref="A2:A31""#)
        return pair
    }

    static let sheet = "xl/worksheets/sheet1.xml"

    /// What the experiment took out.
    var allTicked: HealRemoval {
        let titles = ["Данные", "Настройки"]
        let names = tags("definedName", before["xl/workbook.xml"] ?? "")
        let styles = tags("cellStyle", before["xl/styles.xml"] ?? "")
        return HealRemoval(
            names: names.compactMap { tag in
                guard let name = value("name", tag),
                    ["битое_", "лишнее_", "old.name"].contains(where: name.hasPrefix)
                else { return nil }
                return .init(name, sheet: value("localSheetId", tag).flatMap { Int($0) }.map { titles[$0] })
            },
            styles: styles.compactMap { value("name", $0) }.filter { $0.hasPrefix("Старый стиль") },
            rows: [.init(sheet: titles[0], first: 201, last: 500)])
    }

    private func tags(_ name: String, _ text: String) -> [String] {
        text.components(separatedBy: "<\(name) ").dropFirst().map { String($0.prefix { $0 != ">" }) }
    }

    private func value(_ attribute: String, _ tag: String) -> String? {
        guard let start = tag.range(of: attribute + "=\"") else { return nil }
        return String(tag[start.upperBound...].prefix { $0 != "\"" })
    }

    // MARK: damage

    mutating func old(_ part: String, _ text: String, _ other: String, _ at: SourceLocation = #_sourceLocation) {
        #expect(before[part]?.contains(text) == true, "nothing to replace", sourceLocation: at)
        if let range = before[part]?.range(of: text) { before[part]?.replaceSubrange(range, with: other) }
    }

    mutating func new(_ part: String, _ text: String, _ other: String, _ at: SourceLocation = #_sourceLocation) {
        #expect(after[part]?.contains(text) == true, "nothing to replace", sourceLocation: at)
        if let range = after[part]?.range(of: text) { after[part]?.replaceSubrange(range, with: other) }
    }

    mutating func both(_ part: String, _ text: String, _ other: String, _ at: SourceLocation = #_sourceLocation) {
        old(part, text, other, at)
        new(part, text, other, at)
    }

    /// A part of both, with its content type.
    mutating func add(_ part: String, _ text: String, type: String = "application/xml", from owner: String? = nil) {
        for path in [\HealPair.before, \.after] {
            self[keyPath: path][part] = text
            let types = "[Content_Types].xml"
            self[keyPath: path][types] = self[keyPath: path][types]?.replacing(
                "</Types>", with: #"<Override PartName="/\#(part)" ContentType="\#(type)"/></Types>"#)
        }
    }

    // MARK: comparison

    func report(ownAddIns: Set<String> = probes) async throws -> HealReport {
        let (old, new) = try files()
        defer {
            for url in [old, new] { try? FileManager.default.removeItem(at: url) }
        }
        return try await Self.compare(old, new, ticked, ownAddIns: ownAddIns)
    }

    func files() throws -> (old: URL, new: URL) { (try file(before, oldBytes), try file(after, newBytes)) }

    /// `Id` of the add-ins of the two probes: in these files it was theirs that Excel wrote down.
    static let probes: Set<String> = ["9a5b7c24-e2b4-48c1-86ff-d65e9b9cdbb1", "a8192eec-43ba-4b66-81c3-46849973b803"]

    static func compare(
        _ before: URL, _ after: URL, _ ticked: HealRemoval, limits: ReadLimits = ReadLimits(),
        ownAddIns: Set<String> = probes
    ) async throws -> HealReport {
        try await HealCheck.compare(
            before: preflight(before, limits: limits, log: QuietLog()),
            after: preflight(after, limits: limits, log: QuietLog()), ticked: ticked, ownAddIns: ownAddIns)
    }

    private func file(_ parts: [String: String], _ bytes: [String: [UInt8]]) throws -> URL {
        // `[Content_Types].xml` goes first, as in every package
        let sorted = parts.sorted { ($0.key.first == "[" ? 0 : 1, $0.key) < ($1.key.first == "[" ? 0 : 1, $1.key) }
        let url = FileManager.default.temporaryDirectory.appending(path: "heal-\(UUID().uuidString).xlsx")
        let binary = bytes.sorted { $0.key < $1.key }.map { name, bytes in
            var part = PackagePart(name, "")
            part.data = bytes
            return part
        }
        try Data(zip(sorted.map { PackagePart($0.key, $0.value) } + binary)).write(to: url)
        return url
    }

    private static func parts(_ url: URL) async throws -> (texts: [String: String], bytes: [String: [UInt8]]) {
        let package = try #require(await preflight(url, limits: ReadLimits(), log: QuietLog()).package as? ZipPackage)
        var parts: [String: String] = [:]
        var others: [String: [UInt8]] = [:]
        for part in package.index.parts {
            var name = part.rawValue
            if name.hasPrefix("/") { name.removeFirst() }
            let bytes = try package.stream(part).readAll(maxBytes: 4 << 20)
            if let text = String(validating: bytes, as: UTF8.self) {
                parts[name] = text
            } else {
                others[name] = Array(bytes)
            }
        }
        return (parts, others)
    }
}

extension HealReport {
    /// `kind place name`, for a glance.
    var lines: [String] {
        differences.map { ([$0.kind.rawValue] + [$0.place, $0.name].compactMap { $0 }).joined(separator: " ") }
    }
}
