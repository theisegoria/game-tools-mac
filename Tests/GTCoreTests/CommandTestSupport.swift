import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import GTCore

/// A pretend tool that uses every kind of field.
enum CommandFake: ExportingModule {
    static let descriptor = ModuleDescriptor(id: "fake", name: "Fake Tool", symbol: "star", accent: 0, toolVersion: "9.9", licenseNotes: ["Only for tests."])
    static let assetKinds = [
        AssetKind(id: "note", fileExtension: "note", isFolder: false, inspect: { url in
            let text = try String(contentsOf: url, encoding: .utf8)
            if text == "broken" { throw CommandError("fake.broken", "Not a note.") }
            return ["text": .string(text)]
        }, preview: { _, _ in CommandFake.png(1500, 700) },
           // Everything after "history" is a record.
           content: { url in Data(try String(contentsOf: url, encoding: .utf8).components(separatedBy: "history")[0].utf8) }),
        AssetKind(id: "box", fileExtension: "box", isFolder: true, inspect: { _ in [:] }),
    ]
    static let all = Schema([
        Field("file", .inputPath, "A file", position: 0), Field("tags", .list, "Tags"), Field("maxPixel", .int, "Size", default: 64, range: 1...128),
        Field("gain", .number, "Gain", range: 0...2), Field("fast", .bool, "Hurry", default: true), Field("mode", .choice(["soft", "hard"]), "Mode", default: "soft"),
        Field("out", .outputPath, "New file"), Field("options", .object, "Options"), Field("label", .string, "Label"), Field("source", .asset, "An asset"),
    ])
    static let commands = [
        Command(name: "fake.echo", summary: "Return the input", input: all, output: Schema([Field("label", .string, "Label")]), effect: .read, needsProject: false) { i, _ in CommandOutput(i) },
        Command(name: "fake.need", summary: "Need a value", input: Schema([Field("value", .string, "The value", required: true, position: 0)]), effect: .read, needsProject: false) { i, _ in CommandOutput(i) },
        Command(name: "fake.import", summary: "Make a note from anything", input: Schema([Field("picture", .inputPath, "A picture", required: true, position: 0), Field("name", .string, "Name")]),
                effect: .write, needsProject: false) { i, _ in CommandOutput(i) },
        Command(name: "fake.play", summary: "Make a sound", effect: .device, approval: .always, needsProject: false) { _, _ in CommandOutput() },
        Command(name: "fake.fail", summary: "Fail in a strange way", effect: .read, needsProject: false) { _, _ in throw CocoaError(.fileReadCorruptFile) },
        Command(name: "fake.nan", summary: "Answer with a number JSON cannot hold", effect: .read, needsProject: false) { _, _ in CommandOutput(["x": .number(.nan)]) },
        Command(name: "fake.train", summary: "Train", input: Schema([Field("name", .string, "Name", required: true, position: 0)]), effect: .job(.gpu)) { i, c in
            let job = try await c.requireJobs().enqueue(JobRequest(command: "fake.train", input: i, lane: .gpu, caller: c.caller, sources: [], timeLimit: 90,
                                                                  diskEstimate: 1_000_000, resultName: "T", resultKind: "note", tool: "fake"))
            return CommandOutput(["state": .string(job.state.rawValue)], job: job.id)
        },
    ]
    static let jobRunners = [JobRunner(command: "fake.train") { _ in throw CancellationError() }]
    /// A folder with a file "text", which becomes a note.
    static let captures = [CaptureImporter(fileExtension: "shot", isFolder: true, kind: "note") { capture, name, work in
        try Data("left".utf8).write(to: work.appending(path: "leftover"))
        let text = try String(contentsOf: capture.appending(path: "text"), encoding: .utf8)
        if text == "damaged" { throw Damaged() }
        let file = work.appending(path: "Import.note")
        try Data(text.utf8).write(to: file)
        return CaptureResult(file: file, captureID: "id-1", settings: ["frames": 3, "file": "never this"], warnings: ["The rest stays in \(capture.lastPathComponent)."])
    }]
    struct Damaged: LocalizedError { var errorDescription: String? { "Hash mismatch." } }
    static let exporters = [AssetExporter(kind: "note", formats: ["txt"]) { r in
        try FileManager.default.copyItem(at: r.source, to: r.folder.appending(path: "\(r.asset.name).txt"))
        return ExportResult(warnings: ["up is \(r.profile.upAxis.rawValue)"], commercialUse: .yes)
    }]

    static func png(_ w: Int, _ h: Int) -> Data {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let out = NSMutableData(), to = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(to, c.makeImage()!, nil)
        CGImageDestinationFinalize(to)
        return out as Data
    }
}

/// A second tool, whose own import makes an asset from another kind of file.
enum CommandFakeNote: ToolModule {
    static let descriptor = ModuleDescriptor(id: "note", name: "Notes", symbol: "note", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static let commands = [Command(name: "note.import", summary: "Make a note from a picture", input: Schema([
        Field("picture", .inputPath, "A picture", required: true, position: 0), Field("name", .string, "Name")]), effect: .write, needsProject: false) { i, _ in CommandOutput(i) }]
}

let commandFakes = CommandRegistry(modules: [ProjectModule.self, CommandFake.self, CommandFakeNote.self])

/// A temporary folder with a project in it. Nothing touches the real state folder.
final class CommandBench: Sendable {
    static let state: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "gt-cmd-state-\(getpid())")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        setenv("GAMETOOLS_STATE_DIR", url.path, 1)
        atexit { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appending(path: "gt-cmd-state-\(getpid())")) }
        return url
    }()
    let base: URL
    var project: URL { base.appending(path: "Game") }
    let out = Mutex(Data()), err = Mutex(Data())

    init() throws {
        _ = Self.state
        base = FileManager.default.temporaryDirectory.appending(path: "gt-cmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    func write(_ path: String, _ text: String) throws -> URL {
        let url = base.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    func host(with registry: CommandRegistry = commandFakes, allowRead: [URL]? = nil, patience: Duration = .seconds(20)) -> CommandHost {
        CommandHost(registry: registry, project: project, allowRead: allowRead, workerExecutable: URL(filePath: "/usr/bin/false"), patience: patience)
    }
    /// Runs one line as the CLI would.
    @discardableResult func cli(_ arguments: String..., typed: String? = nil) async -> (code: Int32, out: String, err: String) {
        out.withLock { $0 = Data() }; err.withLock { $0 = Data() }
        let hooks = CommandLineTool.Hooks(out: { d in self.out.withLock { $0 += d } }, err: { d in self.err.withLock { $0 += d } }, ask: { q in
            self.err.withLock { $0 += Data(q.utf8) }
            return typed
        }, worker: { _, _ in 7 }, mcp: { _, _, _ in 8 })
        let tool = CommandLineTool(registry: commandFakes, executable: URL(filePath: "/usr/bin/false"), folder: base, environment: [:], hooks: hooks)
        let code = await tool.run(arguments)
        return (code, String(decoding: out.withLock { $0 }, as: UTF8.self), String(decoding: err.withLock { $0 }, as: UTF8.self))
    }
}

func commandContext(_ caller: Caller = .hand, dryRun: Bool = false, allowRead: [URL]? = nil) -> CommandContext {
    CommandContext(caller: caller, project: nil, jobs: nil, dryRun: dryRun, allowRead: allowRead)
}
