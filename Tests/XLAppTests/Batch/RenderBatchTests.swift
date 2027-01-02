import AppKit
import Foundation
import SwiftUI
import Testing
import XLCore
import XLReport

@testable import XLApp

// Design 8.1: the screens of the batch in both languages, themes and window sizes, and the time of a long list.

private struct BatchSample {
    let isRussian: Bool
    var ready: [BatchBook] = []
    var others: [BatchBook] = []
    var questions: [BatchQuestion] = []

    var books: [BatchBook] { ready + others }

    init(_ language: ReportLanguage, count: Int = 74) {
        isRussian = language == .ru
        let names =
            isRussian
            ? ["Бюджет", "Отчёт о продажах", "План закупок", "Склад", "Зарплата", "Прогноз", "Реестр договоров"]
            : ["Budget", "Sales report", "Purchase plan", "Stock", "Payroll", "Forecast", "Contracts"]
        for index in 0..<count {
            let isLong = index == 2
            let name =
                isLong
                ? (isRussian
                    ? "Сводный отчёт о движении денежных средств по всем подразделениям, версия 14 (исправленная).xlsx"
                    : "Consolidated statement of cash flows for all departments, version 14 (corrected, final).xlsx")
                : names[index % names.count] + " \(2_026 - index / 7)" + (index % 9 == 4 ? ".xlsm" : ".xlsx")
            let size = Int64(48_000_000 / (index + 1) + 340_000)
            ready.append(
                batchBook(
                    index == 3
                        ? (isRussian ? "Склад 2026 (оптимизировано).xlsx" : "Stock 2026 (optimized).xlsx") : name,
                    size, saves: size * Int64(20 + index % 5 * 10) / 100, hasMacros: index % 9 == 4,
                    looksLikeCopy: index == 3))
        }
        let old = isRussian ? "Архив" : "Archive"
        others = [
            batchBook(old + " 2003.xls", 800_000, .skipped(.refused(.legacyXls))),
            batchBook(old + " 2019.xlsx", 700_000, .skipped(.needsRepair)),
            batchBook(old + " 2020.xlsx", 700_000, .skipped(.refused(.encrypted))),
            batchBook(old + " 2021.xlsx", 40_000, .compact), batchBook(old + " 2022.xlsx", 38_000, .compact),
        ]
        func ask(
            _ kind: SimpleQuestion.Kind, _ range: Range<Int>, _ grants: Set<WriteConfirmation>, saves: Int64? = nil,
            count: Int = 0, links: Int = 0, warnings: Set<String> = [], faster: Bool = false
        ) -> BatchQuestion {
            batchAsked(
                kind,
                ready[range.clamped(to: ready.indices)].map { book in
                    let ofMacros: Set<WriteConfirmation> =
                        book.hasMacros && [.futureFormat, .styleMerge].contains(kind) ? [.usedRangeChange] : []
                    return (
                        book,
                        batchQuestion(
                            kind, grants: grants.union(ofMacros), saves: saves, count: count, links: links,
                            warnings: warnings, faster: faster)
                    )
                })
        }
        questions = [
            ask(.signature, 0..<2, [.signedPackage]),
            ask(.names, 0..<23, [.definedNameRemoval], saves: 1_400_000, count: 209, links: 2),
            ask(
                .plainNames, 5..<9, [.definedNameRemoval, .plainNameRemoval], saves: 90_000, count: 31,
                warnings: ["NAME-001.powerQuery", "NAME-001.indirect"]),
            ask(.futureFormat, 3..<40, [.futureInputFormat], saves: 600_000),
            ask(.styleMerge, 0..<6, [.namedStyleMerge], saves: 12_000, faster: true),
        ]
    }

    var copies: [BatchBook] { ready.filter { !$0.looksLikeCopy } }

    func snapshot(_ state: BatchState = .choosing, step: SimpleStep = .found, ticked: Set<SimpleQuestion.Kind> = [])
        -> BatchSnapshot
    {
        batchSnapshot(
            state, step: step, books: books, included: copies, questions: questions, ticked: ticked,
            toWrite: copies.count - (ticked.contains(.signature) ? 0 : 2), inner: 2)
    }

    func result(_ kind: BatchCase) -> BatchResult {
        let full = ExecutionError.diskFull(needed: 48_000_000, available: 12_000_000)
        let went = [
            Cleanup.Item(kind: .cells, removed: 1_240_000, before: 1_250_000),
            Cleanup.Item(kind: .styles, removed: 830, before: 900),
            Cleanup.Item(kind: .names, removed: 209, before: 260),
            Cleanup.Item(kind: .printer, removed: 2, before: nil),
        ]
        func outcome(_ index: Int, _ book: BatchBook) -> BatchOutcome {
            switch (kind, index) {
            case (.verified, 5): .failed(.planChanged)
            case (.nothingSaved, 0), (_, 5): .failed(.sourceChanged)
            case (.stopped, 12): .failed(.execution(full))
            case (.nothingSaved, _), (.stopped, 13...), (.cancelled, 12...): .notStarted
            case (_, 7): .failed(.execution(.validationFailed(batchFailedCheck)))
            case (_, 9): .nothingToGain
            default: batchWritten(book, book.size * 6 / 10, went, packed: 900_000)
            }
        }
        let outcomes = copies.enumerated().map { ($0.element, outcome($0.offset, $0.element)) }
        return batchResult(
            outcomes, cancelled: kind == .cancelled || kind == .nothingSaved,
            stoppedBy: kind == .stopped ? full : nil, verified: kind == .verified)
    }
}

private enum BatchCase: String, CaseIterable {
    case found, measuring, permissions, finished, verified, cancelled, stopped, nothingSaved, compact, mixed, empty

    func snapshot(_ sample: BatchSample) -> BatchSnapshot {
        switch self {
        case .found: sample.snapshot()
        case .measuring:
            batchSnapshot(
                books: sample.books, included: sample.copies, questions: sample.questions,
                sizes: [sample.ready[0].id: .bytes(9_000_000), sample.ready[1].id: .failed(.sourceChanged)])
        case .permissions: sample.snapshot(step: .permissions, ticked: [.names])
        case .finished, .verified, .cancelled, .stopped, .nothingSaved:
            sample.snapshot(.finished(sample.result(self)), step: .copy)
        case .compact: batchSnapshot(books: sample.others.filter { $0.verdict == .compact })
        case .mixed: batchSnapshot(books: sample.others)
        case .empty: batchSnapshot(inner: 3)
        }
    }
}

/// As in the window of the app: never smaller than it, and a taller page scrolls. The half width stands for large text.
@MainActor private func drawBatch(_ view: some View, _ name: String, expanded: Bool = false) throws {
    let narrow = CGSize(width: WindowMetrics.minimumWidth / 2, height: WindowMetrics.minimumHeight)
    for size in simpleSizes + [narrow] {
        for dark in [false, true] {
            let shot = try drawSimple(
                view.frame(minWidth: size.width, minHeight: size.height),
                "\(name)-\(Int(size.width))-\(dark ? "dark" : "light")", size: size, dark: dark, expanded: expanded)
            let height = try #require(NSBitmapImageRep(data: shot.picture)).size.height
            #expect(height <= size.height + 1, "\(name) makes the window taller")
        }
    }
}

@MainActor @Suite(.serialized) struct RenderBatchTests {
    @Test(arguments: BatchCase.allCases, ReportLanguage.allCases)
    private func everyStateFits(state: BatchCase, language: ReportLanguage) throws {
        let view = BatchRootView(
            snapshot: state.snapshot(BatchSample(language)), language: language, openElsewhere: { _ in },
            perform: { _ in })
        try drawBatch(view, "batch-\(state.rawValue)-\(language.rawValue)")
    }

    @Test(arguments: ReportLanguage.allCases)
    func theListsFitWhenOpen(language: ReportLanguage) throws {
        let sample = BatchSample(language, count: 6)
        for state in [BatchCase.found, .permissions, .finished] {
            let view = BatchRootView(
                snapshot: state.snapshot(sample), language: language, openElsewhere: { _ in },
                perform: { _ in })
            try drawBatch(view, "batch-\(state.rawValue)-open-\(language.rawValue)", expanded: true)
        }
    }

    /// These two have no page that scrolls: they have to fit the smallest window.
    @Test(arguments: ReportLanguage.allCases, [false, true])
    func theProgressFits(language: ReportLanguage, isWriting: Bool) throws {
        let sample = BatchSample(language)
        let progress = BatchProgress(done: 12, total: 74, names: sample.ready[1...2].map(\.name), fraction: 0.31)
        let snapshot = sample.snapshot(isWriting ? .writing(progress) : .examining(progress), step: .copy)
        let host = NSHostingView(
            rootView: BatchRootView(snapshot: snapshot, language: language) { _ in }
                .background(Color(.windowBackgroundColor)))
        host.frame = CGRect(x: 0, y: 0, width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight)
        _ = try png(of: host, "batch-\(isWriting ? "writing" : "examining")-\(language.rawValue)")
        #expect(host.fittingSize.height <= WindowMetrics.minimumHeight)
    }

    @Test(arguments: ReportLanguage.allCases)
    func theEmptyWindowFits(language: ReportLanguage) throws {
        let view = IntakeEmptyView(
            localizer: Localizer(language: language), notice: nil, choose: {}, dismiss: {}
        ).background(Color(.windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight)
        _ = try png(of: host, "batch-window-\(language.rawValue)")
        #expect(host.fittingSize.width <= WindowMetrics.minimumWidth)
    }

    /// Л-8: 4.5 : 1 in both themes, on the page, on a card and on the card of the signature.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func theQuietTextCanBeRead(theme: NSAppearance.Name) throws {
        typealias RGB = [Double]
        var layers: (page: RGB, text: [Double], orange: RGB)?
        try #require(NSAppearance(named: theme)).performAsCurrentDrawingAppearance {
            func parts(_ color: NSColor) -> [Double] {
                guard let color = color.usingColorSpace(.sRGB) else { return [] }
                return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map(
                    Double.init)
            }
            layers = (parts(.windowBackgroundColor), parts(.labelColor), parts(.systemOrange))
        }
        let (page, text, orange) = try #require(layers)
        func over(_ top: RGB, _ alpha: Double, _ ground: RGB) -> RGB {
            (0..<3).map { top[$0] * alpha + ground[$0] * (1 - alpha) }
        }
        func light(_ color: RGB) -> Double {
            zip([0.2126, 0.7152, 0.0722], color).reduce(0) {
                $0 + $1.0 * ($1.1 <= 0.04045 ? $1.1 / 12.92 : pow(($1.1 + 0.055) / 1.055, 2.4))
            }
        }
        for ground in [page, over(text, text[3] * 0.05, page), over(orange, 0.14, page)] {
            let words = over(text, text[3] * Color.batchQuietShare, ground)
            let (first, second) = (light(words), light(ground))
            let contrast = (max(first, second) + 0.05) / (min(first, second) + 0.05)
            #expect(contrast >= 4.5, "\(contrast)")
        }
    }

    @Test func aWorkbookIsOpenedByItsPlaceOnTheDisk() {
        let sample = BatchSample(.ru, count: 2)
        var opened: [URL] = []
        let view = BatchRootView(
            snapshot: sample.snapshot(), language: .ru, openElsewhere: { opened.append($0) }, perform: { _ in })
        view.open?(sample.others[1].id)
        view.open?(UUID())
        #expect(opened == [sample.others[1].url])
        #expect(BatchRootView(snapshot: sample.snapshot(), language: .ru) { _ in }.open == nil)
    }

    /// 500 workbooks: the first drawing and a tick take a moment. Only the rows on the screen are made.
    @Test func aLongListDoesNotHoldTheWindow() throws {
        let sample = BatchSample(.ru, count: 500)
        var snapshot = sample.snapshot()
        let host = NSHostingView(rootView: BatchRootView(snapshot: snapshot, language: .ru) { _ in })
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: WindowMetrics.minimumWidth, height: WindowMetrics.minimumHeight),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        let clock = ContinuousClock()
        let first = clock.measure { _ = try? png(of: host, "batch-500") }
        let tick = clock.measure {
            snapshot.included.remove(sample.ready[0].id)
            host.rootView = BatchRootView(snapshot: snapshot, language: .ru) { _ in }
            _ = try? png(of: host, "batch-500")
        }
        print("500 workbooks: first \(first), tick \(tick)")
        // far above what it takes here: a slow machine of the CI is not a fault of the list
        #expect(first < .seconds(3) && tick < .seconds(1))
    }
}
