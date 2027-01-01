import Foundation

#if canImport(WinSDK)
    import WinSDK
#endif

/// Processor time of this thread: the clock also counts the other work of a busy machine.
func threadCPUSeconds() -> Double {
    #if os(Windows)
        var times = (FILETIME(), FILETIME(), FILETIME(), FILETIME())
        _ = GetThreadTimes(GetCurrentThread(), &times.0, &times.1, &times.2, &times.3)
        let ticks = [times.2, times.3].map { UInt64($0.dwHighDateTime) << 32 | UInt64($0.dwLowDateTime) }
        return Double(ticks[0] + ticks[1]) / 1e7
    #else
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    #endif
}
