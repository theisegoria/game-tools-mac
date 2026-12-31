import AppKit
import Foundation
import GTCore
import SwiftUI
import Testing
@testable import StudioEditors

final class Folder: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "gt-editor-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Records what an editor asks for.
@MainActor final class Desk {
    var asked: [(name: String, input: JSONValue)] = []
    var answers: [String: CommandAnswer] = [:]
    var opened: [String] = []
    func count(_ name: String) -> Int { asked.count { $0.name == name } }
    func run(_ name: String, _ input: JSONValue) async -> CommandAnswer {
        asked.append((name, input))
        return answers[name] ?? CommandAnswer(command: name, output: CommandOutput())
    }
}

@MainActor func waitUntil(_ what: Comment, seconds: Double = 20, _ done: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !done() {
        guard ContinuousClock.now < end else { Issue.record(what); throw CancellationError() }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Draws without a window. Returns how many different colours came out.
@MainActor @discardableResult func draw(_ view: some View, width: CGFloat = 760, height: CGFloat = 560, dark: Bool = false) async throws -> Int {
    let host = NSHostingView(rootView: view.frame(width: width, height: height).background(.background))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    host.frame = CGRect(x: 0, y: 0, width: width, height: height)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    if let folder = ProcessInfo.processInfo.environment["EDITOR_SHOTS"] {
        shot += 1
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "shot-\(shot).png"))
    }
    var colours: Set<String> = []
    for y in stride(from: 4, to: bitmap.pixelsHigh, by: 12) { for x in stride(from: 4, to: bitmap.pixelsWide, by: 12) {
        if let c = bitmap.colorAt(x: x, y: y) { colours.insert("\(Int(c.redComponent * 31)),\(Int(c.greenComponent * 31)),\(Int(c.blueComponent * 31))") }
    } }
    return colours.count
}
@MainActor private var shot = 0
