import AppKit
import Foundation
import PDFKit
import SwiftUI
import Synchronization
import Testing
import XLCore
import XLReport

@testable import XLApp

/// Answers for the person at the save panel.
@MainActor private final class Panel: SavePanel {
    var places: [URL] = []
    private(set) var requests: [SavePanelRequest] = []
    private(set) var refusals: [String] = []

    func choose(_ request: SavePanelRequest) async -> URL? {
        requests.append(request)
        return places.isEmpty ? nil : places.removeFirst()
    }

    func refuse(title: String, message: String) async { refusals.append(message) }
}

@MainActor @Suite(.serialized) struct CompareDeskTests {
    @MainActor private struct Bench {
        let folder: Workfolder
        let old: URL
        let new: URL
        let session = AnalysisSession(language: .en)
        let panel = Panel()
        let batch: BatchDesk
        let desk: CompareDesk
        var model: CompareModel { desk.model }

        init(
            _ compared: Compared = CompareSamples.compared(), excel: ExcelOpener? = nil,
            reveal: @escaping @MainActor (URL) -> Void = { _ in }
        ) throws {
            folder = try Workfolder()
            old = folder.url.appending(path: "Смета v1.xlsx")
            new = folder.url.appending(path: "Смета v2.xlsm")
            try FileManager.default.copyItem(at: AnalysisFixtures.url("F-01/pos_xlsx_minimal.xlsx"), to: old)
            try FileManager.default.copyItem(at: AnalysisFixtures.url("F-01/pos_xlsm_minimal.xlsm"), to: new)
            let (old, new) = (old, new)
            batch = BatchDesk(session: session, batch: .live(language: .en), choose: { _ in nil })
            desk = CompareDesk(
                session: session, batch: batch,
                model: CompareModel(
                    engine: CompareStandIn(.success(compared)).engine, language: .ru, quitGuard: QuitGuard(),
                    say: { _ in }),
                panel: panel, choose: { $0 == .old ? [old] : [new] },
                excel: excel ?? ExcelOpener(application: { nil }, launch: { _, _ in nil }), reveal: reveal,
                quitGuard: QuitGuard())
        }

        func compare() async {
            desk.open()
            desk.chooseNext()
            await desk.panelTask?.value
            await model.looking?.value
            desk.chooseNext()
            await desk.panelTask?.value
            await model.looking?.value
            desk.perform(.compare)
            await model.task?.value
        }
    }

    @Test func thePlaceIsNeitherOfTheTwoWorkbooks() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        await bench.compare()
        #expect(bench.model.phase == .compared)
        let good = bench.folder.url.appending(path: "x.xlsm")
        bench.panel.places = [bench.old, bench.new, bench.folder.url.appending(path: "x.xlsx"), good]
        bench.desk.perform(.save)
        #expect(!bench.desk.canChoose && !bench.desk.giveWay())
        await bench.desk.panelTask?.value
        await bench.model.task?.value
        #expect(bench.panel.requests.count == 4 && bench.panel.refusals.count == 3)
        let request = bench.panel.requests[0]
        #expect(request.name == "Смета v2 (сравнение).xlsm" && request.fileExtension == "xlsm")
        #expect(request.directory.path == bench.folder.url.path)
        #expect(bench.panel.refusals[0].contains("старая") && bench.panel.refusals[1].contains("новая"))
        #expect(bench.model.phase == .saved(CompareSaved(url: good, markedCells: 3, sheetName: "Changes")))
    }

    /// Review 1.6, V-3: X was opened before; now Y and Z come from Finder while the window is busy.
    @Test func filesFromFinderDoNotMixWithAnEarlierOne() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        let other = try Bench()
        defer { other.folder.remove() }
        let together = OpenedTogether(patience: .milliseconds(20))
        together.open(bench.old, at: bench.batch)
        await bench.session.task?.value
        await bench.compare()
        #expect(!bench.desk.giveWay())

        // a window comes
        together.openElsewhere(bench.new) {
        } refused: {
            Issue.record("a window came")
        }
        together.openRest([bench.old])
        together.take(to: other.batch)
        await other.batch.batch.task?.value
        #expect(other.batch.batch.snapshot.books.count == 2 && !bench.batch.batch.isActive)
        #expect(bench.model.phase == .compared)

        // none comes: the words say why
        together.openElsewhere(bench.new) {
        } refused: {
            bench.desk.refuse(bench.new)
        }
        together.openRest([bench.old])
        await together.windowEnd?.value
        #expect(bench.model.notice == .fileWaits(bench.new.lastPathComponent))
        together.take(to: bench.batch)
        #expect(!bench.batch.batch.isActive)
    }

    /// Second review 1.6, N-6: no window came, and meanwhile another file was opened in another window.
    @Test func aFileThatWaitsIsNotForgottenForAnotherOne() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        let other = try Bench()
        defer { other.folder.remove() }
        await bench.compare()
        let together = OpenedTogether(patience: .milliseconds(50))
        together.openElsewhere(bench.new) {
        } refused: {
            bench.desk.refuse(bench.new)
        }
        together.open(other.old, at: other.batch)
        #expect(try await until { bench.model.notice == .fileWaits(bench.new.lastPathComponent) })
        together.take(to: other.batch)
        #expect(!other.batch.batch.isActive, "the file that was refused comes no more")
        await other.session.task?.value
    }

    /// The same: the rest belongs to the file that came last, not to the one that waits.
    @Test func filesComeTogetherWhileAnotherOneWaits() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        let other = try Bench()
        defer { other.folder.remove() }
        // longer than the slowest Mac takes to come here: 60 s were not enough on GitHub (02.01.2027)
        let together = OpenedTogether(patience: .seconds(3600))
        together.openElsewhere(bench.new) {
        } refused: {
        }
        together.open(other.old, at: other.batch)
        together.openRest([other.new])
        await other.batch.batch.task?.value
        #expect(other.batch.batch.snapshot.books.count == 2)

        // and the one that waits still gets its window, alone
        together.take(to: bench.batch)
        await bench.session.task?.value
        #expect(!bench.batch.batch.isActive)
        if case .empty = bench.session.state { Issue.record("the file is lost") }
    }

    @Test func theFirstFileIsForgottenSoon() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        let together = OpenedTogether(patience: .milliseconds(1))
        together.open(bench.old, at: bench.batch)
        await together.end?.value
        together.openRest([bench.new])
        #expect(!bench.batch.batch.isActive)
        await bench.session.task?.value
    }

    @Test func cancelOfThePanelChangesNothing() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        await bench.compare()
        bench.desk.perform(.save)
        await bench.desk.panelTask?.value
        #expect(bench.model.phase == .compared && bench.desk.panelTask == nil)
        #expect(!bench.desk.giveWay() && bench.model.isActive, "a comparison that is not saved stays")
    }

    @Test func theReportIsWrittenAndNeverOverAWorkbook() async throws {
        let bench = try Bench(CompareSamples.compared(blocker: .sourceNotWritable))
        defer { bench.folder.remove() }
        await bench.compare()
        let place = bench.folder.url.appending(path: "report.pdf")
        bench.panel.places = [place]
        bench.desk.perform(.saveReport)
        await bench.desk.panelTask?.value
        await bench.desk.errand?.value
        #expect(bench.panel.requests.last?.name == "Смета v2 (сравнение).pdf")
        #expect(try PDFDocument(data: Data(contentsOf: place))?.string?.contains("the report") == true)
        #expect(bench.model.notice == .reportSaved("report.pdf"))

        let link = bench.folder.url.appending(path: "trap.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bench.old)
        let before = try Data(contentsOf: bench.old)
        bench.panel.places = [link]
        bench.desk.perform(.saveReport)
        await bench.desk.panelTask?.value
        await bench.desk.errand?.value
        if case .failure = bench.model.notice {} else { Issue.record("the report went over a workbook") }
        #expect(try Data(contentsOf: bench.old) == before)
    }

    @Test func theSavedWorkbookIsShownAndOpened() async throws {
        var shown: [URL] = []
        let bench = try Bench(
            excel: ExcelOpener(
                application: { URL(filePath: "/Excel.app") }, exists: { _ in false }, launch: { _, _ in nil }),
            reveal: { shown.append($0) })
        defer { bench.folder.remove() }
        await bench.compare()
        let place = bench.folder.url.appending(path: "x.xlsm")
        bench.panel.places = [place]
        bench.desk.perform(.save)
        await bench.desk.panelTask?.value
        await bench.model.task?.value
        bench.desk.perform(.showInFinder)
        #expect(shown == [place] && bench.desk.hasExcel)
        bench.desk.perform(.openInExcel)
        await bench.desk.errand?.value
        if case .failure = bench.model.notice {} else { Issue.record("a missing file was not told of") }
        bench.desk.perform(.back)
        bench.desk.perform(.back)
        #expect(bench.model.isActive && bench.model.phase == .choosing)
        bench.desk.perform(.back)
        #expect(!bench.model.isActive && bench.desk.canOpen)
    }

    /// One thing at a time in a window: the workbook on the screen gives way to the comparison, and the other way round.
    @Test func theComparisonTakesTheWindow() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        bench.session.open([bench.old])
        await bench.session.task?.value
        #expect(bench.desk.canOpen)
        bench.desk.open()
        if case .empty = bench.session.state {} else { Issue.record("the window has two owners") }
        #expect(bench.model.isActive && !bench.desk.canOpen)
        #expect(bench.desk.giveWay() && !bench.model.isActive)
    }

    /// The screen of the program in a window: the comparison is drawn and ends with the window.
    @Test func aClosedWindowClosesTheComparison() async throws {
        let bench = try Bench()
        defer { bench.folder.remove() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: IntakeScreen(session: bench.session, many: bench.batch, compare: bench.desk))
        func settle() async {
            for _ in 0..<5 {
                window.contentView?.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        await settle()
        await bench.compare()
        await settle()
        #expect(bench.model.phase == .compared)
        window.close()
        #expect(!bench.model.isActive && bench.model.result == nil)
    }
}

/// The opening of the files is the real one; nothing is compared here.
@Suite struct CompareEngineTests {
    private func file(_ path: String) -> CompareFile {
        let url = AnalysisFixtures.url(path)
        return CompareFile(url: url, facts: CompareFile.Facts(url), hold: nil)
    }

    private func refusals(_ old: String, _ new: String) async -> [CompareSide: CompareRefusal] {
        let engine = CompareEngine.live(language: .en)
        guard
            case .failure(.refused(let reasons)) = await engine.compare(
                file(old), file(new), BookCompareOptions(), { _, _ in })
        else { return [:] }
        return reasons
    }

    @Test func everyFileThatCannotBeComparedSaysWhy() async {
        #expect(
            await refusals("F-01/pos_xlsb_skeleton.xlsb", "F-01/neg_lo_xls_biff8.xls") == [.old: .xlsb, .new: .xls])
        #expect(
            await refusals("F-01/neg_lo_encrypted.xlsx", "F-01/neg_truncated_zip.xlsx") == [
                .old: .password, .new: .damaged,
            ])
        #expect(
            await refusals("F-01/pos_xlam_addin.xlam", "F-01/neg_docx_main.xlsx") == [.old: .addIn, .new: .notBook])
        #expect(
            await refusals("F-01/no such file.xlsx", "F-01/neg_csv_as_xlsx.xlsx") == [.old: .noAccess, .new: .notBook])
    }
}
