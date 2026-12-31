import Foundation
import Synchronization

/// Fewer frames while a GPU job runs, so a preview that plays doesn't slow the training down. The tools draw a still view only when
/// something changes, so only playback needs this. It counts for jobs of every program that uses Game Tools' worker.
enum PreviewPace {
    /// About 15 frames a second. The tools take the time from a clock, so playback keeps its speed.
    static let quiet = Duration.milliseconds(66)

    private struct State {
        var checked: ContinuousClock.Instant?
        var isBusy = false
        var lock = PreviewPace.gpuLock
    }
    private static let state = Mutex(State())

    /// The worker holds a lock on this file during a job of the "gpu" lane. The same place as in GTCore's FileLock.swift, which this module can't see.
    private static var gpuLock: URL {
        let folder = ProcessInfo.processInfo.environment["GAMETOOLS_STATE_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        return (folder ?? URL.applicationSupportDirectory.appending(path: "GameTools", directoryHint: .isDirectory)).appending(path: "gpu.lock")
    }

    /// Looks at most once a second, and only when something plays.
    static var gpuIsBusy: Bool {
        state.withLock {
            let now = ContinuousClock.now
            if let checked = $0.checked, checked.duration(to: now) < .seconds(1) { return $0.isBusy }
            $0.checked = now
            $0.isBusy = isHeld($0.lock)
            return $0.isBusy
        }
    }

    // The build puts these in place of the pauses in the tools' playback loops. See targets/*.yml.
    static func pause(_ frame: Duration) async throws { try await Task.sleep(for: gpuIsBusy ? max(frame, quiet) : frame) }
    static func pause(until deadline: ContinuousClock.Instant) async throws {
        try await ContinuousClock().sleep(until: gpuIsBusy ? max(deadline, .now + quiet) : deadline)
    }
    /// For a playback that the display drives.
    static func mayDraw(since last: ContinuousClock.Instant) -> Bool { last.duration(to: .now) >= quiet || !gpuIsBusy }

    /// Asks who holds the lock without taking it, so no job ever waits for this.
    static func isHeld(_ url: URL) -> Bool {
        let file = open(url.path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        var question = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        return fcntl(file, F_GETLK, &question) == 0 && question.l_type != Int16(F_UNLCK)
    }

    /// For tests: another lock file, and a fresh look at it.
    static func watch(_ lock: URL?) { state.withLock { $0 = State(lock: lock ?? gpuLock) } }
}
