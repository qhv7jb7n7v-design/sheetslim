import SwiftUI
import XLCore
import XLReport

/// Step 2: how much has changed, then every change by the sheets. The list may have tens of thousands of lines: one
/// lazy column, of which only the lines on the screen are made.
struct CompareResultView: View {
    static var columnWidth: CGFloat { 760 }

    let screen: CompareResultScreen
    let listing: CompareListing
    let model: CompareModel
    let presenter: ComparePresenter

    private var localizer: Localizer { Localizer(language: presenter.language) }

    var body: some View {
        ScrollView {
            // the search stays over the list, however far that is scrolled
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                header.padding(.bottom, 4)
                Section {
                    list
                } header: {
                    if screen.hasSearch || !screen.groups.isEmpty {
                        tools
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.windowBackgroundColor))
                    }
                }
            }
            .frame(maxWidth: Self.columnWidth, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var list: some View {
        ForEach(listing.rows(folds: model.folds, opensRecalculated: model.opensRecalculated)) { row($0) }
        if let nothing = screen.nothing {
            Text(nothing).foregroundStyle(.compareQuiet).padding(.vertical, 12)
        }
        ForEach(screen.notLookedInto, id: \.self) { quiet($0) }
        if let unchanged = screen.unchanged { quiet(unchanged) }
        if let rest = screen.notCompared { quiet(rest) }
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.compareQuiet)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 16)
    }

    // MARK: Over the list

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                SimpleHeadline(title: screen.title, isDone: !screen.hasChanges && screen.cautions.isEmpty)
                if let summary = screen.summary {
                    Text(summary).font(.title3).fixedSize(horizontal: false, vertical: true)
                }
                Text(screen.pair)
                    .foregroundStyle(.compareQuiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(screen.cautions, id: \.self) { SimpleLineView(line: SimpleLine(kind: .warning, text: $0)) }
            if let key = screen.key { CompareKeyView(screen: key) { model.compareAgain(keys: $0) } }
        }
    }

    private var tools: some View {
        // under each other where the line is too short for both
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                groups.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                search.frame(minWidth: 180, maxWidth: 240)
            }
            VStack(alignment: .leading, spacing: 8) {
                groups.pickerStyle(.segmented).labelsHidden().fixedSize()
                search.frame(maxWidth: 320)
            }
            VStack(alignment: .leading, spacing: 8) {
                groups.pickerStyle(.menu).fixedSize()
                search
            }
        }
    }

    @ViewBuilder private var groups: some View {
        if !screen.groups.isEmpty {
            Picker(
                localizer.t(.compareFilterLabel),
                selection: Binding(
                    get: { model.filter.group },
                    set: { model.setFilter(CompareFilter(group: $0, search: model.filter.search)) })
            ) {
                ForEach(screen.groups) { Text($0.title).tag($0.group) }
            }
        }
    }

    @ViewBuilder private var search: some View {
        if screen.hasSearch {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.compareQuiet).accessibilityHidden(true)
                TextField(
                    localizer.t(.compareSearch),
                    text: Binding(
                        get: { model.filter.search },
                        set: { model.setFilter(CompareFilter(group: model.filter.group, search: $0)) })
                )
                .textFieldStyle(.plain)
                if !model.filter.search.isEmpty {
                    Button {
                        model.setFilter(CompareFilter(group: model.filter.group))
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.compareQuiet)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(localizer.t(.compareSearchClear))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    // MARK: The list

    @ViewBuilder private func row(_ row: CompareListing.Row) -> some View {
        switch row {
        case .section(let place): section(listing.sections[place])
        case .line(let place, let line):
            CompareLineView(line: listing.sections[place].lines[line], presenter: presenter)
        case .cut(let place): note(presenter.cut(edits: listing.sections[place].missing))
        case .recalculated:
            DisclosureGroup(
                isExpanded: Binding(get: { model.opensRecalculated }, set: { model.foldRecalculated(isOpen: $0) })
            ) {
            } label: {
                Text(screen.recalculated).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 18)
            .padding(.bottom, 4)
        case .recalculatedNote: note(localizer.t(.compareRecalculatedNote))
        case .recalculatedSheet(let place):
            Text(listing.recalculated[place].title)
                .fontWeight(.medium)
                .padding(.leading, 18)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
        case .recalculatedLine(let place, let line):
            CompareLineView(line: listing.recalculated[place].lines[line], presenter: presenter)
        case .recalculatedCut(let place): note(presenter.cut(recalculated: listing.recalculated[place].missing))
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.compareQuiet)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 18)
            .padding(.vertical, 6)
    }

    @ViewBuilder private func section(_ section: CompareListing.Section) -> some View {
        let title = VStack(alignment: .leading, spacing: 2) {
            Text(section.title).font(.headline)
            Text(presenter.summary(section, filter: listing.filter)).font(.callout).foregroundStyle(.compareQuiet)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        Group {
            if section.lines.isEmpty, section.missing == 0 {
                title.padding(.leading, 18)
            } else {
                // the lines are rows of the page, not the inside of the group: a group would make them all at once
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { model.folds[section.id] ?? section.startsOpen },
                        set: { model.fold(section.id, isOpen: $0) })
                ) {
                } label: {
                    title
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

/// "B12 · Cable · Price: the value is changed, 120 → 135".
struct CompareLineView: View {
    let line: CompareLine
    let presenter: ComparePresenter
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // the words say it too: colour is not the only carrier
            Capsule().fill(Self.color(line.tone)).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(line.place).fontWeight(.semibold).monospacedDigit()
                    if let context = line.context {
                        Text(context).foregroundStyle(.compareQuiet).lineLimit(1).truncationMode(.tail).help(context)
                    }
                    Spacer(minLength: 8)
                    Text(line.what).font(.callout).foregroundStyle(.compareQuiet).multilineTextAlignment(.trailing)
                }
                if line.before != nil || line.after != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) { values(1) }
                        VStack(alignment: .leading, spacing: 2) { values(nil) }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 18)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presenter.spoken(line))
    }

    @ViewBuilder private func values(_ limit: Int?) -> some View {
        if let before = line.before {
            Text(Self.marked(before, line.difference?.before))
                .strikethrough(line.after == nil)
                .foregroundStyle(.compareQuiet)
                .lineLimit(limit)
        }
        if let after = line.after {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if line.before != nil { Text(verbatim: "→").foregroundStyle(.compareQuiet) }
                Text(Self.marked(after, line.difference?.after))
                    // beside the bold part the rest has to be plain
                    .fontWeight(line.difference == nil ? .medium : .regular)
                    .lineLimit(limit)
            }
        }
    }

    /// The part that differs is bold, and in the quiet text darker too.
    static func marked(_ text: String, _ part: Range<String.Index>?) -> AttributedString {
        guard let part, !part.isEmpty else { return AttributedString(text) }
        var middle = AttributedString(text[part])
        middle.inlinePresentationIntent = .stronglyEmphasized
        middle.foregroundColor = .primary
        return AttributedString(text[..<part.lowerBound]) + middle + AttributedString(text[part.upperBound...])
    }

    /// The colours of the book with marks (`MarkStyles.color`): one meaning in both places.
    private static func color(_ tone: CompareTone) -> Color {
        switch tone {
        case .edited: .yellow
        case .added: .blue
        case .removed: .orange
        case .moved: .gray
        case .recalculated: .gray.opacity(0.4)
        }
    }
}

/// "Match the rows by a column…": a sheet, a column of it, and the comparison once more.
private struct CompareKeyView: View {
    let screen: CompareKeyScreen
    let run: ([String: Int]) -> Void

    @Environment(\.opensSimpleDisclosures) private var opened
    @State private var isExpanded: Bool?
    @State private var sheet: String?
    /// What is picked and not yet compared with.
    @State private var picked: [String: Int]?

    private var shown: CompareKeyScreen.Sheet? { screen.sheets.first { $0.id == sheet } ?? screen.sheets.first }
    private var keys: [String: Int] { picked ?? screen.chosen }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let used = screen.used { Text(used).fixedSize(horizontal: false, vertical: true) }
            DisclosureGroup(isExpanded: Binding(get: { isExpanded ?? opened }, set: { isExpanded = $0 })) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(screen.text).foregroundStyle(.compareQuiet).fixedSize(horizontal: false, vertical: true)
                    if let shown {
                        if screen.sheets.count > 1 {
                            Picker(screen.sheetLabel, selection: Binding(get: { shown.id }, set: { sheet = $0 })) {
                                ForEach(screen.sheets) { Text($0.title).tag($0.id) }
                            }
                            .frame(maxWidth: 420, alignment: .leading)
                        }
                        Picker(
                            screen.columnLabel,
                            selection: Binding(
                                get: { keys[shown.id] ?? 0 }, set: { set($0, of: shown.id) })
                        ) {
                            Text(screen.none).tag(0)
                            ForEach(shown.columns) { Text($0.title).tag($0.id) }
                        }
                        .frame(maxWidth: 420, alignment: .leading)
                        Button(screen.button) { run(keys) }
                            .disabled(keys == screen.chosen)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.leading, 18)
            } label: {
                Text(screen.title)
            }
        }
    }

    private func set(_ column: Int, of sheet: String) {
        var new = keys
        new[sheet] = column == 0 ? nil : column
        picked = new
    }
}
