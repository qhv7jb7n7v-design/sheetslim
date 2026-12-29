#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Opens the file read-only, decides what it is (F-01) and reads what every analyzer needs (ADR-0007, §6).
/// It does not check for cancellation: only headers and metadata parts are read. The caller checks after it.
///
/// - Parameter name: what the workbook is called, if not as the file: its extension counts.
public func preflight(
    _ file: URL, named name: String? = nil, limits: ReadLimits, log: any CoreLog
) async -> PreflightResult {
    let handle: ReadOnlyFile
    do throws(FileOpenError) {
        handle = try ReadOnlyFile(url: file)
    } catch {
        return rejected(error, log: log)
    }
    let named = name.map { URL(filePath: $0) } ?? file
    return preflight(handle, fileExtension: named.pathExtension, limits: limits, log: log)
}

/// The answer about a file that did not open.
func rejected(_ error: FileOpenError, log: any CoreLog) -> PreflightResult {
    let reason =
        switch error {
        case .notFound: "notFound"
        case .permissionDenied: "permissionDenied"
        case .notRegularFile: "notRegularFile"
        case .io: "io"
        }
    return rejected(.rejected(.unsupported, reason: "io.\(reason)"), log: log)
}

/// The steps after the file is open; tests hand in a file with a failing disk. `onRead`: see `AnalysisRunner`.
func preflight(
    _ handle: ReadOnlyFile, fileExtension: String, limits: ReadLimits, log: any CoreLog,
    onRead: (@Sendable () -> Void)? = nil
) -> PreflightResult {
    let budget = DecompressionBudget(limit: limits.maxTotalUncompressedBytes, onUse: onRead)
    let detection = FormatDetector.detect(
        file: handle, fileExtension: fileExtension, limits: limits, budget: budget)
    let format = detection.format
    guard format.verdict == .spreadsheet, let package = detection.package,
        let contentTypes = detection.contentTypes
    else { return rejected(format, log: log) }

    let graph = PackageGraphBuilder.build(package, contentTypes: contentTypes, limits: limits)
    let unreadable = graph.unreadableRelationshipParts
    // a failing disk says nothing about the file: no partial answer about it is given
    let diskFailed = unreadable.contains { if case .io = $0.error { true } else { false } }
    let sheets: SheetDirectory
    let foreignEncoding: [PartName]
    do throws(PartReadError) {
        guard !diskFailed else { throw PartReadError.io(errno: 0) }
        sheets = try SheetDirectoryBuilder.directory(package, format: format, graph: graph, limits: limits)
        foreignEncoding = try EncodingCheck.foreignParts(package, contentTypes: contentTypes)
    } catch {
        return rejected(.rejected(.unsupported, reason: "io.io", isZip64: format.isZip64), log: log)
    }
    // damaged data, not merely bad XML: a raw copy would carry it on (ADR-0001)
    let damaged = unreadable.filter {
        switch $0.error {
        case .crcMismatch, .sizeMismatch, .inflate: true
        case .missing, .limitExceeded, .xml, .dtdForbidden, .io: false
        }
    }.map(\.part)
    let policy = FormatPolicyBuilder.policy(
        for: format, index: package.index, crcFailures: damaged, foreignEncoding: foreignEncoding,
        opc: OPCViolations(graph, sheets: sheets))
    let context = AnalysisContext(
        format: format, policy: policy, index: package.index, graph: graph,
        ownership: OwnershipBuilder.ownership(graph, parts: package.index.parts),
        sheets: sheets,
        limits: limits, budget: budget, log: log)
    let findings = PreflightFindings.accepted(
        format, policy: policy, index: package.index, damaged: damaged, foreignEncoding: foreignEncoding,
        unreadableRelationshipParts: unreadable.map(\.part))
    log.debug("preflight: \(policy.displayVerdict.rawValue)")
    return PreflightResult(format: format, policy: policy, findings: findings, context: context, package: package)
}

private func rejected(_ format: FormatInfo, log: any CoreLog) -> PreflightResult {
    let policy = FormatPolicyBuilder.policy(for: format, index: nil, crcFailures: [], foreignEncoding: [])
    log.debug("preflight: \(policy.displayVerdict.rawValue)")
    return PreflightResult(
        format: format, policy: policy, findings: PreflightFindings.rejection(format, policy: policy),
        context: nil)
}
