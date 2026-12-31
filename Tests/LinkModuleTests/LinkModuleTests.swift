import Foundation
import GTCore
import Testing
import struct NeuralMotionStudioKit.TrainingRecord
import struct NeuralMotionStudioKit.Project
@testable import LightModule
@testable import LinkModule
@testable import MotionModule
@testable import SkinModule

/// Every payload goes through the C header that the studios give to games, in a process of its own, and is compared with
/// what the studio's own command line sends. All channels are temporary folders.
@Suite(.serialized) struct LinkModuleTests {
    /// The first four bytes of a payload, in hex.
    private static func magic(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }

    /// Sends by hand, compares payload and ticket with the studio's, and lets the receiver read ours.
    private func compare(_ b: Bench, _ asset: String, _ input: [String: JSONValue] = [:], tool: String, file: URL, kind: String, extra: [String] = [],
                         authority: String = "presentation", start: String? = nil, at place: SourceLocation = #_sourceLocation) async throws -> [String] {
        let name = kind.replacing("_", with: "-"), ours = "ours-\(name)", theirs = "theirs-\(name)"
        let all = input.merging(["asset": .string(asset), "channel": .string(ours), "id": "Thing"]) { $1 }
        let dry = try await b.ok("link.send", .object(all), dry: true)
        #expect(!FileManager.default.fileExists(atPath: b.channels.appending(path: ours).path), "a dry run writes nothing", sourceLocation: place)
        let sent = try await b.ok("link.send", .object(all))
        try await b.studio(tool, send: file, channel: theirs, id: "Thing", extra: extra)

        let payload = try Data(contentsOf: b.file(ours, "asset-1.\(kind)"))
        #expect(payload == (try Data(contentsOf: b.file(theirs, "asset-1.\(kind)"))), "another payload than \(tool)", sourceLocation: place)
        let ticket = try Data(contentsOf: b.file(ours, "ticket-1.json"))
        #expect(ticket == (try Data(contentsOf: b.file(theirs, "ticket-1.json"))), "another ticket than \(tool)", sourceLocation: place)
        #expect(b.list(ours) == b.list(theirs) && b.list(ours) == ["1 \(kind) Thing"], sourceLocation: place)
        for key in ["kind", "id", "tool", "bytes", "crc32", "formatVersion", "authority", "channel"] { #expect(dry.result[key] == sent.result[key] && dry.result[key] != nil, "\(key)", sourceLocation: place) }
        #expect(sent.result["number"] == 1 && sent.result["file"]?.stringValue == b.file(ours, "asset-1.\(kind)").path, sourceLocation: place)
        #expect(sent.result["sha256"]?.stringValue == (try FileHash.sha256(of: b.file(ours, "asset-1.\(kind)"))), sourceLocation: place)

        let rows = try await b.receive(ours), row = try #require(rows.first, sourceLocation: place)
        #expect(rows.count == 1 && row.count >= 11, "\(rows)", sourceLocation: place)
        let version = try #require(sent.result["formatVersion"]?.intValue), crc = try #require(sent.result["crc32"]?.intValue)
        #expect(Array(row.prefix(10)) == ["ready", "1", kind, "Thing", tool, row[5], "\(version)", authority, "\(payload.count)", "\(crc)"], sourceLocation: place)
        if let start { #expect(row[10] == Self.magic(start), sourceLocation: place) }
        let status = try await b.ok("link.status", ["channel": .string(ours), "number": 1])
        #expect(status.result["state"] == "applied" && status.result["message"] == "frame 42" && status.result["waiting"] == 0, sourceLocation: place)
        return Array(row.dropFirst(11))
    }

    // MARK: Each kind

    @Test func hapticRules() async throws {
        let b = try await Bench()
        for (name, example) in [("Plain", "States"), ("Undo", "History")] {
            let file = try await b.add("Haptic Composer/Examples/\(example).hapticrules", as: name)
            _ = try await compare(b, name, tool: "haptic-composer", file: file, kind: "hapticrules")
            // The undo history can hold discarded work.
            let payload = try Data(contentsOf: b.file("ours-hapticrules", "asset-1.hapticrules"))
            #expect(try JSONDecoder().decode(JSONValue.self, from: payload)["suite"] == nil)
            for side in ["ours", "theirs"] { try FileManager.default.removeItem(at: b.channels.appending(path: "\(side)-hapticrules")) }
        }
    }

    @Test func terrainAndItsPlants() async throws {
        let b = try await Bench()
        let file = try await b.add("Terrain Studio/Examples/Glade.terrainproject", as: "Land"), folder = b.folder.appending(path: "Studio.terrain")
        try await b.program("terrain-studio", ["export", file.path, "--out", folder.path])
        // It changes play, so it needs a yes of its own, even by hand.
        #expect(await b.run("link.send", ["asset": "Land", "channel": "land"]).error?.code == "link.changesPlay")
        #expect(try await b.ok("link.send", ["asset": "Land", "channel": "land"], dry: true).warnings.contains { $0.contains("--changes-play") })
        #expect(!FileManager.default.fileExists(atPath: b.channels.appending(path: "land").path))

        let members = try await compare(b, "Land", ["changesPlay": true], tool: "terrain-studio", file: folder, kind: "terrain_bundle", authority: "simulation", start: "SLB1")
        #expect(Set(members).isSuperset(of: ["manifest.json", "scene.gltf", "height.u16"]) && members == members.sorted())
        let plants = try await compare(b, "Land", ["format": "terrain_scatter"], tool: "terrain-studio", file: folder, kind: "terrain_scatter", extra: ["--scatter"], start: "SLB1")
        #expect(plants.first == "manifest.json" && plants.count > 4 && plants.dropFirst().allSatisfy { $0.hasPrefix("scatter/") })
    }

    /// A large landscape takes longer to export than an agent may wait for an answer.
    @Test func aDryRunOfALargeTerrainIsQuick() async throws {
        let b = try await Bench()
        var land = try #require(JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: tools.appending(path: "Terrain Studio/Examples/Glade.terrainproject"))).objectValue)
        var values = try #require(land["values"]?.objectValue)
        values["power"] = 11
        land["values"] = .object(values)
        let file = b.folder.appending(path: "Large.terrainproject")
        try JSONValue.object(land).data().write(to: file)
        try await b.ok("asset.import", ["file": .string(file.path)])
        let start = ContinuousClock.now
        let dry = try await b.ok("link.send", ["asset": "Large", "changesPlay": true], dry: true)
        #expect(.now - start < .seconds(5))
        #expect(dry.result["kind"] == "terrain_bundle" && dry.result["bytes"] == nil && dry.warnings.contains { $0.contains("is large") })
    }

    @Test func faceTrackAndStyle() async throws {
        let b = try await Bench()
        let file = try await b.add("Face Animation Studio/Examples/Sample.faceproject", as: "Line"), track = b.folder.appending(path: "Line.facetrack")
        try await b.program("face-animation", ["export", file.path, "--out", track.path])
        _ = try await compare(b, "Line", tool: "face-animation", file: track, kind: "facetrack", start: "FTRK")
        try await b.ok("face.export", ["faceProject": "Line", "format": "facestyle", "name": "Line"])
        let style = try #require(FileManager.default.enumerator(at: b.project.root.appending(path: "Exports"), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .first { $0.pathExtension == "facestyle" })
        _ = try await compare(b, "Line", ["format": "facestyle"], tool: "face-animation", file: style, kind: "facestyle")
    }

    @Test func motionWithAndWithoutTraining() async throws {
        let b = try await Bench()
        let file = try await b.add("Neural Motion Studio/Examples/Sample.nmotionproject", as: "Walk"), model = b.folder.appending(path: "Walk.nmotion")
        try await b.program("neural-motion", ["export", file.path, "--out", model.path])
        _ = try await compare(b, "Walk", tool: "neural-motion", file: model, kind: "nmotion", start: "NMOT")

        // Learned weights only come from a finished training. Nothing is trained while sending.
        try await b.ok("motion.set", ["motion": "Walk", "setting": "learned", "value": "1"])
        let refused = await b.run("link.send", ["asset": "Walk", "channel": "learned"])
        #expect(refused.error?.code == "link.notFinished" && refused.error?.next?.contains("motion.train") == true, "\(refused.error as Any)")
        let run = try await b.finished("Walk run", kind: "motionrun", ending: "motionrun", from: "Walk", files: try motionRun(file, model))
        #expect(await b.run("link.send", ["asset": "Walk", "channel": "learned"]).error?.next?.contains("Walk run") == true)
        #expect(!FileManager.default.fileExists(atPath: b.channels.appending(path: "learned").path))
        for side in ["ours", "theirs"] { try FileManager.default.removeItem(at: b.channels.appending(path: "\(side)-nmotion")) }
        _ = try await compare(b, "Walk run", tool: "neural-motion", file: run.appending(path: MotionRun.modelName), kind: "nmotion", start: "NMOT")
    }

    private func motionRun(_ project: URL, _ model: URL) throws -> [String: Data] {
        var record = try TrainingRecord(project: Project.read(Data(contentsOf: project)))
        record.state = .completed
        record.fraction = 1
        let manifest = MotionRun.Manifest(name: "Walk", conditionedFit: false, commercialUse: .unknown, licenses: [])
        return [MotionRun.manifestName: try JSONEncoder().encode(manifest), MotionRun.recordName: try JSONEncoder().encode(record), MotionRun.modelName: try Data(contentsOf: model)]
    }

    @Test(arguments: ["Aqueduct", "CubeLive.gen2"]) func voxels(_ example: String) async throws {
        let b = try await Bench()
        let file = try await b.add("Voxel Octree Baker/iOS/Fixtures/\(example).svo", as: "Bridge")
        _ = try await compare(b, "Bridge", tool: "svo-bake", file: file, kind: "svo", start: "SVOB")
        try await b.add("Voxel Octree Baker/Examples/Sample.svoproject", as: "Recipe")
        #expect(await b.run("link.send", ["asset": "Recipe"]).error?.code == "link.notFinished")
    }

    /// The bytes after the header are not a real network. The link checks the header, and a game checks the rest.
    private static func made(_ magic: String, version: UInt32) -> Data {
        var data = Data(magic.utf8)
        withUnsafeBytes(of: version.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        return data
    }

    @Test func light() async throws {
        let b = try await Bench()
        let file = try await b.add("Neural Light Studio/Examples/Sample.nlightproject", as: "Room")
        var files = [LightBake.projectName: try Data(contentsOf: file), LightBake.fieldName: Self.made("NLGT", version: 3)]
        func manifest(_ what: LightBake.What) throws -> Data { var m = LightBake.Manifest(); m.what = what; return try JSONEncoder().encode(m) }
        files[LightBake.manifestName] = try manifest(.field)
        let bake = try await b.finished("Room bake", kind: "lightbake", ending: "nlightbake", from: "Room", files: files)
        _ = try await compare(b, "Room bake", tool: "neural-light", file: bake.appending(path: LightBake.fieldName), kind: "nlight", start: "NLGT")
        let refused = await b.run("link.send", ["asset": "Room"])
        #expect(refused.error?.code == "link.notFinished" && refused.error?.next?.contains("Room bake") == true, "\(refused.error as Any)")

        files[LightBake.fieldName] = nil
        files[LightBake.manifestName] = try manifest(.states)
        files["\(LightBake.folder(.states))/States.nlight"] = Self.made("NLGT", version: 2)
        let states = try await b.finished("Doors", kind: "lightbake", ending: "nlightbake", files: files)
        for side in ["ours", "theirs"] { try FileManager.default.removeItem(at: b.channels.appending(path: "\(side)-nlight")) }
        _ = try await compare(b, "Doors", tool: "neural-light", file: states.appending(path: "States/States.nlight"), kind: "nlight", start: "NLGT")

        files["\(LightBake.folder(.states))/States.nlight"] = nil
        files[LightBake.manifestName] = try manifest(.door)
        _ = try await b.finished("Study", kind: "lightbake", ending: "nlightbake", files: files)
        #expect(await b.run("link.send", ["asset": "Study", "id": "Study"]).error?.code == "link.noField")
    }

    @Test func skin() async throws {
        let b = try await Bench()
        let file = try await b.add("Neural Skin Studio/Examples/Sample.nskinproject", as: "Arm")
        #expect(await b.run("link.send", ["asset": "Arm"]).error?.next?.contains("skin.train") == true)
        // A finished run in the tool's own words, without training one.
        var project = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let record: [String: Any] = ["id": UUID().uuidString, "number": 1, "started": 0, "settings": try Data(contentsOf: file).base64EncodedString(), "samples": [], "report": [:],
                                     "state": "Completed", "fraction": 1]
        project["trainingHistory"] = [record]
        let files = [SkinTraining.manifestName: try JSONEncoder().encode(SkinTraining.Manifest()), SkinTraining.projectName: try JSONSerialization.data(withJSONObject: project),
                     LinkSender.skinModel: Self.made("NSKN", version: 4)]
        let run = try await b.finished("Arm run", kind: "skintraining", ending: "nskintraining", from: "Arm", files: files)
        _ = try await compare(b, "Arm run", tool: "neural-skin", file: run.appending(path: LinkSender.skinModel), kind: "nskinmodel", start: "NSKN")
    }

    @Test func otherKindsAreRefused() async throws {
        let b = try await Bench()
        for kind in ["material", "ntex", "cloth", "terrain-model"] {
            _ = try await b.finished("My \(kind)", kind: kind, ending: kind, files: ["a.txt": Data("a".utf8)])
            for dry in [true, false] {
                let error = await b.run("link.send", ["asset": .string("My \(kind)")], dry: dry).error
                #expect(error?.code == "link.cannotReceive" && error?.next?.contains("project.export") == true, "\(error as Any)")
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.channels.path).isEmpty)
    }

    /// The names used here are the ones the modules write, and every kind and command exists.
    @Test func agreesWithTheOtherModules() async throws {
        let b = try await Bench()
        #expect(SkinTraining.exports["nskinmodel"]?.path == LinkSender.skinModel)
        #expect(MotionRun.modelName == LinkSender.motionModel)
        #expect(LinkSender.lightFields == [LightBake.fieldName, "\(LightBake.folder(.states))/States.nlight"])
        let kinds = Set(b.registry.assetKinds.map(\.id))
        #expect(kinds.isSuperset(of: LinkSender.all.keys) && kinds.isSuperset(of: LinkSender.results.keys))
        #expect(LinkModule.kinds == ["haptic", "terrain", "lightbake", "skintraining", "voxelbake", "motion", "motionrun", "face"])
        for (_, result) in LinkSender.results {
            #expect(LinkSender.all[result.kind] != nil)
            guard case .job = b.registry.command(result.command)?.effect else { Issue.record("\(result.command) is not a job"); continue }
        }
        #expect(LinkSender.formats == ["facestyle", "facetrack", "hapticrules", "nlight", "nmotion", "nskinmodel", "svo", "terrain_bundle", "terrain_scatter"])
        #expect(b.registry.problems(plainText: ["haptic.render.profile"]).filter { $0.hasPrefix("link.") }.isEmpty)
        #expect(ProcessInfo.processInfo.environment["STUDIO_LINK_ROOT"] == "/var/empty/no-studio-link")
    }

    // MARK: Who may send

    @Test func onlyAPersonSendsByHand() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        for caller in [Caller.agent, .cli] {
            #expect(await b.run("link.send", ["asset": "Rules"], caller: caller).error?.code == "approval.required")
            let dry = await b.run("link.send", ["asset": "Rules"], caller: caller, dry: true)
            #expect(dry.ok && dry.result["bytes"]?.intValue ?? 0 > 0 && dry.warnings.contains { $0.contains("needs a person's approval") })
            #expect(await b.run("link.status", [:], caller: caller).result["state"] == "nothing")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.channels.path).isEmpty)
        #expect(await b.run("link.send", ["asset": "Rules"]).ok)
    }

    @Test func badNamesAndFormats() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "My rules")
        for input: [String: JSONValue] in [[:], ["id": "../x"], ["id": ""], ["id": "ok", "channel": "../x"], ["id": "ok", "channel": ""], ["id": "ok", "channel": .string(String(repeating: "a", count: 65))]] {
            #expect(await b.run("link.send", .object(input.merging(["asset": "My rules"]) { $1 })).error?.code == "usage.badName", "\(input)")
        }
        #expect(await b.run("link.send", ["asset": "My rules", "id": "ok", "format": "svo"]).error?.code == "usage.badChoice")
        #expect(await b.run("link.status", ["channel": "a/b"]).error?.code == "usage.badName")
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.channels.path).isEmpty)
    }

    @Test func aChangedOrMissingFileIsNotSent() async throws {
        let b = try await Bench()
        let file = try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        try Data("{}".utf8).write(to: file)
        #expect(await b.run("link.send", ["asset": "Rules"]).error?.code == "asset.changedOutside")
        try FileManager.default.removeItem(at: file)
        #expect(await b.run("link.send", ["asset": "Rules"]).error?.code == "asset.missing")
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.channels.path).isEmpty)
    }

    // MARK: Status

    @Test func statusFollowsTheGame() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        let empty = try await b.ok("link.status", [:])
        #expect(empty.result["state"] == "nothing" && empty.result["programs"] == [] && !empty.warnings.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: b.channels.appending(path: "preview").path), "looking makes nothing")

        let sent = try await b.ok("link.send", ["asset": "Rules"])
        #expect(sent.result["programs"] == [] && sent.warnings.contains { $0.contains("No program") })
        try await b.ok("link.send", ["asset": "Rules"])
        let waiting = try await b.ok("link.status", [:])
        #expect(waiting.result["state"] == "waiting" && waiting.result["waiting"] == 2 && waiting.result["sent"]?["number"] == 2 && waiting.result["sent"]?["crc32"] == sent.result["crc32"])
        try await b.whileOpen("preview") {
            let names = try await b.ok("link.status", [:]).result["programs"]?.arrayValue ?? []
            #expect(names.count == 1 && names[0].stringValue?.hasPrefix("LinkTestReceiver (") == true, "\(names)")
            #expect(try await b.ok("link.send", ["asset": "Rules"]).warnings.isEmpty)
        }
        #expect(try await b.receive("preview").map { $0[1] } == ["1", "2", "3"])
        let taken = try await b.ok("link.status", [:])
        #expect(taken.result["state"] == "applied" && taken.result["message"] == "frame 42" && taken.result["programs"] == [])
        #expect(await b.run("link.status", ["number": 9]).error?.code == "link.unknownNumber")
    }

    // MARK: Broken tickets

    @Test func theReceiverRefusesBrokenTickets() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        for _ in 1...5 { try await b.ok("link.send", ["asset": "Rules"]) }
        let ticket = b.file("preview", "ticket-1.json"), whole = try Data(contentsOf: ticket)
        try whole.prefix(whole.count / 2).write(to: ticket)                                                  // half a ticket
        var bytes = try Data(contentsOf: b.file("preview", "asset-2.hapticrules"))
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: b.file("preview", "asset-2.hapticrules"))                                        // one wrong bit
        try bytes.dropLast(10).write(to: b.file("preview", "asset-3.hapticrules"))                           // half a payload
        let lie = String(decoding: try Data(contentsOf: b.file("preview", "ticket-4.json")), as: UTF8.self).replacing("presentation", with: "simulation")
        try Data(lie.utf8).write(to: b.file("preview", "ticket-4.json"))                                     // the wrong authority
        let rows = try await b.receive("preview")
        #expect(rows.map { $0[0] } == ["rejected", "rejected", "rejected", "rejected", "ready"], "\(rows)")
        for (number, reason) in [(1, "invalid ticket"), (2, "CRC32"), (3, "byte count"), (4, "invalid ticket")] {
            // A ticket that can't be read has no facts to show, but its answer is there.
            let answer = try String(contentsOf: b.file("preview", "ack-\(number).json"), encoding: .utf8)
            #expect(answer.contains("rejected") && answer.contains(reason), "\(answer)")
        }
        #expect(await b.run("link.status", ["number": 1]).error?.code == "link.damaged")
        #expect(try await b.ok("link.status", ["number": 2]).result["state"] == "rejected")
    }

    @Test func aHalfWrittenSendIsNeverSeen() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        try await b.ok("link.send", ["asset": "Rules"])
        // A sender that died before it wrote the list: the payload and ticket are there, the list is not.
        for (from, to) in [("asset-1.hapticrules", "asset-2.hapticrules"), ("ticket-1.json", "ticket-2.json")] {
            try FileManager.default.copyItem(at: b.file("preview", from), to: b.file("preview", to))
        }
        try Data("half".utf8).write(to: b.file("preview", ".sending"))
        #expect(try await b.receive("preview").count == 1)
        #expect(try await b.ok("link.status", [:]).result["sent"]?["number"] == 1)
        // The next send takes that place.
        #expect(try await b.ok("link.send", ["asset": "Rules"]).result["number"] == 2)
        #expect(try await b.receive("preview").map { $0[1] } == ["2"])
        // Half a list stops both sides instead of being guessed at.
        try Data("1 hapticrules Rules\n2 haptic".utf8).write(to: b.file("preview", "head"))
        #expect(try await b.receive("preview") == [["stop", "invalid"]])
        #expect(await b.run("link.send", ["asset": "Rules"]).error?.code == "link.damaged")
        #expect(await b.run("link.status", [:]).error?.code == "link.damaged")
    }

    // MARK: Other programs

    @Test func manySendersAtOnce() async throws {
        let b = try await Bench()
        let file = try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<6 {
                group.addTask { try await b.ok("link.send", ["asset": "Rules", "id": .string("ours\(i)")]) }
                group.addTask { try await b.studio("haptic-composer", send: file, channel: "preview", id: "theirs\(i)") }
            }
            try await group.waitForAll()
        }
        let rows = try await b.receive("preview")
        #expect(rows.count == 12 && rows.allSatisfy { $0[0] == "ready" } && rows.map { $0[1] } == (1...12).map(String.init))
        #expect(Set(rows.map { $0[3] }) == Set((0..<6).flatMap { ["ours\($0)", "theirs\($0)"] }))
    }

    @Test func waitsForAnotherSenderButNotForever() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        try await b.ok("link.send", ["asset": "Rules"])
        let fd = open(b.file("preview", ".writer").path, O_RDWR)
        #expect(fd >= 0 && flock(fd, LOCK_EX) == 0)
        let busy = await LinkChannel.$patience.withValue(.milliseconds(200)) { await b.run("link.send", ["asset": "Rules"]) }
        #expect(busy.error?.code == "link.busy" && b.list("preview").count == 1)
        async let later = b.run("link.send", ["asset": "Rules"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(b.list("preview").count == 1)
        close(fd)
        #expect(await later.ok)
        #expect(b.list("preview").count == 2)
    }

    @Test func aTicketThatAGameMayStillNeedStays() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        for _ in 1...32 { try await b.ok("link.send", ["asset": "Rules"]) }
        try await b.whileOpen("preview") {
            #expect(await b.run("link.send", ["asset": "Rules"]).error?.code == "link.unanswered")
            #expect(b.list("preview").first == "1 hapticrules Rules" && b.list("preview").count == 32)
            #expect(await b.run("link.send", ["asset": "Rules", "id": "Other"]).ok, "another asset removes nothing")
        }
        // After its answers the game is done with them.
        #expect(try await b.receive("preview").count == 33)
        try await b.whileOpen("preview") { #expect(await b.run("link.send", ["asset": "Rules"]).ok) }
        #expect(b.list("preview").count == 33 && b.list("preview").first == "2 hapticrules Rules")
        #expect(!FileManager.default.fileExists(atPath: b.file("preview", "asset-1.hapticrules").path))
    }

    // MARK: Folders and disk

    @Test func missingFoldersAndLinksAreRefused() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        let missing = b.folder.appending(path: "Nowhere", directoryHint: .notDirectory), other = b.folder.appending(path: "Other", directoryHint: .notDirectory)
        #expect(await b.run("link.send", ["asset": "Rules"], root: missing).error?.code == "link.badFolder")
        #expect(await b.run("link.status", [:], root: missing).error?.code == "link.badFolder")
        #expect(!FileManager.default.fileExists(atPath: missing.path))

        try LinkChannel.makePrivate(other)
        try FileManager.default.createSymbolicLink(at: missing, withDestinationURL: other)                    // the whole place is a link
        try FileManager.default.createSymbolicLink(at: b.channels.appending(path: "preview"), withDestinationURL: other)  // one channel is
        for root in [missing, b.channels] {
            #expect(await b.run("link.send", ["asset": "Rules"], root: root).error?.code == "link.badFolder")
            #expect(await b.run("link.status", [:], root: root).error?.code == "link.badFolder")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
        // A folder that others can write to.
        let open = b.channels.appending(path: "open")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: open.path)
        #expect(await b.run("link.send", ["asset": "Rules", "channel": "open"]).error?.code == "link.badFolder")
    }

    /// A real small disk, never shown in the Finder.
    @Test func aFullDiskLeavesTheChannelAsItWas() async throws {
        let b = try await Bench()
        try await b.add("Haptic Composer/Examples/Sample.hapticrules", as: "Rules")
        let image = b.folder.appending(path: "small.dmg"), place = b.folder.appending(path: "Small", directoryHint: .notDirectory)
        try LinkChannel.makePrivate(place)
        func disk(_ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        try #require(try disk(["create", "-size", "8m", "-fs", "HFS+", "-volname", "GTLink", image.path]) == 0)
        try #require(try disk(["attach", image.path, "-nobrowse", "-noautofsck", "-mountpoint", place.path]) == 0)
        defer { _ = try? disk(["detach", place.path, "-force"]) }
        let root = place.appending(path: "Link", directoryHint: .notDirectory)
        try LinkChannel.makePrivate(root)
        #expect(await b.run("link.send", ["asset": "Rules"], root: root).ok)
        let list = try Data(contentsOf: root.appending(path: "preview/head"))

        // Fill it up to the last block.
        let filler = open(place.appending(path: "filler").path, O_WRONLY | O_CREAT, 0o600)
        for size in [1 << 16, 1 << 12, 1 << 9] { let block = [UInt8](repeating: 7, count: size); while write(filler, block, size) == size {} }
        close(filler)
        #expect(await b.run("link.send", ["asset": "Rules"], root: root).error?.code == "link.diskFull")
        // The same when the disk fills up only after the check: the studio's own code fails and leaves the list alone.
        let rules = b.project.root.appending(path: "Assets/Rules.hapticrules")
        #expect(throws: (any Error).self) { try LinkSender.all["haptic"]!.deliver(rules, "preview", "Rules", false, root) }
        #expect(try LinkChannel.$testRoot.withValue(root) { try LinkChannel("preview").hasRoom(for: rules) } == false)
        let system = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect((LinkChannel.failure(system, "Rules") as? CommandError)?.code == "link.diskFull")
        #expect(try Data(contentsOf: root.appending(path: "preview/head")) == list)

        try FileManager.default.removeItem(at: place.appending(path: "filler"))
        #expect(await b.run("link.send", ["asset": "Rules"], root: root).result["number"] == 2)
    }
}

private extension JSONValue {
    var objectValue: [String: JSONValue]? { if case .object(let all) = self { all } else { nil } }
}
