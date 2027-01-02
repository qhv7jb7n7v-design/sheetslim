import SwiftUI

/// Step 4, when it is over: what is saved, what went from the workbooks, and what was not saved and why.
struct BatchFinishedView: View {
    let screen: BatchFinishedScreen
    var open: ((UUID) -> Void)?

    var body: some View {
        SimplePage {
            SimpleHeadline(title: screen.title, isDone: screen.isComplete)
            lines(screen.reasons)
            if let sizes = screen.sizes { SimpleSizesView(sizes: sizes) }
            if let folder = screen.folder {
                Text(folder)
                    .foregroundStyle(.batchQuiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            // what needs the user comes before the good news
            BatchListsView(lists: screen.lists.filter { $0.kind == .failed }, open: open)
            if let cleanup = screen.cleanup { SimpleCleanupView(cleanup: cleanup) }
            lines(screen.lines)
            BatchListsView(lists: screen.lists.filter { $0.kind != .failed }, open: open)
        }
    }

    private func lines(_ lines: [SimpleLine]) -> some View {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in SimpleLineView(line: line) }
    }
}
