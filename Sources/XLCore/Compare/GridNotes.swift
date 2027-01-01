import XLPackage

/// `comments*.xml`: a text for each cell with a note.
final class GridNotesHandler: XMLEventHandler {
    private static func main(_ local: String) -> XMLName { XMLName(.spreadsheetML, local) }
    private static let reference = XMLName(nil, "ref")
    static let vocabulary = XMLVocabulary([main("comment"), main("t"), main("rPh"), reference])

    private let comment = vocabulary.id(of: main("comment"))
    private let textID = vocabulary.id(of: main("t"))
    private let phonetic = vocabulary.id(of: main("rPh"))
    private let referenceID = vocabulary.id(of: reference)
    private var place: GridArea?
    private var text = ""
    private(set) var notes: [(place: GridArea, text: String)] = []
    private(set) var isBroken = false

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        guard let name = element.name else { return .proceed }
        switch name {
        case comment:
            place = referenceID.flatMap { element.attribute($0) }.flatMap { GridArea($0) }
            text = ""
            guard place != nil else {
                isBroken = true
                return .stop
            }
            return .proceed
        case textID: return .collectText
        case phonetic: return .skipChildren
        default: return .proceed
        }
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        guard value.utf8.count <= 1 << 20, text.utf8.count <= 1 << 20 else {
            isBroken = true
            return .stop
        }
        text += value
        return .proceed
    }

    func end(_ name: XMLNameID?, depth: Int) -> XMLDirective {
        if name == comment, let place { notes.append((place, GridTexts.shown(Array(text.utf8)))) }
        return .proceed
    }
}

@available(*, unavailable)
extension GridNotesHandler: Sendable {}

/// `threadedComment*.xml` ([MS-XLSX] 2.6.205): every remark of a talk is an element of its own, in the order they were
/// made. A cell with a talk also has a plain note that only tells an older Excel to get a newer one.
final class GridThreadsHandler: XMLEventHandler {
    private static let comment = XMLName(.threadedComments, "threadedComment")
    private static let text = XMLName(.threadedComments, "text")
    private static let reference = XMLName(nil, "ref")
    static let vocabulary = XMLVocabulary([comment, text, reference])

    private let commentID = vocabulary.id(of: comment)
    private let textID = vocabulary.id(of: text)
    private let referenceID = vocabulary.id(of: reference)
    private var place: GridArea?
    /// In the order of the first remark.
    private(set) var remarks: [(place: GridArea, text: String)] = []
    private(set) var isBroken = false

    func start(_ element: borrowing XMLStartElement) -> XMLDirective {
        if element.name != nil, element.name == commentID {
            place = referenceID.flatMap { element.attribute($0) }.flatMap { GridArea($0) }
            guard place != nil else {
                isBroken = true
                return .stop
            }
        }
        return element.name != nil && element.name == textID ? .collectText : .proceed
    }

    func text(_ value: String, of name: XMLNameID?, depth: Int) -> XMLDirective {
        if let place { remarks.append((place, value)) }
        return .proceed
    }
}

@available(*, unavailable)
extension GridThreadsHandler: Sendable {}
