import SwiftUI
import UniformTypeIdentifiers
import XLReport

/// A window: takes a file by drop, the open panel or the system, shows the analysis and then the report
/// (design 1.7 §2).
struct IntakeScreen: View {
    @State private var session: AnalysisSession
    /// Above the switch of the views: the steps, the signature and the refusals outlive it.
    @State private var desk: SimpleDesk
    /// Where the panels of this screen go.
    @State private var book: BookWindow
    @State private var many: BatchDesk
    /// Two versions of a workbook; over the workbook and the batch while it is active.
    @State private var compare: CompareDesk
    /// All of this as one: for the files from outside, and for what must not be lost.
    @State private var place: WindowPlace
    private let recent: RecentBooks?
    @AppStorage private var mode: ViewMode
    @State private var isChoosing = false
    @State private var isTargeted = false
    @Environment(\.openWindow) private var openWindow

    init(
        session: AnalysisSession? = nil, desk: SimpleDesk? = nil, many: BatchDesk? = nil,
        compare: CompareDesk? = nil, recent: RecentBooks? = nil, defaults: UserDefaults = .standard
    ) {
        let session = session ?? AnalysisSession(language: Localizer.app.language)
        let book = BookWindow()
        _session = State(initialValue: session)
        let many = many ?? BatchDesk(session: session, in: book)
        _many = State(initialValue: many)
        let compare = compare ?? CompareDesk(session: session, batch: many, in: book)
        _compare = State(initialValue: compare)
        let desk = desk ?? SimpleDesk()
        _desk = State(initialValue: desk)
        _place = State(
            initialValue: WindowPlace(session: session, many: many, compare: compare, simple: desk, book: book))
        self.recent = recent
        _book = State(initialValue: book)
        _mode = AppStorage(wrappedValue: ViewMode.initial, ViewMode.key, store: defaults)
    }

    private var hasReport: Bool {
        if case .report = session.state { true } else { false }
    }

    /// `IntakeOpeningView` is over the screen.
    private var isWaiting: Bool {
        session.opening != nil || session.optimization?.isCheckingPlace == true || compare.isCheckingPlace
    }

    private var localizer: Localizer { Localizer(language: session.language) }

    var body: some View {
        content
            // Esc, Enter and the rest of the keys belong to what is over the screen
            .disabled(isWaiting)
            .frame(minWidth: WindowMetrics.minimumWidth, maxWidth: .infinity)
            .frame(minHeight: WindowMetrics.minimumHeight, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let notice = session.refused {
                    IntakeBanner(text: IntakeText(localizer: localizer).notice(notice))
                } else if let count = session.openedFirstOf {
                    IntakeBanner(text: IntakeText(localizer: localizer).openedFirst(of: count))
                }
            }
            // the whole window takes files, also during an analysis and over a report
            .acceptsDroppedFiles(isTargeted: $isTargeted) { [place] in place.take($0) }
            // any data: Preflight tells the type, not the extension
            .fileImporter(
                isPresented: $isChoosing, allowedContentTypes: [.data, .folder], allowsMultipleSelection: true
            ) { choice in
                // a failure of the panel leaves the window as it was
                if case .success(let files) = choice { place.take(files) }
            }
            // SwiftUI calls this once, with the first of the files the system opens together: no "first of N" here
            .onOpenURL { OpenedTogether.shared.open($0, at: place) }
            // this window may be the one a file waits for
            .onAppear(perform: appeared)
            // a file from Finder or the Dock comes to a window that is there; `WindowPlace` says whether it may stay
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .focusedSceneValue(\.intakeOpen, openAction)
            .focusedSceneValue(\.compareOpen, compare.canOpen ? CompareOpenAction { place.openComparison() } : nil)
            // the empty window and the analysis are the same in both views: nothing to switch there
            .toolbar {
                if hasReport {
                    ToolbarItem { ViewModeSwitch(mode: $mode, localizer: localizer) }
                }
            }
            .modifier(SimpleDeskRefresh(desk: desk, session: session, mode: mode))
            .modifier(RepairSpeech(session: session, desk: desk, mode: mode))
            // ⇧⌘E, the toolbar button and the save panel of the report
            .exportingReport(of: session, in: book)
            .modifier(RepairListSaving(session: session, book: book))
            // a disk that is slow to answer about a file that was dropped: the wait is seen and can be cancelled
            .overlay {
                if let name = session.opening {
                    IntakeOpeningView(
                        text: localizer.t(.analyzeOpening, [.literal(TextSafety.line(name))]),
                        cancelTitle: localizer.t(.analyzeCancel), cancel: session.cancel)
                } else if session.optimization?.isCheckingPlace == true {
                    // the place for the copy is being checked on a slow disk: back to the plan is the way out
                    IntakeOpeningView(
                        text: localizer.t(.analyzeCheckingPlace), cancelTitle: localizer.t(.analyzeCancel),
                        cancel: { session.optimization?.backToPlan() })
                } else if compare.isCheckingPlace {
                    IntakeOpeningView(
                        text: localizer.t(.analyzeCheckingPlace), cancelTitle: localizer.t(.analyzeCancel),
                        cancel: compare.stopChecking)
                }
            }
            // the sheet of confirmations, the save panel of the copy, ⌘S
            .optimizeFlow(of: session, in: book)
            // ⌘S of the simple view: outside, to win over the one of `optimizeFlow`
            .modifier(SimpleSaveCommand(desk: desk, session: session, mode: mode))
            // the commands of the menu do not know that the screen is off; the outer value wins, but only if not nil
            .focusedSceneValue(\.optimizeSave, outerSave)
            .focusedSceneValue(\.simpleQuestions, isWaiting ? SimpleQuestionsAction(items: []) { _, _ in } : nil)
            .background {
                AppKitBacked {
                    BookWindowMark(book: book) { [weak session, weak many, weak compare] in
                        session?.windowClosed()
                        many?.windowClosed()
                        compare?.windowClosed()
                    }
                    .accessibilityHidden(true)
                }
            }
            // the end of an analysis is spoken: the screen changes with no action of the user
            .onChange(of: announcement) { _, words in
                if let words { Announcement.post(words) }
            }
            .onChange(of: many.stage) {
                if let words = many.news { Announcement.post(words) }
            }
    }

    private var isBatch: Bool { many.batch.isActive }

    /// ⌘S of what is on the screen instead of a workbook; nil leaves it to the workbook.
    private var outerSave: OptimizeSaveAction? {
        if isWaiting { return OptimizeSaveAction {} }
        if compare.model.isActive {
            let canSave = compare.model.canSave && compare.panelTask == nil
            return OptimizeSaveAction { if canSave { compare.perform(.save) } }
        }
        guard isBatch, many.canSave else { return nil }
        return OptimizeSaveAction { many.perform(.save) }
    }

    /// ⌘O; over a comparison it fills the two places.
    private var openAction: IntakeOpenAction? {
        guard compare.model.isActive else { return IntakeOpenAction { isChoosing = true } }
        return compare.canChoose ? IntakeOpenAction { compare.chooseNext() } : nil
    }

    private func appeared() {
        place.bringWindow = { openWindow(id: RootView.windowID) }
        book.asksToClose = { [weak place] in place?.asksToClose == true }
        book.mayClose = { [weak place] in await place?.mayClose() ?? true }
        session.onOpened = { [weak recent] in recent?.note($0) }
        many.openElsewhere = { [weak place, weak many] book in
            guard let place else { return }
            OpenedTogether.shared.openApart(book, through: many?.scope(of: book), from: place)
        }
        if OpenedTogether.shared.register(place) { place.comeForward() }
    }

    private var announcement: String? {
        Announcement.words(
            for: session.state, openedFirstOf: session.openedFirstOf, refused: session.refused,
            hasRepair: session.repair != nil, localizer: localizer)
    }

    private var returnToBook: (@MainActor () -> Void)? {
        guard session.repair?.isOptional == true else { return nil }
        return { session.returnToBook() }
    }

    @ViewBuilder private var content: some View {
        if compare.model.isActive {
            CompareRootView(desk: compare)
                .navigationTitle(localizer.t(.compareWindow))
        } else if isBatch {
            BatchRootView(
                snapshot: many.batch.snapshot, language: session.language,
                openElsewhere: { many.openElsewhere($0) }, perform: { many.perform($0) })
        } else {
            single
        }
    }

    @ViewBuilder private var single: some View {
        switch session.state {
        case .empty:
            empty(nil)
        case .notice(let notice):
            empty(notice)
        case .analyzing(let progress):
            IntakeProgressView(localizer: localizer, progress: progress, cancel: session.cancel)
                .navigationTitle(TextSafety.line(progress.fileName))
        case .report(let result):
            // another file starts at the overview
            IntakeReport(
                result: result, language: session.language, optimization: session.optimization,
                repair: session.repair, openRepair: { desk.openRepair(of: session) },
                adaptation: session.repair == nil ? session.adaptation : nil,
                openAdaptation: { desk.openAdaptation(of: session) },
                returnToBook: returnToBook,
                reopen: { session.reopenSource() },
                simple: mode == .simple || desk.isRepairOpen(in: session)
                    ? SimpleContext(session: session, desk: desk, isOverReport: mode == .advanced) : nil
            )
            .equatable()
            .id("\(result.file.name.value)\n\(result.file.sha256 ?? "")")
        }
    }

    private func empty(_ notice: IntakeNotice?) -> some View {
        IntakeEmptyView(
            localizer: localizer, notice: notice, isTargeted: isTargeted,
            choose: { isChoosing = true }, dismiss: session.cancel, compare: { place.openComparison() }
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if VersionReminder.shared.isShown {
                VersionBanner(
                    localizer: localizer, open: { ReleasesPage.open() }, hide: { VersionReminder.shared.hide() })
            }
        }
    }
}
