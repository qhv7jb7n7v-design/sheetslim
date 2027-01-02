import AppKit
import Observation
import SwiftUI
import XLReport

/// "Open Recent" (design 10.2, Л-9): the list of the system, which also keeps the right of the sandbox to read its
/// files. The program itself stores no path.
@MainActor @Observable
final class RecentBooks {
    static let shared = RecentBooks()

    private(set) var books: [URL] = []
    @ObservationIgnored private let list: @MainActor () -> [URL]
    @ObservationIgnored private let add: @MainActor (URL) -> Void
    @ObservationIgnored private let empty: @MainActor () -> Void

    init(
        list: @escaping @MainActor () -> [URL] = { NSDocumentController.shared.recentDocumentURLs },
        add: @escaping @MainActor (URL) -> Void = { NSDocumentController.shared.noteNewRecentDocumentURL($0) },
        empty: @escaping @MainActor () -> Void = { NSDocumentController.shared.clearRecentDocuments(nil) }
    ) {
        self.list = list
        self.add = add
        self.empty = empty
    }

    func refresh() {
        let now = list()
        if now != books { books = now }
    }

    func note(_ book: URL) {
        add(book)
        refresh()
    }

    func clear() {
        empty()
        refresh()
    }

    /// The names; two alike are told apart by their folders.
    static func titles(_ books: [URL]) -> [String] {
        let names = books.map { TextSafety.line($0.lastPathComponent) }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        return zip(books, names).map { book, name in
            counts[name, default: 0] > 1
                ? "\(name) – \(TextSafety.line(book.deletingLastPathComponent().lastPathComponent))" : name
        }
    }
}

struct RecentMenu: View {
    let recent: RecentBooks
    let localizer: Localizer
    let open: @MainActor (URL) -> Void

    var body: some View {
        let titles = RecentBooks.titles(recent.books)
        Menu(localizer.t(.intakeMenuRecent)) {
            ForEach(Array(zip(recent.books, titles)), id: \.0) { book, title in
                Button(title) { open(book) }
            }
            Divider()
            Button(localizer.t(.intakeMenuClearRecent)) { recent.clear() }
                .disabled(recent.books.isEmpty)
        }
    }
}
