import AppKit
import SwiftUI
import XLApp

@main
struct SheetSlimApp: App {
    @NSApplicationDelegateAdaptor(QuitDelegate.self) private var quitDelegate

    var body: some Scene {
        WindowGroup(id: RootView.windowID) {
            RootView()
        }
        // files of the system go to `QuitDelegate` and `OpenedTogether`: SwiftUI would make a window for every one
        .handlesExternalEvents(matching: [])
        .commands {
            VersionCommands()
            IntakeCommands()
            ExportCommands()
            OptimizeCommands()
            ViewCommands()
            HelpCommands()
        }
        HelpScene()
    }
}
