import AppKit
import Foundation
import SwiftUI
import Testing
import XLCore
import XLReport

@testable import XLApp

@MainActor @Suite struct IntakeRenderTests {
    private func expectDrawn(_ view: some View, sourceLocation: SourceLocation = #_sourceLocation) {
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(
                content: view.frame(width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight)
                    .environment(\.colorScheme, scheme))
            let image = renderer.cgImage
            #expect((image?.width ?? 0) > 0 && (image?.height ?? 0) > 0, sourceLocation: sourceLocation)
        }
    }

    @Test(arguments: ReportLanguage.allCases)
    func emptyWindowDraws(language: ReportLanguage) {
        let localizer = Localizer(language: language)
        for notice in [nil, IntakeNotice.folder, .notAFile, .analysisFailed, .notABook("Notes.txt")] {
            expectDrawn(IntakeEmptyView(localizer: localizer, notice: notice, choose: {}, dismiss: {}))
        }
    }

    @Test(arguments: ReportLanguage.allCases)
    func runningAnalysisDraws(language: ReportLanguage) {
        let localizer = Localizer(language: language)
        var progress = AnalysisProgress(
            fileName: "book.xlsx", fileSize: 12_345_678, modules: [ModuleID(rawValue: "A-01")])
        expectDrawn(IntakeProgressView(localizer: localizer, progress: progress, cancel: {}))
        progress.apply(.preflightFinished(.supported))
        expectDrawn(IntakeProgressView(localizer: localizer, progress: progress, cancel: {}))
        expectDrawn(IntakeBanner(text: IntakeText(localizer: localizer).openedFirst(of: 3)))
    }
}

@Suite struct IntakeTextTests {
    @Test(arguments: ReportLanguage.allCases)
    func noTextIsAKey(language: ReportLanguage) {
        let text = IntakeText(localizer: Localizer(language: language))
        let modules = ["A-01", "A-02", "A-03"].map { ModuleID(rawValue: $0) }
        var strings = [IntakeNotice.folder, .notAFile, .analysisFailed, .notABook("Notes.txt")].map(text.notice)
        strings += [1, 2, 5, 21].map(text.openedFirst)
        strings += [.checkingFormat, .finishing].map(text.stage)
        strings += modules.map { text.stage(.module($0, number: 1, total: 3)) }

        strings += modules.compactMap { text.stageDetail(.module($0, number: 1, total: 3)) }

        for string in strings {
            #expect(!string.contains("ui."))
        }
    }

    @Test(arguments: ReportLanguage.allCases)
    func theModuleIsNamedInTheDetailOnly(language: ReportLanguage) {
        let localizer = Localizer(language: language)
        let text = IntakeText(localizer: localizer)
        let stage = AnalysisProgress.Stage.module(ModuleID(rawValue: "A-02"), number: 2, total: 3)

        #expect(text.stage(stage) == localizer.t(.analyzeLooking))
        #expect(
            text.stageDetail(stage)
                == localizer.t(.analyzeModule, [.integer(2), .integer(3), .literal(localizer.t(.moduleStructure))]))
        #expect(text.stageDetail(.checkingFormat) == nil)
        #expect(text.stageDetail(.finishing) == nil)
    }
}

/// Design 10.2, Л-5: a file that is not a workbook is one line, with nothing of a report around it.
@MainActor @Suite struct NotABookTests {
    @Test func aTextFileHasNoReport() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let notes = folder.url.appending(path: "Notes.txt")
        try Data("Buy milk\n".utf8).write(to: notes)
        let recorder = Recorder()
        let session = AnalysisSession(service: RunnerService(), language: .ru, access: recorder.access)
        session.open([notes])
        await session.task?.value
        #expect(session.notice == .notABook("Notes.txt") && session.result == nil && session.optimization == nil)
        #expect(recorder.all == ["start Notes.txt", "stop Notes.txt"])
        let text = IntakeText(localizer: Localizer(language: .ru))
        #expect(text.notice(.notABook("Notes.txt")) == "Это не книга Excel. Выберите файл .xlsx, .xlsm или .xlsb.")
        session.cancel()
        #expect(session.isEmpty)
    }

    /// The access of a workbook of a folder comes from the folder, also when the file is read again.
    @Test func theAccessMayComeFromTheFolder() async throws {
        let folder = try Workfolder()
        defer { folder.remove() }
        let file = try folder.copy("PKG-003/pos_calcchain.xlsx")
        let recorder = Recorder()
        let session = AnalysisSession(service: RunnerService(), language: .en, access: recorder.access)
        session.open([file], through: folder.url)
        await session.task?.value
        session.reopenSource()
        await session.task?.value
        session.close()
        let name = folder.url.lastPathComponent
        #expect(recorder.all == ["start \(name)", "start \(name)", "stop \(name)", "stop \(name)"])
    }
}

/// Design 10.2, Л-8: 4.5 : 1 for the explanations, on the window as it is in both themes.
@MainActor @Suite struct IntakeContrastTests {
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theExplanationsAreReadable(name: NSAppearance.Name) throws {
        var ratio = 0.0
        try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            guard let back = NSColor.windowBackgroundColor.usingColorSpace(.sRGB),
                let words = NSColor(Color.intakeQuiet).usingColorSpace(.sRGB)
            else { return }
            let light = [back, words].map { color in
                let alpha = color.alphaComponent
                let parts = [
                    (color.redComponent, back.redComponent), (color.greenComponent, back.greenComponent),
                    (color.blueComponent, back.blueComponent),
                ].map { part, under in
                    let value = part * alpha + under * (1 - alpha)
                    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2] + 0.05
            }
            ratio = max(light[0], light[1]) / min(light[0], light[1])
        }
        #expect(ratio >= 4.5, "\(ratio)")
    }
}

/// Design 1.7 §1.3, У-6: the app opens Excel files and is never their default program.
@Suite struct DocumentTypeTests {
    @Test func everyDocumentTypeIsViewerWithoutRank() throws {
        let plist = URL(filePath: #filePath)
            .deletingLastPathComponent()  // XLAppTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()
            .appending(path: "App/Support/Info.plist")
        let data = try Data(contentsOf: plist)
        let root = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let types = try #require(root["CFBundleDocumentTypes"] as? [[String: Any]])

        for type in types {
            #expect(type["LSHandlerRank"] as? String == "None")
            #expect(type["CFBundleTypeRole"] as? String == "Viewer")
        }
        let identifiers = Set(types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
        #expect(identifiers.count == 6)
    }
}
