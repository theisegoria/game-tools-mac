import Darwin
import Foundation
import Synchronization
import Testing
@testable import GTCore

/// A tool whose exporter does what the asset's own text says.
private enum Parts: ExportingModule {
    static let descriptor = ModuleDescriptor(id: "part", name: "Parts", symbol: "p", accent: 0, toolVersion: "3.1", licenseNotes: ["A note."])
    static let assetKinds = [AssetKind(id: "part", fileExtension: "part", isFolder: false, inspect: { _ in [:] })]
    static let commands: [Command] = []
    static let exporters = [AssetExporter(kind: "part", formats: ["two"]) { r in
        try Data("a".utf8).write(to: r.folder.appending(path: "a.bin"))
        switch try String(contentsOf: r.source, encoding: .utf8) {
        case "fail": throw CommandError("part.broken", "It broke.")
        case "edited": try Data("other".utf8).write(to: r.source)
        default: break
        }
        try Data("b".utf8).write(to: r.folder.appending(path: "b.bin"))
        return ExportResult(commercialUse: r.asset.name == "Paid" ? .no : .yes, licenses: [PartLicense(part: "picture", license: "CC0-1.0")])
    }, AssetExporter(kind: "part", formats: ["points", "scene"]) { r in
        // Points have no rule of their own. A scene is something like glTF, where everybody knows the axes.
        try Data(r.format.utf8).write(to: r.folder.appending(path: r.format))
        return ExportResult(data: r.format == "points" ? .yUpMeters : nil)
    }]
}

private final class Bench: Sendable {
    let base: URL, store: ProjectStore
    let registry = CommandRegistry(modules: [ProjectModule.self, Parts.self])
    init() async throws {
        _ = CommandBench.state
        base = FileManager.default.temporaryDirectory.appending(path: "gt-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        store = try await ProjectStore.create(at: base.appending(path: "Game"))
        try profile("two", #"{"part":["two","source"]}"#)
    }
    deinit { try? FileManager.default.removeItem(at: base) }
    func profile(_ name: String, _ formats: String) throws {
        try write("Profiles/\(name).json", #"{"name":"\#(name)","upAxis":"y","units":"m","normalY":"+y","formats":\#(formats),"layout":"{kind}/{name}"}"#)
    }
    func write(_ path: String, _ text: String) throws {
        let url = store.root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    @discardableResult func add(_ name: String, _ text: String, from: [AssetSource] = []) async throws -> Asset {
        let file = try await store.stagingFolder().appending(path: "x.part")
        try Data(text.utf8).write(to: file)
        return try await store.add(staged: file, name: name, kind: "part", tool: "part", origin: Origin(command: "part.make", settings: ["n": 1], sources: from), caller: .hand)
    }
    func export(_ input: JSONValue) async -> CommandAnswer {
        await registry.run("project.export", input: input, context: CommandContext(caller: .cli, project: store, jobs: nil))
    }
    func files(_ path: String) -> [String] { ((try? FileManager.default.subpathsOfDirectory(atPath: store.root.appending(path: path).path)) ?? []).sorted() }
    func origin(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: store.root.appending(path: path))) }
}

@Suite struct ExportTests {
    /// What the numbers mean stands in the origin file of every format that doesn't say it by itself, and a profile that asks for
    /// something else gets a warning for exactly those.
    @Test func dataSaysItsAxesAndUnits() async throws {
        let b = try await Bench()
        try await b.add("Hill", "x")
        let formats = #"{"part":["points","scene","source"]}"#
        try b.profile("same", formats)
        let same = await b.export(["profile": "same"])
        #expect(same.ok && same.warnings.isEmpty, "\(same.warnings)")
        let note = try b.origin("Exports/same/Export/part/Hill/origin.json")
        #expect(note["data"] == ["points": ["upAxis": "y", "units": "m"]])

        try b.write("Profiles/other.json", #"{"name":"other","upAxis":"z","units":"cm","normalY":"-y","formats":\#(formats),"layout":"{kind}/{name}"}"#)
        let other = await b.export(["profile": "other"])
        #expect(other.warnings == ["Hill: the points export has units m, upAxis y, but the profile other asks for units cm, upAxis z. Its origin file says so too."])
        #expect(try b.origin("Exports/other/Export/part/Hill/origin.json")["data"] == note["data"])

        #expect(other.result["assets"]?.arrayValue?.first?["data"] == note["data"])

        // Nothing to say, nothing written.
        try b.profile("plain", #"{"part":["scene"]}"#)
        #expect(await b.export(["profile": "plain"]).ok)
        #expect(try b.origin("Exports/plain/Export/part/Hill/origin.json")["data"] == nil)
        await b.store.close()
    }

    @Test func shippedProfilesAreFoundOutsideTheSources() throws {
        let folder = try #require(EngineProfile.shippedFolder)
        #expect(!folder.path.contains("/Sources/") && folder.path.contains("GTCore_GTCore.bundle"))
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["blender.json", "generic.json"])
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "gt-none")
        for file in files {
            let found = try EngineProfile.find(String(file.dropLast(5)), project: nowhere)
            #expect(found.place == "shipped" && found.sha256.count == 64 && !found.profile.formats.isEmpty)
        }
        #expect(try EngineProfile.find("blender", project: nowhere).profile.upAxis == .z)
        #expect(EngineProfile.shippedFolder(in: [nowhere]) == nil)
    }

    @Test func missingProfilesSayWhatToDo() throws {
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "gt-none")
        func error(_ name: String, _ shipped: URL?) -> CommandError? {
            do { _ = try EngineProfile.find(name, project: nowhere, shipped: shipped); return nil } catch { return error as? CommandError }
        }
        let gone = error("generic", nil)
        #expect(gone?.code == "profile.notFound" && gone?.next?.contains("install it again") == true)
        #expect(error("none", EngineProfile.shippedFolder)?.next?.contains("blender, generic") == true)
        // Otherwise it would work on one disk and not on another.
        #expect(error("Blender", EngineProfile.shippedFolder)?.code == "profile.notFound")
    }

    @Test func aProjectProfileComesFirstAndSaysSo() async throws {
        let b = try await Bench()
        try await b.add("A", "x")
        #expect(await b.export(["profile": "blender"]).error?.code == "export.nothing")
        try b.profile("blender", #"{"part":["source"]}"#)
        let a = await b.export(["profile": "blender"])
        #expect(a.ok && a.result["profile"]?["from"] == "project", "\(String(describing: a.error))")
        let file = b.store.root.appending(path: "Profiles/blender.json")
        #expect(try a.result["profile"]?["sha256"]?.stringValue == FileHash.sha256(of: file))
        #expect(try b.origin("Exports/blender/Export/part/A/origin.json")["settings"]?["profileSHA256"] == a.result["profile"]?["sha256"])
    }

    @Test(arguments: [
        "", "[]", "{", #"{"name":"bad"}"#,
        #"{"name":"other","upAxis":"y","units":"m","normalY":"+y","formats":{"part":["two"]},"layout":"{name}"}"#,
        #"{"name":"bad","upAxis":"x","units":"m","normalY":"+y","formats":{"part":["two"]},"layout":"{name}"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":"+y","formats":{"part":["two","two"]},"layout":"{name}"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":"+y","formats":{"part":["two"]},"layout":"../{name}"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":"+y","formats":{"part":["two"]},"layout":"/{name}"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":"+y","formats":{"part":["two"]},"layout":"{engine}/{name}"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":"+y","formats":{"part":["two"]},"layout":"{name}","run":"x"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":"up","formats":{"part":["two"]},"layout":"{name}"}"#,
        #"{"name":"bad","upAxis":"y","units":"m","normalY":null,"formats":{"part":["two"]},"layout":"{name}"}"#,
    ]) func damagedProfilesAreRefused(_ text: String) async throws {
        let b = try await Bench()
        try await b.add("A", "x")
        try b.write("Profiles/bad.json", text)
        #expect(await b.export(["profile": "bad"]).error?.code == "profile.invalid")
        #expect(b.files("Exports").isEmpty)
    }

    @Test func theDirectionOfNormalsMayBeLeftOut() async throws {
        let b = try await Bench()
        try await b.add("A", "x")
        for (name, field, value) in [("open", "", JSONValue.null), ("up", #""normalY":"+y","#, "+y"), ("down", #""normalY":"-y","#, "-y")] {
            try b.write("Profiles/\(name).json", #"{"name":"\#(name)","upAxis":"y","units":"m",\#(field)"formats":{"part":["two"]},"layout":"{name}"}"#)
            #expect(try EngineProfile.load(b.store.root.appending(path: "Profiles/\(name).json")).profile.normalY?.rawValue == value.stringValue)
            #expect(await b.export(["profile": .string(name)]).ok)
            #expect(try b.origin("Exports/\(name)/Export/A/origin.json")["settings"]?["normalY"] == value)
        }
    }

    @Test func originSaysWhereItCameFrom() async throws {
        let b = try await Bench()
        let a = try await b.add("Base", "x")
        try await b.add("Paid", "y", from: [AssetSource(asset: a.id, sha256: a.sha256, role: "base")])
        let done = await b.export(["profile": "two"])
        #expect(done.ok && done.warnings.isEmpty, "\(String(describing: done.error)) \(done.warnings)")
        #expect(b.files("Exports/two/Export/part/Paid") == ["Paid.part", "a.bin", "b.bin", "origin.json"])
        for file in done.outputs { #expect(try FileHash.sha256(of: b.store.root.appending(path: file.path)) == file.sha256) }
        let note = try b.origin("Exports/two/Export/part/Paid/origin.json")
        #expect(note["format"] == "gametools.origin" && note["tool"]?["version"] == "3.1" && note["tool"]?["notes"] == ["A note."])
        #expect(note["state"] == "current" && note["madeBy"]?["command"] == "part.make" && note["licenses"] == [["part": "picture", "license": "CC0-1.0"]])
        // Decided by the tool's exporter. A plain copy beside it changes nothing.
        #expect(note["commercialUse"] == "no")
        #expect(try b.origin("Exports/two/Export/part/Base/origin.json")["commercialUse"] == "yes")
        #expect(note["sources"]?.arrayValue?.map { $0["name"]?.stringValue } == ["Paid", "Base"])
    }

    @Test func sameInputSameBytes() async throws {
        let b = try await Bench()
        for name in ["C", "A", "B"] { try await b.add(name, name) }
        #expect(await b.export(["profile": "two", "name": "One"]).ok)
        #expect(await b.export(["profile": "two", "name": "Two"]).ok)
        let one = b.files("Exports/two/One")
        #expect(one == b.files("Exports/two/Two") && one.filter { $0.hasSuffix("origin.json") }.count == 3)
        #expect(try FileHash.sha256(of: b.store.root.appending(path: "Exports/two/One")) == FileHash.sha256(of: b.store.root.appending(path: "Exports/two/Two")))
    }

    @Test func outOfDateIsExportedAndMarked() async throws {
        let b = try await Bench()
        let a = try await b.add("Base", "x")
        try await b.add("Made", "y", from: [AssetSource(asset: a.id, sha256: a.sha256, role: "base")])
        let file = try await b.store.stagingFolder().appending(path: "x.part")
        try Data("new".utf8).write(to: file)
        _ = try await b.store.replace(a.id, staged: file, origin: nil, caller: .hand)
        let done = await b.export(["profile": "two"])
        #expect(done.ok && done.warnings.count == 1 && done.warnings[0].contains("Made is out of date"))
        #expect(try b.origin("Exports/two/Export/part/Made/origin.json")["state"] == "outOfDate")
        #expect(try b.origin("Exports/two/Export/part/Base/origin.json")["state"] == "current")
    }

    @Test(arguments: [("fail", "part.broken"), ("edited", "export.changed")]) func aFailureBetweenFilesLeavesNothing(_ text: String, _ code: String) async throws {
        let b = try await Bench()
        try await b.add("A", "fine")
        let bad = try await b.add("B", text)
        #expect(await b.export(["profile": "two"]).error?.code == code)
        #expect(b.files("Exports").isEmpty && b.files(".gametools/staging").isEmpty)
        #expect(await b.export(["profile": "two", "assets": ["A"]]).ok)
        #expect(!b.files("Exports").contains { $0.contains(bad.name + ".part") })
    }
}

/// Kills a separate process at every file of an export, and at random moments. The helper is GTCore itself with another main.
@Suite(.serialized) struct ExportCrashTests {
    static let program = #"""
    import Darwin
    import Foundation

    let root = URL(filePath: CommandLine.arguments[1]), stopAt = Int(CommandLine.arguments[2])!
    nonisolated(unsafe) var written = 0
    func put(_ url: URL) throws {
        try Data(repeating: 7, count: 100_000).write(to: url)
        written += 1
        if written == stopAt { kill(getpid(), SIGKILL); pause() }
    }
    enum Parts: ExportingModule {
        static let descriptor = ModuleDescriptor(id: "part", name: "Parts", symbol: "p", accent: 0, toolVersion: "1")
        static let assetKinds = [AssetKind(id: "part", fileExtension: "part", isFolder: false, inspect: { _ in [:] })]
        static let commands: [Command] = []
        static let exporters = [AssetExporter(kind: "part", formats: ["two"]) { r in
            for name in ["a", "b"] { try put(r.folder.appending(path: name)) }
            return ExportResult()
        }]
    }
    let store = try await ProjectStore.open(at: root)
    print("open"); fflush(stdout)
    let answer = await CommandRegistry(modules: [ProjectModule.self, Parts.self])
        .run("project.export", input: ["profile": "two"], context: CommandContext(caller: .cli, project: store, jobs: nil))
    exit(answer.ok ? 0 : 3)
    """#

    @Test func killsLeaveAllOrNothing() async throws {
        let b = try await Bench()
        for name in ["A", "B", "C"] { try await b.add(name, name) }
        try b.profile("two", #"{"part":["two"]}"#)
        await b.store.close()
        let root = b.store.root, helper = b.base.appending(path: "helper"), main = b.base.appending(path: "main.swift")
        try Data(Self.program.utf8).write(to: main)
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/GTCore").standardizedFileURL
        let all = try FileManager.default.subpathsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }.map { sources.appending(path: $0).path }
        let built = try await offThread { try run("/usr/bin/xcrun", ["swiftc", "-swift-version", "6", "-target", "arm64-apple-macos27.0", "-module-name", "Helper",
                                           "-module-cache-path", b.base.appending(path: "cache").path, "-o", helper.path, main.path] + all).wait() }
        #expect(built == 0)
        let exported = root.appending(path: "Exports/two/Export")
        let whole = ["A", "B", "C"].flatMap { n in ["a", "b", "origin.json"].map { "part/\(n)/\($0)" } }

        func check(_ label: String) async throws -> Bool {
            let there = FileManager.default.fileExists(atPath: exported.path)
            if there {
                let files = try FileManager.default.subpathsOfDirectory(atPath: exported.path).filter { $0.split(separator: "/").count == 3 }
                #expect(files.sorted() == whole, "\(label)")
                try FileManager.default.removeItem(at: exported)
            }
            // The next open clears what the killed process left in staging.
            await (try ProjectStore.open(at: root)).close()
            #expect(b.files(".gametools/staging").isEmpty, "\(label)")
            return there
        }
        for file in 1...6 {
            #expect(try await offThread { try run(helper.path, [root.path, "\(file)"]).wait() } == SIGKILL)
            #expect(try await check("file \(file)") == false)
        }
        var landed = 0, killed = 0
        for round in 0..<60 {
            // One thread from start to end: waitUntilExit can hang when it is called from another thread than run().
            let status = try await offThread {
                let child = try run(helper.path, [root.path, "0"])
                child.waitForLine()
                usleep(UInt32.random(in: 0...12_000))
                kill(child.process.processIdentifier, SIGKILL)
                return child.wait()
            }
            if status == SIGKILL { killed += 1 }
            if try await check("round \(round)") { landed += 1 }
        }
        print("EXPORT CRASH TEST: 6 kills between files, \(killed) random kills in 60 runs, \(landed) exports had landed whole")
        #expect(killed > 0)
        #expect(try await offThread { try run(helper.path, [root.path, "0"]).wait() } == 0)
        #expect(try await check("last"))
    }

    private struct Child {
        let process: Process, pipe: Pipe
        func wait() -> Int32 { process.waitUntilExit(); return process.terminationStatus }
        func waitForLine() { _ = pipe.fileHandleForReading.availableData }
    }
    private func run(_ path: String, _ arguments: [String]) throws -> Child {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        return Child(process: process, pipe: pipe)
    }
}
