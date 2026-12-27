import Foundation

/// The Mac does not go to sleep by itself, and the program is not slowed down in the background, while the batch
/// works. The display may go dark.
@MainActor enum SleepBlocker {
    /// Begins it and returns what ends it.
    typealias Hold = @MainActor () -> @MainActor () -> Void

    static let system: Hold = {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Working on several workbooks")
        return { ProcessInfo.processInfo.endActivity(activity) }
    }
}
