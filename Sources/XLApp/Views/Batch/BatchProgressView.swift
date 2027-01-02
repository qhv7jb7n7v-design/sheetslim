import SwiftUI

/// The analysis and the writing: how many are done, the bar, the workbooks in work.
struct BatchProgressView: View {
    let screen: BatchProgressScreen
    let cancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            Text(screen.title)
                .font(.title2.weight(.semibold))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits([.isHeader, .updatesFrequently])
            bar.frame(maxWidth: 360).accessibilityHidden(true)
            VStack(spacing: 4) {
                ForEach(Array(screen.names.enumerated()), id: \.offset) { _, name in
                    Text(name).lineLimit(1).truncationMode(.middle)
                }
            }
            .foregroundStyle(.batchQuiet)
            // two lines always: the button below does not jump when one workbook is left
            .frame(minHeight: 40, alignment: .top)
            if let title = screen.cancel {
                Button(title, role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!screen.canCancel)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var bar: some View {
        if let fraction = screen.fraction {
            ProgressView(value: fraction).animation(reduceMotion ? nil : .default, value: fraction)
        } else if reduceMotion {
            ProgressView(value: 0)
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }
}
