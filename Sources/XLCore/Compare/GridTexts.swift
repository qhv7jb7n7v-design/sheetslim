import XLPackage

/// Why reading stops. Everything but a broken part is about the whole book.
enum GridStop: Error, Equatable {
    case cancelled
    case tooLarge
    case broken
}

/// The way of one book into the pool, with an end to how much it may bring: a small file can unpack to very much text.
final class GridTexts {
    static let maxBytes = 1 << 30
    /// Of the formulas written anew for the cells of shared ones, known texts or not: one long formula over many
    /// cells is small in a file and hours of work.
    static let maxWritten = 2 << 30

    let pool: ComparePool
    private(set) var isFull = false
    private var left: Int
    private var leftToWrite: Int

    init(_ pool: ComparePool, maxBytes: Int = GridTexts.maxBytes, maxWritten: Int = GridTexts.maxWritten) {
        self.pool = pool
        left = maxBytes
        leftToWrite = maxWritten
    }

    func writtenNumber(_ bytes: [UInt8]) -> Int32 {
        leftToWrite -= bytes.count
        if leftToWrite < 0 { isFull = true }
        return number(bytes)
    }

    func number(_ text: String) -> Int32 {
        let count = pool.count
        return counted(pool.number(text), text.utf8.count, before: count)
    }

    func number(_ bytes: [UInt8]) -> Int32 {
        let count = pool.count
        return counted(pool.number(bytes), bytes.count, before: count)
    }

    private func counted(_ number: Int32, _ bytes: Int, before count: Int) -> Int32 {
        if pool.count > count {
            left -= bytes
            if left < 0 { isFull = true }
        }
        return number
    }

    /// A text of a cell, as Excel shows it: `_x000D_` is one character.
    func shownNumber(_ bytes: [UInt8]) -> Int32 {
        bytes.contains(UInt8(ascii: "_")) ? number(Self.shown(bytes)) : number(bytes)
    }

    static func shown(_ bytes: [UInt8]) -> String {
        let text = String(decoding: bytes, as: UTF8.self)
        return ExcelText.shown(text) ?? text
    }
}

/// `sharedStrings.xml`: the numbers of its texts in the pool, in order.
final class GridStringsHandler: XMLEventHandler {
    private static let item = XMLName(.spreadsheetML, "si")
    private static let text = XMLName(.spreadsheetML, "t")
    private static let phonetic = XMLName(.spreadsheetML, "rPh")
    private static let root = XMLName(.spreadsheetML, "sst")
    private static let run = XMLName(.spreadsheetML, "r")
    static let vocabulary = XMLVocabulary([text, item, run, phonetic, root])

    private let itemID = vocabulary.id(of: item)
    private let textID = vocabulary.id(of: text)
    private let phoneticID = vocabulary.id(of: phonetic)
    private let rootID = vocabulary.id(of: root)
    private let texts: GridTexts
    private let limit: Int
    private var bytes: [UInt8] = []
    private var isText = false
    private(set) var numbers: [Int32] = []
    private(set) var stop: GridStop?

    init(_ texts: GridTexts, limits: ReadLimits) {
        self.texts = texts
        limit = limits.maxTextAccumulationBytes
    }

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return element.depth == 0 ? fail(.broken) : .skipChildren }
        switch name {
        case textID: isText = true
        case itemID: bytes.removeAll(keepingCapacity: true)
        case phoneticID: return .skipChildren
        case rootID: break
        default: return element.depth == 0 ? fail(.broken) : .proceed
        }
        return stop == nil ? .proceed : .stop
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        if name == textID {
            isText = false
        } else if name == itemID {
            numbers.append(texts.shownNumber(bytes))
            if texts.isFull { return fail(.tooLarge) }
        }
        return stop == nil ? .proceed : .stop
    }

    var takesTextPieces: Bool { true }

    func textPiece(_ piece: UnsafeBufferPointer<UInt8>) {
        guard isText, stop == nil else { return }
        guard piece.count <= limit - bytes.count else {
            stop = .broken
            return
        }
        bytes.append(contentsOf: piece)
    }

    private func fail(_ reason: GridStop) -> XMLDirective {
        stop = reason
        return .stop
    }
}

@available(*, unavailable)
extension GridStringsHandler: Sendable {}
