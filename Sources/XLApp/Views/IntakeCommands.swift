import SwiftUI
import XLReport

/// What ⌘O does in the window that has the focus.
struct IntakeOpenAction {
    let run: @MainActor () -> Void
}

/// What "Compare Workbooks…" does in the window that has the focus; nil while a copy is being written or chosen.
struct CompareOpenAction {
    let run: @MainActor () -> Void
}

private struct CompareOpenKey: FocusedValueKey {
    typealias Value = CompareOpenAction
}

private struct IntakeOpenKey: FocusedValueKey {
    typealias Value = IntakeOpenAction
}

extension FocusedValues {
    // written out: the `@Entry` macro is not in the Command Line Tools
    var intakeOpen: IntakeOpenAction? {
        get { self[IntakeOpenKey.self] }
        set { self[IntakeOpenKey.self] = newValue }
    }

    var compareOpen: CompareOpenAction? {
        get { self[CompareOpenKey.self] }
        set { self[CompareOpenKey.self] = newValue }
    }
}

/// «File → Open…» ⌘O, «Open Recent» and «Compare Workbooks…» ⇧⌘D, below «New Window» (design 1.7 §2).
public struct IntakeCommands: Commands {
    @FocusedValue(\.intakeOpen) private var open
    @FocusedValue(\.compareOpen) private var compare
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Commands {
        // the menu is there also when every window is closed
        let _ = OpenedTogether.shared.windowsComeBy { openWindow(id: RootView.windowID) }
        CommandGroup(after: .newItem) {
            Button(Localizer.app.t(.menuOpen)) { open?.run() }
                .keyboardShortcut("o")
                .disabled(open == nil)
            RecentMenu(recent: .shared, localizer: .app) { book in
                OpenedTogether.shared.openRecent(book) { openWindow(id: RootView.windowID) }
            }
            Button(Localizer.app.t(.compareMenu)) { compare?.run() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(compare == nil)
        }
    }
}
