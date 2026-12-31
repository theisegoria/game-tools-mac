import Foundation
import Testing
@testable import GTCore

/// The separate tools are never started here. Their processes and files are made up in a temporary folder.
@Suite struct OtherTrainingTests {
    private func app(_ name: String) -> OtherTraining.Program { OtherTraining.Program(path: "/Applications/\(name).app/Contents/MacOS/\(name)") }
    private func tool(_ name: String, _ arguments: String...) -> OtherTraining.Program { OtherTraining.Program(path: "/usr/local/bin/\(name)", arguments: [name] + arguments) }

    @Test func aTrainingIsNamedAndAnOpenAppIsOnlyOpen() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "gt-training-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        func warning(_ running: OtherTraining.Program...) -> String? { OtherTraining.warning(running, support: support) }
        #expect(warning() == nil && warning(app("Haptic Composer"), tool("neural-light", "inspect", "train.nlightproject"), tool("grep", "train")) == nil)
        #expect(warning(tool("neural-biped", "train", "--run", "/a b")) == "Training seems to be running in Neural Biped Studio. Two runs at once are slower and can run out of memory.")
        #expect(warning(tool("neural-skin", "train"), tool("neural-light", "train"), app("Terrain Studio"))
            == "Training seems to be running in Neural Light Studio, Neural Skin Studio. Two runs at once are slower and can run out of memory.")
        // Nothing shows whether these train, so the sentence doesn't claim it.
        #expect(warning(app("Terrain Studio"), app("Neural Texture Studio"))
            == "Open apps that may be training: Neural Texture Studio, Terrain Studio. Game Tools can't see whether they are.")
        #expect(!FileManager.default.fileExists(atPath: support.path))
    }

    @Test func clothSaysSoInItsQueue() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "gt-training-\(UUID().uuidString)"), queue = support.appending(path: "Neural Cloth Studio/Queue/queue.json")
        try FileManager.default.createDirectory(at: queue.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        func write(_ states: String...) throws { try JSONSerialization.data(withJSONObject: ["version": 1, "retired": [], "jobs": states.map { ["state": $0, "name": "Sleeve"] }]).write(to: queue) }
        try write("finished", "running")
        #expect(OtherTraining.warning([app("Neural Cloth Studio")], support: support)?.contains("in Neural Cloth Studio.") == true)
        // The app quit in the middle of a run and left the file behind.
        #expect(OtherTraining.warning([], support: support) == nil)
        try write("paused", "waiting")
        #expect(OtherTraining.warning([app("Neural Cloth Studio")], support: support) == nil)
        try Data("not a queue".utf8).write(to: queue)
        #expect(OtherTraining.warning([app("Neural Cloth Studio")], support: support) == nil)
    }

    /// A program of the test's own, with the name of one of the tools' programs.
    @Test func seesTheArgumentsOfARealProcess() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gt-training-\(UUID().uuidString)"), program = folder.appending(path: "neural-motion")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Its arguments are seen even when it only waits.
        let build = Process()
        build.executableURL = URL(filePath: "/usr/bin/xcrun")
        build.arguments = ["clang", "-x", "c", "-o", program.path, "-"]
        let source = Pipe()
        build.standardInput = source
        try build.run()
        source.fileHandleForWriting.write(Data("#include <unistd.h>\nint main(void) { sleep(20); return 0; }".utf8))
        try source.fileHandleForWriting.close()
        build.waitUntilExit()
        try #require(build.terminationStatus == 0)
        let child = Process()
        child.executableURL = program
        child.arguments = ["train", "--out", "a b", ""]
        try child.run()
        defer { child.terminate() }
        let real = program.resolvingSymlinksInPath().path
        var found: OtherTraining.Program?
        for _ in 0..<100 where found == nil {
            found = OtherTraining.running().first { URL(filePath: $0.path).resolvingSymlinksInPath().path == real && $0.arguments.count == 5 }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(found?.arguments.dropFirst() == ["train", "--out", "a b", ""])
    }
}
