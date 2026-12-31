import Foundation
import GTCore
import MaterialLabKit
@testable import MaterialModule
import Testing

private let cli = ProcessInfo.processInfo.environment["GT_MATERIAL_CLI"]

/// Compares with the separate `material-lab`. Set TEST_RUNNER_GT_MATERIAL_CLI to its path to run these.
@Suite(.enabled(if: cli != nil)) struct CommandLineComparisonTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let input: [String: JSONValue], arguments: [String]
        var testDescription: String { arguments.joined(separator: " ") }
    }
    static let cases = [
        Case(input: ["preset": "red-brick"], arguments: ["--preset", "red-brick"]),
        Case(input: ["preset": "rusted-steel", "roughness": 0.4, "aoRadius": 20, "bentNormal": true, "directx": true],
             arguments: ["--preset", "rusted-steel", "--roughness", "0.4", "--ao-radius", "20", "--bent-normal", "--normal-dx"]),
        Case(input: ["preset": "fabric", "repair": "quilt", "equalize": 0.3, "heightStrength": 0.31, "tileMetres": 0.5, "midRelief": 0.2],
             arguments: ["--preset", "fabric", "--repair-albedo", "quilt", "--equalize", "0.3", "--height-strength", "0.31", "--tile-metres", "0.5", "--mid-relief-share", "0.2"]),
        Case(input: ["preset": "coated-metal", "seamless": 0.1, "seamlessMode": "blend", "metalness": 0.7, "invertHeight": true, "tile": false],
             arguments: ["--preset", "coated-metal", "--seamless", "0.1", "--seamless-mode", "blend", "--metalness", "0.7", "--polarity", "-1", "--no-tile"]),
        Case(input: ["normalStrength": 1.7, "aoStrength": 1.3, "roughnessVariation": 0.2, "roughnessAlbedoLimit": 0.3, "substrateRelief": 0.4],
             arguments: ["--normal-strength", "1.7", "--ao-strength", "1.3", "--roughness-variation", "0.2", "--roughness-albedo-limit", "0.3", "--substrate-relief", "0.4"]),
    ]

    func run(_ arguments: [String]) throws {
        let p = Process(), errors = Pipe()
        p.executableURL = URL(filePath: try #require(cli)); p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice; p.standardError = errors
        try p.run()
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "\(text)")
    }

    /// Every path where two JSON values differ. Numbers count as equal at six digits, which is what the library writes.
    func differences(_ a: JSONValue?, _ b: JSONValue?, _ path: String = "") -> [String] {
        if case .object(let x)? = a, case .object(let y)? = b {
            return Set(x.keys).union(y.keys).sorted().flatMap { differences(x[$0], y[$0], path.isEmpty ? $0 : "\(path).\($0)") }
        }
        if let x = a?.doubleValue, let y = b?.doubleValue { return abs(x - y) <= 1e-5 * max(1, abs(x)) ? [] : [path] }
        return a == b ? [] : [path]
    }

    @Test(arguments: cases) func mapsAreByteIdentical(_ c: Case) async throws {
        let bench = try await Bench()
        let picture = try bench.picture()
        _ = try await bench.ok("material.import", .object(c.input.merging(["picture": .string(picture.path), "name": "Brick"]) { $1 }))
        let mine = bench.project.url(of: try await bench.only()), theirs = bench.folder.appending(path: "Brick.pbrmaterial")
        try run(["--input", picture.path, "--output", theirs.path, "--label", "Brick", "--id", "Brick"] + c.arguments)
        let names = try FileManager.default.contentsOfDirectory(atPath: theirs.path).sorted()
        #expect(try FileManager.default.contentsOfDirectory(atPath: mine.path).sorted() == names)
        var same = 0
        for name in names where name.hasSuffix(".png") {
            let equal = try Data(contentsOf: mine.appending(path: name)) == Data(contentsOf: theirs.appending(path: name))
            #expect(equal, "\(name)")
            same += equal ? 1 : 0
        }
        let found = differences(try MaterialFacts(bundle: mine).manifest, try MaterialFacts(bundle: theirs).manifest)
        print("COMPARE \(c.testDescription): \(same) identical maps; manifest differs in \(found.joined(separator: ", "))")
        // The library and the CLI describe the source and the maps in their own words. Nothing else may differ.
        let expected = ["category", "estimation_notice", "material_id", "source."]
        #expect(found.allSatisfy { f in expected.contains { f.hasPrefix($0) } || (f.hasPrefix("maps.") && f.hasSuffix(".provenance")) }, "\(found)")
    }

    @Test func exportsAreByteIdentical() async throws {
        let bench = try await Bench()
        _ = try await bench.ok("material.import", ["picture": .string(bench.picture().path), "name": "Brick", "preset": "rusted-steel"])
        let bundle = bench.project.url(of: try await bench.only())
        for target in ExportTarget.all {
            let a = try await bench.ok("material.export", ["material": "Brick", "format": .string(target.id)])
            let name = target.fileExtension.map { "Brick.\($0)" } ?? "Brick-\(target.id)"
            let mine = bench.project.root.appending(path: "Exports/\(target.id)/\(name)"), theirs = bench.folder.appending(path: name)
            try run(["--export", bundle.path, "--format", target.id, "--output", theirs.path])
            let same = try FileHash.sha256(of: mine) == FileHash.sha256(of: theirs)
            print("COMPARE export \(target.id): \(a.outputs.count - 1) files, \(same ? "identical" : "DIFFERENT")")
            #expect(same, "\(target.id)")
        }
    }
}
