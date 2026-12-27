import SwiftUI

/// Step 2: what comes of all the workbooks together, then each with a checkbox, the heaviest first.
struct BatchFoundView: View {
    let screen: BatchFoundScreen
    let include: (UUID, Bool) -> Void

    var body: some View {
        SimplePage {
            SimpleHeadline(title: screen.title)
            if let sizes = screen.sizes { SimpleSizesView(sizes: sizes) }
            ForEach(Array(screen.lines.enumerated()), id: \.offset) { _, line in SimpleLineView(line: line) }
            if !screen.books.isEmpty { books }
            BatchListsView(lists: screen.lists)
            ForEach(screen.notes, id: \.self) { note in
                Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var books: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let hint = screen.hint {
                Text(hint)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // only the rows on the screen are made: there may be 500
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(screen.books) { book in
                    BatchBookRowView(book: book) { include(book.id, $0) }
                    if book.id != screen.books.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
        }
        .padding(.top, 4)
    }
}

private struct BatchBookRowView: View {
    let book: BatchBookRow
    let include: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { book.isOn }, set: { include($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    BatchName(name: book.name)
                    Spacer(minLength: 0)
                    Text(book.sizes).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                if let note = book.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel(book.spoken)
        .padding(.vertical, 6)
    }
}

/// The name of a file: two lines at most, the end with the extension is always seen, the whole of it under the pointer.
struct BatchName: View {
    let name: String

    var body: some View {
        Text(name).lineLimit(2).truncationMode(.middle).help(name)
    }
}

/// "We will skip: 6", "Already compact: 3".
struct BatchListsView: View {
    let lists: [BatchList]

    var body: some View {
        ForEach(lists) { list in
            BatchListView(title: list.title, text: list.text, rows: list.rows, isOpen: list.isOpen)
        }
    }
}

struct BatchListView: View {
    let title: String
    var text: String?
    let rows: [BatchListRow]
    var isOpen = false

    @Environment(\.opensSimpleDisclosures) private var opened
    /// nil until the user opens or closes it.
    @State private var isExpanded: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { isExpanded ?? (isOpen || opened) }, set: { isExpanded = $0 })) {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let text { Text(text).fixedSize(horizontal: false, vertical: true) }
                ForEach(rows) { BatchListRowView(row: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BatchListRowView: View {
    let row: BatchListRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                BatchName(name: row.name).fontWeight(.medium)
                Spacer(minLength: 0)
                if let figure = row.figure {
                    Text(figure).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
            }
            if let text = row.text {
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
