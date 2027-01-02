import SwiftUI
import XLReport

/// «Help → SheetSlim Help» ⌘?, in place of the item of the system, which says that there is no help.
public struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(Localizer.app.t(.helpMenu)) { openWindow(id: HelpScene.windowID) }
                .keyboardShortcut("?", modifiers: .command)
        }
    }
}

/// The one window of the help. Files opened from Finder never go to it, and it does not come back by itself at the
/// next launch.
public struct HelpScene: Scene {
    static let windowID = "help"

    public init() {}

    public var body: some Scene {
        Window(Localizer.app.t(.helpTitle), id: Self.windowID) {
            HelpView(localizer: .app)
                .handlesExternalEvents(preferring: [], allowing: [])
        }
        .defaultSize(width: 560, height: 640)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: [])
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // the menu "Help" has the item already
        .commandsRemoved()
    }
}

/// Questions that open to their answers, and below them what the browser opens.
struct HelpView: View {
    let localizer: Localizer
    @State var opened: Set<UIKey> = []

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { topics.padding(20) }
            Divider()
            links.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(minWidth: 420, minHeight: 360)
    }

    var topics: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localizer.t(.helpLead))
            ForEach(HelpTopic.all) { topic in
                DisclosureGroup(isExpanded: isOpen(topic)) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(topic.paragraphs(localizer), id: \.self) {
                            Text($0).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4).padding(.bottom, 8)
                } label: {
                    Text(localizer.t(topic.question)).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disclosureGroupStyle(WholeLineDisclosureStyle())
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 20) {
                ForEach(HelpPage.allCases, id: \.self) { page in
                    let address = page.address(localizer.language)
                    if let url = URL(string: address) {
                        Link(localizer.t(page.title), destination: url).help(address)
                    }
                }
            }
            Text(localizer.t(.helpBrowser)).font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isOpen(_ topic: HelpTopic) -> Binding<Bool> {
        Binding(
            get: { opened.contains(topic.id) },
            set: { if $0 { opened.insert(topic.id) } else { opened.remove(topic.id) } })
    }
}

#Preview {
    HelpView(localizer: Localizer(language: .ru), opened: [.helpFileQuestion])
}
