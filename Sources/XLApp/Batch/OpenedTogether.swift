import Foundation

/// Files opened from outside: Finder, the Dock, "Open Recent" (design 10.2, М-1 and М-2).
///
/// Several at once come in portions: files with the mark of a download are a portion of their own. All of them come to
/// the delegate of the program (`openRest`), and SwiftUI has no part in it: left to itself it makes a window for every
/// file, and the files went to windows that nobody saw (seen in the running program, 02.01.2027). What comes within
/// `gathering` is given to one window at once, what comes within `patience` joins it. Later it is another action of the
/// person, and it never takes the place of work: an empty window gets the files, or a new one.
@MainActor final class OpenedTogether {
    static let shared = OpenedTogether()

    private struct Window {
        weak var place: (any FilePlace)?
    }

    /// What came last and where it went, for the rest to join.
    private struct Delivery {
        /// The window the system gave it to; another one than `place` when that had work in it.
        weak var origin: (any FilePlace)?
        weak var place: (any FilePlace)?
        var files: [URL]
    }

    /// Files for one window that is not there yet.
    private final class Waiting {
        var files: [URL]
        weak var origin: (any FilePlace)?
        var scope: URL?
        /// Ends the access to `scope`, which the window takes over.
        var release: @Sendable () -> Void = {}
        /// Nobody asked for a window: the first file of this portion has not come yet.
        var isHeadless = false
        /// Files of a later portion may be added.
        var isOpen = true
        var refused: @MainActor ([URL]) -> Void = { _ in }
        var clock: Task<Void, Never>?

        init(_ files: [URL], origin: (any FilePlace)?) {
            self.files = files
            self.origin = origin
        }
    }

    private var windows: [Window] = []
    private var delivery: Delivery?
    private var waiting: [Waiting] = []
    /// The file that came last waits, and so does the rest of its portion.
    private weak var lastWaiting: Waiting?

    /// Two clocks: a file opened in one window says nothing of a file that waits for another. Tests wait for them.
    private(set) var end: Task<Void, Never>?
    private(set) var windowEnd: Task<Void, Never>?

    /// A portion, and a window, come soon; with time to spare for a busy Mac.
    private let patience: Duration
    /// Portions of one action are 5 to 50 ms apart.
    private let gathering: Duration
    /// "New Window" of the program, for files that come while there is no window at all.
    private var bringWindow: @MainActor () -> Void = {}
    private let access: AnalysisSession.Access

    init(patience: Duration = .seconds(2), access: @escaping AnalysisSession.Access = AnalysisSession.securityScope) {
        self.patience = patience
        gathering = min(patience, .milliseconds(300))
        self.access = access
    }

    func windowsComeBy(_ maker: @escaping @MainActor () -> Void) { bringWindow = maker }

    // MARK: The windows

    private var places: [any FilePlace] { windows.compactMap(\.place).filter { !$0.isGone } }

    /// A window is on the screen. True: files have waited for it.
    @discardableResult func register(_ place: any FilePlace) -> Bool {
        windows.removeAll { $0.place == nil || $0.place === place }
        windows.append(Window(place: place))
        return take(to: place)
    }

    /// A new window is there. True: it is the one that was waited for.
    @discardableResult func take(to place: any FilePlace) -> Bool {
        guard place.load != .work, let group = waiting.first else { return false }
        remove(group)
        if group.isOpen {
            give(group.files, to: place, from: group.origin)
        } else {
            place.open(group.files, through: group.scope)
        }
        group.release()
        return true
    }

    private func emptyPlace(besides busy: (any FilePlace)? = nil) -> (any FilePlace)? {
        places.last { $0 !== busy && $0.load == .empty }
    }

    /// Every window with a repaired copy that is not saved asks; one "no" is enough.
    func mayQuit() async -> Bool {
        for place in places {
            guard await place.mayQuit() else { return false }
        }
        return true
    }

    // MARK: From outside

    /// One file for this window, at once: whether there are more is not known, and one file is the usual case.
    func open(_ url: URL, at place: any FilePlace) {
        place.forgetRefusal()
        var files = [url]
        for group in waiting where group.isHeadless {
            files = Self.merged(files, group.files)
            remove(group)
        }
        if let delivery, delivery.place === place || delivery.origin === place, join(files) { return }
        if let group = waiting.last(where: { $0.isOpen && $0.origin === place }) {
            group.files = Self.merged(group.files, files)
            lastWaiting = group
            return
        }
        settle(files, at: place)
    }

    /// A portion of the system. With nothing to join it waits a moment for the other portions.
    func openRest(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let lastWaiting {
            lastWaiting.files = Self.merged(lastWaiting.files, urls)
        } else if let delivery {
            if !join(urls) { settle(urls, at: delivery.place) }
        } else if let group = waiting.first(where: \.isHeadless) {
            group.files = Self.merged(group.files, urls)
        } else {
            let group = Waiting(urls, origin: nil)
            group.isHeadless = true
            waiting.append(group)
            group.clock = later(after: gathering) { [weak group] in
                if let group { $0.noFirstCame(group) }
            }
        }
    }

    /// From the menu, which is there without a window too.
    func openRecent(_ url: URL, makeWindow: () -> Void) {
        if let place = places.first(where: \.isFront) ?? emptyPlace() ?? places.last {
            open(url, at: place)
            if place.load != .work { place.comeForward() }
        } else {
            openElsewhere(url, makeWindow: makeWindow) {}
        }
    }

    /// A workbook of a batch, by the button: a window for it alone, and nothing joins it. `scope`: the folder the access
    /// comes from; it is held until the window has it.
    func openApart(_ url: URL, through scope: URL?, from place: any FilePlace) {
        place.forgetRefusal()
        if let shown = places.first(where: { $0.shows(url) }) { return shown.comeForward() }
        guard !waiting.contains(where: { !$0.isOpen && $0.files == [url] }) else { return }
        if let empty = emptyPlace(besides: place) {
            empty.open([url], through: scope)
            return empty.comeForward()
        }
        let group = Waiting([url], origin: place)
        group.isOpen = false
        group.scope = scope
        group.release = access(scope ?? url)
        group.refused = { [weak place] in place?.refuse($0) }
        wait(group)
        place.makeWindow()
    }

    /// The file, and the rest of its portion, goes to the window that `makeWindow` brings. `refused`: none came.
    func openElsewhere(_ url: URL, makeWindow: () -> Void, refused: @escaping @MainActor () -> Void) {
        let group = Waiting([url], origin: nil)
        group.refused = { _ in refused() }
        wait(group)
        lastWaiting = group
        makeWindow()
    }

    // MARK: The way of the files

    /// The rule: work stays.
    private func settle(_ files: [URL], at place: (any FilePlace)?) {
        if let place, !place.isGone, place.load != .work { return give(files, to: place, from: place) }
        if let empty = emptyPlace(besides: place) {
            give(files, to: empty, from: place)
            return empty.comeForward()
        }
        let group = Waiting(files, origin: place)
        guard let maker = place ?? places.last else {
            // no window at all: the next one takes them
            group.isHeadless = true
            return waiting.append(group)
        }
        group.refused = { [weak maker] in maker?.refuse($0) }
        wait(group)
        lastWaiting = group
        maker.makeWindow()
    }

    /// Adds files to what came last. False: that has become work meanwhile, or its window is closed.
    private func join(_ files: [URL]) -> Bool {
        guard let delivery, let place = delivery.place, !place.isGone, place.takesMore else { return false }
        // what the person has cancelled meanwhile does not come back
        let before = place.load == .empty ? [] : delivery.files
        let all = Self.merged(before, files)
        // the same file once more: it is open
        guard all.count > before.count else { return true }
        give(all, to: place, from: delivery.origin)
        return true
    }

    private func give(_ files: [URL], to place: any FilePlace, from origin: (any FilePlace)?) {
        delivery = Delivery(origin: origin, place: place, files: files)
        lastWaiting = nil
        end?.cancel()
        // the next files that are opened have nothing to do with these
        end = later { $0.delivery = nil }
        place.open(files, through: nil)
    }

    private func wait(_ group: Waiting) {
        waiting.append(group)
        let clock = later { [weak group] in
            if let group { $0.noWindowCame(group) }
        }
        group.clock = clock
        windowEnd = clock
    }

    private func noWindowCame(_ group: Waiting) {
        remove(group)
        group.release()
        group.refused(group.files)
    }

    private func noFirstCame(_ group: Waiting) {
        guard !places.isEmpty else {
            // the next window takes them: at the start of the program its own is on the way
            group.clock = later(after: gathering * 4) { [weak group] in
                if let group, $0.waiting.contains(where: { $0 === group }), $0.places.isEmpty { $0.bringWindow() }
            }
            return
        }
        remove(group)
        let place = places.first(where: \.isFront) ?? emptyPlace() ?? places.last
        place?.forgetRefusal()
        settle(group.files, at: place)
        // another window of the program may be over it
        if let taker = delivery?.place, !taker.isFront { taker.comeForward() }
    }

    private func remove(_ group: Waiting) {
        group.clock?.cancel()
        waiting.removeAll { $0 === group }
        if lastWaiting === group { lastWaiting = nil }
    }

    /// Each file once, in the order they came. The disk is not asked: it may be slow.
    private static func merged(_ first: [URL], _ second: [URL]) -> [URL] {
        var seen: Set<String> = []
        return (first + second).filter {
            seen.insert($0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString).inserted
        }
    }

    private func later(
        after time: Duration? = nil, _ action: @escaping @MainActor (OpenedTogether) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self, time = time ?? patience] in
            try? await Task.sleep(for: time)
            if !Task.isCancelled, let self { action(self) }
        }
    }
}
