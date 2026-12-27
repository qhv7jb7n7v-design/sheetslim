import Foundation
import Testing

@testable import XLModules

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

// Design 1.6 §6.1: the reference scan alone over one large part, in release:
// XLOPT_BENCH_FILE=<path> XLOPT_BENCH_PART=/xl/worksheets/sheet13.xml Tools/test.sh -c release --filter ImageUsage
// Goals: at least 180 MB/s, peak RSS at most 64 MB.

private let benchFile = ProcessInfo.processInfo.environment["XLOPT_BENCH_FILE"]
private let benchPart = ProcessInfo.processInfo.environment["XLOPT_BENCH_PART"]

private struct QuietLog: CoreLog {
    func debug(_ message: @autoclosure () -> String) {}
    func warning(_ message: @autoclosure () -> String) {}
}

private func peakMegabytes() -> Int {
    var usage = rusage()
    #if canImport(Darwin)
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss >> 20
    #else
        // in kilobytes
        getrusage(__rusage_who_t(RUSAGE_SELF.rawValue), &usage)
        return usage.ru_maxrss >> 10
    #endif
}

@Suite struct ImageUsageBenchmarkTests {
    @Test(.enabled(if: benchFile != nil && benchPart != nil))
    func scanOfOnePart() async throws {
        let path = try #require(benchFile)
        let name = try #require(benchPart)
        let gate = await preflight(URL(filePath: path), limits: ReadLimits(), log: QuietLog())
        let context = try #require(gate.context)
        let package = try #require(gate.package)
        let part = PartName(rawValue: name)
        let size = try #require(context.index.entry(for: part)).uncompressedSize

        let handler = ImageUsageScanner(kind: .sheet, imageIds: [], allIds: [])
        let clock = ContinuousClock()
        let start = clock.now
        _ = try readXML(
            package.stream(part), vocabulary: ImageUsageScanner.vocabulary, limits: context.limits, handler: handler)
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        print("scan: \(Double(size) / 1e6 / seconds) MB/s, \(seconds) s, peak RSS \(peakMegabytes()) MB")
    }
}
