import Foundation

extension ProjectStore {
    /// Looks whether another program wrote into content after the project had put it away. It can when it had the file open before
    /// (see ProjectSaving). That is a new version of the file, and whoever saved it believes that it is in the project.
    /// Only dates and sizes are compared, about a millisecond for a thousand files. What differs is read.
    func lookAtKept() {
        let clock = ContinuousClock(), start = clock.now
        defer { lastLook = (clock.now, clock.now - start) }
        guard (try? checkLinks(".gametools/removed")) != nil else { return }
        for (index, step) in log.steps.enumerated() {
            guard let before = step.kept else { continue }
            let isDone = index < log.position, path = isDone ? step.oldPath : step.newPath
            guard let now = Disk.stamp(rootPath + "/" + path), now != before else { continue }
            // Told once. The next step writes this down, so it stays told.
            log.steps[index].kept = now
            if holds(path, isDone ? step.keptHash : step.after?.asset.sha256) { continue }
            let name = (step.before ?? step.after)?.asset.name ?? ""
            notices.append(lateWriteWarning(name, path))
        }
    }

    private func lateWriteWarning(_ name: String, _ path: String) -> String {
        "Another program wrote to \(name) after the project had put that version away. What it wrote is in \(path)."
    }

    /// Each notice is given out once.
    public func takeNotices() -> [String] {
        defer { notices = [] }
        return notices
    }
}
