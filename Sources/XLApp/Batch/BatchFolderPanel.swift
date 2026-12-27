import AppKit

/// The panel that chooses where the folder of the copies is made (design 8.1 §2.8). It only chooses: nothing is
/// made or written here.
@MainActor
final class BatchFolderPanel {
    private let book: BookWindow
    private var isOpen = false

    init(book: BookWindow = BookWindow()) {
        self.book = book
    }

    /// The folder the person chose; nil on cancel, when the window went away or a panel is open already.
    /// - Parameter directory: where the panel opens, the folder of the first workbook.
    func choose(startingAt directory: URL, prompt: String, message: String) async -> URL? {
        guard !Task.isCancelled, !isOpen else { return nil }
        isOpen = true
        defer { isOpen = false }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        panel.prompt = prompt
        panel.message = message
        return await book.present(HostedPanel(panel)) == .OK ? panel.url : nil
    }
}
