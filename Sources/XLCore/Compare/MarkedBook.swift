import XLPackage

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a mark says; one colour each.
public enum CompareTone: String, Sendable, Hashable, Codable, CaseIterable {
    case edited, added, removed, moved, recalculated
}

/// The sheet of changes, in the words of the caller.
public struct MarkedSheet: Sendable, Hashable {
    public struct Row: Sendable, Hashable {
        /// A heading of a sheet, not a change.
        public var isHeading: Bool
        /// One per column of `headers`.
        public var cells: [String]
        public var tone: CompareTone?
        /// The cell of the copy the row leads to; nil: there is none (a removed row).
        public var link: Link?

        public init(isHeading: Bool = false, cells: [String], tone: CompareTone? = nil, link: Link? = nil) {
            self.isHeading = isHeading
            self.cells = cells
            self.tone = tone
            self.link = link
        }
    }

    public struct Link: Sendable, Hashable {
        /// The name in the new book.
        public var sheet: String
        public var address: CompareAddress

        public init(sheet: String, address: CompareAddress) {
            self.sheet = sheet
            self.address = address
        }
    }

    /// The wished name; another one is made from it if the book has it.
    public var name: String
    /// Lines above the table: what is compared with what, the meaning of the colours.
    public var intro: [String]
    /// The meaning of each colour, drawn with it.
    public var legend: [CompareTone: String]
    public var headers: [String]
    public var rows: [Row]

    public init(name: String, intro: [String], legend: [CompareTone: String], headers: [String], rows: [Row]) {
        self.name = name
        self.intro = intro
        self.legend = legend
        self.headers = headers
        self.rows = rows
    }
}

public struct MarkedBookReport: Sendable, Equatable {
    public let target: URL
    public let size: Int64
    /// Cells with a mark.
    public let markedCells: Int
    /// The name the sheet of changes got.
    public let sheetName: String
    public var protectionLosses: [ProtectionLoss] = []
}

/// The new book with the differences marked: a copy, its cells untouched, with one rule of conditional formatting per
/// colour and a sheet of changes in front (design 10.1, section 6).
public enum MarkedBook {
    /// Why no such copy can be made of this book; nil: it can. Asked before the button is offered.
    public static func blocker(of new: PreflightResult) -> ExecutionError? {
        .sourceNotWritable
    }

    public static func write(
        _ diff: BookDiff, sheet: MarkedSheet, new: PreflightResult, source: URL, to destination: OutputDestination,
        progress: some ExecutionProgress = NoExecutionProgress()
    ) async throws(ExecutionError) -> MarkedBookReport {
        throw .sourceNotWritable
    }
}
