import Foundation
import GTCore
import NeuralClothKit
import Testing
@testable import ClothModule

@Suite(.serialized) struct ClothModuleTests {
    @Test func commandListIsSound() {
        let registry = CommandRegistry(modules: [ClothModule.self])
        #expect(registry.problems(plainText: ["cloth.export.profile", "cloth.export.name"]) == [])
        #expect(registry.commands.map(\.name) == ["cloth.check", "cloth.create", "cloth.export", "cloth.inspect", "cloth.preview", "cloth.set", "cloth.train"])
        #expect(ClothModule.descriptor.toolVersion == NeuralClothMCPServer.serverVersion)
        #expect(Set(ClothSettings.allNames).count == ClothSettings.all.count)
    }

    @Test func createSetUndo() async throws {
        let b = try await Bench()
        let made = try await b.ok("cloth.create", ["name": "Sleeve"])
        let path = b.cloth("Sleeve"), original = try FileHash.sha256(of: path)
        #expect(made.outputs == [OutputFile(path: "Assets/Sleeve.nclothproject", size: ClothFile.size(of: path), sha256: original)])
        #expect(try await b.ok("cloth.set", ["cloth": "Sleeve", "setting": "stretchStiffness", "value": "123.5"]).result["changed"] == true)
        #expect(try ClothProject.load(from: path).material.stretchStiffness == 123.5)
        #expect(try await b.project.undo() != nil)
        #expect(try FileHash.sha256(of: path) == original)
        #expect(try await b.project.redo() != nil)
        #expect(try ClothProject.load(from: path).material.stretchStiffness == 123.5)

        let same = try await b.ok("cloth.set", ["cloth": "Sleeve", "setting": "stretchStiffness", "value": "123.5"])
        #expect(same.result["changed"] == false && same.outputs.isEmpty)
        // Every setting accepts what inspect shows for it, and that changes nothing.
        let shown = try await b.ok("cloth.inspect", ["cloth": "Sleeve"]).result["facts"]?["settings"]
        for setting in ClothSettings.all {
            let value = try #require(shown?[setting.name], "\(setting.name)")
            let text = switch value {
            case .null: "none"
            case .array(let list): list.isEmpty ? "none" : list.compactMap(\.stringValue).joined(separator: ",")
            case .bool(let on): on ? "true" : "false"
            case .int(let v): "\(v)"
            case .number(let v): "\(v)"
            default: value.stringValue ?? ""
            }
            let answer = await b.run("cloth.set", ["cloth": "Sleeve", "setting": .string(setting.name), "value": .string(text)])
            #expect(answer.result["changed"] == false, "\(setting.name) \(text): \(answer.error as Any)")
        }
        for (setting, value) in [("name", "Left sleeve"), ("plasticHinges", "0.5,0.1"), ("basisSize", "16"), ("learningRateSchedule", "cosine"), ("rootFeatures", "headingFree"),
                                 ("materialRange", "stretch=0.5:2,density=0.5:2,bending=0.25:4"), ("gradientClipNorm", "1"), ("dynamicLossNormalization", "true"), ("seed", "18446744073709551615"), ("driverJoints", "elbow")] {
            #expect(try await b.ok("cloth.set", ["cloth": "Sleeve", "setting": .string(setting), "value": .string(value)]).result["changed"] == true, "\(setting)")
        }
        let project = try ClothProject.load(from: path)
        #expect(project.name == "Left sleeve" && project.material.plasticYield == 0.5 && project.training.basisSize == 16 && project.training.seed == .max)
        #expect(project.training.driverJoints == ["elbow"] && project.training.rootFeatures == .headingFree && project.training.materialRange != nil)
        await b.project.close()
    }

    @Test func filesOpenBothWays() async throws {
        let b = try await Bench(), own = b.folder.appending(path: "Demo.nclothproject")
        try tool(["demo", own.path])
        // Files the tool doesn't know are kept.
        try Data("mine".utf8).write(to: own.appending(path: "notes.txt"))
        try await b.ok("cloth.create", ["name": "Copy", "from": .string(own.path)])
        #expect(try differences(b.cloth("Copy"), own) == [])
        try await b.set("Copy", "arealDensity", "0.31")
        #expect(try ClothProject.load(from: b.cloth("Copy")).material.arealDensity == 0.31)
        #expect(try Data(contentsOf: b.cloth("Copy").appending(path: "notes.txt")) == Data("mine".utf8))
        let read = try tool(["inspect", b.cloth("Copy").path])
        #expect(try read.contains("2304 triangles") && read != tool(["inspect", own.path]), "\(read)")

        // The demo made here is the tool's own, apart from its name.
        try await b.ok("cloth.create", ["name": "Demo"])
        var demo = try ClothProject.load(from: b.cloth("Demo"))
        #expect(demo.name == "Demo")
        demo.name = try ClothProject.load(from: own).name
        #expect(try demo == ClothProject.load(from: own))
        await b.project.close()
    }

    @Test func importMatchesTheToolsOwn() async throws {
        let b = try await Bench(), scene = toolFolder.appending(path: "Samples/Shirt.glb").path, own = b.folder.appending(path: "own.nclothproject")
        try tool(["import", scene, "-o", own.path, "--clips", "Turn", "--name", "Shirt"])
        try await b.ok("cloth.create", ["name": "Shirt", "scene": .string(scene), "clips": ["Turn"]])
        #expect(try differences(b.cloth("Shirt"), own) == [])
        let facts = try await b.ok("cloth.inspect", ["cloth": "Shirt"]).result["facts"]
        #expect(facts?["motions"]?.arrayValue?.count == 1 && facts?["trained"] == false)
        for (field, value, code) in [("body", "Nobody", "usage.badChoice"), ("garment", "Hat", "usage.badChoice")] {
            #expect(await b.run("cloth.create", ["name": "Other", "scene": .string(scene), field: .string(value)]).error?.code == code)
        }
        #expect(await b.run("cloth.create", ["name": "Other", "scene": .string(scene), "clips": ["Jump"]]).error?.code == "usage.badChoice")
        await b.project.close()
    }

    @Test func dryRunsWriteNothing() async throws {
        let b = try await Bench()
        let planned = try await b.ok("cloth.create", ["name": "Sleeve"], dry: true)
        #expect(await b.project.assets().isEmpty)
        // It says what the project would hold.
        #expect(try await b.ok("cloth.create", ["name": "Real"]).result["facts"]?["garment"] == planned.result["facts"]?["garment"] && planned.result["facts"]?["garment"] != nil)
        try await b.tiny()
        let before = try tree(b.project.root)
        for (name, input) in [("cloth.set", ["cloth": "Sleeve", "setting": "basisSize", "value": "6"]), ("cloth.preview", ["cloth": "Sleeve"]),
                              ("cloth.export", ["cloth": "Sleeve"]), ("cloth.train", ["cloth": "Sleeve"])] as [(String, JSONValue)] {
            let answer = await b.run(name, input, dry: true)
            #expect(answer.ok && answer.outputs.isEmpty, "\(name): \(answer.error as Any)")
        }
        #expect(try tree(b.project.root) == before)
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    /// A point cache comes with the mesh it belongs to, and each of the two says where it came from. Needs no training.
    @Test func everyExportedFileHasItsOrigin() async throws {
        let b = try await Bench()
        try await b.tiny()
        let asset = try await b.project.asset("Sleeve"), folder = "Exports/cloth/"
        for (format, files) in [("pc2", ["Sleeve.pc2", "Sleeve.obj"]), ("glb", ["Sleeve.glb"])] {
            let sent = try await b.ok("cloth.export", ["cloth": "Sleeve", "format": .string(format)])
            #expect(sent.result["files"] == .array(files.map { .string(folder + $0) }))
            #expect(Set(sent.outputs.map(\.path)) == Set(files.flatMap { [folder + $0, folder + $0 + ".origin.json"] }), "\(format)")
            for file in files {
                let note = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file(folder + file + ".origin.json")))
                #expect(note == sent.result["origin"], "\(file)")
                // glTF has Y up and meters by its specification. A point cache says nothing by itself.
                #expect(note["data"] == (format == "glb" ? nil : ["pc2": ["upAxis": "y", "units": "m"]]), "\(file)")
                #expect(note["sources"]?.arrayValue?.first?["sha256"]?.stringValue == asset.sha256, "\(file)")
            }
        }
        // A leftover of either stops the export before anything is written.
        for file in ["Two.obj", "Two.obj.origin.json"] {
            try Data("theirs".utf8).write(to: b.file(folder + file))
            #expect(await b.run("cloth.export", ["cloth": "Sleeve", "format": "pc2", "name": "Two"]).error?.code == "export.exists", "\(file)")
            #expect(!FileManager.default.fileExists(atPath: b.file(folder + "Two.pc2").path))
            try FileManager.default.removeItem(at: b.file(folder + file))
        }
        await b.project.close()
    }

    @Test func badInputIsUsage() async throws {
        let b = try await Bench()
        try await b.tiny()
        let bad = b.folder.appending(path: "bad.glb"), broken = b.folder.appending(path: "broken.nclothproject")
        try Data("{}".utf8).write(to: bad)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        func change(_ setting: String, _ value: String) -> JSONValue { ["cloth": "Sleeve", "setting": .string(setting), "value": .string(value)] }
        let cases: [(String, JSONValue, String)] = [
            ("cloth.set", change("poissonRatio", "0.9"), "usage.outOfRange"),
            ("cloth.set", change("learningRate", "2"), "usage.outOfRange"),
            ("cloth.set", change("basisSize", "0"), "usage.outOfRange"),
            ("cloth.set", change("basisSize", "4.5"), "usage.wrongType"),
            ("cloth.set", change("arealDensity", "nan"), "usage.wrongType"),
            ("cloth.set", change("arealDensity", "none"), "usage.wrongType"),
            ("cloth.set", change("plasticHinges", "0.5"), "usage.wrongType"),
            ("cloth.set", change("materialRange", "wool"), "usage.wrongType"),
            ("cloth.set", change("rootFeatures", "world"), "usage.wrongType"),
            ("cloth.set", change("driverJoints", "elbow,knee"), "usage.badChoice"),
            ("cloth.set", change("colour", "1"), "usage.unknownSetting"),
            ("cloth.create", ["name": "a/b"], "usage.badName"),
            ("cloth.create", ["name": "New", "scene": .string(bad.path)], "usage.badScene"),
            ("cloth.create", ["name": "New", "from": .string(bad.path)], "usage.wrongFile"),
            ("cloth.create", ["name": "New", "from": .string(broken.path)], "cloth.unreadable"),
            ("cloth.create", ["name": "New", "model": .string(bad.path)], "usage.badModel"),
            ("cloth.create", ["name": "New", "body": "Body"], "usage.notUsed"),
            ("cloth.create", ["name": "New", "from": .string(broken.path), "scene": .string(bad.path)], "usage.notUsed"),
            ("cloth.create", ["name": "Sleeve"], "asset.exists"),
            ("cloth.preview", ["cloth": "Sleeve", "view": "trained"], "cloth.notTrained"),
            ("cloth.preview", ["cloth": "Sleeve", "frame": 9999], "usage.outOfRange"),
            ("cloth.preview", ["cloth": "Sleeve", "motion": "jump"], "usage.badChoice"),
            ("cloth.check", ["cloth": "Sleeve", "measure": true], "cloth.notTrained"),
            ("cloth.export", ["cloth": "Sleeve", "format": "nclothmodel"], "cloth.notTrained"),
            ("cloth.export", ["cloth": "Sleeve", "format": "runtime"], "cloth.notTrained"),
            ("cloth.export", ["cloth": "Sleeve", "format": "glb", "metal": true], "usage.notUsed"),
            ("cloth.export", ["cloth": "Sleeve", "name": "../x"], "usage.badName"),
            ("cloth.train", ["cloth": "Sleeve", "resume": 7], "job.notFound"),
        ]
        for (name, input, code) in cases {
            let answer = await b.run(name, input)
            #expect(answer.error?.code == code, "\(name) \(input): \(answer.error as Any)")
        }
        #expect(await b.project.assets().count == 1)

        // Another program's change is never overwritten or trained.
        let path = b.cloth("Sleeve")
        var other = try ClothProject.load(from: path)
        other.material.arealDensity = 0.44
        try other.save(to: path)
        #expect(await b.run("cloth.set", change("basisSize", "6")).error?.code == "asset.changedOutside")
        #expect(await b.run("cloth.train", ["cloth": "Sleeve"]).error?.code == "asset.changedOutside")
        #expect(try ClothProject.load(from: path) == other)
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    @Test func aBadBodyIsRefusedBeforeAnyoneApproves() async throws {
        let b = try await Bench()
        try await b.tiny("Good")
        let fine = try await b.ok("cloth.check", ["cloth": "Good"]).result
        #expect(fine["parameters"]?.intValue ?? 0 > 0 && fine["energy"] == .null)
        try await b.tiny("Inside out") { $0.body.triangles = $0.body.triangles.map { SIMD3($0.x, $0.z, $0.y) } }
        try await b.tiny("No steps", staticSteps: 0, dynamicSteps: 0)
        #expect(await b.run("cloth.check", ["cloth": "Inside out"]).error?.code == "cloth.checkFailed")
        #expect(await b.run("cloth.train", ["cloth": "Inside out"]).error?.code == "cloth.checkFailed")
        #expect(await b.run("cloth.train", ["cloth": "No steps"]).error?.code == "cloth.cannotTrain")
        #expect(await b.jobs.asked.isEmpty)
        await b.project.close()
    }

    // MARK: Training, a few small steps

    @Test func aTrainedClothMatchesTheToolsOwnFiles() async throws {
        let b = try await Bench(), project = try await b.tiny()
        let asked = try await b.ok("cloth.train", ["cloth": "Sleeve"])
        #expect(asked.job == 1 && asked.warnings.contains { $0.contains("approval") } && asked.warnings.contains { $0.contains("--resume 1") })
        #expect(asked.result["totalSteps"] == 7)
        #expect(await b.project.assets().count == 1, "nothing is trained before a person agrees")
        #expect(await b.jobs.asked[0].lane == .gpu)

        let seen = Reports(), (asset, url, result) = try await b.train(["cloth": "Sleeve", "name": "Trained"], seen: seen)
        #expect(asset.kind == "cloth" && result["steps"] == 7 && result["facts"]?["trained"] == true && result["energy"]?["frames"]?.intValue ?? 0 > 0)
        #expect(seen.list.map(\.progress) == seen.list.map(\.progress).sorted() && seen.list.last?.progress == 1)
        #expect(seen.list.contains { $0.metrics["loss"]?.doubleValue ?? 0 > 0 })

        // The cloth is the same one, with the model where the tool's app keeps it. The tool's own training gives the same model, apart from the GPU's rounding.
        let model = url.appending(path: "model.nclothmodel"), own = b.folder.appending(path: "own", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        #expect(try ClothProject.load(from: url) == project)
        #expect(try tree(url) == (tree(b.cloth("Sleeve")) + ["model.nclothmodel"]).sorted())
        let theirs = own.appending(path: "garment.nclothmodel")
        try tool(["train", b.cloth("Sleeve").path, "-o", theirs.path])
        #expect(try NeuralClothModel(data: Data(contentsOf: theirs)).header == NeuralClothModel(data: Data(contentsOf: model)).header)
        #expect(try distance(model, theirs) < 1e-4)
        try Data(contentsOf: model).write(to: theirs)

        // Exports, each beside the one of the tool's command line.
        let sources = ["T.glb": ["export-gltf", url.path, model.path], "T.usda": ["export-usd", url.path, model.path], "T.usdz": ["export-usd", url.path, model.path],
                       "T.pc2": ["export-pc2", url.path, model.path, "--mesh", own.appending(path: "T.obj").path], "T Runtime": ["export-runtime", theirs.path]]
        for (name, arguments) in sources { try tool(arguments + ["-o", own.appending(path: name).path]) }
        try FileManager.default.copyItem(at: model, to: own.appending(path: "T.nclothmodel"))
        for format in ClothModule.formats {
            let sent = try await b.ok("cloth.export", ["cloth": "Trained", "format": .string(format), "name": "T"])
            for path in try #require(sent.result["files"]?.arrayValue).compactMap(\.stringValue) {
                #expect(try differences(b.file(path), own.appending(path: b.file(path).lastPathComponent)) == [], "\(path)")
            }
            let note = b.file("Exports/cloth/\(ClothModule.files(format, name: "T")[0]).origin.json")
            #expect(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: note))["sources"]?.arrayValue?.first?["asset"]?.stringValue == asset.id)
            #expect(await b.run("cloth.export", ["cloth": "Trained", "format": .string(format), "name": "T"]).error?.code == "export.exists")
        }
        for (name, extra, arguments) in [("Bare.glb", ["format": "glb", "body": false], ["export-gltf", url.path, model.path, "--body", "no"]),
                                         ("Out.pc2", ["format": "pc2", "pushOut": true], ["export-pc2", url.path, model.path, "--push-out", "yes"]),
                                         ("Metal Runtime", ["format": "runtime", "metal": true], ["export-runtime", theirs.path, "--metal", "yes"])]
            as [(String, [String: JSONValue], [String])] {
            try tool(arguments + ["-o", own.appending(path: name).path])
            let stem = name.replacing(" Runtime", with: "").split(separator: ".")[0]
            try await b.ok("cloth.export", .object(extra.merging(["cloth": "Trained", "name": .string(String(stem))]) { a, _ in a }))
            #expect(try differences(b.file("Exports/cloth/\(name)"), own.appending(path: name)) == [], "\(name)")
        }

        // The profiles that ship. The untrained cloth gives what it can.
        let sent = try await b.ok("project.export", ["profile": "generic"])
        #expect(sent.warnings.contains { $0.contains("not trained") })
        #expect(try differences(b.file("Exports/generic/Export/cloth/Trained/Trained.nclothmodel"), model) == [])
        #expect(try differences(b.file("Exports/generic/Export/cloth/Trained/Trained.glb"), own.appending(path: "T.glb")) == [])
        #expect(try tree(b.file("Exports/generic/Export/cloth/Sleeve")) == ["Sleeve.glb", "origin.json"])
        try await b.ok("project.export", ["profile": "blender"])
        #expect(try differences(b.file("Exports/blender/Export/cloth/Trained/Trained.glb"), own.appending(path: "T.glb")) == [])

        let measured = try await b.ok("cloth.check", ["cloth": "Trained", "measure": true]).result["energy"]
        #expect(measured == result["energy"] && measured?["skinned"]?.doubleValue ?? 0 > 0)
        await b.project.close()
    }

    @Test func aModelStaysOnlyWhileItFits() async throws {
        let b = try await Bench()
        try await b.tiny()
        let (first, url, _) = try await b.train(["cloth": "Sleeve", "name": "Trained"]), model = try Data(contentsOf: url.appending(path: ClothFile.modelName))
        // Another name in the source project changes nothing for the training. Another fabric does.
        for (setting, value, state) in [("name", "Left sleeve", AssetState.current), ("bendingStiffness", "0.0002", .outOfDate)] {
            try await b.set("Sleeve", setting, value)
            #expect(try await b.project.state(of: first) == state, "\(setting)")
            _ = try await b.project.undo()
        }
        #expect(try await b.ok("cloth.set", ["cloth": "Trained", "setting": "name", "value": "Cuff"]).result["trained"] == true)
        #expect(try Data(contentsOf: url.appending(path: ClothFile.modelName)) == model)
        let changed = try await b.ok("cloth.set", ["cloth": "Trained", "setting": "bendingStiffness", "value": "0.0002"])
        #expect(changed.result["trained"] == false && changed.warnings.contains { $0.contains("Undo") })
        let facts = try await b.ok("cloth.inspect", ["cloth": "Trained"]).result["facts"]
        #expect(facts?["trained"] == false && facts?["earlierModels"] == ["model.outdated.nclothmodel"])
        #expect(try Data(contentsOf: url.appending(path: "model.outdated.nclothmodel")) == model && !tree(url).contains(ClothFile.modelName))
        #expect(try await b.project.undo() != nil)
        #expect(try Data(contentsOf: url.appending(path: ClothFile.modelName)) == model)

        // Training it again keeps the earlier model too.
        try await b.set("Trained", "name", "Again")
        let (_, again, _) = try await b.train(["cloth": "Trained", "name": "Again"]), second = try Data(contentsOf: again.appending(path: ClothFile.modelName))
        #expect(try second != model && Data(contentsOf: again.appending(path: "model.replaced.nclothmodel")) == model)

        // The model can go into a new asset, but not into another garment.
        let loose = b.folder.appending(path: "loose.nclothmodel"), source = b.folder.appending(path: "Sleeve.nclothproject").path
        try model.write(to: loose)
        try await b.ok("cloth.create", ["name": "With model", "from": .string(source), "model": .string(loose.path)])
        #expect(try Data(contentsOf: b.cloth("With model").appending(path: ClothFile.modelName)) == model)
        #expect(await b.run("cloth.create", ["name": "Other", "model": .string(loose.path)]).error?.code == "usage.badModel")

        try second.write(to: b.folder.appending(path: "Sleeve.nclothproject").appending(path: ClothFile.modelName))
        try await b.ok("cloth.create", ["name": "Two models", "from": .string(source), "model": .string(loose.path)])
        #expect(try Data(contentsOf: b.cloth("Two models").appending(path: ClothFile.modelName)) == model)
        #expect(try Data(contentsOf: b.cloth("Two models").appending(path: "model.replaced.nclothmodel")) == second)

        // A damaged model is reported, and the project still opens.
        let damaged = b.folder.appending(path: "Sleeve.nclothproject").appending(path: ClothFile.modelName)
        try Data("no model".utf8).write(to: damaged)
        #expect(try await b.ok("cloth.create", ["name": "Damaged", "from": .string(source)]).warnings.contains { $0.contains("not used") })
        #expect(try await b.ok("cloth.inspect", ["cloth": "Damaged"]).result["facts"]?["trained"] == false)
        await b.project.close()
    }

    @Test func previewsShowDifferentThings() async throws {
        let b = try await Bench()
        // The model that comes with the tool fits its demo.
        let model = toolFolder.appending(path: "Sources/NeuralClothStudio/Resources/DemoSleeve.nclothmodel").path
        try await b.ok("cloth.create", ["name": "Sleeve", "model": .string(model)])
        var seen = Set<Data>()
        for (name, extra) in [("trained", [:]), ("skinned", ["view": "skinned"]), ("start", ["frame": 0])] as [(String, [String: JSONValue])] {
            let made = try await b.ok("cloth.preview", .object(extra.merging(["cloth": "Sleeve", "maxPixel": 256]) { a, _ in a }))
            let file = b.file(try #require(made.outputs.first).path)
            #expect(try colors(file, side: 256) > 50, "\(name)")
            seen.insert(try Data(contentsOf: file))
            try keep(file, name)
        }
        #expect(seen.count == 3)
        await b.project.close()
    }

    /// What a person says about their file when they make the asset stays with it through changes, training and exports.
    @Test func theOriginKeepsWhoseContentItIs() async throws {
        let b = try await Bench()
        try await b.tiny("Source")
        let source = b.folder.appending(path: "Copy.nclothproject")
        try FileManager.default.copyItem(at: b.cloth("Source"), to: source)
        try await b.ok("cloth.create", ["name": "Sleeve", "from": .string(source.path), "license": "Shop terms", "commercialUse": "no"])
        try await b.ok("cloth.set", ["cloth": "Sleeve", "setting": "stretchStiffness", "value": "123.5"])
        try await b.train(["cloth": "Sleeve", "name": "Trained"])
        try await b.ok("cloth.set", ["cloth": "Trained", "setting": "name", "value": "Shown"])
        for format in ["nclothmodel", "runtime"] { try await b.ok("cloth.export", ["cloth": "Trained", "format": .string(format)]) }
        func note(_ path: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: b.file("Exports/\(path)"))) }
        let model = try note("cloth/Trained.nclothmodel.origin.json"), runtime = try note("cloth/Trained Runtime.origin.json")
        #expect(model["commercialUse"] == "no" && model["licenses"] == [["part": "scene", "license": "Shop terms"]], "\(model)")
        #expect(runtime["commercialUse"] == "no" && runtime["licenses"] == [["part": "scene", "license": "Shop terms"], ["part": "Neural Cloth Studio runtime", "license": "Apache-2.0"]], "\(runtime)")
        #expect(model["sources"]?.arrayValue?.map { $0["name"] ?? .null } == ["Trained", "Sleeve"] && model["state"] == "current" && model["madeBy"]?["command"] == "cloth.set")
        await b.project.close()
    }

    /// The tool adds optional fields without a new schema, so a folder of a newer version opens here. Saving it must not drop them.
    @Test func fieldsOfANewerVersionAreNotDropped() async throws {
        let b = try await Bench()
        try await b.tiny()
        let source = b.folder.appending(path: "Newer.nclothproject"), manifest = source.appending(path: "project.json")
        try FileManager.default.copyItem(at: b.cloth("Sleeve"), to: source)
        let known = try Data(contentsOf: manifest), trial = b.folder.appending(path: "Trial.nclothproject")
        try FileManager.default.copyItem(at: source, to: trial)
        let levels = try checkUnknownFields(in: known, "the tool's demo") { data in
            try data.write(to: trial.appending(path: "project.json"))
            try ClothProject.load(from: trial).save(to: trial)
            return try Data(contentsOf: trial.appending(path: "project.json"))
        }
        #expect(levels.isSuperset(of: ["", "material", "training", "sequences[]"]), "\(levels.sorted())")

        try JSONDecoder().decode(JSONValue.self, from: known).adding("addedLater", ["amount": 0.5]).data().write(to: manifest)
        try await b.ok("cloth.create", ["name": "Newer", "from": .string(source.path)])
        let error = await b.run("cloth.set", ["cloth": "Newer", "setting": "stretchStiffness", "value": "123.5"]).error
        #expect(error?.code == "asset.newerVersion" && error?.message.contains("addedLater") == true, "\(error as Any)")
        #expect(try Data(contentsOf: b.cloth("Newer").appending(path: "project.json")) == Data(contentsOf: manifest))
        await b.project.close()
    }

    @Test func aFinishedClothStaysWhenAStopComesLate() async throws {
        let b = try await Bench()
        try await b.tiny()
        try await b.ok("cloth.train", ["cloth": "Sleeve", "name": "Late"])
        let request = try #require(await b.jobs.asked.last)
        let late = try await b.work(request, once: "Late.nclothproject/\(ClothFile.modelName)", stop: true)
        #expect(late.result["facts"]?["trained"] == true && late.result["energy"] == nil)
        #expect(late.result["warnings"]?.arrayValue?.contains { $0.stringValue?.contains("comparison") == true } == true, "\(late.result)")
        await b.project.close()
    }

    @Test func troubleInARunIsExplained() async throws {
        let b = try await Bench()
        try await b.tiny()
        try await b.ok("cloth.train", ["cloth": "Sleeve"])
        let request = try #require(await b.jobs.asked.first)

        // Stopped at once: nothing is added, and the answer says how to go on.
        let stopped = Reports()
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, seen: stopped, stopAfter: 1) }
        #expect(stopped.list.last?.metrics["resume"]?.stringValue?.hasSuffix("--resume 1") == true, "\(stopped.log)")
        #expect(stopped.log.contains("Go on with: gametools cloth train"))
        #expect(await b.project.assets().count == 1)

        // A checkpoint that can't be written costs nothing but the chance to resume.
        let unsaved = Reports(), done = try await b.work(request, seen: unsaved, readOnly: true)
        #expect(try ClothFile(done.file).model != nil && done.result["warnings"]?.arrayValue?.count == 1 && unsaved.log.contains("could not be saved"), "\(unsaved.log)")
        let lost = Reports()
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, seen: lost, stopAfter: 1, readOnly: true) }
        #expect(lost.log.contains("cannot be resumed") && lost.list.last?.metrics["resume"] == .null, "\(lost.log)")

        // The cloth changed after the job was asked for.
        try await b.set("Sleeve", "arealDensity", "0.4")
        let late = await #expect(throws: CommandError.self) { _ = try await b.work(request) }
        #expect(late?.code == "job.sourceChanged")
        await b.project.close()
    }

    /// Going on after a stop gives what one run without a stop gives.
    @Test func aResumeLosesNothing() async throws {
        let b = try await Bench()
        try await b.tiny(staticSteps: 40, dynamicSteps: 10)
        let straight = try await b.train(["cloth": "Sleeve", "name": "Straight"]).url.appending(path: ClothFile.modelName)
        // Stops at the first report after "Preparing", which comes at step 25.
        try await b.ok("cloth.train", ["cloth": "Sleeve", "name": "Resumed"])
        let request = try #require(await b.jobs.asked.last), first = Reports()
        await #expect(throws: CancellationError.self) { _ = try await b.work(request, job: 2, seen: first, stopAfter: 1) }
        #expect(first.list.last?.metrics["completedSteps"] == 25 && first.list.last?.metrics["savedSteps"] == 25, "\(first.log)")
        #expect(await b.run("cloth.train", ["cloth": "Sleeve", "resume": 2]).error?.code == "job.notFinished")
        await b.jobs.stop(2)

        let seen = Reports(), resumed = try await b.train(["cloth": "Sleeve", "resume": 2], seen: seen)
        #expect(resumed.asset.name == "Resumed" && resumed.result["steps"] == 50)
        #expect(seen.list.compactMap { $0.metrics["step"]?.intValue } == [40, 10], "25 static steps are not repeated")
        #expect(try distance(resumed.url.appending(path: ClothFile.modelName), straight) < 1e-4)

        // The comparison would notice a single missing step.
        try await b.set("Sleeve", "dynamicSteps", "9")
        #expect(try await distance(b.train(["cloth": "Sleeve", "name": "Shorter"]).url.appending(path: ClothFile.modelName), straight) > 2e-4)

        // A checkpoint that was exchanged after the request is refused.
        try await b.ok("cloth.train", ["cloth": "Sleeve", "resume": 2, "name": "Late"])
        let late = try #require(await b.jobs.asked.last), file = b.file(".gametools/jobs/2/\(ClothModule.checkpointName)")
        try (Data(contentsOf: file) + Data([0])).write(to: file)
        let refused = await #expect(throws: CommandError.self) { _ = try await b.work(late, job: 5) }
        #expect(refused?.code == "cloth.badCheckpoint")
        await b.project.close()
    }

    // MARK: The whole way, in processes of their own

    /// One training that is stopped in every way there is. Each stop is followed by a new job that goes on from it.
    @Test func trainingSurvivesEveryKindOfStop() async throws {
        let b = try await Bench(), worker = products.appending(path: "ClothTestWorker")
        try await b.tiny(staticSteps: 1_000_000, dynamicSteps: 0)
        var center = JobCenter(projectRoot: b.project.root, workerExecutable: worker)
        func folder(_ id: Int) -> URL { b.file(".gametools/jobs/\(id)") }
        func checkpoint(_ id: Int) throws -> NeuralClothCheckpoint.Header { try NeuralClothCheckpoint(contentsOf: folder(id).appending(path: ClothModule.checkpointName)).header }
        func ask(_ input: JSONValue) async throws -> Int {
            let id = try #require(try await b.ok("cloth.train", input, jobs: center).job)
            #expect(try await center.job(id).state == .waitingForApproval)
            return id
        }
        func wait(_ id: Int, _ what: String, until done: (JobStatus) -> Bool) async throws -> JobStatus {
            for _ in 0..<600 {
                let status = try await center.job(id)
                if done(status) { return status }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw CommandError("test.timeout", "job \(id): \(what)")
        }
        func running(_ s: JobStatus) -> Bool { s.state.isFinished || (s.state == .running && s.metrics["step"]?.intValue ?? 0 > 0) }

        // 1. The time limit.
        let first = try await ask(["cloth": "Sleeve", "name": "Trained", "minutes": 0.05])
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await center.job(first).state == .waitingForApproval && !FileManager.default.fileExists(atPath: folder(first).appending(path: "worker.json").path))
        _ = try await center.approve(first)
        _ = try await wait(first, "steps", until: running)
        #expect(await b.run("cloth.train", ["cloth": "Sleeve", "resume": .int(first)], jobs: center).error?.code == "job.notFinished")
        let limited = try await wait(first, "the time limit") { $0.state.isFinished }
        #expect(limited.state == .failed && limited.error?.code == "job.timeLimit", "\(limited)")
        #expect(limited.metrics["resume"]?.stringValue?.hasSuffix("--resume \(first)") == true)
        let one = try checkpoint(first).step
        #expect(one > 0 && limited.metrics["completedSteps"]?.intValue == one)

        // 2. Goes on from there. The app quits and comes back while it runs, and then the worker is killed.
        let second = try await ask(["cloth": "Sleeve", "resume": .int(first)])
        #expect(try await center.job(second).request.resultName == "Trained")
        _ = try await center.approve(second)
        center = JobCenter(projectRoot: b.project.root, workerExecutable: worker)
        let step = try await wait(second, "steps", until: running)
        #expect(step.state == .running && step.metrics["step"]?.intValue ?? 0 > one, "\(step)")
        let record = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder(second).appending(path: "worker.json")))
        #expect(kill(pid_t(try #require(record["pid"]?.intValue)), SIGKILL) == 0)
        let killed = try await wait(second, "its end") { $0.state.isFinished }
        #expect(killed.error?.code == "job.workerDied")
        let two = try checkpoint(second).step
        #expect(two >= one)

        // 3. Goes on from there, and a person stops it.
        let third = try await ask(["cloth": "Sleeve", "resume": .int(second)])
        _ = try await center.approve(third)
        _ = try await wait(third, "steps", until: running)
        _ = try await center.cancel(third)
        let canceled = try await wait(third, "its end") { $0.state.isFinished }
        #expect(canceled.state == .canceled && canceled.metrics["resume"]?.stringValue?.hasSuffix("--resume \(third)") == true, "\(canceled)")
        #expect(try String(contentsOf: b.file(canceled.log), encoding: .utf8).contains("--resume \(third)"))
        let three = try checkpoint(third).step
        #expect(three > two)
        #expect(try await center.settle(into: b.project).isEmpty)
        #expect(await b.project.assets().count == 1, "stopped runs add nothing")

        // Only the step counts and the learning rate may change in between.
        try await b.set("Sleeve", "bendingStiffness", "0.0002")
        #expect(await b.run("cloth.train", ["cloth": "Sleeve", "resume": .int(third)], jobs: center).error?.code == "cloth.changed")
        #expect(try await b.project.undo() != nil)
        try await b.set("Sleeve", "staticSteps", "\(three + 10)")
        try await b.set("Sleeve", "dynamicSteps", "5")

        // 4. To the end.
        let fourth = try await ask(["cloth": "Sleeve", "resume": .int(third)])
        _ = try await center.approve(fourth)
        let done = try await wait(fourth, "its end") { $0.state.isFinished }
        #expect(done.state == .done, "\(done)")
        #expect(!FileManager.default.fileExists(atPath: folder(fourth).appending(path: ClothModule.checkpointName).path))
        #expect(await b.run("cloth.train", ["cloth": "Sleeve", "resume": .int(fourth)], jobs: center).error?.code == "cloth.alreadyTrained")
        let added = try await center.settle(into: b.project)
        #expect(added.map(\.name) == ["Trained"])
        let result = try ClothFile(b.project.url(of: #require(added.first))), model = try #require(result.model).header
        #expect(try model.hasDynamics && model.trainingSHA256 == ClothProvenance.training(ClothProject.load(from: b.cloth("Sleeve"))))
        #expect(done.metrics["result"]?["steps"]?.intValue == three + 15)
        await b.project.close()
    }
}
