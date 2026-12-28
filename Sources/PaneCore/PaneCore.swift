import Crypto
import Synchronization
import XLCore
import XLModules
import XLPackage
import XLReport

#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The core for the pane in Excel (design 9.1, section 3): one request, one answer, then the end. No arguments:
///
/// - `/in/request.json`, `/in/book` and, for `check`, `/in/before`: read, never written;
/// - `/out/response.json`: the answer, there only if the exit code is 0. A workbook that is refused is an answer too;
/// - stdout: how far it is, a line of JSON at a time, and the last one again while a sheet takes long; stderr: a log without a word of the workbook.
///
/// It is built for WebAssembly. Elsewhere it is the other side of a comparison (`Tools/wasm-compare.mjs`), and
/// `XLCORE_ROOT` is the folder that holds `in` and `out`.
@main struct PaneCoreMain {
    static func main() async {
        do {
            try await run()
        } catch let failure as Failure {
            end(failure)
        } catch {
            // the type alone: a description may quote the workbook
            log("failed: \(type(of: error))")
            end(.software)
        }
    }

    /// The exit codes of `xlopt`.
    enum Failure: Int32, Error {
        case request = 64
        case software = 70
        case answerNotWritten = 73
    }

    private static func end(_ failure: Failure) -> Never {
        log("exit \(failure.rawValue)")
        exit(failure.rawValue)
    }

    private static func run() async throws {
        let root = ProcessInfo.processInfo.environment["XLCORE_ROOT"] ?? ""
        let input = URL(filePath: root + "/in", directoryHint: .isDirectory)
        let request = try Request.read(input.appending(path: "request.json"))
        let book = input.appending(path: "book")
        let answer: Data
        switch request.want {
        case .panel(let language, let ending):
            answer = try encoded(try await panel(book, ending, language))
        case .check(let language, let tasks):
            answer = try encoded(try await check(input.appending(path: "before"), book, tasks, language))
        case .report(let key, let ending):
            answer = try await report(book, ending, key)
        }
        try write(answer, to: root + "/out/response.json")
        log("answer: \(answer.count) bytes")
    }

    // MARK: answers

    private static func panel(_ book: URL, _ ending: String?, _ language: ReportLanguage) async throws -> PanelReport {
        let counter = StepCounter()
        let beat: @Sendable () -> Void = { counter.beat(of: steps) }
        return try await ReadingPulse.$beat.withValue(beat) {
            let result = try await analyze(book, ending, more: 1, counter)
            let report = try await PanelReport.make(result, file: book, language: language)
            progress("plan", steps, steps)
            return report
        }
    }

    private static func check(
        _ before: URL, _ after: URL, _ tasks: HealTasks, _ language: ReportLanguage
    ) async throws -> CheckReport {
        let old = await opened(before)
        progress("open", 1, 3)
        let new = await opened(after)
        progress("open", 2, 3)
        let report = try await CheckReport.make(before: old, after: new, asked: tasks, language: language) {
            progress("sheet", $0.doneSheets, $0.sheets)
        }
        progress("compare", 3, 3)
        return report
    }

    /// Byte for byte `xlopt analyze --format json --corpus --key-file` of a file of the name `book` with that ending.
    private static func report(_ book: URL, _ ending: String?, _ key: [UInt8]) async throws -> Data {
        let result = try await analyze(book, ending, more: 0, StepCounter())
        let id = SHA256.hash(data: key).prefix(4).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        return try ReportExport.encode(
            AnalysisReport(
                snapshot: result.snapshot, file: result.file, profile: .corpus, corpusKeyID: id,
                xloptVersion: xloptVersion),
            redaction: Redaction(profile: .corpus, key: SymmetricKey(data: key)), topics: ProblemCatalog.topics)
    }

    // MARK: reading

    private static let analyzers = ModuleCatalog.release01
    /// Opening, the analyzers and the plan.
    private static let steps = analyzers.count + 2

    private static func analyze(
        _ book: URL, _ ending: String?, more: Int, _ counter: StepCounter
    ) async throws -> AnalysisResult {
        let ending = await self.ending(of: book, ending)
        let total = analyzers.count + 1 + more
        return try await AnalysisRunner(analyzers: analyzers, limits: ReadLimits(), log: Quiet())
            .run(book, named: "book." + ending) { event in
                switch event {
                case .preflightFinished(let verdict):
                    log("opened: \(verdict.rawValue)")
                    progress("open", counter.next(), total)
                case .moduleStarted: break
                case .moduleFinished(let module, let status):
                    if case .failed = status { log("\(module.rawValue): failed") }
                    progress("module", counter.next(), total)
                }
            }
    }

    private static func opened(_ book: URL) async -> PreflightResult {
        let result = await preflight(
            book, named: "book." + (await ending(of: book, nil)), limits: ReadLimits(), log: Quiet())
        log("opened: \(result.policy.displayVerdict.rawValue)")
        return result
    }

    /// A workbook that was never saved has no name: then what is inside decides, and all but macros is `.xlsx`.
    private static func ending(of book: URL, _ asked: String?) async -> String {
        if let asked { return asked }
        let found = await preflight(book, named: "book.xlsx", limits: ReadLimits(), log: Quiet())
        return found.format.kind == .xlsm ? "xlsm" : "xlsx"
    }

    // MARK: writing

    private static func encoded(_ answer: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(answer)
    }

    private static func write(_ data: Data, to path: String) throws(Failure) {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { throw .answerNotWritten }
        let isWritten = data.withUnsafeBytes { say($0, to: descriptor) }
        guard close(descriptor) == 0, isWritten else { throw .answerNotWritten }
    }

    static func progress(_ phase: String, _ done: Int, _ total: Int) {
        line(#"{"phase":"\#(phase)","done":\#(done),"total":\#(total)}"#, to: 1)
    }

    static func log(_ words: String) { line("xlcore: " + words, to: 2) }

    private static func line(_ text: String, to descriptor: Int32) {
        // nobody has to listen
        _ = Array((text + "\n").utf8).withUnsafeBytes { say($0, to: descriptor) }
    }

    /// Past every buffer: a line is of use only while the work goes on.
    private static func say(_ bytes: UnsafeRawBufferPointer, to descriptor: Int32) -> Bool {
        var rest = bytes[...]
        while !rest.isEmpty {
            let count = put(descriptor, UnsafeRawBufferPointer(rebasing: rest))
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return false }
            rest = rest.dropFirst(count)
        }
        return true
    }
}

/// `write` of the C library: inside the program the name belongs to a method.
private func put(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer) -> Int {
    write(descriptor, bytes.baseAddress, bytes.count)
}

/// Lines come from the tasks of the analyzers.
private final class StepCounter: Sendable {
    private let state = Mutex((done: 0, last: ContinuousClock.now))

    func next() -> Int {
        state.withLock { state in
            state.done += 1
            return state.done
        }
    }

    /// The step the work stands at, once a second at most.
    func beat(of total: Int) {
        state.withLock { state in
            let time = ContinuousClock.now
            guard time - state.last >= .seconds(1) else { return }
            state.last = time
            PaneCoreMain.progress("sheet", state.done, total)
        }
    }
}

/// What the core says while it reads may name parts of the workbook.
private struct Quiet: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}
