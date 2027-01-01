import Foundation

/// Files opened from Finder. Several at once: the system gives the first to a window (`onOpenURL`) and right after it
/// the rest to the delegate of the program. Here they come together again: the rest goes to the desk that got the
/// first, as one drop of all of them. Where the window is busy with a comparison, they wait for a new one.
@MainActor final class OpenedTogether {
    static let shared = OpenedTogether()

    private weak var desk: BatchDesk?
    private var first: URL?
    /// For the window that was asked for.
    private var waiting: [URL] = []
    /// Ends the time in which the rest may come, or a window; tests wait for it.
    private(set) var end: Task<Void, Never>?

    /// The rest comes in the same turn of the system, and a window soon after it; with time to spare for a busy Mac.
    private let patience: Duration

    init(patience: Duration = .seconds(2)) { self.patience = patience }

    /// At once: whether there are more is not known, and one file is the usual case.
    func open(_ url: URL, at desk: BatchDesk) {
        self.desk = desk
        first = url
        // the next files that are opened have nothing to do with this one
        later { $0.first = nil }
        desk.open([url])
    }

    /// The window keeps what it has: the file, and the rest of them, goes to the window that `makeWindow` brings.
    /// `refused`: none came.
    func openElsewhere(_ url: URL, makeWindow: () -> Void, refused: @escaping @MainActor () -> Void) {
        first = nil
        waiting.append(url)
        later {
            guard !$0.waiting.isEmpty else { return }
            $0.waiting = []
            refused()
        }
        makeWindow()
    }

    /// A new window is there.
    func take(to desk: BatchDesk) {
        let files = waiting
        waiting = []
        if files.count == 1 { open(files[0], at: desk) } else if !files.isEmpty { desk.open(files) }
    }

    func openRest(_ urls: [URL]) {
        guard waiting.isEmpty else {
            waiting += urls
            return
        }
        guard let desk, let first, !urls.isEmpty else { return }
        self.first = nil
        desk.open([first] + urls)
    }

    private func later(_ action: @escaping @MainActor (OpenedTogether) -> Void) {
        end?.cancel()
        end = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled, let self { action(self) }
        }
    }
}
