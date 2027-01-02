import Foundation
import SwiftUI
import Testing
import XLReport

@testable import XLApp

@MainActor @Suite struct HelpTests {
    @Test(arguments: ReportLanguage.allCases)
    func everyQuestionHasItsAnswer(language: ReportLanguage) {
        let localizer = Localizer(language: language)
        #expect((8...12).contains(HelpTopic.all.count))
        #expect(Set(HelpTopic.all.map(\.id)).count == HelpTopic.all.count)
        for topic in HelpTopic.all {
            let paragraphs = topic.paragraphs(localizer)
            #expect((1...4).contains(paragraphs.count), "\(topic.question)")
            for text in paragraphs + [localizer.t(topic.question)] {
                #expect(!text.isEmpty && !text.contains("ui.") && !text.contains("%"), "\(text)")
            }
            for name in topic.names { #expect(paragraphs.joined().contains(localizer.t(name)), "\(name)") }
        }
    }

    /// Each page is in the language of the program, and the file is in the repository under this name.
    @Test(arguments: ReportLanguage.allCases)
    func theLinksLeadToTheRepository(language: ReportLanguage) throws {
        let address = HelpPage.full.address(language)
        #expect(address.hasSuffix("/blob/main/docs/help/\(language.rawValue).md"))
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "docs/help/\(language.rawValue).md").path))
        for page in HelpPage.allCases {
            let url = try #require(URL(string: page.address(language)))
            #expect(url.scheme == "https" && url.host() == "github.com")
        }
    }

    @Test(arguments: ReportLanguage.allCases, [ColorScheme.light, .dark])
    func anOpenedAnswerIsDrawn(language: ReportLanguage, scheme: ColorScheme) throws {
        func image(_ opened: Set<UIKey>) -> CGImage? {
            let view = HelpView(localizer: Localizer(language: language), opened: opened)
            return rendered(view.topics.padding(20).frame(width: 560).background(.background), scheme)
        }
        let closed = try #require(image([]))
        let all = try #require(image(Set(HelpTopic.all.map(\.id))))
        #expect(all.height > closed.height * 2, "\(closed.height) \(all.height)")
        try keep(all, "help-\(language.rawValue)-\(scheme == .dark ? "dark" : "light")")
    }

    /// For the eyes: XLOPT_HELP_SHOTS is a folder.
    private func keep(_ image: CGImage, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["XLOPT_HELP_SHOTS"] else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(filePath: folder).appending(path: name + ".png"))
    }
}
