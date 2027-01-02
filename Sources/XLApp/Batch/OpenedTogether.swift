import Foundation

/// Files opened from Finder. Several at once: the system gives the first to a window (`onOpenURL`) and right after it
/// the rest to the delegate of the program. Here they come together again: the rest goes to the desk that got the
/// first, as one drop of all of them. Where the window is busy with a comparison, they wait for a new one.
@MainActor final class OpenedTogether {
    static let shared = OpenedTogether()

    private weak var desk: BatchDesk?
    /// What `desk` got last, for the rest to join.
    private var given: [URL] = []
    /// For the window that was asked for.
    private var waiting: [URL] = []
    /// Where the files that wait came from: told if no window comes.
    private var refusals: [@MainActor () -> Void] = []
    /// The file that came last waits, and so does the rest of them.
    private var lastOneWaits = false

    /// Two clocks: a file opened in one window says nothing of a file that waits for another. Tests wait for them.
    private(set) var end: Task<Void, Never>?
    private(set) var windowEnd: Task<Void, Never>?

    /// The rest comes in the same turn of the system, and a window soon after it; with time to spare for a busy Mac.
    private let patience: Duration

    init(patience: Duration = .seconds(2)) { self.patience = patience }

    /// At once: whether there are more is not known, and one file is the usual case.
    func open(_ url: URL, at desk: BatchDesk) { give([url], to: desk) }

    /// The window keeps what it has: the file, and the rest of them, goes to the window that `makeWindow` brings.
    /// `refused`: none came.
    func openElsewhere(_ url: URL, makeWindow: () -> Void, refused: @escaping @MainActor () -> Void) {
        given = []
        lastOneWaits = true
        waiting.append(url)
        refusals.append(refused)
        windowEnd?.cancel()
        windowEnd = later { $0.noWindowCame() }
        makeWindow()
    }

    /// A new window is there. True: it is the one that was waited for.
    @discardableResult func take(to desk: BatchDesk) -> Bool {
        guard !waiting.isEmpty else { return false }
        let files = waiting
        stopWaiting()
        give(files, to: desk)
        return true
    }

    func openRest(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if lastOneWaits {
            waiting += urls
        } else if let desk, !given.isEmpty {
            let all = given + urls
            given = []
            desk.open(all)
        }
    }

    private func give(_ files: [URL], to desk: BatchDesk) {
        self.desk = desk
        given = files
        lastOneWaits = false
        end?.cancel()
        // the next files that are opened have nothing to do with these
        end = later { $0.given = [] }
        desk.open(files)
    }

    private func noWindowCame() {
        let told = refusals
        stopWaiting()
        for refusal in told { refusal() }
    }

    private func stopWaiting() {
        windowEnd?.cancel()
        (waiting, refusals, lastOneWaits) = ([], [], false)
    }

    private func later(_ action: @escaping @MainActor (OpenedTogether) -> Void) -> Task<Void, Never> {
        Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled, let self { action(self) }
        }
    }
}
