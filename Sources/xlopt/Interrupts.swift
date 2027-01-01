import Dispatch
import Synchronization
import XLCore

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// SIGINT, SIGTERM and SIGHUP cancel the work, which removes what it has begun; a second one ends the process at once.
///
/// Not a part of `main`: a handler written there belongs to the main actor, and the runtime traps when the
/// signal queue calls it.
enum Interrupts {
    /// The first signal received; 0: none.
    private static let first = Atomic<Int32>(0)

    #if os(Windows)
        /// Ctrl+C ends the process at once: nothing is written there yet, so nothing is left behind
        /// (docs/plans/windows, card 07).
        static func cancel(_ work: Task<Outcome, Never>) -> [any Sendable] { [] }
    #else
        /// The signal sources; they work while they are held.
        static func cancel(_ work: Task<Outcome, Never>) -> [any DispatchSourceSignal] {
            #if !canImport(Darwin)
                let registered = DispatchSemaphore(value: 0)
            #endif
            let sources = [SIGINT, SIGTERM, SIGHUP].compactMap { number -> (any DispatchSourceSignal)? in
                let before = signal(number, SIG_IGN)
                // `nohup` starts a command with SIGHUP ignored: it is to outlive the terminal
                if number == SIGHUP, unsafeBitCast(before, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) {
                    return nil
                }
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { @Sendable in
                    if first.compareExchange(expected: 0, desired: number, ordering: .relaxed).exchanged {
                        work.cancel()
                    } else {
                        OutputFile.pending.withLock { path in
                            if let path { _ = unlink(path) }
                        }
                        cleanUp()
                        _exit(128 + number)
                    }
                }
                #if !canImport(Darwin)
                    source.setRegistrationHandler { @Sendable in _ = registered.signal() }
                #endif
                source.resume()
                return source
            }
            #if !canImport(Darwin)
                // Without kqueue the source is registered later, on its queue, and a signal until then would be lost. It is a
                // matter of microseconds; the limit is there so that the command never hangs on it.
                for _ in sources { _ = registered.wait(timeout: .now() + .seconds(1)) }
            #endif
            return sources
        }
    #endif

    /// The last thing before the process ends, however it ends: work that was given up may still run, and the corrected
    /// workbook it writes is a copy of somebody's data.
    static func cleanUp() { RepairSession.removeAllFiles() }

    /// An interrupted run ends with 128 and the number of the signal, as shells do; any other keeps its own code, also
    /// when the signal came too late to stop it.
    static func exitCode(of outcome: Outcome) -> Int32 {
        let number = first.load(ordering: .relaxed)
        return outcome.exitCode == ExitCode.interrupted && number != 0 ? 128 + number : outcome.exitCode
    }
}
