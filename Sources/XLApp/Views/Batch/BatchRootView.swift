import SwiftUI
import XLReport

/// Many workbooks at once (design 8.1), in the frame of the simple view. It keeps no state of the batch: the snapshot
/// comes in, what was pressed goes out.
struct BatchRootView: View {
    let snapshot: BatchSnapshot
    let language: ReportLanguage
    /// Opens a workbook by itself and leaves the batch as it is; without it there are no buttons for that.
    var openElsewhere: (@MainActor (URL) -> Void)?
    /// Reads the names a question takes from a workbook; without it there are no lists of them.
    var readNames: (@MainActor (SimpleNamesList, UUID) async -> NamesListModel?)?
    let perform: (BatchAction) -> Void

    var body: some View {
        let screen = BatchPresenter(language: language).screen(snapshot)
        Group {
            if let chrome = screen.chrome {
                SimpleChrome(
                    model: chrome, localizer: Localizer(language: language), titles: BatchPresenter.titles,
                    perform: { press($0) }
                ) {
                    content(screen.content)
                }
            } else {
                content(screen.content)
            }
        }
        .disclosureGroupStyle(WholeLineDisclosureStyle())
    }

    @ViewBuilder private func content(_ content: BatchScreen.Content) -> some View {
        switch content {
        case .examining(let progress), .writing(let progress):
            BatchProgressView(screen: progress) { perform(.cancel) }
        case .found(let found):
            BatchFoundView(screen: found, open: open) { perform(.includeBook($0, $1)) }
        case .permissions(let permissions):
            BatchPermissionsView(screen: permissions, names: names) { perform(.tick($0, $1)) }
        case .finished(let finished):
            BatchFinishedView(screen: finished, open: open)
        }
    }

    private var names: ((UUID) -> SimpleNamesAccess)? {
        guard let readNames else { return nil }
        return { [language] id in
            SimpleNamesAccess(text: ReportText(language: language)) { await readNames($0, id) }
        }
    }

    var open: ((UUID) -> Void)? {
        guard let openElsewhere else { return nil }
        return { id in
            if let book = snapshot.books.first(where: { $0.id == id }) { openElsewhere(book.url) }
        }
    }

    /// The frame speaks the actions of the simple view; the batch uses only some of them.
    private func press(_ action: SimpleAction) {
        switch action {
        case .next: perform(.next)
        case .back: perform(.back)
        case .save: perform(.save)
        case .cancelWrite: perform(.cancel)
        case .showInFinder: perform(.showInFinder)
        case .anotherBook: perform(.anotherBooks)
        case .retry, .chooseTargetAgain, .reopen, .openInExcel, .adapt: break
        }
    }
}

#Preview("Findings") {
    BatchRootView(snapshot: .preview, language: .ru) { _ in }
        .frame(width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight)
}

extension BatchSnapshot {
    /// Made-up workbooks for the preview.
    fileprivate static var preview: BatchSnapshot {
        let books = (1...12).map { number in
            BatchBook(
                id: UUID(), url: URL(filePath: "/Книга \(number).xlsx"), size: Int64(number) * 1_300_000, sha256: "",
                verdict: .ready(SimplePlan(automatic: [], questions: [], advancedOnly: [], advancedOnlyBytes: 0)),
                automaticBytes: Int64(number) * 400_000, hasMacros: false, looksLikeCopy: number == 3)
        }
        return BatchSnapshot(
            state: .choosing, step: .found,
            intake: BatchIntakeResult(files: [], innerFolders: 1, unreadableFolders: 0), books: books,
            included: Set(books.filter { !$0.looksLikeCopy }.map(\.id)), toWrite: 11, toMeasure: 11,
            sizes: books.reduce(into: [:]) { sizes, book in
                if !book.looksLikeCopy { sizes[book.id] = .bytes(book.size * 7 / 10) }
            })
    }
}
