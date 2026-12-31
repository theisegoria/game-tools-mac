import AppKit
import Foundation
import GTCore
import SwiftUI
import Testing
@testable import GTApp

/// Until ProjectModule has `asset.vary` in its list.
private enum Added: ModuleAwareModule {
    static let descriptor = ModuleDescriptor(id: "variations", name: "Variations", symbol: "star", accent: 0, toolVersion: "1")
    static let assetKinds: [AssetKind] = []
    static func commands(with modules: [any ToolModule.Type]) -> [Command] { VariationCommands.commands(with: modules) }
}

@MainActor @Suite(.serialized) struct VariationsTests {
    private func open(_ place: Place) async throws -> ProjectSession {
        var environment = place.environment()
        if environment.registry.command("asset.vary") == nil { environment.registry = CommandRegistry(modules: environment.registry.modules + [Added.self]) }
        return try await ProjectSession.open(at: place.project, environment: environment)
    }
    private func made(_ session: ProjectSession, _ command: String, _ input: JSONValue, name: String) async throws -> String {
        let answer = await session.run(command, input: input)
        try #require(answer.ok, "\(String(describing: answer.error))")
        await session.refreshNow()
        return try #require(session.model.assets.first { $0.name == name }?.id)
    }
    private func staged(_ place: Place) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: place.project.path + "/.gametools/staging")) ?? [] }
    private func pictures(_ v: VariationsSession) throws -> [Data] {
        try v.cells.map { cell in
            if case .failed(let why) = cell.picture { Issue.record("\(cell.values): \(why)") }
            return try #require(cell.picture.image?.dataProvider?.data) as Data
        }
    }
    /// Makes the pictures for one setting. Every one must be different.
    private func check(_ v: VariationsSession, _ name: String, _ from: String, _ to: String) async throws {
        v.choose(name, second: false)
        v.first.from = from; v.first.to = to; v.first.steps = 3
        v.make()
        try await until(90, name) { !v.isMaking }
        #expect(Set(try pictures(v)).count == 3, "\(name) shows no difference")
    }

    @Test func aMaterialsVariationsAreKept() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place)
        let id = try await made(session, "material.import", ["picture": .string(place.picture().path), "name": "Brick", "size": 64, "preset": "stone"], name: "Brick")
        let v = try #require(VariationsSession(asset: id, session: session))
        let steps = await session.store.history().count
        await v.start()
        try await until(90) { !v.isMaking }
        #expect(v.problem == nil && v.first.name == "heightStrength" && v.cells.count == 5)
        #expect(v.cells.filter(\.isOriginal).count == 1)
        #expect(Set(try pictures(v)).count > 1)
        for (name, from, to) in [("normalStrength", "0.5", "4"), ("roughness", "0.1", "0.9"), ("metalness", "0.2", "1")] { try await check(v, name, from, to) }

        // Two settings make a table.
        v.choose("roughness", second: false)
        v.first.from = "0.2"; v.first.to = "0.8"; v.first.steps = 2
        v.choose("aoStrength", second: true)
        v.second?.from = "0"; v.second?.to = "4"; v.second?.steps = 2
        v.make()
        try await until(90) { !v.isMaking }
        #expect(v.cells.count == 4 && v.cells[1].values["roughness"]?.doubleValue == 0.8 && v.cells[1].values["aoStrength"]?.doubleValue == 0)
        // Nothing of all this is in the project.
        #expect(await session.store.assets().count == 1 && staged(place).isEmpty)
        #expect(await session.store.history().count == steps)

        v.toggle(1); v.toggle(2); v.toggle(3); v.toggle(3)
        #expect(v.selection == [1, 2])
        #expect(await v.keep(), "\(v.problem ?? "")")
        let assets = await session.store.assets()
        #expect(assets.count == 3 && v.selection.isEmpty && staged(place).isEmpty)
        let kept = try #require(assets.first { $0.name.hasPrefix("Brick – ") && $0.name.contains(VariationsSession.shown(0.8)) })
        let kind = try #require(session.environment.registry.assetKinds.first { $0.id == "material" })
        #expect(try kind.inspect(session.store.url(of: kept))["recipe"]?["roughness_base"]?.doubleValue == 0.8)
        // The same again gets a free name.
        v.toggle(1)
        #expect(await v.keep())
        #expect(await session.store.assets().contains { $0.name == kept.name + " 2" })
        // The project's log has one asset in each step.
        #expect(await session.store.history().count == steps + 3)
        await v.close()
        await session.close()
    }

    @Test func aLandscapeShowsItsErosion() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place)
        let id = try await made(session, "terrain.create", ["name": "Hills", "size": "129"], name: "Hills")
        let v = try #require(VariationsSession(asset: id, session: session))
        await v.start()
        for (name, from, to) in [("rain", "0", "4"), ("relief", "20", "200"), ("seed", "1", "3")] { try await check(v, name, from, to) }
        v.choose("landform", second: false)
        #expect(v.first.chosen.count == 5)
        v.make()
        try await until(90) { !v.isMaking }
        #expect(v.cells.count == 5 && v.cells.filter(\.isOriginal).count == 1)
        #expect(Set(try pictures(v)).count == 5)
        await v.close()
        #expect(staged(place).isEmpty)
        await session.close()
    }

    @Test func hapticRulesShowAWaveform() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place)
        let id = try await made(session, "haptic.create", ["name": "Tap"], name: "Tap")
        let v = try #require(VariationsSession(asset: id, session: session))
        await v.start()
        for (name, from, to) in [("gain", "0.2", "1"), ("mass", "0.1", "3")] { try await check(v, name, from, to) }
        await v.close()
        await session.close()
    }

    @Test func closingStopsAndCleansUp() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place)
        let id = try await made(session, "material.import", ["picture": .string(place.picture().path), "name": "Brick", "size": 256], name: "Brick")
        let v = try #require(VariationsSession(asset: id, session: session))
        await v.start()
        // It came in without a preset, so it is flat.
        #expect(v.first.name == "roughness")
        v.first.steps = 25
        v.make()
        // A second start gives the first one up.
        v.make()
        try await until(30) { v.cells.contains { $0.picture.image != nil } }
        await v.close()
        #expect(!v.isMaking && v.cells.contains { $0.picture.image == nil } && staged(place).isEmpty)
        v.make()
        #expect(!v.isMaking)
        #expect(await session.store.assets().count == 1)
        await session.close()
    }

    @Test func wrongFieldsAreExplained() async throws {
        let place = try await Place(); defer { place.clean() }
        let session = try await open(place)
        let id = try await made(session, "haptic.create", ["name": "Tap"], name: "Tap")
        let v = try #require(VariationsSession(asset: id, session: session))
        await v.start()
        for (from, to) in [("x", "1"), ("0", "9"), ("", "1")] {
            v.first.from = from; v.first.to = to
            v.make()
            #expect(v.problem != nil && v.plannedCount == nil, "\(from) to \(to)")
        }
        v.first.from = "0"; v.first.to = "2"; v.first.steps = 9
        v.choose("mass", second: true)
        #expect(v.first.steps == 5 && v.plannedCount == 25)
        v.first.steps = 6
        #expect(v.plannedCount == nil)
        await v.close()
        await session.close()
    }

    @Test func namesAndArrowKeys() async throws {
        let rough = VariationSetting(name: "roughness", range: 0...1), relief = VariationSetting(name: "relief", label: "Relief (m)", range: 5...500)
        let plan = try VariationPlan(asset: "a", axes: [.init(rough, [0.4]), .init(relief, [80])])
        let name = VariationsSession.name("Brick wall", ["roughness": 0.4, "relief": 80], plan)
        #expect(name.hasPrefix("Brick wall – ") && name.hasSuffix(" 80") && name.contains(", ") && !name.contains("("))
        #expect(VariationsSession.name(String(repeating: "Long ", count: 30), ["roughness": 0.4], plan).count < 70)
        #expect(VariationsSession.freeName("A – seed 3", taken: ["a – seed 3"]) == "A – seed 3 2")
        #expect(VariationsSession.freeName("A – seed 3", taken: ["A – seed 3", "A – seed 3 2"]) == "A – seed 3 3")

        let place = try await Place(); defer { place.clean() }
        let session = try await open(place)
        let id = try await made(session, "haptic.create", ["name": "Tap"], name: "Tap")
        let v = try #require(VariationsSession(asset: id, session: session))
        await v.start()
        v.move(.down, columns: 2); #expect(v.cursor == 0)
        v.move(.down, columns: 2); v.move(.right, columns: 2); #expect(v.cursor == 3)
        v.move(.down, columns: 2); v.move(.up, columns: 2); #expect(v.cursor == 1)
        // The original can't be kept a second time.
        let original = try #require(v.cells.first(where: \.isOriginal)?.id)
        v.toggle(original)
        #expect(v.selection.isEmpty && v.cursor == original)
        try await until(60) { !v.isMaking }

        // The sheet lays out with one setting and with two.
        // A view that goes away closes the session, so both stay until the end.
        var hosts: [NSView] = []
        for two in [false, true] {
            if two { v.choose("mass", second: true); v.first.steps = 3; v.second?.steps = 2; v.make(); try await until(60) { !v.isMaking } }
            let host = NSHostingView(rootView: VariationsView(variations: v).frame(width: 900, height: 640))
            hosts.append(host)
            host.frame = CGRect(x: 0, y: 0, width: 900, height: 640)
            host.layoutSubtreeIfNeeded()
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            if let folder = ProcessInfo.processInfo.environment["GT_PICTURES"] {
                try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "variations-\(two ? 2 : 1).png"))
            }
        }
        #expect(hosts.count == 2 && v.cells.count == 6 && v.cells.allSatisfy { $0.picture.image != nil })
        await v.close()
        await session.close()
    }
}
