import Darwin
import Foundation

/// Notices when one of the separate tools is training, because two trainings share one GPU and one memory.
/// This only looks: at the list of processes and at the queue file of Neural Cloth Studio. It never stops, signals or connects to anything.
public enum OtherTraining {
    /// The tools' command-line programs that train, by the name of the file. With `train` as an argument they are training.
    /// Neural Biped Studio trains in its program too, which goes on after its app is closed.
    static let programs = ["neural-texture": "Neural Texture Studio", "terrain-studio": "Terrain Studio", "neural-light": "Neural Light Studio",
                           "neural-skin": "Neural Skin Studio", "neural-motion": "Neural Motion Studio", "neural-cloth": "Neural Cloth Studio",
                           "neural-biped": "Neural Biped Studio"]
    /// These train on the GPU inside their app and leave no sign of it, so all one can say is that they are open.
    static let silentApps = ["Neural Texture Studio", "Terrain Studio"]

    struct Program: Sendable, Equatable {
        /// The path of the file that runs.
        var path: String
        /// Read only for the tools' own programs.
        var arguments: [String] = []
    }

    /// One sentence, or nil when there is nothing to say. Reads files and processes, so not on the main actor.
    public static func warning() -> String? {
        if let testAnswer { return testAnswer() }
        return warning(running(), support: .applicationSupportDirectory)
    }
    /// Tests answer here, so that they don't depend on what else this Mac does.
    @TaskLocal static var testAnswer: (@Sendable () -> String?)?

    static func warning(_ running: [Program], support: URL) -> String? {
        var training: Set<String> = [], open: Set<String> = []
        for program in running {
            if let tool = programs[(program.path as NSString).lastPathComponent], program.arguments.dropFirst().contains("train") { training.insert(tool) }
            for app in silentApps where isApp(app, program) { open.insert(app) }
        }
        let cloth = "Neural Cloth Studio"
        // The file alone can be left from an app that quit in the middle of a run.
        if running.contains(where: { isApp(cloth, $0) }), clothIsTraining(support.appending(path: "\(cloth)/Queue/queue.json")) { training.insert(cloth) }
        if !training.isEmpty {
            return "Training seems to be running in \(training.sorted().joined(separator: ", ")). Two runs at once are slower and can run out of memory."
        }
        guard !open.isEmpty else { return nil }
        return "Open apps that may be training: \(open.sorted().joined(separator: ", ")). Game Tools can't see whether they are."
    }

    private static func isApp(_ name: String, _ program: Program) -> Bool { program.path.contains("/\(name).app/Contents/MacOS/") }

    private static func clothIsTraining(_ file: URL) -> Bool {
        struct Queue: Decodable {
            struct Job: Decodable { let state: String }
            let jobs: [Job]
        }
        guard let data = try? Data(contentsOf: file), let queue = try? JSONDecoder().decode(Queue.self, from: data) else { return false }
        return queue.jobs.contains { $0.state == "running" }
    }

    // MARK: Processes

    /// Every process that this user may see.
    static func running() -> [Program] {
        let room = Int(proc_listallpids(nil, 0))
        guard room > 0 else { return [] }
        // A few more, for programs that start meanwhile.
        var ids = [pid_t](repeating: 0, count: room + 64)
        let count = Int(proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.size)))
        return ids.prefix(max(0, count)).compactMap { id in
            var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
            let length = Int(proc_pidpath(id, &buffer, UInt32(buffer.count)))
            guard length > 0 else { return nil }
            let path = String(decoding: buffer.prefix(length), as: UTF8.self)
            return Program(path: path, arguments: programs[(path as NSString).lastPathComponent] == nil ? [] : arguments(of: id))
        }
    }

    /// The memory that `KERN_PROCARGS2` gives: the number of arguments, the path, zeros, then the arguments, each ended by a zero.
    private static func arguments(of id: pid_t) -> [String] {
        var name = [CTL_KERN, KERN_PROCARGS2, id], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let text = bytes[MemoryLayout<Int32>.size..<size].drop { $0 != 0 }.drop { $0 == 0 }
        return text.split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }
}
