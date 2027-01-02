import AppKit
import Observation
import UniformTypeIdentifiers
import XLCore
import XLReport

/// The window's side of the comparison (design 10.1, section 8): the way in and out, the panels, what is done with the
/// saved workbook. The comparison is over the workbook or the batch of the window: only one of them is at work.
@MainActor @Observable
final class CompareDesk {
    let model: CompareModel
    /// The disk is slow to answer about the chosen place.
    private(set) var isCheckingPlace = false

    @ObservationIgnored private let session: AnalysisSession
    @ObservationIgnored private let batch: BatchDesk
    @ObservationIgnored private let panel: any SavePanel
    @ObservationIgnored private let pick: @MainActor (CompareSide) async -> [URL]
    @ObservationIgnored private let excel: ExcelOpener
    @ObservationIgnored private let reveal: @MainActor (URL) -> Void
    @ObservationIgnored private let quitGuard: QuitGuard
    @ObservationIgnored private let patience: Duration
    /// A panel is open or the chosen place is looked at; tests wait for it.
    private(set) var panelTask: Task<Void, Never>?
    /// The report or the start of Excel; tests wait for it.
    @ObservationIgnored private(set) var errand: Task<Void, Never>?

    init(
        session: AnalysisSession, batch: BatchDesk, model: CompareModel, panel: any SavePanel,
        choose: @escaping @MainActor (CompareSide) async -> [URL], excel: ExcelOpener = .system,
        reveal: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        quitGuard: QuitGuard = .shared, patience: Duration = .milliseconds(300)
    ) {
        self.session = session
        self.batch = batch
        self.model = model
        self.panel = panel
        pick = choose
        self.excel = excel
        self.reveal = reveal
        self.quitGuard = quitGuard
        self.patience = patience
    }

    /// The desk of the program.
    convenience init(session: AnalysisSession, batch: BatchDesk, in book: BookWindow) {
        let language = session.language
        self.init(
            session: session, batch: batch, model: CompareModel(engine: .live(language: language), language: language),
            panel: AppSavePanel(book: book), choose: { await Self.openPanel($0, language: language, in: book) })
    }

    private static func openPanel(_ side: CompareSide, language: ReportLanguage, in book: BookWindow) async -> [URL] {
        let localizer = Localizer(language: language)
        let panel = NSOpenPanel()
        // the two that are refused are here too: the screen says what to do with them
        panel.allowedContentTypes = ["xlsx", "xlsm", "xltx", "xltm", "xlsb", "xls"].compactMap {
            UTType(filenameExtension: $0)
        }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = localizer.t(.comparePanelChoose)
        panel.message = localizer.t(side == .old ? .comparePanelChooseOld : .comparePanelChooseNew)
        return await book.present(HostedPanel(panel), patience: .seconds(1)) == .OK ? panel.urls : []
    }

    // MARK: In and out

    /// Whether the window may show the comparison: nothing is being written, no panel of the workbook is open.
    var canOpen: Bool {
        !model.isActive && session.optimization?.isWriting != true && session.optimization?.isChoosing != true
            && !batch.batch.isWriting && batch.choosing == nil
    }

    func open() {
        guard canOpen else { return }
        session.close()
        batch.batch.shutDown()
        model.start()
    }

    /// A workbook comes from Finder or the Dock. It takes the window only if nothing is lost by it: no workbook is chosen
    /// yet, or the workbook with marks is saved. False: the comparison stays, and the file needs another window.
    func giveWay() -> Bool {
        guard model.isActive else { return true }
        guard panelTask == nil else { return false }
        switch model.phase {
        case .choosing: guard model.slot(.old).isEmpty, model.slot(.new).isEmpty else { return false }
        case .saved: break
        case .comparing, .compared, .writing, .stopped: return false
        }
        model.shutDown()
        return true
    }

    /// No other window took the file: the person is told why it is not open. A comparison that has ended since then has
    /// no place for the words, and nothing stands in the way of the file any more.
    func refuse(_ file: URL) {
        model.tell(model.isWriting ? .waitForWrite : .fileWaits(file.lastPathComponent))
    }

    /// ⌘O: a file for the place that is free, or another new version.
    var canChoose: Bool { model.isActive && model.phase == .choosing && panelTask == nil }

    func chooseNext() { choose(model.slot(.old).isEmpty ? .old : .new) }

    func choose(_ side: CompareSide) {
        guard canChoose else { return }
        panelTask = Task { [weak self, pick] in
            let urls = await pick(side)
            guard let self else { return }
            panelTask = nil
            if !urls.isEmpty { model.put(urls, into: side) }
        }
    }

    /// The window is closed.
    func windowClosed() {
        panelTask?.cancel()
        model.shutDown()
    }

    // MARK: The buttons

    func perform(_ action: CompareAction) {
        // the sheet of a panel takes the keys, but a command of the menu may still come
        guard panelTask == nil || action == .cancel else { return }
        switch action {
        case .compare: model.compare()
        case .cancel: model.cancel()
        case .back: if !model.back() { model.shutDown() }
        case .another: model.another()
        case .save: save()
        case .saveReport: saveReport()
        case .showInFinder: if let url = savedURL { reveal(url) }
        case .openInExcel: openInExcel()
        }
    }

    private var savedURL: URL? { if case .saved(let saved) = model.phase { saved.url } else { nil } }

    private var target: CompareTarget? {
        guard let old = model.old.file, let new = model.new.file else { return nil }
        return CompareTarget(old: old, new: new, language: model.language)
    }

    /// The panel only names the place; it is looked at before anything is written, and asked for again after a refusal.
    private func save() {
        guard model.canSave, let target else { return }
        let localizer = Localizer(language: model.language)
        panelTask = Task { [weak self, panel] in
            defer { self?.panelTask = nil }
            while !Task.isCancelled {
                guard let url = await panel.choose(target.bookPanel()), let self,
                    let refusal = await look(at: url, target), !Task.isCancelled
                else { return }
                guard let reason = refusal.reason else {
                    // a window that was closed meanwhile has no comparison any more: `write` does nothing then
                    return model.write(to: url)
                }
                await panel.refuse(title: localizer.t(.compareTargetTitle), message: target.words(reason))
            }
        }
    }

    private struct Look: Sendable {
        let reason: CompareTarget.Refusal?
    }

    /// nil: the person did not wait for the disk.
    private func look(at url: URL, _ target: CompareTarget) async -> Look? {
        let patience = patience
        let signal = Task { [weak self] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self?.isCheckingPlace = true }
        }
        defer {
            signal.cancel()
            isCheckingPlace = false
        }
        return await OffMain.run { Look(reason: target.refusal(url)) }
    }

    /// "Cancel" of the wait for the disk.
    func stopChecking() { if isCheckingPlace { panelTask?.cancel() } }

    private func saveReport() {
        guard let result = model.result, let target else { return }
        let localizer = Localizer(language: model.language)
        panelTask = Task { [weak self, panel, quitGuard] in
            defer { self?.panelTask = nil }
            guard let url = await panel.choose(target.reportPanel()), let self, !Task.isCancelled else { return }
            let model = model
            // the program may be told to quit right after the panel
            errand = quitGuard.guarded(cleans: true) {
                let outcome = await OffMain.run {
                    Result { try ReportWriter.write(try target.reportFile(result.report()), to: url) }
                }
                switch outcome {
                case .success: model.tell(.reportSaved(url.lastPathComponent))
                case .failure(let error): model.tell(.failure(ReportWriter.failureText(error, localizer: localizer)))
                case nil: break
                }
            }
        }
    }

    var hasExcel: Bool { excel.isAvailable }

    private func openInExcel() {
        guard let url = savedURL else { return }
        let localizer = Localizer(language: model.language)
        errand = Task { [excel, model] in
            guard let failure = await excel.open(url) else { return }
            model.tell(.failure(ExcelOpener.message(failure, localizer: localizer)))
        }
    }
}
