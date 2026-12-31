import AppKit
import Foundation
import GTCore
import Testing
@testable import GTApp
@testable import HapticEditor
@testable import TerrainEditor

final class Marker {}
let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
let builtApp = products.appending(path: "Game Tools.app")
let helper = builtApp.appending(path: "Contents/MacOS/gametools")
let examples = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Haptic Composer/Examples").standardizedFileURL

/// A project in a temporary folder, with its own state folder.
@MainActor final class Place {
    /// One for the whole run: the environment belongs to the process.
    static let state: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "gt-app-state-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        setenv("GAMETOOLS_STATE_DIR", url.path, 1)
        atexit { if let path = ProcessInfo.processInfo.environment["GAMETOOLS_STATE_DIR"], path.contains("/gt-app-state-") { try? FileManager.default.removeItem(atPath: path) } }
        return url
    }()
    let folder: URL
    let project: URL
    var asked: [Int] = []
    /// Stands in for `gametools worker`: it does nothing until the job is canceled or `clean` removes the folder.
    let idleWorker: URL

    init() async throws {
        _ = Self.state
        folder = FileManager.default.temporaryDirectory.appending(path: "gt-app-\(UUID().uuidString)")
        project = AppState.address(folder.appending(path: "Courtyard"))
        idleWorker = folder.appending(path: "worker.sh")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "#!/bin/sh\nwhile [ -e \"$0\" ] && [ ! -e \"$2/cancel\" ]; do sleep 0.05; done\n".write(to: idleWorker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: idleWorker.path)
        await (try ProjectStore.create(at: project)).close()
    }
    func environment() -> SessionEnvironment {
        SessionEnvironment(registry: AppState.registry, worker: idleWorker, catalog: .standard(), tellWaiting: { [weak self] job, _ in self?.asked.append(job.id) })
    }
    func open() async throws -> ProjectSession { try await ProjectSession.open(at: project, environment: environment()) }
    func clean() { try? FileManager.default.removeItem(at: folder) }

    func picture() throws -> URL {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<64 { for y in 0..<64 { rep.setColor(NSColor(deviceRed: Double(x) / 64, green: Double((x ^ y) & 15) / 15, blue: Double(y) / 64, alpha: 1), atX: x, y: y) } }
        let url = folder.appending(path: "Brick.png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }
}

extension ProjectSession {
    func importHaptic(_ example: String = "Sample.hapticrules", name: String = "Contacts") async throws -> String {
        let answer = await run("asset.import", input: ["file": .string(examples.appending(path: example).path), "name": .string(name)])
        try #require(answer.ok, "\(String(describing: answer.error))")
        await refreshNow()
        return try #require(model.assets.first { $0.name == name }?.id)
    }
    func edit(_ id: String, mass: Double) throws {
        let editor = try #require(try openEditor(id)?.editor as? StudioFileEditor<HapticEditorHost>)
        let document = try #require(editor.host.model.document)
        var next = document.project
        next["mass"] = mass
        document.change(next, undo: editor.undoManager, name: "Set Mass")
    }
    func mass(_ id: String) throws -> Double {
        let editor = try #require(try openEditor(id)?.editor as? StudioFileEditor<HapticEditorHost>)
        return try #require(editor.host.model.document).project["mass"]
    }
    func choose(_ id: String) throws {
        let question = try #require(questions.first)
        answer(question, try #require(question.choices.first { $0.id == id }))
    }
}

/// Task.sleep is ambiguous in a file that imports two editors: each has one of its own, for its previews.
nonisolated func pause(_ duration: Duration) async throws { try await ContinuousClock().sleep(for: duration) }

/// Waits for the main actor's other work to make something true.
@MainActor func until(_ seconds: Double = 10, _ what: String = "", _ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        try #require(ContinuousClock.now < end, "timed out: \(what)")
        try await pause(.milliseconds(20))
    }
}

/// Runs another program and returns its exit code and output, without blocking the main thread.
nonisolated func launch(_ tool: URL, _ arguments: [String]) async throws -> (code: Int32, out: String) {
    try await Task.detached {
        let process = Process(), pipe = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }.value
}
