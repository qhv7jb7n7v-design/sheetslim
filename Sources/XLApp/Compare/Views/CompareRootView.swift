import SwiftUI
import XLCore
import XLReport

/// The comparison of two versions of a workbook (design 10.1, section 8), one step at a time, in a frame like that of
/// the simple view.
struct CompareRootView: View {
    let desk: CompareDesk

    private var model: CompareModel { desk.model }

    var body: some View {
        let presenter = ComparePresenter(language: model.language)
        let hasExcel = if case .saved = model.phase { desk.hasExcel } else { false }
        Group {
            if let frame = presenter.frame(model, hasExcel: hasExcel) {
                CompareFrameView(frame: frame, localizer: Localizer(language: model.language), perform: desk.perform) {
                    content(presenter)
                }
            } else {
                content(presenter)
            }
        }
        .disclosureGroupStyle(WholeLineDisclosureStyle())
    }

    @ViewBuilder private func content(_ presenter: ComparePresenter) -> some View {
        switch presenter.screen(model) {
        case .choice(let screen):
            CompareChoiceView(
                screen: screen, choose: desk.choose, drop: { model.put($0, into: $1) }, swap: model.swap,
                compareFormats: model.setComparesFormats)
        case .work(let screen):
            BatchProgressView(
                screen: BatchProgressScreen(
                    title: screen.title, names: screen.names, fraction: screen.fraction, cancel: screen.cancel,
                    canCancel: screen.canCancel)
            ) { desk.perform(.cancel) }
        case .result(let screen):
            if let listing = model.listing {
                CompareResultView(screen: screen, listing: listing, model: model, presenter: presenter)
            }
        case .saved(let screen):
            SimplePage {
                SimpleHeadline(title: screen.title, isDone: true)
                Text(screen.fileName)
                    .foregroundStyle(.compareQuiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ForEach(Array(screen.lines.enumerated()), id: \.offset) { _, line in SimpleLineView(line: line) }
            }
        case .stopped(let screen):
            SimplePage { SimpleStoppedView(stopped: screen) }
        }
    }
}

/// The steps above, the line about the two workbooks and the buttons below; the same measures as `SimpleChrome`, whose
/// buttons speak of the optimization only.
struct CompareFrameView<Content: View>: View {
    let frame: CompareFrame
    let localizer: Localizer
    let perform: (CompareAction) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            SimpleStepsBar(model: frame.steps, localizer: localizer, titles: ComparePresenter.titles)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(Color(.windowBackgroundColor))
                .zIndex(1)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            Divider()
            footer
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = frame.notice { line(notice, "info.circle") }
            line(frame.steps.safeLine, "lock").font(.callout).foregroundStyle(.compareQuiet)
            HStack(spacing: 10) {
                if let back = frame.back { button(back).keyboardShortcut(.cancelAction) }
                Spacer(minLength: 0)
                // the nearest to the main button is the next in importance
                ForEach(Array(frame.extra.reversed().enumerated()), id: \.offset) { _, extra in button(extra) }
                if let primary = frame.primary {
                    button(primary)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityHint(primary.isEnabled ? "" : frame.notice ?? "")
                }
            }
            .controlSize(.large)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func line(_ text: String, _ symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text)
        }
    }

    private func button(_ button: CompareButton) -> some View {
        Button(button.title) { perform(button.action) }
            .disabled(!button.isEnabled)
    }
}
