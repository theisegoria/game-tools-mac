import Foundation
import Testing

/// The rules of docs/ARCHITECTURE.md about who may use whom, read from the sources and targets/*.yml. Nothing is built.
@Suite struct LayeringTests {
    private let real = Layers(root: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..").standardizedFileURL)

    @Test func theCoreImportsNoTool() throws {
        #expect(try real.files("Sources/GTCore").count > 20)
        for text in try real.toolsInCore() { Issue.record(Broken(text)) }
    }

    @Test func noModuleImportsAnEditor() throws {
        // Every editor's folder belongs to a target that is known as one, so none is overlooked.
        let sources = try real.interface().flatMap { real.targets[$0]?.sources ?? [] }
        for folder in try real.folders("Sources/GTEditors") { #expect(sources.contains("Sources/GTEditors/\(folder)"), "No target in targets/*.yml has \(folder)") }
        for text in try real.editorsInModules() { Issue.record(Broken(text)) }
    }

    @Test func theCommandLineLinksNoEditor() throws {
        let linked = real.reached(from: "gametools")
        for module in try real.folders("Sources/GTModules") { #expect(linked[module] != nil, "gametools doesn't link \(module)") }
        for text in try real.editorsInCommandLine() { Issue.record(Broken(text)) }
    }

    @Test func brokenRulesAreNoticed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "gt-layers-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in [
            "Package.swift": "dependencies: [\n    .package(path: \"../Some Tool\")\n]",
            "Sources/GTCore/Core.swift": "import Foundation\nimport Synchronization\n// import FakeEditor\n@preconcurrency import SomeToolKit\n",
            "Sources/GTModules/FakeModule/Fake.swift": "import GTCore\ninternal import FakeEditor\n",
            "Sources/gametools/main.swift": "import struct Window.Pane\n",
            "Sources/GTEditors/FakeEditor/Editor.swift": "import SwiftUI\n",
            "Sources/App/Kit/Window.swift": "import SwiftUI\n",
            "targets/fake.yml": """
                targetTemplates:
                  Tools:
                    dependencies:
                      - package: GTCore
                        product: GTCore
                      - {target: FakeModule}
                targets:
                  FakeModule:
                    sources: [Sources/GTModules/FakeModule]
                    dependencies:
                      # - target: Window
                      - target: FakeEditor
                        link: false
                  FakeEditor:
                    sources:
                      - ../Some Tool/App
                      - path: Sources/GTEditors/FakeEditor
                  Window:
                    sources: ["Sources/App/Kit"]
                  gametools:
                    templates: [Tools]
                    sources: [Sources/gametools]
                """,
        ] {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let broken = Layers(root: root)
        #expect(try broken.toolsInCore() == ["Package.swift has a dependency", "Sources/GTCore/Core.swift imports SomeToolKit"])
        #expect(try broken.editorsInModules() == ["Sources/GTModules/FakeModule/Fake.swift imports FakeEditor", "Sources/gametools/main.swift imports Window"])
        #expect(try broken.editorsInCommandLine() == ["gametools > Tools > FakeModule > FakeEditor"])
    }
}

/// An error, because script/test.sh prints only the first line of an issue, and only an error's text is on it.
private struct Broken: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

private struct Layers {
    struct Target { var sources: [String] = [], templates: [String] = [], dependencies: [String] = [] }
    let root: URL
    /// Targets and templates by name, from every file in targets/.
    let targets: [String: Target]

    init(root: URL) {
        self.root = root
        let files = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "targets"), includingPropertiesForKeys: nil)) ?? []
        targets = files.filter { $0.pathExtension == "yml" }.reduce(into: [:]) { all, file in
            all.merge(Self.targets(in: (try? String(contentsOf: file, encoding: .utf8)) ?? "")) { $1 }
        }
    }

    /// Only the part of YAML these files use: names at two spaces, their keys at four, lists as lines or in brackets.
    static func targets(in text: String) -> [String: Target] {
        var found: [String: Target] = [:], inTargets = false, name = "", key = ""
        for line in text.split(separator: "\n") {
            let body = line.drop { $0 == " " }, depth = line.count - body.count
            guard !body.hasPrefix("#") else { continue }
            if depth == 0 { inTargets = body.hasPrefix("targets:") || body.hasPrefix("targetTemplates:"); continue }
            guard inTargets else { continue }
            if depth == 2 { name = String(body.prefix { $0 != ":" }); found[name] = Target(); key = ""; continue }
            var items: [Substring] = [body]
            if depth == 4 {
                key = String(body.prefix { $0 != ":" })
                guard let list = body.firstMatch(of: /\[(.*)\]/) else { continue }
                items = list.1.split(separator: ",").map { Substring("- " + $0.trimmingCharacters(in: .whitespaces)) }
            }
            for item in items {
                switch key {
                case "sources": if let m = item.firstMatch(of: /^- (?:\{?path: )?"?([^",}]+)/) { found[name]?.sources.append(String(m.1)) }
                case "templates": if let m = item.firstMatch(of: /^- "?([^",}]+)/) { found[name]?.templates.append(String(m.1)) }
                case "dependencies": if let m = item.firstMatch(of: /\b(?:target|product): "?([^",}]+)/) { found[name]?.dependencies.append(String(m.1)) }
                default: break
                }
            }
        }
        return found
    }

    /// Everything a target needs, directly or not, each with the way there. Also what it needs without linking it.
    func reached(from start: String) -> [String: String] {
        var ways = [start: start], open = [start]
        while let name = open.popLast(), let way = ways[name] {
            for next in (targets[name]?.templates ?? []) + (targets[name]?.dependencies ?? []) where ways[next] == nil {
                ways[next] = "\(way) > \(next)"
                if targets[next] != nil { open.append(next) }
            }
        }
        return ways
    }

    /// Targets with a file of an editor or of the window. Their names are also the names to import.
    func interface() throws -> [String] {
        targets.filter { $0.value.sources.contains { ["Sources/GTEditors/", "Sources/GTShell", "Sources/App/"].contains(where: $0.hasPrefix) } }.keys.sorted()
    }

    func toolsInCore() throws -> [String] {
        let package = try String(contentsOf: root.appending(path: "Package.swift"), encoding: .utf8)
        return (package.contains(".package(") ? ["Package.swift has a dependency"] : []) + (try imports("Sources/GTCore") { !Self.isApples($0) })
    }
    func editorsInModules() throws -> [String] {
        let editors = Set(try interface())
        return try imports("Sources/GTModules", where: editors.contains) + imports("Sources/gametools", where: editors.contains)
    }
    func editorsInCommandLine() throws -> [String] {
        let linked = reached(from: "gametools")
        return try interface().compactMap { linked[$0] }
    }

    /// A framework of the system, or one of Swift's own modules, which have no folder there.
    static func isApples(_ module: String) -> Bool {
        ["Darwin", "Dispatch", "Observation", "Synchronization", "os", "simd"].contains(module)
            || FileManager.default.fileExists(atPath: "/System/Library/Frameworks/\(module).framework")
    }

    func imports(_ folder: String, where isWrong: (String) -> Bool) throws -> [String] {
        let line = /^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:(?:struct|class|enum|protocol|typealias|func|let|var)\s+)?(\w+)/
            .anchorsMatchLineEndings()
        return try files(folder).flatMap { file in
            try String(contentsOf: root.appending(path: file), encoding: .utf8).matches(of: line).map { String($0.1) }.filter(isWrong).map { "\(file) imports \($0)" }
        }
    }
    func files(_ folder: String) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: root.appending(path: folder).path).filter { $0.hasSuffix(".swift") }.sorted().map { "\(folder)/\($0)" }
    }
    func folders(_ folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path).filter { !$0.hasPrefix(".") }.sorted()
    }
}
