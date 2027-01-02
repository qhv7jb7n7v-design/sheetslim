import SwiftUI
import XLReport

/// Step 3: a card for each question, as in the simple view, with the list of its workbooks in it.
struct BatchPermissionsView: View {
    let screen: BatchPermissionsScreen
    /// For a workbook; nil: the lists of names are not offered.
    var names: ((UUID) -> SimpleNamesAccess)?
    let tick: (SimpleQuestion.Kind, Bool) -> Void

    var body: some View {
        SimplePage {
            SimpleHeadline(title: screen.title)
            Text(screen.hint)
                .foregroundStyle(.batchQuiet)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(screen.questions) { card($0) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(screen.title)
        }
    }

    private func card(_ row: BatchQuestionRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { row.isOn }, set: { tick(row.kind, $0) })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).fontWeight(.semibold)
                    Text(row.figure).monospacedDigit()
                    ForEach(Array(row.texts.enumerated()), id: \.offset) { _, text in
                        Text(text).foregroundStyle(.batchQuiet)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .contentShape(Rectangle())
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(row.spoken)
            BatchListView(title: row.booksTitle, rows: row.books, names: names)
                .accessibilityHint(row.title)
                .padding(.leading, 22)
        }
        .padding(12)
        .background(
            row.isImportant ? Color.orange.opacity(0.14) : Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 9)
        )
    }
}
