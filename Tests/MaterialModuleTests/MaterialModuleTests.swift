import Foundation
import GTCore
import MaterialLabKit
@testable import MaterialModule
import Testing

@Suite struct MaterialModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [MaterialModule.self])
        // A plain name, checked by folderName. Slashes are refused below.
        #expect(registry.problems(plainText: ["material.import.name", "material.export.profile"]) == [])
        #expect(registry.commands.map(\.name) == ["derive", "export", "import", "inspect", "presets", "preview"].map { "material.\($0)" })
        #expect(Set(RecipeOptions.presetNames).count == RecipeOptions.presetNames.count)
        #expect(MaterialModule.descriptor.toolVersion == "1.7.0")
    }

    @Test func importMakesAnAssetAndReadsItBack() async throws {
        let bench = try await Bench()
        let picture = try bench.picture()
        let a = try await bench.ok("material.import", ["picture": .string(picture.path), "name": "Brick", "preset": "red-brick", "license": "CC0-1.0", "commercialUse": "yes"])
        let asset = try await bench.only()
        #expect(asset.name == "Brick" && asset.kind == "material" && asset.path.hasSuffix(".pbrmaterial"))
        #expect(a.outputs.first?.sha256 == asset.sha256)
        #expect(try FileHash.sha256(of: bench.project.url(of: asset)) == asset.sha256)
        #expect(asset.origin?.command == "material.import")
        #expect(asset.origin?.settings["picture"] == "wall.png")
        #expect(asset.origin?.settings["pictureSHA256"]?.stringValue == (try FileHash.sha256(of: picture)))
        #expect(a.result["size"] == 128)

        let facts = try #require(await bench.ok("material.inspect", ["material": "Brick"]).result["facts"])
        #expect(facts["problems"] == [])
        #expect(facts["usedLearnedModel"] == false)
        #expect(facts["maps"]?.arrayValue?.count == 9)
        #expect(facts["recipe"]?["material_preset"] == "red-brick")
        #expect(facts["recipe"]?["guide_normal_weight"]?.doubleValue == 0)
        #expect(bench.files(".gametools/staging").isEmpty)
    }

    @Test func everySettingReachesTheRecipe() throws {
        // Set each field to its upper limit, or true, and see that the recipe changed.
        for option in RecipeOptions.numbers {
            var recipe = MaterialRecipe.empty
            let limit = try #require(option.field.range?.upperBound)
            RecipeOptions.apply(.object([option.field.name: .number(limit)]), to: &recipe)
            var other = MaterialRecipe.empty
            RecipeOptions.apply(.object([option.field.name: .number(limit / 2)]), to: &other)
            #expect(recipe != other, "\(option.field.name)")
        }
        for option in RecipeOptions.switches {
            var on = MaterialRecipe.empty, off = MaterialRecipe.empty
            RecipeOptions.apply(.object([option.field.name: true]), to: &on)
            RecipeOptions.apply(.object([option.field.name: false]), to: &off)
            #expect(on != off, "\(option.field.name)")
        }
        for name in RecipeOptions.presetNames { _ = try RecipeOptions.recipe(preset: name) }
    }

    @Test func dryRunsWriteNothing() async throws {
        let bench = try await Bench()
        let picture = try bench.picture()
        let input: JSONValue = ["picture": .string(picture.path), "name": "Brick"]
        _ = try await bench.ok("material.import", input, dryRun: true)
        #expect(await bench.project.assets().isEmpty && bench.files("Assets").isEmpty)
        _ = try await bench.ok("material.import", input)
        let before = try await bench.only()
        _ = try await bench.ok("material.derive", ["material": "Brick", "preset": "slate"], dryRun: true)
        _ = try await bench.ok("material.export", ["material": "Brick", "format": "glb"], dryRun: true)
        _ = try await bench.ok("material.preview", ["material": "Brick"], dryRun: true)
        #expect(try await bench.only() == before)
        #expect(bench.files("Exports").isEmpty && bench.files(".gametools/previews").isEmpty)
    }

    @Test func deriveChangesTheAssetAndUndoes() async throws {
        let bench = try await Bench()
        _ = try await bench.ok("material.import", ["picture": .string(bench.picture().path), "name": "Brick", "preset": "red-brick", "license": "CC0-1.0"])
        let before = try await bench.only()
        let a = try await bench.ok("material.derive", ["material": "Brick", "roughness": 0.25, "bentNormal": true])
        let after = try await bench.only()
        #expect(after.id == before.id && after.sha256 != before.sha256)
        #expect(a.outputs.first?.sha256 == after.sha256)
        #expect(after.origin?.command == "material.derive")
        #expect(after.origin?.settings["license"] == "CC0-1.0")
        let facts = try MaterialFacts(bundle: bench.project.url(of: after))
        #expect(facts.manifest["recipe"]?["roughness_base"]?.doubleValue == 0.25)
        #expect(facts.manifest["recipe"]?["material_preset"] == "red-brick")
        #expect(facts.mapNames.contains("bent_normal"))
        #expect(facts.manifest["semantic_label"] == "Brick")

        // Another preset must not even out the base colour twice.
        _ = try await bench.ok("material.derive", ["material": "Brick", "preset": "concrete"])
        let again = try await MaterialFacts(bundle: bench.project.url(of: bench.only()))
        #expect(again.manifest["recipe"]?["material_preset"] == "concrete")
        #expect(again.manifest["recipe"]?["albedo_equalize"]?.doubleValue == 0)

        #expect(try await bench.project.undo() != nil)
        #expect(try await bench.project.undo() != nil)
        let undone = try await bench.only()
        #expect(undone == before)
        #expect(try FileHash.sha256(of: bench.project.url(of: undone)) == before.sha256)
    }

    /// The files forget the evening out once the maps are made again, and a plain setting in between must not bring it back.
    @Test func anotherPresetKeepsWhatThePictureAndTheUserDecided() async throws {
        let bench = try await Bench()
        func recipe() async throws -> JSONValue { try await MaterialFacts(bundle: bench.project.url(of: bench.only())).manifest["recipe"] ?? .null }
        _ = try await bench.ok("material.import", ["picture": .string(bench.picture().path), "name": "Wall", "preset": "slate", "tile": false, "bentNormal": true, "directx": true])
        #expect(try await recipe()["albedo_equalize"]?.doubleValue == 0)

        // Not evened out yet, so the first preset that asks for it gets it.
        _ = try await bench.ok("material.derive", ["material": "Wall", "preset": "concrete"])
        var now = try await recipe()
        #expect(now["albedo_equalize"]?.doubleValue == 0.35)
        #expect(now["tile_wrap"] == false && now["bent_normal_enabled"] == true && now["material_preset"] == "concrete")
        for _ in 0..<2 {
            _ = try await bench.ok("material.derive", ["material": "Wall", "roughness": 0.5])
            _ = try await bench.ok("material.derive", ["material": "Wall", "preset": "red-brick"])
            now = try await recipe()
            #expect(now["albedo_equalize"]?.doubleValue == 0 && now["material_preset"] == "red-brick")
        }
        #expect(now["tile_wrap"] == false && now["bent_normal_enabled"] == true)

        // What the caller says still counts more.
        _ = try await bench.ok("material.derive", ["material": "Wall", "preset": "concrete", "tile": true, "bentNormal": false, "equalize": 0.1])
        now = try await recipe()
        #expect(now["tile_wrap"] == true && now["bent_normal_enabled"] == false && now["albedo_equalize"]?.doubleValue == 0.1)
    }

    @Test func badInputHasUsageCodes() async throws {
        let bench = try await Bench()
        let picture = try bench.picture()
        let text = bench.folder.appending(path: "note.png")
        try Data("hello".utf8).write(to: text)
        func code(_ name: String, _ input: JSONValue) async -> String? {
            let a = await bench.answer(name, input)
            #expect(a.error?.next != nil || a.error?.code == "usage.fileNotFound" || a.error?.code == "usage.outOfRange", "\(a)")
            return a.error?.code
        }
        #expect(await code("material.import", ["picture": .string(text.path)]) == "usage.notAPicture")
        #expect(await code("material.import", ["picture": "/no/such/file.png"]) == "usage.fileNotFound")
        #expect(await code("material.import", ["picture": .string(picture.path), "roughness": 1.5]) == "usage.outOfRange")
        #expect(await code("material.import", ["picture": .string(picture.path), "preset": "cheese"]) == "usage.badChoice")
        for name in ["../out", "a/b", ".hidden"] {
            #expect(await bench.answer("material.import", ["picture": .string(picture.path), "name": .string(name)], dryRun: true).error?.code == "usage.badName", "\(name)")
        }
        #expect(await bench.project.assets().isEmpty && bench.files("Assets").isEmpty)
        _ = try await bench.ok("material.import", ["picture": .string(picture.path), "name": "Brick"])
        #expect(await code("material.import", ["picture": .string(picture.path), "name": "brick"]) == "asset.exists")
        #expect(await code("material.derive", ["material": "Brick"]) == "usage.nothingToDo")
        #expect(await code("material.derive", ["material": "Stone", "preset": "slate"]) == "asset.notFound")
        #expect(await code("material.preview", ["material": "Brick", "map": "orm"]) == "usage.noSuchMap")
        #expect(await code("material.export", ["material": "Brick", "format": "glb", "name": "../out"]) == "usage.badName")
        #expect(await code("material.export", ["material": "Brick", "format": "glb", "profile": "a/b"]) == "usage.badName")
    }

    @Test func previewsAreSmallAndReused() async throws {
        let bench = try await Bench()
        _ = try await bench.ok("material.import", ["picture": .string(bench.picture(width: 200, height: 160).path), "name": "Brick"])
        #expect(try MaterialFacts(bundle: bench.project.url(of: await bench.only())).size == 160)
        for map in ["albedo", "height", "normal"] {
            let first = try await bench.ok("material.preview", ["material": "Brick", "map": .string(map), "maxPixel": 64])
            let file = try #require(first.outputs.first)
            let url = bench.project.root.appending(path: file.path)
            #expect(pixelSize(url) == 64)
            #expect(try FileHash.sha256(of: url) == file.sha256)
            #expect(try await bench.ok("material.preview", ["material": "Brick", "map": .string(map), "maxPixel": 64]).outputs == first.outputs)
        }
        #expect(bench.files(".gametools/previews").count == 3)
        let kind = MaterialModule.assetKinds[0]
        let png = try #require(try kind.preview(bench.project.url(of: await bench.only()), 32))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func everyFormatExportsWithItsOrigin() async throws {
        let bench = try await Bench()
        _ = try await bench.ok("material.import", ["picture": .string(bench.picture().path), "name": "Brick", "preset": "rusted-steel", "license": "CC0-1.0", "commercialUse": "yes"])
        #expect(ExportTarget.all.count == 11)
        for target in ExportTarget.all {
            let a = try await bench.ok("material.export", ["material": "Brick", "format": .string(target.id)])
            #expect(a.outputs.count >= 2)
            for file in a.outputs { #expect(try FileHash.sha256(of: bench.project.root.appending(path: file.path)) == file.sha256) }
            let note = try #require(a.outputs.last)
            #expect(note.path.hasSuffix(".origin.json"))
            let origin = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: bench.project.root.appending(path: note.path)))
            #expect(origin["tool"]?["version"] == "1.7.0" && origin["commercialUse"] == "yes")
            #expect(origin["sources"]?.arrayValue?.first?["sha256"]?.stringValue == (try await bench.only().sha256))
            // The second time is refused and changes nothing.
            #expect(await bench.answer("material.export", ["material": "Brick", "format": .string(target.id)]).error?.code == "export.exists")
        }
        #expect(bench.files(".gametools/staging").isEmpty)
    }

    /// As in the other tools: what was made from something that has changed since says so.
    @Test func anOldMaterialSaysSo() {
        let asset = Asset(id: "1", name: "Brick", kind: "material", tool: "material", path: "Assets/Brick.pbrmaterial", sha256: "", origin: nil)
        #expect(MaterialModule.stateWarnings(asset, .outOfDate).first?.contains("out of date") == true)
        #expect(MaterialModule.stateWarnings(asset, .changedOutside).count == 1 && MaterialModule.stateWarnings(asset, .current).isEmpty)
    }

    @Test func outsideChangesAreNoticed() async throws {
        let bench = try await Bench()
        _ = try await bench.ok("material.import", ["picture": .string(bench.picture().path), "name": "Brick"])
        let url = bench.project.url(of: try await bench.only())
        try Data("x".utf8).write(to: url.appending(path: "ao.png"))
        let a = try await bench.ok("material.inspect", ["material": "Brick"])
        #expect(a.result["state"] == "changedOutside" && !a.warnings.isEmpty)
        #expect(a.result["facts"]?["problems"]?.arrayValue?.count == 1)
        #expect(await bench.answer("material.derive", ["material": "Brick", "preset": "slate"]).error?.code == "asset.changedOutside")
    }
}
