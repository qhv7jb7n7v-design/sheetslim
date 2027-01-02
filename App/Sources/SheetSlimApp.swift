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
