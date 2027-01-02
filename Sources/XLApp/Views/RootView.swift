import SwiftUI

/// Content of a window: the intake and analysis screens, then the report.
public struct RootView: View {
    /// Of the group in the program: a file may need a window of its own.
    public static let windowID = "main"

    public init() {}

    public var body: some View {
        IntakeScreen(recent: .shared)
            .disclosureGroupStyle(WholeLineDisclosureStyle())
    }
}
