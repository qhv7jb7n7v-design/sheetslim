import XLCore
import XLPackage
import XLReport

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// `/in/request.json`. Written by the pane, so what is wrong with it is a fault of ours and not an answer.
struct Request: Decodable {
    enum Want {
        case panel(ReportLanguage, ending: String?)
        case check(ReportLanguage, HealTasks)
        /// For CI: `xlopt analyze --format json`, with a key so that two of them can be compared.
        case report(key: [UInt8], ending: String?)
    }

    static let schema = 1
    /// Longer than the longest list the pane may be given (`PanelLimits`).
    static let longest: Int64 = 64 << 20

    let want: Want

    private enum Key: String, CodingKey { case schema, want, language, `extension`, tasks, key }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        guard try fields.decode(Int.self, forKey: .schema) == Self.schema else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: fields, debugDescription: "another schema")
        }
        func language() throws -> ReportLanguage {
            guard let language = ReportLanguage(rawValue: try fields.decode(String.self, forKey: .language)) else {
                throw DecodingError.dataCorruptedError(forKey: .language, in: fields, debugDescription: "unknown")
            }
            return language
        }
        func ending() throws -> String? {
            guard let ending = try fields.decodeIfPresent(String.self, forKey: .extension) else { return nil }
            guard (1...10).contains(ending.utf8.count), ending.utf8.allSatisfy(Self.isLetterOrDigit) else {
                throw DecodingError.dataCorruptedError(forKey: .extension, in: fields, debugDescription: "no extension")
            }
            return ending
        }
        switch try fields.decode(String.self, forKey: .want) {
        case "panel": want = .panel(try language(), ending: try ending())
        case "check": want = .check(try language(), try fields.decode(HealTasks.self, forKey: .tasks))
        case "report":
            let digits = Array(try fields.decode(String.self, forKey: .key))
            let key = stride(from: 0, to: digits.count - 1, by: 2).compactMap {
                UInt8(String(digits[$0...($0 + 1)]), radix: 16)
            }
            guard digits.count == 64, key.count == 32 else {
                throw DecodingError.dataCorruptedError(forKey: .key, in: fields, debugDescription: "no key")
            }
            want = .report(key: key, ending: try ending())
        default: throw DecodingError.dataCorruptedError(forKey: .want, in: fields, debugDescription: "unknown")
        }
    }

    static func read(_ file: URL) throws(PaneCoreMain.Failure) -> Request {
        do {
            let file = try ReadOnlyFile(url: file)
            guard file.size <= longest else { throw PaneCoreMain.Failure.request }
            var data = Data()
            try file.forEachChunk { data.append(contentsOf: $0) }
            return try JSONDecoder().decode(Request.self, from: data)
        } catch {
            PaneCoreMain.log("no request: \(type(of: error))")
            throw .request
        }
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
        default: false
        }
    }
}
