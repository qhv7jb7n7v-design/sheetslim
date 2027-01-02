import Foundation
import XLReport

/// A question and a short answer of the Help window (design 10.2, З-12). The whole help is in the repository.
struct HelpTopic: Identifiable, Sendable {
    let question: UIKey
    let answer: UIKey
    /// Buttons and menu items the answer names, by the same keys as the screens: renamed there, renamed here.
    var names: [UIKey] = []

    var id: UIKey { question }

    /// Paragraphs of the answer.
    func paragraphs(_ localizer: Localizer) -> [String] {
        localizer.t(answer, names.map { .literal(localizer.t($0)) }).components(separatedBy: "\n\n")
    }

    static let all = [
        HelpTopic(question: .helpWhatQuestion, answer: .helpWhatAnswer),
        HelpTopic(question: .helpFileQuestion, answer: .helpFileAnswer, names: [.optimizeResultFinder]),
        HelpTopic(question: .helpWordsQuestion, answer: .helpWordsAnswer),
        HelpTopic(question: .helpTicksQuestion, answer: .helpTicksAnswer),
        HelpTopic(question: .helpBrokenQuestion, answer: .helpBrokenAnswer, names: [.repairStart]),
        HelpTopic(question: .helpCopyQuestion, answer: .helpCopyAnswer),
        HelpTopic(question: .helpGoogleQuestion, answer: .helpGoogleAnswer, names: [.googleStart]),
        HelpTopic(question: .helpManyQuestion, answer: .helpManyAnswer),
        HelpTopic(question: .helpCompareQuestion, answer: .helpCompareAnswer, names: [.compareMenu]),
        HelpTopic(question: .helpMacrosQuestion, answer: .helpMacrosAnswer),
        HelpTopic(question: .helpReportQuestion, answer: .helpReportAnswer, names: [.menuExportReport]),
        HelpTopic(question: .helpPrivacyQuestion, answer: .helpPrivacyAnswer),
    ]
}

/// The pages the Help window leads to; the browser opens them.
enum HelpPage: CaseIterable {
    case full, issues

    private static let repository = "https://github.com/qhv7jb7n7v-design/sheetslim"

    var title: UIKey {
        switch self {
        case .full: .helpFull
        case .issues: .helpIssues
        }
    }

    func address(_ language: ReportLanguage) -> String {
        switch self {
        case .full: Self.repository + "/blob/main/docs/help/\(language.rawValue).md"
        case .issues: Self.repository + "/issues"
        }
    }
}
