import AppKit
import XLReport

/// All that one window has, for the files that come from outside and for the question about a repaired copy that is not
/// saved (design 10.2, М-2 and Л-9). Asks the models themselves: nothing here waits for the window to be drawn.
@MainActor final class WindowPlace: FilePlace {
    /// What the window is about to do with the repaired workbook in it.
    enum Leaving: Equatable {
        case close, quit
        /// Another workbook or a comparison in this window.
        case another
    }

    enum Answer: Equatable {
        case stay, leave
        /// The copy first; then what was begun goes on.
        case save
    }

    private let session: AnalysisSession
    private let many: BatchDesk
    private let compare: CompareDesk
    private let simple: SimpleDesk
    private let book: BookWindow
    private let ask: @MainActor (Leaving, _ fileName: String, _ canSave: Bool) async -> Answer
    /// "New Window"; given by the screen, which has the action.
    var bringWindow: @MainActor () -> Void = {}
    private var isAsking = false
    /// Tests wait for it.
    private(set) var question: Task<Void, Never>?
    /// "Save…" of the question before the program quits; tests wait for it.
    private(set) var saving: Task<Void, Never>?

    init(
        session: AnalysisSession, many: BatchDesk, compare: CompareDesk, simple: SimpleDesk, book: BookWindow,
        ask: (@MainActor (Leaving, String, Bool) async -> Answer)? = nil
    ) {
        self.session = session
        self.many = many
        self.compare = compare
        self.simple = simple
        self.book = book
        let localizer = Localizer(language: session.language)
        self.ask = ask ?? { await Self.alert($0, fileName: $1, canSave: $2, localizer: localizer, in: book) }
    }

    // MARK: What is there

    var load: WindowLoad {
        // a list, a question or a panel of what is under it
        if book.window?.attachedSheet != nil { return .work }
        if compare.model.isActive { return isCompareUntouched ? .untouched : .work }
        let inside = many.load
        return inside == .untouched && hasSteps ? .work : inside
    }

    private var isCompareUntouched: Bool {
        compare.model.phase == .choosing && compare.panelTask == nil
            && compare.model.slot(.old).isEmpty && compare.model.slot(.new).isEmpty
    }

    /// The person is at the questions or has allowed the change of a signed workbook: the session knows of neither.
    private var hasSteps: Bool {
        guard let model = session.optimization else { return false }
        if simple.step(of: model) == .permissions { return true }
        return simple.plan(for: model)?.questions.contains {
            $0.opportunities.isEmpty && simple.flow.isOn($0, model: model)
        } == true
    }

    var takesMore: Bool {
        guard many.batch.isActive else { return load != .work }
        return book.window?.attachedSheet == nil && !compare.model.isActive && many.takesMore
    }

    var isGone: Bool { book.isGone }
    var isFront: Bool { book.window?.isKeyWindow == true || book.window?.isMainWindow == true }

    func shows(_ file: URL) -> Bool {
        session.given?.standardizedFileURL.path == file.standardizedFileURL.path
    }

    // MARK: Files

    func open(_ files: [URL], through scope: URL?) {
        // only one that nobody has begun gives way; any other keeps the window
        guard compare.giveWay() else { return refuse(files) }
        many.open(files, through: scope)
    }

    /// Dropped on the window or chosen in its panel: the person means this window.
    func take(_ files: [URL]) {
        if compare.model.isActive {
            compare.model.put(files, into: nil)
        } else {
            leave { [many] in many.open(files) }
        }
    }

    func openComparison() { leave { [compare] in compare.open() } }

    func comeForward() { Task { await book.comeForward() } }

    func makeWindow() { bringWindow() }

    func refuse(_ files: [URL]) {
        guard compare.model.isActive else { return session.tellWaiting(files) }
        if files.count == 1, let file = files.first { return compare.refuse(file) }
        compare.model.tell(.fileWaits(files.map(\.lastPathComponent).joined(separator: ", ")))
    }

    func forgetRefusal() { session.forgetWaiting() }

    // MARK: A repaired copy that is not saved

    /// Before the window closes. Also while the copy is being written: closing would cancel that.
    var asksToClose: Bool { session.hasUnsavedRepair }

    func mayClose() async -> Bool { await mayLose(.close) }

    /// A write that is on its way is asked about by the program itself.
    func mayQuit() async -> Bool {
        guard session.hasUnsavedRepair, !isWriting else { return true }
        book.window?.makeKeyAndOrderFront(nil)
        return await mayLose(.quit)
    }

    private var isWriting: Bool { session.optimization?.isWriting == true }

    /// At once when there is nothing to lose. A file that comes during a write is refused by the desk with words.
    func leave(_ action: @escaping @MainActor () -> Void) {
        guard session.hasUnsavedRepair, !isWriting else { return action() }
        question = Task {
            if await mayLose(.another) { action() }
        }
    }

    private func mayLose(_ leaving: Leaving) async -> Bool {
        guard session.hasUnsavedRepair else { return true }
        guard !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        switch await ask(leaving, session.given?.lastPathComponent ?? "", session.savableRepair != nil) {
        case .leave: return true
        // saved meanwhile, or the window is gone: there is nothing to keep
        case .stay: return !session.hasUnsavedRepair
        case .save where leaving == .quit:
            saveAfterQuit()
            return false
        case .save: return await save()
        }
    }

    /// The system waits for the answer and shows no panel meanwhile: the program stays, and the window comes forward
    /// with the panel.
    private func saveAfterQuit() {
        saving = Task {
            await book.comeForward()
            // another question may be there by now: the panel would be under it
            guard !isAsking else { return }
            isAsking = true
            defer { isAsking = false }
            _ = await save()
        }
    }

    /// True: the copy is saved. Cancelled or failed, the window stays and shows what it was.
    private func save() async -> Bool {
        guard session.hasUnsavedRepair else { return true }
        guard let model = simple.saveRepaired(of: session) else { return false }
        // the panel, the sheet before it and the write belong to the screen; here only their end is awaited
        while !book.isGone, model.isChoosing || model.isWriting {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if case .result = model.phase { return true }
        return false
    }

    private static func alert(
        _ leaving: Leaving, fileName: String, canSave: Bool, localizer: Localizer, in book: BookWindow
    ) async -> Answer {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let words = words(leaving, fileName: fileName, localizer: localizer)
        alert.messageText = words.title
        alert.informativeText = words.message
        // the first one is the default button: nothing is lost with it
        var answers: [Answer] = [.stay, .leave]
        if canSave {
            answers.insert(.save, at: 0)
            alert.addButton(withTitle: words.save)
        }
        let stay = alert.addButton(withTitle: words.stay)
        if canSave { stay.keyEquivalent = "\u{1b}" }
        alert.addButton(withTitle: words.leave).hasDestructiveAction = true
        let response = await book.present(HostedPanel(alert))
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return answers.indices.contains(index) ? answers[index] : .stay
    }

    static func words(_ leaving: Leaving, fileName: String, localizer: Localizer) -> (
        title: String, message: String, save: String, stay: String, leave: String
    ) {
        let (title, button): (UIKey, UIKey) =
            switch leaving {
            case .close: (.quitUnsavedCloseTitle, .quitUnsavedCloseButton)
            case .quit: (.quitUnsavedQuitTitle, .quitUnsavedQuitButton)
            case .another: (.quitUnsavedAnotherTitle, .quitUnsavedAnotherButton)
            }
        return (
            localizer.t(title), localizer.t(.quitUnsavedMessage, [.literal(TextSafety.line(fileName))]),
            localizer.t(.quitUnsavedSave), localizer.t(.quitUnsavedStay), localizer.t(button)
        )
    }
}
