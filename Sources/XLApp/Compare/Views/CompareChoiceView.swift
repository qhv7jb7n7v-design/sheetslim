import SwiftUI
import XLCore

/// Step 1: two places for the two versions. A file is dropped on a place or chosen by a press on it.
struct CompareChoiceView: View {
    let screen: CompareChoiceScreen
    let choose: (CompareSide) -> Void
    let drop: @MainActor @Sendable ([URL], CompareSide) -> Void
    let swap: () -> Void
    let compareFormats: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SimpleHeadline(title: screen.title)
                Text(screen.text)
                    .foregroundStyle(.compareQuiet)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 12) {
                    place(screen.old)
                    Image(systemName: "arrow.right")
                        .font(.title2)
                        .foregroundStyle(.compareQuiet)
                        .frame(maxHeight: .infinity)
                        .accessibilityHidden(true)
                    place(screen.new)
                }
                .fixedSize(horizontal: false, vertical: true)
                Button(action: swap) { Label(screen.swap, systemImage: "arrow.left.arrow.right") }
                    .disabled(!screen.canSwap)
                    .frame(maxWidth: .infinity)
                Toggle(isOn: Binding(get: { screen.comparesFormats }, set: { compareFormats($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(screen.looks)
                        Text(screen.looksNote).font(.callout).foregroundStyle(.compareQuiet)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)
                }
                .toggleStyle(.checkbox)
            }
            .frame(maxWidth: CompareResultView.columnWidth, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .passesDroppedFiles()
        }
        .passesDroppedFiles()
        .scrollBounceBehavior(.basedOnSize)
    }

    private func place(_ slot: CompareSlotScreen) -> some View {
        ComparePlaceView(slot: slot, choose: { choose(slot.side) }, drop: { drop($0, slot.side) })
    }
}

/// The whole place is a button and takes files.
private struct ComparePlaceView: View {
    let slot: CompareSlotScreen
    let choose: () -> Void
    let drop: @MainActor @Sendable ([URL]) -> Void

    @State private var isTargeted = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 10) {
                VStack(spacing: 1) {
                    Text(slot.title).font(.title3.weight(.semibold))
                    Text(slot.note).font(.callout).foregroundStyle(.compareQuiet)
                }
                if let name = slot.name { file(name) } else { empty }
                Spacer(minLength: 0)
                Text(slot.button).foregroundStyle(.compareLink)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
            .background(Color.primary.opacity(slot.name == nil ? 0 : 0.05), in: shape)
            .overlay { border }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls)
            return !urls.isEmpty
        } isTargeted: {
            isTargeted = $0
        }
        .accessibilityLabel(slot.spoken)
        .accessibilityHint(slot.button)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12) }

    @ViewBuilder private var border: some View {
        if isTargeted {
            shape.strokeBorder(Color.accentColor, lineWidth: 3)
        } else if slot.refusal != nil {
            shape.strokeBorder(Color.orange, lineWidth: 1.5)
        } else if slot.name == nil {
            shape.strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [8, 6]))
        } else {
            shape.strokeBorder(.quaternary, lineWidth: 1)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "tablecells").font(.system(size: 30)).foregroundStyle(.compareQuiet)
            Text(slot.drop).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 6)
    }

    private func file(_ name: String) -> some View {
        VStack(spacing: 6) {
            Text(name).fontWeight(.medium).lineLimit(3).truncationMode(.middle).help(name)
            if slot.isWaiting { ProgressView().controlSize(.small) }
            ForEach(slot.details, id: \.self) { detail in
                Text(detail).font(.callout).foregroundStyle(.compareQuiet).lineLimit(2).truncationMode(.middle)
            }
            if let refusal = slot.refusal {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(refusal).fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                .padding(8)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
