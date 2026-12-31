import Foundation

/// The files of one job: <project>/.gametools/jobs/<number>/.
/// Only the process that holds `worker.lock` may change status.json. The worker holds it for its whole life,
/// so an unfinished job whose lock is free has no worker.
struct JobFolder: Sendable {
    let url: URL
    let id: Int

    init(_ url: URL) throws {
        guard let id = Int(url.lastPathComponent), id > 0 else {
            throw CommandError("usage.jobFolder", "\(url.path) is not a job folder.")
        }
        self.url = url; self.id = id
    }

    static func jobsRoot(_ project: URL) -> URL { project.appending(path: ".gametools/jobs", directoryHint: .isDirectory) }

    var projectRoot: URL { url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    var output: URL { url.appending(path: "output", directoryHint: .isDirectory) }
    var log: URL { url.appending(path: "log.txt") }
    var lock: URL { url.appending(path: "worker.lock") }
    var logPath: String { Self.logPath(id) }
    static func logPath(_ id: Int) -> String { ".gametools/jobs/\(id)/log.txt" }
    var outputPath: String { ".gametools/jobs/\(id)/output" }

    /// This folder where it is now. The project may be moved or renamed while a worker runs, but the worker's lock stays open.
    func now(_ lock: FileLock) -> JobFolder {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(lock.fd, F_GETPATH, &buffer) == 0 else { return self }
        let file = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return (try? JobFolder(URL(fileURLWithPath: file).deletingLastPathComponent())) ?? self
    }

    // MARK: Status

    func readStatus() throws -> JobStatus { try read("status.json") }

    func write(_ status: JobStatus, durable: Bool = true) throws { try write(status, to: "status.json", durable: durable) }

    /// Saves a new state and notes it in events.jsonl.
    func record(_ status: JobStatus) throws {
        try write(status)
        appendEvent(status)
    }

    func appendEvent(_ status: JobStatus) {
        var event: [String: JSONValue] = [
            // Lines from before December 2026 hold only the time of day.
            "time": .string(Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))),
            "state": .string(status.state.rawValue), "progress": .number(status.progress),
            "message": .string(status.message), "metrics": status.metrics,
        ]
        if let error = status.error { event["error"] = .string(error.code) }
        if let line = try? JSONValue.object(event).data() { Self.append(line + Data("\n".utf8), to: url.appending(path: "events.jsonl")) }
    }

    func appendLog(_ text: String) { Self.append(Data((text + "\n").utf8), to: log) }

    // MARK: Control and records

    /// The worker looks for this file several times a second.
    private var cancelFile: URL { url.appending(path: "cancel") }
    var cancelRequested: Bool { access(cancelFile.path, F_OK) == 0 }
    func requestCancel() throws { try Data().write(to: cancelFile) }

    struct WorkerRecord: Codable {
        let pid: Int32
        let started: Date
        /// Which file worker.lock was for that worker. A copy of the project has another one there, also when the disk shares their content.
        var lock: UInt64?
    }
    var worker: WorkerRecord? { try? read("worker.json") }
    var lockNumber: UInt64? { (try? Disk.item(lock.path))??.inode }
    /// The worker in worker.json ran in the project that this one was copied from. A record that doesn't say counts as our own.
    var isWorkerElsewhere: Bool { worker?.lock.map { $0 != lockNumber } ?? false }
    func forgetWorker() { unlink(url.appending(path: "worker.json").path) }

    /// Written once the runner's result is complete, before the state changes to done.
    struct ResultRecord: Codable { let file: String; let result: JSONValue }
    var result: ResultRecord? { try? read("result.json") }

    /// Written just before a result is added, so that a crash can't lead to adding it twice.
    struct SettleRecord: Codable { let name: String; let before: [String] }
    var settle: SettleRecord? { try? read("settle.json") }

    struct LaunchRecord: Codable { let count: Int }
    var launches: Int { (try? read("launch.json") as LaunchRecord)?.count ?? 0 }

    var hasOutput: Bool { (try? FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty) == false }

    /// Only for files the project has its own copy of, or that a run left half made. Never through a link.
    func clearOutput() {
        guard (try? Disk.item(output.path))??.isFolder == true else { return }
        for item in (try? FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: Files

    func read<T: Decodable>(_ name: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: url.appending(path: name)))
    }

    func write(_ value: some Encodable, to name: String, durable: Bool = true) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try Self.replace(url.appending(path: name), with: encoder.encode(value), durable: durable)
    }

    /// Readers see the old file or the new one, never half of one.
    static func replace(_ url: URL, with data: Data, durable: Bool) throws {
        let temporary = url.path + ".tmp"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure(url) }
        let written = data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0 { if errno == EINTR { continue }; return false }
                sent += count
            }
            return !durable || fsync(fd) == 0
        }
        let error = written ? nil : failure(url)
        close(fd)
        if let error { throw error }
        guard rename(temporary, url.path) == 0 else { throw failure(url) }
    }

    private static func failure(_ url: URL) -> CommandError {
        CommandError("job.write", "Could not write \(url.lastPathComponent): \(String(cString: strerror(errno))).")
    }

    /// One write call with O_APPEND, so lines from different threads don't mix.
    private static func append(_ data: Data, to url: URL) {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }
}

extension JSONValue {
    /// JSON has no NaN or infinity. A diverging loss must not stop the status file from being written.
    var finite: JSONValue {
        switch self {
        case .number(let v): v.isFinite ? self : .string("\(v)")
        case .array(let v): .array(v.map(\.finite))
        case .object(let v): .object(v.mapValues(\.finite))
        default: self
        }
    }
}
