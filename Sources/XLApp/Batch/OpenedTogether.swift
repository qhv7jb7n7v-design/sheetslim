import Foundation

/// Several files opened from Finder at once: the system gives the first to a window (`onOpenURL`) and right after it the
/// rest to the delegate of the program. Here they come together again: the rest goes to the desk that got the first,
/// as one drop of all of them.
@MainActor final class OpenedTogether {
    static let shared = OpenedTogether()

    private weak var desk: BatchDesk?
    private var first: URL?

    /// At once: whether there are more is not known, and one file is the usual case.
    func open(_ url: URL, at desk: BatchDesk) {
        self.desk = desk
        first = url
        desk.open([url])
    }

    func openRest(_ urls: [URL]) {
        guard let desk, let first, !urls.isEmpty else { return }
        self.first = nil
        desk.open([first] + urls)
    }
}
