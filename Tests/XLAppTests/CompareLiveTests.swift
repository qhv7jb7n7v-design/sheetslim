import AppKit
import SwiftUI
import Synchronization
import Testing
import XLCore
import XLReport

@testable import XLApp

// The whole way with the real comparison: two files, the list, the workbook with marks.

@MainActor private final class OnePlace: SavePanel {
    let place: URL
    init(_ place: URL) { self.place = place }
    func choose(_ request: SavePanelRequest) async -> URL? { place }
    func refuse(title: String, message: String) async { Issue.record("refused: \(message)") }
}

/// Holds the comparison at its first step until it is let go.
private final class Gate: Sendable {
    private let isOpen = Mutex(false)
    private let isReached = Mutex(false)

    func open() { isOpen.withLock { $0 = true } }
    var reached: Bool { isReached.withLock { $0 } }

    func wait() {
        isReached.withLock { $0 = true }
        while !isOpen.withLock({ $0 }) { usleep(500) }
    }
}

@MainActor @Suite(.serialized) struct CompareLiveTests {
    /// A workbook of the public corpus and the same one with a value, a date and a text changed.
    private struct Pair {
        let folder: Workfolder
        let old: URL
        let new: URL
        var target: URL { folder.url.appending(path: "marked.xlsx") }

        init() throws {
            folder = try Workfolder()
            old = folder.url.appending(path: "old.xlsx")
            new = folder.url.appending(path: "new.xlsx")
            let corpus = AnalysisFixtures.url("").deletingLastPathComponent().appending(path: "Corpus/public")
            for copy in [old, new] {
                try FileManager.default.copyItem(at: corpus.appending(path: "calamine/pivots.xlsx"), to: copy)
            }
            let part = "xl/worksheets/sheet5.xml"
            let text = try String(contentsOf: run("unzip", "-p", new.path, part), encoding: .utf8)
            let edited =
                text
                .replacing(#"<c r="D2"><v>10</v></c>"#, with: #"<c r="D2"><v>12.5</v></c>"#)
                .replacing(#"<c r="E3"><v>2.012</v></c>"#, with: "")
            #expect(edited != text)
            let file = folder.url.appending(path: part)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(edited.utf8).write(to: file)
            _ = try run("zip", "-q", new.path, part)
        }

        /// The output is in a file: a pipe would have to be emptied meanwhile.
        private func run(_ tool: String, _ arguments: String...) throws -> URL {
            let output = folder.url.appending(path: "output")
            try Data().write(to: output)
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/\(tool)")
            process.arguments = arguments
            process.currentDirectoryURL = folder.url
            process.standardOutput = try FileHandle(forWritingTo: output)
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return output
        }
    }

    private func desk(_ pair: Pair, language: ReportLanguage = .en, gate: Gate? = nil) -> CompareDesk {
        let live = CompareEngine.live(language: language)
        let engine = CompareEngine { old, new, options, progress in
            await live.compare(old, new, options) { phase, fraction in
                gate?.wait()
                progress(phase, fraction)
            }
        }
        let session = AnalysisSession(language: language)
        return CompareDesk(
            session: session,
            batch: BatchDesk(session: session, batch: .live(language: language), choose: { _ in nil }),
            model: CompareModel(engine: engine, language: language, quitGuard: QuitGuard(), say: { _ in }),
            panel: OnePlace(pair.target), choose: { _ in [] }, quitGuard: QuitGuard())
    }

    private func begin(_ desk: CompareDesk, _ old: URL, _ new: URL) async {
        desk.open()
        desk.model.put([old], into: .old)
        await desk.model.looking?.value
        desk.model.put([new], into: .new)
        await desk.model.looking?.value
        desk.perform(.compare)
    }

    private func names(_ folder: Workfolder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
    }

    @Test func fromTwoFilesToTheWorkbookWithMarks() async throws {
        let pair = try Pair()
        defer { pair.folder.remove() }
        let before = try [pair.old, pair.new].map { try Data(contentsOf: $0) }
        let files = try names(pair.folder)
        let desk = desk(pair)
        await begin(desk, pair.old, pair.new)
        await desk.model.task?.value
        #expect(desk.model.phase == .compared)
        let sections = try #require(desk.model.listing).sections
        #expect(sections.map(\.title) == ["DataSheet"])
        #expect(sections.first?.lines.map(\.place) == ["D2", "E3"])
        #expect(sections.first?.lines.first?.after == "12.5" && sections.first?.lines.last?.after == nil)

        guard case .result(let screen) = ComparePresenter(language: .en).screen(desk.model) else { return }
        #expect(screen.notCompared?.hasPrefix("Not compared: ") == true)

        desk.perform(.save)
        await desk.panelTask?.value
        await desk.model.task?.value
        guard case .saved(let saved) = desk.model.phase else {
            Issue.record("not saved: \(desk.model.phase)")
            return
        }
        #expect(saved.url == pair.target && saved.markedCells == 2 && saved.droppedLines == 0)
        #expect(try names(pair.folder) == (files + ["marked.xlsx"]).sorted(), "no temporary file is left")
        #expect(try [pair.old, pair.new].map { try Data(contentsOf: $0) } == before)

        // the workbook is a workbook: compared with the new version it has one more sheet and the same cells
        desk.perform(.another)
        desk.model.put([pair.new], into: .old)
        await desk.model.looking?.value
        desk.model.put([pair.target], into: .new)
        await desk.model.looking?.value
        desk.perform(.compare)
        await desk.model.task?.value
        let marked = try #require(desk.model.listing)
        #expect(marked.sections.allSatisfy { $0.lines.allSatisfy { $0.group != .cells && $0.group != .rows } })
        #expect(marked.sections.contains { $0.title.contains(saved.sheetName) })
    }

    @Test func cancelledWhileItReads() async throws {
        let pair = try Pair()
        defer { pair.folder.remove() }
        let files = try names(pair.folder)
        let gate = Gate()
        defer { gate.open() }
        let desk = desk(pair, gate: gate)
        await begin(desk, pair.old, pair.new)
        #expect(try await until { gate.reached })
        let task = desk.model.task
        desk.perform(.cancel)
        #expect(desk.model.isCancelling)
        gate.open()
        await task?.value
        #expect(desk.model.phase == .choosing && desk.model.canCompare && desk.model.result == nil)
        #expect(try names(pair.folder) == files)
    }

    @Test func theWindowIsClosedWhileItReads() async throws {
        let pair = try Pair()
        defer { pair.folder.remove() }
        let gate = Gate()
        defer { gate.open() }
        let desk = desk(pair, gate: gate)
        let session = AnalysisSession(language: .en)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: IntakeScreen(session: session, compare: desk))
        for _ in 0..<5 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        await begin(desk, pair.old, pair.new)
        #expect(try await until { gate.reached })
        let task = desk.model.task
        window.close()
        #expect(!desk.model.isActive)
        gate.open()
        await task?.value
        #expect(desk.model.result == nil && !desk.model.isActive)
    }

    /// With XLOPT_COMPARE_PAIRS=<folder> and XLOPT_COMPARE_SHOTS=<folder>: pictures of the comparison of real workbooks.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["XLOPT_COMPARE_PAIRS"] != nil), arguments: ["12", "16"],
        ReportLanguage.allCases)
    func picturesOfRealWorkbooks(number: String, language: ReportLanguage) async throws {
        let environment = ProcessInfo.processInfo.environment
        let pairs = URL(filePath: try #require(environment["XLOPT_COMPARE_PAIRS"]))
        let shots = URL(filePath: try #require(environment["XLOPT_COMPARE_SHOTS"]))
        let pair = try Pair()
        defer { pair.folder.remove() }
        let desk = desk(pair, language: language)
        await begin(
            desk, pairs.appending(path: "\(number)-old.xlsx"), pairs.appending(path: "\(number)-new.xlsx"))
        let start = ContinuousClock.now
        await desk.model.task?.value
        print("comparison \(number): \(ContinuousClock.now - start)")
        #expect(desk.model.phase == .compared)
        try draw(desk, shots.appending(path: "\(number)-list-\(language.rawValue).png"), height: 1_000)
        try draw(desk, shots.appending(path: "\(number)-list-\(language.rawValue)-dark.png"), height: 600, dark: true)
        desk.model.foldRecalculated(isOpen: true)
        for section in desk.model.listing?.sections ?? [] { desk.model.fold(section.id, isOpen: false) }
        try draw(desk, shots.appending(path: "\(number)-folded-\(language.rawValue).png"), height: 800)
        desk.perform(.save)
        await desk.panelTask?.value
        await desk.model.task?.value
        try draw(desk, shots.appending(path: "\(number)-saved-\(language.rawValue).png"), height: 600)
    }

    private func draw(_ desk: CompareDesk, _ file: URL, height: CGFloat, dark: Bool = false) throws {
        let host = NSHostingView(
            rootView: CompareRootView(desk: desk).background(Color(.windowBackgroundColor)))
        host.sizingOptions = []
        let size = NSSize(width: 900, height: height)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        }
        try png(of: host, file.lastPathComponent).write(to: file)
    }
}
