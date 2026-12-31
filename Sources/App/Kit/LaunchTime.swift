import Foundation
import OSLog

/// Logs once how long the app took from its start as a process to its first window. Read it with:
/// log show --last 5m --predicate 'subsystem == "io.github.theisegoria.gametools" AND category == "launch"'
@MainActor enum LaunchTime {
    private static var isLogged = false
    private static let logger = Logger(subsystem: "io.github.theisegoria.gametools", category: "launch")

    /// Call when a window appears.
    static func windowAppeared() {
        guard !isLogged, let start = processStart else { return }
        isLogged = true
        // The next turn comes after the window's first layout and drawing.
        DispatchQueue.main.async {
            let ms = Int(Date.now.timeIntervalSince(start) * 1000)
            logger.notice("First window after \(ms, privacy: .public) ms")
            OSSignposter(logger: logger).emitEvent("First window", "\(ms) ms")
        }
    }

    /// The system's own record, so loading the app counts too.
    static var processStart: Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&query, u_int(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
    }
}
