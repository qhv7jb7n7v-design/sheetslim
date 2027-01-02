import Foundation
import XLReport

/// Where and under what name the workbook with marks is offered, and what is checked in the chosen place: it is neither
/// of the two workbooks, and Excel will open it. The panel has asked already about replacing any other file.
struct CompareTarget: Sendable {
    enum Refusal: Error, Equatable, Sendable { case isOld, isNew, wrongExtension }

    private static let nameLimit = 255

    let old: CompareFile
    let new: CompareFile
    let language: ReportLanguage

    /// That of the new workbook as the disk knows it, without a dot: macros need `.xlsm`.
    var fileExtension: String { new.facts.mark.copyExtension }

    /// "Budget (comparison).xlsx" / "Бюджет (сравнение).xlsx"
    var bookName: String { name(fileExtension) }
    var reportName: String { name(ExportKind.pdf.fileExtension) }

    private func name(_ fileExtension: String) -> String {
        let localizer = Localizer(language: language)
        let ending =
            " (" + localizer.t(.compareSuffix) + ")" + (fileExtension.isEmpty ? "" : "." + fileExtension)
        // a name from the disk may hold line breaks; a dot in front would hide the file
        let clean = String(
            String.UnicodeScalarView(new.name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
        var stem = String((clean as NSString).deletingPathExtension.drop { $0 == "." || $0 == " " })
        while !stem.isEmpty, (stem + ending).utf8.count > Self.nameLimit { stem.removeLast() }
        return stem.isEmpty ? String(ending.drop { $0 == " " }) : stem + ending
    }

    func bookPanel() -> SavePanelRequest {
        let localizer = Localizer(language: language)
        return SavePanelRequest(
            name: bookName, directory: new.url.deletingLastPathComponent(), fileExtension: fileExtension,
            prompt: localizer.t(.comparePanelPrompt), message: localizer.t(.comparePanelMessage))
    }

    func reportPanel() -> SavePanelRequest {
        let localizer = Localizer(language: language)
        return SavePanelRequest(
            name: reportName, directory: new.url.deletingLastPathComponent(),
            fileExtension: ExportKind.pdf.fileExtension, prompt: localizer.t(.comparePanelPrompt),
            message: localizer.t(.comparePanelReport))
    }

    /// Asks the disk: off the main actor only.
    func refusal(_ target: URL) -> Refusal? {
        if old.facts.mark.isSameFile(as: target) { return .isOld }
        if new.facts.mark.isSameFile(as: target) { return .isNew }
        return target.resolvingSymlinksInPath().pathExtension.lowercased() == fileExtension ? nil : .wrongExtension
    }

    func words(_ refusal: Refusal) -> String {
        let localizer = Localizer(language: language)
        return switch refusal {
        case .isOld: localizer.t(.compareTargetIsOld)
        case .isNew: localizer.t(.compareTargetIsNew)
        case .wrongExtension: localizer.t(.compareTargetExtension, [.literal("." + fileExtension)])
        }
    }

    /// The report, ready for `ReportWriter`, which writes into neither of the two workbooks.
    func reportFile(_ text: String) throws -> ReportFile {
        ReportFile(
            kind: .pdf, data: try ReportPDF.data(markdown: text, title: new.name, language: language),
            defaultName: reportName, source: new.facts.mark, copy: old.facts.mark)
    }
}
