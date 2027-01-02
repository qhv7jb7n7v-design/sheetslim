import Foundation

/// What a file from outside would take away from the person if it took the window (design 10.2, М-2). The one rule for
/// Finder, the Dock and "Open Recent".
enum WindowLoad: Equatable {
    /// Nothing is there.
    case empty
    /// A workbook that was only opened, or a comparison nobody has begun: another file may take its place.
    case untouched
    /// Ticks, a batch, a comparison, a repair, a result, a write: the file goes to another window.
    case work
}

/// A window as the files that come from outside see it.
@MainActor protocol FilePlace: AnyObject {
    var load: WindowLoad { get }
    /// What came a moment ago is still as it came, and the rest of it may be added.
    var takesMore: Bool { get }
    /// The window is closed.
    var isGone: Bool { get }
    var isFront: Bool { get }
    /// `scope`: what the access to the files comes from, when that is not the files themselves.
    func open(_ files: [URL], through scope: URL?)
    /// Whether this one workbook is what the window has.
    func shows(_ file: URL) -> Bool
    /// The system brings the window that got the address to the front; this one is to be over it.
    func comeForward()
    func makeWindow()
    /// No other window took the files: the person is told.
    func refuse(_ files: [URL])
    /// The words of an earlier refusal are out of date.
    func forgetRefusal()
    /// Asks about a repaired copy that is not saved. False: the program stays.
    func mayQuit() async -> Bool
}

extension FilePlace {
    var isGone: Bool { false }
    var isFront: Bool { false }
    func shows(_ file: URL) -> Bool { false }
    func comeForward() {}
    func makeWindow() {}
    func refuse(_ files: [URL]) {}
    func forgetRefusal() {}
    func mayQuit() async -> Bool { true }
}
