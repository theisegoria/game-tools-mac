import CryptoKit
import Foundation
import GTCore
import ImageIO
import Network
import TerrainStudioCompanionFormat
import TerrainStudioCompanionLink
import Testing
@testable import GTApp
@testable import GTPhoneLink

/// Phones over the loopback interface in this process. Nothing is advertised, and no Keychain or real folder is used.
@Suite(.serialized) @MainActor struct PhoneHostTests {
    /// Keys in memory, in the place of the Secure Enclave.
    struct Keys: PhoneKeys {
        let connection = P256.Signing.PrivateKey(), approval = P256.Signing.PrivateKey()
        var connectionKey: Data { connection.publicKey.x963Representation }
        var approvalKey: Data { approval.publicKey.x963Representation }
        func signConnection(_ statement: Data) throws -> Data { try connection.signature(for: statement).rawRepresentation }
        func signApproval(_ statement: Data, reason: String) async throws -> Data { try approval.signature(for: statement).rawRepresentation }
    }

    /// One open project, the phone link and a phone.
    @MainActor final class Rig {
        let place: Place, app: AppState, session: ProjectSession, host: PhoneHost, forget: () -> Void
        let folder: URL
        let store = MemoryPhoneLinkStore()
        let macs = PairedMacs(store: MemoryPhoneLinkStore())
        let defaults: UserDefaults

        init(isOn: Bool = true, prepare: (Place) async throws -> Void = { _ in }) async throws {
            place = try await Place()
            try await prepare(place)
            // Always the same name: the system leaves an empty file behind for each one. The tests here run one after another.
            let name = "gt-phone-tests"
            defaults = try #require(UserDefaults(suiteName: name))
            defaults.removePersistentDomain(forName: name)
            forget = { [defaults] in defaults.removePersistentDomain(forName: name) }
            app = AppState(environment: place.environment(), defaults: defaults)
            session = try await app.session(at: place.project)
            folder = place.folder.appending(path: "PhoneLink", directoryHint: .isDirectory)
            var phonePlace = PhonePlace(folder: folder, store: store)
            phonePlace.adjust = { $0.loopbackOnly = true }
            host = PhoneHost(app: app, place: phonePlace, defaults: defaults)
            if isOn {
                host.allow(true)
                await host.settle()
                try #require(host.state == .listening, "\(host.state)")
            }
        }
        var endpoint: NWEndpoint { get throws { .hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: host.port))) } }

        /// Pairs as a person does: a code at the Mac, and a yes to the name.
        func pair(_ name: String = "Test Phone", answer: Bool = true) async throws -> MacConnection {
            await host.newCode()
            #expect(host.code != nil)
            // The picture can't be read back here, so the test asks for a code of its own.
            let code = try #require(await host.link?.newPairingCode()), endpoint = try endpoint, macs = macs
            let connection = Task { try await PhoneLinkClient(keys: Keys(), macs: macs, name: name).pair(with: code, at: endpoint) }
            try await until(10, "question") { host.asking != nil }
            #expect(host.asking?.name == name)
            host.decide(try #require(host.asking).id, answer)
            return try await connection.value
        }

        func job(_ name: String) async throws -> Int {
            let job = try await session.center.enqueue(JobRequest(command: "texture.train", input: ["length": "preview"], lane: .gpu, caller: .agent, sources: [],
                                                                  timeLimit: 600, diskEstimate: 1_000_000, resultName: name, resultKind: "ntex", tool: "texture"))
            #expect(job.state == .waitingForApproval)
            await session.refreshNow()
            return job.id
        }
        func state(_ job: Int) async throws -> JobState { try await session.center.job(job).state }

        func end() async {
            for job in (try? await session.center.jobs()) ?? [] where !job.state.isFinished { _ = try? await session.center.cancel(job.id) }
            for _ in 0..<100 where ((try? await session.center.jobs()) ?? []).contains(where: { !$0.state.isFinished }) { try? await pause(.milliseconds(50)) }
            host.allow(false)
            await host.settle()
            await session.close()
            forget()
            place.clean()
        }
    }

    private func kind(_ work: () async throws -> Void) async -> PhoneLinkError.Kind? {
        do { try await work(); return nil } catch { return (error as? PhoneLinkError)?.kind ?? .failed }
    }

    @Test func offUntilAPersonAllowsIt() async throws {
        let rig = try await Rig(isOn: false)
        rig.host.begin()
        await rig.host.settle()
        await rig.host.showPhones()
        #expect(rig.host.state == .off && rig.host.port == 0 && rig.host.link == nil)
        // Not even a certificate was made.
        #expect(!FileManager.default.fileExists(atPath: rig.folder.path))
        #expect(await kind { _ = try await rig.host.project() } == .failed)
        await rig.end()
    }

    @Test func aPairedPhoneSeesTheProject() async throws {
        let rig = try await Rig(), id = try await rig.session.importHaptic()
        let phone = try await rig.pair()
        let project = try await phone.project()
        #expect(project.name == "Courtyard" && project.assets.map(\.name) == ["Contacts"] && project.assets.map(\.state) == ["current"])
        #expect(!project.id.contains("/"))
        try await until(5, "phone in the list") { rig.host.phones.first?.isConnected == true }
        #expect(rig.host.phones.map(\.name) == ["Test Phone"] && rig.host.phones[0].lastSeen != nil && rig.host.justPaired == "Test Phone")

        let got = try await phone.file(ofAsset: id, inProject: project.id, into: rig.place.folder.appending(path: "Phone"))
        let own = try #require(rig.session.url(ofAsset: id))
        #expect(try Data(contentsOf: got) == Data(contentsOf: own))
        #expect(await kind { _ = try await phone.file(ofAsset: "../project.json", inProject: project.id, into: rig.place.folder) } == .failed)
        #expect(await kind { _ = try await phone.jobs(inProject: "other") } == .failed)
        phone.close()
        await rig.end()
    }

    @Test func aPictureIsSmall() async throws {
        let rig = try await Rig()
        #expect(await rig.session.importFiles([try rig.place.picture()])?.value == true)
        try await until(60, "picture") { rig.session.model.assets.first?.picture != nil }
        let asset = try #require(rig.session.model.assets.first), phone = try await rig.pair(), project = try await phone.project()
        let picture = try await phone.picture(ofAsset: asset.id, inProject: project.id)
        let image = try #require(CGImageSourceCreateWithData(picture.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(picture.format == .png && max(image.width, image.height) <= 512)
        // A material is a folder.
        #expect(await kind { _ = try await phone.file(ofAsset: asset.id, inProject: project.id, into: rig.place.folder) } == .failed)
        phone.close()
        await rig.end()
    }

    @Test func aNoAtTheMacPairsNothing() async throws {
        let rig = try await Rig()
        await #expect(throws: PhoneLinkError.self) { _ = try await rig.pair(answer: false) }
        #expect(rig.host.phones.isEmpty)
        // With the sheet closed nobody is asked.
        rig.host.endPairing()
        #expect(await rig.host.confirmPairing(name: "Another", id: "x") == false)
        await rig.end()
    }

    @Test func approvesExactlyOneJob() async throws {
        let rig = try await Rig(), first = try await rig.job("One"), second = try await rig.job("Two")
        let phone = try await rig.pair("Studio Phone"), project = try await phone.project()
        #expect(try await phone.jobs(inProject: project.id).map(\.needsApproval) == [true, true])
        let request = try await phone.approvalRequest(forJob: first, inProject: project.id)
        #expect(request.description.title == "One" && request.description.lines.contains { $0.value.contains("10") })

        // A signature for one job, sent for the other.
        let swapped = ApprovalRequest(project: request.project, job: second, description: request.description, nonce: request.nonce, secondsLeft: request.secondsLeft)
        #expect(await kind { try await phone.approve(swapped, reason: "Test") } == .signature)
        #expect(try await rig.state(first) == .waitingForApproval)
        #expect(try await rig.state(second) == .waitingForApproval)

        try await phone.approve(try await phone.approvalRequest(forJob: first, inProject: project.id), reason: "Test")
        #expect(try await [.queued, .running].contains(rig.state(first)))
        #expect(try await rig.state(second) == .waitingForApproval)
        #expect(rig.session.model.events.contains { $0.command == "job.approve" && $0.text.contains("Studio Phone") && $0.text.contains("One") })
        // Nothing is allowed for the session: the next one asks again.
        let third = try await rig.job("Three")
        #expect(try await rig.state(third) == .waitingForApproval)
        // It doesn't wait any more, so there is nothing to approve.
        #expect(await kind { _ = try await phone.approvalRequest(forJob: first, inProject: project.id) } == .failed)

        try await phone.declineJob(second, inProject: project.id)
        #expect(try await rig.state(second) == .canceled)
        #expect(await kind { try await phone.declineJob(first, inProject: project.id) } == .failed)
        try await phone.cancelJob(first, inProject: project.id)
        #expect(rig.session.questions.isEmpty)
        phone.close()
        await rig.end()
    }

    @Test func aChangedRequestIsNotApproved() async throws {
        let rig = try await Rig(), job = try await rig.job("One")
        let phone = try await rig.pair(), project = try await phone.project()
        let request = try await phone.approvalRequest(forJob: job, inProject: project.id)
        // Another program changes the number of seconds in the project's own files.
        let jobs = rig.place.project.appending(path: ".gametools/jobs"), fm = FileManager.default
        var changed = 0
        for path in try fm.subpathsOfDirectory(atPath: jobs.path) where path.hasSuffix(".json") {
            let file = jobs.appending(path: path), text = try String(contentsOf: file, encoding: .utf8)
            let next = text.replacing(/("timeLimit"\s*:\s*)600/) { "\($0.1)60000" }
            if next != text { try next.write(to: file, atomically: true, encoding: .utf8); changed += 1 }
        }
        try #require(changed > 0)
        #expect(await kind { try await phone.approve(request, reason: "Test") } == .failed)
        #expect(try await rig.state(job) == .waitingForApproval)
        // The app's own check, without the one of the package.
        let paired = try #require(try await rig.host.link?.phones().first)
        #expect(await kind { try await rig.host.approveJob(job, inProject: project.id, as: request.description, by: paired) } == .failed)
        #expect(try await rig.state(job) == .waitingForApproval)
        phone.close()
        await rig.end()
    }

    @Test func aRemovedPhoneCanDoNothing() async throws {
        let rig = try await Rig(), job = try await rig.job("One")
        let phone = try await rig.pair(), project = try await phone.project()
        let request = try await phone.approvalRequest(forJob: job, inProject: project.id)
        let paired = try #require(try await rig.host.link?.phones().first)
        await rig.host.remove(try #require(rig.host.phones.first))
        #expect(rig.host.phones.isEmpty)
        #expect(await kind { try await phone.approve(request, reason: "Test") } != nil)
        #expect(await kind { try await rig.host.approveJob(job, inProject: project.id, as: request.description, by: paired) } == .notPaired)
        #expect(try await rig.state(job) == .waitingForApproval)
        await rig.end()
    }

    @Test func aFileNobodyAllowedStaysOnTheMac() async throws {
        // A project from elsewhere can name any file of this person. Nobody here said yes to this one.
        let rig = try await Rig { place in
            let session = try await place.open()
            #expect(await session.run("haptic.create", input: ["name": "Steps"]).ok)
            await session.close()
            let manifest = place.project.appending(path: "project.json")
            var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
            var assets = try #require(json["assets"] as? [[String: Any]])
            let path = try #require(assets.first?["path"] as? String), outside = AppState.address(place.folder).appending(path: "Secret.hapticrules")
            try FileManager.default.moveItem(at: place.project.appending(path: path), to: outside)
            assets[0]["path"] = outside.path
            assets[0]["linked"] = true
            json["assets"] = assets
            try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        }
        let phone = try await rig.pair(), project = try await phone.project()
        let id = try #require(project.assets.first?.id), record = try #require(rig.session.records[id])
        #expect(record.isLinked && !rig.session.store.isAllowed(record))
        #expect(await kind { _ = try await phone.file(ofAsset: id, inProject: project.id, into: rig.place.folder.appending(path: "Phone")) } == .failed)
        #expect(await kind { _ = try await phone.picture(ofAsset: id, inProject: project.id) } == .failed)
        #expect(!FileManager.default.fileExists(atPath: rig.place.folder.appending(path: "Phone/Secret.hapticrules").path))
        // After the person's yes it can go.
        #expect(await rig.session.act("asset.allow", ["asset": .string(id), "file": .string(record.path)]))
        #expect(try await phone.file(ofAsset: id, inProject: project.id, into: rig.place.folder.appending(path: "Phone")).lastPathComponent == "Secret.hapticrules")
        phone.close()
        await rig.end()
    }

    private func groundScan(_ rig: Rig) throws -> URL {
        let side = 65, url = rig.place.folder.appending(path: "Paddock.groundscan", directoryHint: .isDirectory)
        let height = (0..<side * side).map { Float($0 % side) * 0.05 }
        var details = GroundScan.Details(app: .init(name: "Ground Scan", version: "1", build: "1"), device: .init(model: "Synthetic1,1", systemVersion: "27.0", capabilities: []))
        details.pointCount = side * side
        try GroundScan.write(ScanRaster(side: side, cellM: 1, height: height, coverage: [UInt8](repeating: ScanRaster.Coverage.measuredHigh.rawValue, count: side * side)),
                             mode: .field, details: details, to: url)
        return url
    }

    @Test func aCaptureBecomesOneUndoableStep() async throws {
        let rig = try await Rig(), scan = try groundScan(rig), phone = try await rig.pair("Studio Phone")
        // A name that tries to leave its folder.
        for _ in 0..<2 { try await phone.send(try CaptureOffer(kind: "ground-scan", name: "../Paddock", folder: scan), from: scan) }
        try await until(30, "both imports") { rig.session.model.assets.count == 2 }
        #expect(rig.session.model.assets.map(\.kind) == ["terrain", "terrain"] && Set(rig.session.model.assets.map(\.name)) == ["Paddock", "Paddock 2"])
        #expect(rig.session.model.events.contains { $0.text.contains("Studio Phone") })
        // Nothing is left on the way.
        let inbox = rig.folder.appending(path: "Inbox")
        try await until(5, "empty inbox") { (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) == [] }
        #expect(!rig.host.hasLeftovers)
        rig.session.undo()
        try await until(10, "undone") { rig.session.model.assets.count == 1 }

        #expect(await kind { try await phone.send(try CaptureOffer(kind: "holiday-photos", name: "x", folder: scan), from: scan) } == .failed)
        // Damaged: the project says no, and the capture is kept.
        try Data([1, 2, 3]).write(to: scan.appending(path: "height.u16"))
        try await phone.send(try CaptureOffer(kind: "groundscan", name: "Broken", folder: scan), from: scan)
        try await until(20, "kept") { rig.host.hasLeftovers }
        #expect(rig.session.model.assets.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).count == 1)
        phone.close()
        await rig.end()
    }

    /// One of the four older apps, with the phone's side of the link they use.
    @Test func aStudioAppSendsOneCapture() async throws {
        let rig = try await Rig(isOn: false), scan = try groundScan(rig)
        var place = StudioReceiver.Place(folder: rig.folder.appending(path: "StudioApps"), secrets: MemorySecretStore())
        place.adjust = { $0.loopbackOnly = true; $0.advertise = false }
        let receiver = StudioReceiver(phones: rig.host, place: place)
        await receiver.start(.groundScan)
        #expect(receiver.problem == nil && receiver.picture != nil)
        let code = try #require(receiver.code), endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: receiver.port)))
        #expect(code.studio == "terrain-studio")
        let files = try CaptureOffer(kind: "x", name: "x", folder: scan).files.map { LinkFile(path: $0.path, bytes: $0.bytes, sha256: $0.sha256) }
        let sending = Task { try await LinkClient.send(bundle: scan, format: StudioPhoneApp.groundScan.format, captureId: UUID().uuidString, files: files, to: endpoint, code: code) }
        try await until(10, "question") { receiver.asking != nil }
        receiver.decide(try #require(receiver.asking).id, true)
        #expect(try await sending.value.ok)
        try await until(30, "import") { receiver.received != nil || receiver.problem != nil }
        #expect(receiver.received == "Ground Scan" && rig.session.model.events.contains { $0.text.contains("Ground Scan") })
        await rig.session.refreshNow()
        #expect(rig.session.model.assets.map(\.kind) == ["terrain"])
        // The code is used up.
        #expect(receiver.code == nil)
        await #expect(throws: LinkError.self) {
            try await LinkClient.send(bundle: scan, format: StudioPhoneApp.groundScan.format, captureId: UUID().uuidString, files: files, to: endpoint, code: code)
        }
        receiver.stop()
        #expect(receiver.port == 0)
        await rig.end()
    }

    @Test func turningOffStopsListening() async throws {
        let rig = try await Rig(), phone = try await rig.pair(), endpoint = try rig.endpoint
        let mac = try #require(try rig.macs.all().first)
        rig.host.allow(false)
        await rig.host.settle()
        #expect(rig.host.state == .off && rig.host.port == 0)
        #expect(await kind { _ = try await phone.project() } != nil)
        #expect(await kind { _ = try await PhoneLinkClient(keys: Keys(), macs: rig.macs, name: "Test Phone").connect(to: mac, at: endpoint) } != nil)
        // The phone stays in the list, and the choice is kept for the next start.
        #expect(rig.host.phones.count == 1 && !rig.defaults.bool(forKey: PhoneHost.allowedKey))
        rig.host.allow(true); rig.host.allow(false); rig.host.allow(true)
        await rig.host.settle()
        #expect(rig.host.state == .listening)
        await rig.end()
    }

    @Test func namesAndKinds() {
        #expect(PhoneHost.fileName("../a/b:c\\d\u{202E}\n") == "a b c d")
        #expect(!PhoneHost.fileName(" ... ").isEmpty && PhoneHost.fileName(String(repeating: "x", count: 500)).count == 60)
        for app in StudioPhoneApp.allCases {
            #expect(PhoneHost.importer(for: app.format, in: AppState.registry)?.fileExtension == app.fileExtension)
        }
        #expect(PhoneHost.importer(for: "face-capture", in: AppState.registry)?.kind == "face" && PhoneHost.importer(for: "pbrcapture", in: AppState.registry)?.isFolder == false)
        #expect(PhoneHost.importer(for: "", in: AppState.registry) == nil)
        #expect(QRPicture.make(Data("code".utf8)) != nil)
    }
}
