import Foundation
import Testing

@testable import XLApp

/// A window that only remembers what it was told.
@MainActor private final class StandInPlace: FilePlace {
    var load = WindowLoad.empty
    var takesMore = true
    var isGone = false
    var isFront = false
    private(set) var opened: [[String]] = []
    private(set) var scopes: [URL?] = []
    private(set) var refused: [[String]] = []
    private(set) var forward = 0
    private(set) var asked = 0
    var mayGo = true
    /// What "New Window" brings; nil: nothing comes.
    var onWindow: @MainActor () -> Void = {}

    func open(_ files: [URL], through scope: URL?) {
        opened.append(files.map(\.lastPathComponent))
        scopes.append(scope)
        load = files.count > 1 ? .work : .untouched
    }
    func shows(_ file: URL) -> Bool { opened.last == [file.lastPathComponent] }
    func comeForward() { forward += 1 }
    func makeWindow() {
        asked += 1
        onWindow()
    }
    func refuse(_ files: [URL]) { refused.append(files.map(\.lastPathComponent)) }
    func mayQuit() async -> Bool { mayGo }
}

private func file(_ name: String) -> URL { URL(filePath: "/books/\(name)") }

/// Design 10.2, М-1: whatever portions the system makes of one action, the window gets all of the files.
@MainActor @Suite struct OpenedTogetherTests {
    /// Nothing of a test ends by the clock: as long as no test takes.
    private let together = OpenedTogether(patience: .seconds(3600), access: { _ in {} })
    private let place = StandInPlace()

    /// A portion as the system gives it.
    private func portion(_ names: String..., at place: StandInPlace, to other: OpenedTogether? = nil) {
        guard let first = names.first else { return }
        (other ?? together).open(file(first), at: place)
        (other ?? together).openRest(names.dropFirst().map(file))
    }

    @Test func onePortion() {
        portion("a", "b", "c", at: place)
        #expect(place.opened == [["a"], ["a", "b", "c"]])
    }

    @Test func twoPortionsInEveryOrder() {
        for (first, second) in [(["a", "b"], ["c", "d", "e"]), (["a", "b", "c"], ["d"]), (["a"], ["b", "c"])] {
            let (together, place) = (OpenedTogether(patience: .seconds(3600)), StandInPlace())
            for names in [first, second] {
                together.open(file(names[0]), at: place)
                together.openRest(names.dropFirst().map(file))
            }
            #expect(place.opened.last == first + second)
        }
    }

    @Test func threePortionsOfOneFile() {
        portion("a", at: place)
        portion("b", at: place)
        portion("c", at: place)
        #expect(place.opened == [["a"], ["a", "b"], ["a", "b", "c"]])
    }

    /// Both calls of the window first, then both of the delegate.
    @Test func thePortionsOverlap() {
        together.open(file("a"), at: place)
        together.open(file("c"), at: place)
        together.openRest([file("b")])
        together.openRest([file("d")])
        #expect(Set(place.opened.last ?? []) == ["a", "b", "c", "d"] && place.opened.last?.count == 4)
    }

    /// The delegate is told before the window.
    @Test func theRestComesFirst() {
        together.openRest([file("b"), file("c")])
        #expect(place.opened.isEmpty)
        together.open(file("a"), at: place)
        #expect(place.opened == [["a", "b", "c"]])
    }

    @Test func theRestComesWithoutAFirst() async throws {
        let quick = OpenedTogether(patience: .milliseconds(1))
        quick.register(place)
        quick.openRest([file("b"), file("c")])
        #expect(try await until { !place.opened.isEmpty })
        #expect(place.opened == [["b", "c"]])
        // and with no window at all they wait for one
        let none = OpenedTogether(patience: .seconds(3600))
        none.openRest([file("x")])
        let new = StandInPlace()
        #expect(none.register(new) && new.opened == [["x"]])
    }

    /// As the running program gets them: everything by the delegate, one portion right after another.
    @Test func portionsOfTheDelegateComeTogether() async throws {
        let quick = OpenedTogether(patience: .milliseconds(20))
        quick.register(StandInPlace())
        quick.register(place)
        quick.openRest([file("b"), file("d"), file("e")])
        quick.openRest([file("a"), file("c")])
        #expect(try await until { !place.opened.isEmpty })
        #expect(place.opened == [["b", "d", "e", "a", "c"]], "one window, once")
    }

    @Test func aWindowIsMadeWhenThereIsNone() async throws {
        let quick = OpenedTogether(patience: .milliseconds(1))
        quick.windowsComeBy { quick.register(place) }
        quick.openRest([file("a")])
        quick.openRest([file("b")])
        #expect(try await until { !place.opened.isEmpty })
        #expect(place.opened == [["a", "b"]])
    }

    @Test func theSameFileOnceMore() {
        portion("a", at: place)
        portion("a", at: place)
        together.openRest([URL(filePath: "/books/../books/a")])
        #expect(place.opened == [["a"]], "the analysis does not begin again")
        portion("b", "a", "b", at: place)
        #expect(place.opened.last == ["a", "b"])
    }

    /// The first one is the workbook of the window already, analyzed and not touched.
    @Test func aWorkbookThatIsOpenAlreadyIsAmongThem() {
        portion("a", at: place)
        #expect(place.load == .untouched)
        portion("b", "c", at: place)
        #expect(place.opened.last == ["a", "b", "c"])
    }

    @Test func aCancelledFileDoesNotComeBack() {
        portion("a", at: place)
        place.load = .empty
        portion("b", at: place)
        #expect(place.opened == [["a"], ["b"]])
    }

    @Test func aBatchThatWasTouchedIsNotStartedAgain() {
        portion("a", "b", at: place)
        place.takesMore = false
        let new = StandInPlace()
        place.onWindow = { [together] in together.register(new) }
        portion("c", at: place)
        #expect(place.opened.last == ["a", "b"] && new.opened == [["c"]])
    }

    // MARK: Later

    @Test func aLatePortionIsAnotherAction() async {
        let quick = OpenedTogether(patience: .milliseconds(1))
        let new = StandInPlace()
        place.onWindow = { quick.register(new) }
        portion("a", "b", at: place, to: quick)
        await quick.end?.value
        quick.open(file("c"), at: place)
        #expect(place.opened.last == ["a", "b"] && new.opened == [["c"]])

        // a workbook nobody has touched gives way
        let other = StandInPlace()
        quick.open(file("x"), at: other)
        await quick.end?.value
        quick.open(file("y"), at: other)
        #expect(other.opened == [["x"], ["y"]] && other.asked == 0)
    }

    // MARK: Work stays (М-2)

    @Test func anEmptyWindowComesBeforeANewOne() {
        place.load = .work
        let (closed, free) = (StandInPlace(), StandInPlace())
        closed.isGone = true
        for window in [free, place, closed] { together.register(window) }
        portion("a", "b", at: place)
        portion("c", at: place)  // the system still gives it to the window in front
        portion("d", at: free)
        #expect(place.opened.isEmpty && closed.opened.isEmpty && place.asked == 0)
        #expect(free.opened.last == ["a", "b", "c", "d"] && free.forward > 0)
    }

    @Test func portionsWaitForTheNewWindow() {
        place.load = .work
        together.register(place)
        portion("a", "b", at: place)
        portion("c", "a", at: place)
        #expect(place.asked == 1 && place.opened.isEmpty)
        let new = StandInPlace()
        #expect(together.register(new))
        #expect(new.opened == [["a", "b", "c"]])
        // one more after the window has come
        portion("d", at: place)
        #expect(new.opened.last == ["a", "b", "c", "d"] && place.asked == 1)
    }

    @Test func noWindowComesAndThePersonIsTold() async {
        let quick = OpenedTogether(patience: .milliseconds(1))
        place.load = .work
        quick.open(file("a"), at: place)
        quick.openRest([file("b")])
        await quick.windowEnd?.value
        #expect(place.refused == [["a", "b"]] && place.opened.isEmpty)
        #expect(!quick.register(StandInPlace()), "refused files come no more")
    }

    @Test func aWorkbookOfABatchGetsAWindowForItself() {
        final class Held: @unchecked Sendable { var log: [String] = [] }
        let held = Held()
        let together = OpenedTogether(
            patience: .seconds(3600),
            access: { url in
                held.log.append("start \(url.lastPathComponent)")
                return { held.log.append("stop \(url.lastPathComponent)") }
            })
        place.load = .work
        together.register(place)
        let folder = URL(filePath: "/books", directoryHint: .isDirectory)
        together.openApart(file("a"), through: folder, from: place)
        together.openApart(file("a"), through: folder, from: place)  // a double click
        together.openApart(file("b"), through: folder, from: place)
        #expect(place.asked == 2 && held.log == ["start books", "start books"])
        let (first, second) = (StandInPlace(), StandInPlace())
        #expect(together.register(first) && together.register(second))
        #expect(first.opened == [["a"]] && second.opened == [["b"]] && first.scopes == [folder])
        #expect(held.log.suffix(2) == ["stop books", "stop books"])
        // open already: only brought to the front
        together.openApart(file("a"), through: folder, from: place)
        #expect(first.forward == 1 && place.asked == 2)
        // into an empty window
        let empty = StandInPlace()
        together.register(empty)
        together.openApart(file("c"), through: folder, from: place)
        #expect(empty.opened == [["c"]] && empty.forward == 1 && place.asked == 2)
    }

    @Test func recentFilesObeyTheSameRule() {
        var made = 0
        together.openRecent(file("a")) { made += 1 }
        #expect(made == 1)
        together.register(place)
        #expect(place.opened == [["a"]])
        let busy = StandInPlace()
        (busy.load, busy.isFront) = (.work, true)
        let free = StandInPlace()
        together.register(busy)
        together.register(free)
        together.openRecent(file("b")) { made += 1 }
        #expect(busy.opened.isEmpty && free.opened == [["b"]] && made == 1)
    }

    @Test func oneWindowKeepsTheProgram() async {
        let other = StandInPlace()
        together.register(place)
        together.register(other)
        #expect(await together.mayQuit())
        other.mayGo = false
        #expect(await !together.mayQuit())
        other.isGone = true
        #expect(await together.mayQuit())
    }
}
