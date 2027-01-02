import SwiftUI
import XLReport

/// Where the lists under the questions come from; the desk keeps the one of the whole workbook.
struct SimpleNamesAccess {
    let text: ReportText
    /// nil: the workbook could not be read.
    let open: @MainActor (SimpleNamesList) async -> NamesListModel?
}

/// "Show the names: 7" under a question: the list of the advanced view with what this very question takes away. It is
/// read only while it is open.
struct SimpleNamesView: View {
    let list: SimpleNamesList
    let access: SimpleNamesAccess

    @Environment(\.opensSimpleDisclosures) private var opened
    /// nil until the user opens or closes it.
    @State private var isExpanded: Bool?
    @State private var model: NamesListModel?
    @State private var hasFailed = false

    private var isOpen: Bool { isExpanded ?? opened }

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { isOpen }, set: { isExpanded = $0 })) {
            if isOpen { content }
        } label: {
            Text(list.title).fixedSize(horizontal: false, vertical: true)
        }
        // a tick at another question may change what goes with this one
        .task(id: isOpen ? list : nil) { await follow() }
        .onDisappear { model?.close() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let model {
                NamesListTable(model: model, text: access.text)
                NamesListCount(model: model, localizer: access.text.localizer)
            } else if hasFailed {
                Label(access.text(.simpleNamesFailed), systemImage: "xmark.octagon")
            } else {
                ProgressView(access.text(.simpleNamesLoading))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: model == nil ? nil : height)
        .padding(.top, 8)
    }

    /// As high as the names take, but no more than four or five of them: the next question stays in sight.
    private var height: CGFloat { min(300, 100 + 58 * CGFloat(list.names.count + list.links.count)) }

    private func follow() async {
        guard isOpen else {
            model?.close()
            model = nil
            return
        }
        let new = await access.open(list)
        guard !Task.isCancelled else {
            new?.close()
            return
        }
        // the words typed stay
        if let query = model?.query, !query.isEmpty { new?.search(query) }
        model?.close()
        model = new
        hasFailed = new == nil
    }
}
