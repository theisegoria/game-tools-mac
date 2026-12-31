import Foundation
import Network
import Testing
@testable import GTPhoneLink

@Suite(.timeLimit(.minutes(1))) struct TransferTests {
    private func capture(_ rig: Rig) throws -> (CaptureOffer, URL) {
        let folder = rig.app.folder.appending(path: "Phone")
        try FileManager.default.createDirectory(at: folder.appending(path: "frames"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "manifest.json"))
        try Data().write(to: folder.appending(path: "empty.bin"))
        try Data((0..<3_300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: folder.appending(path: "frames/0001.bin"))
        return (try CaptureOffer(kind: "face-capture", name: "Take 1", folder: folder), folder)
    }

    @Test func sendsACaptureOnce() async throws {
        let rig = try await Rig(), connection = try await rig.pair(), (offer, folder) = try capture(rig)
        #expect(offer.files.map(\.path) == ["empty.bin", "frames/0001.bin", "manifest.json"])
        try await connection.send(offer, from: folder)
        #expect(rig.app.inboxContents == [offer.id.uuidString])
        let placed = rig.app.inbox.appending(path: offer.id.uuidString)
        #expect(rig.app.state.withLock { $0.received }.map(\.lastPathComponent) == [offer.id.uuidString])
        #expect(try CaptureOffer(id: offer.id, kind: offer.kind, name: offer.name, folder: placed) == offer)
        #expect(await kind { try await connection.send(offer, from: folder) } == .alreadyThere)
        #expect(try await connection.project().id == "p1")   // a refusal keeps the connection
    }

    @Test func aBrokenTransferLeavesNothing() async throws {
        let rig = try await Rig()
        _ = try await rig.pair()
        let (offer, _) = try capture(rig), channel = try await rig.rawPaired()
        try await channel.send(PhoneMessage.ask(.capture(offer)))
        guard case .reply(.ready) = try await channel.receive(HostMessage.self, limit: PhoneLink.answerLimit) else { Issue.record("not ready"); return }
        try await channel.send(.piece(Data(repeating: 1, count: 1000)))
        #expect(await eventually { rig.app.inboxContents.count == 1 })   // the hidden folder
        channel.close()
        #expect(await eventually { rig.app.inboxContents.isEmpty })
        #expect(rig.app.state.withLock { $0.received }.isEmpty)
    }

    @Test func aFileThatChangedIsNotKept() async throws {
        let rig = try await Rig(), connection = try await rig.pair(), (offer, folder) = try capture(rig)
        try Data("[]".utf8).write(to: folder.appending(path: "manifest.json"))   // the same length
        #expect(await kind { try await connection.send(offer, from: folder) } == .damaged)
        #expect(await eventually { rig.app.inboxContents.isEmpty })
        #expect(rig.app.state.withLock { $0.received }.isEmpty)
        // Shorter than listed: the phone notices it by itself.
        let again = try await rig.client.connect(to: connection.mac, at: rig.endpoint)
        try Data().write(to: folder.appending(path: "manifest.json"))
        #expect(await kind { try await again.send(offer, from: folder) } == .damaged)
        #expect(await eventually { rig.app.inboxContents.isEmpty })
    }

    @Test(arguments: ["../out", "/etc/out", "a/../../out", "a//b", "a\\b", ".hidden", "a/.", "", "a\u{0}b"])
    func refusesPathsThatLeaveTheFolder(path: String) async throws {
        let rig = try await Rig()
        _ = try await rig.pair()
        let channel = try await rig.rawPaired(), file = CaptureFile(path: path, bytes: 1, sha256: PhoneLink.sha256(Data([1])))
        #expect(try await channel.refusal(of: .ask(.capture(CaptureOffer(id: UUID(), kind: "x", name: "x", files: [file])))) == .unsafePath)
        #expect(rig.app.inboxContents.isEmpty)
    }

    @Test func refusesCapturesOutsideTheLimits() async throws {
        let hash = PhoneLink.sha256(Data())
        func check(_ files: [CaptureFile]) async -> PhoneLinkError.Kind? {
            await kind { try CaptureOffer(id: UUID(), kind: "x", name: "x", files: files).validate() }
        }
        #expect(await check([]) == .message)
        #expect(await check([CaptureFile(path: "a", bytes: -1, sha256: hash)]) == .message)
        #expect(await check([CaptureFile(path: "a", bytes: .max, sha256: hash)]) == .tooLarge)
        #expect(await check([CaptureFile(path: "a", bytes: 1 << 29, sha256: hash), CaptureFile(path: "b", bytes: 1 << 29, sha256: hash)]) == nil)
        #expect(await check([CaptureFile(path: "a", bytes: 1 << 30, sha256: hash), CaptureFile(path: "b", bytes: 1, sha256: hash)]) == .tooLarge)
        #expect(await check((0...256).map { CaptureFile(path: "f\($0)", bytes: 0, sha256: hash) }) == .tooLarge)
        #expect(await check([CaptureFile(path: "É", bytes: 0, sha256: hash), CaptureFile(path: "e\u{301}", bytes: 0, sha256: hash)]) == .unsafePath)
        #expect(await check([CaptureFile(path: "a", bytes: 0, sha256: "no")]) == .message)
    }

    @Test func refusesMessagesThatAreTooLarge() async throws {
        let rig = try await Rig()
        // Before the phone is known, 16 KiB are the limit.
        let (guest, _) = try await rig.raw()
        try await guest.send(.json(Data(repeating: 32, count: PhoneLink.greetingLimit + 1)))
        guard case .refused(let first) = try await guest.receive(HostMessage.self, limit: PhoneLink.answerLimit) else { Issue.record("not refused"); return }
        #expect(first.kind == .tooLarge)
        _ = try await rig.pair()
        let known = try await rig.rawPaired()
        try await known.send(.json(Data(repeating: 32, count: PhoneLink.requestLimit + 1)))
        guard case .refused(let second) = try await known.receive(HostMessage.self, limit: PhoneLink.answerLimit) else { Issue.record("not refused"); return }
        #expect(second.kind == .tooLarge)
    }

    @Test func fetchesPicturesAndFiles() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let picture = try await connection.picture(ofAsset: "a1", inProject: "p1")
        #expect(picture.format == .png && picture.data == FakeMac.png)
        #expect(await kind { _ = try await connection.picture(ofAsset: "a2", inProject: "p1") } == .failed)

        let content = Data((0..<2_100_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }), folder = rig.app.folder.appending(path: "Viewer")
        try content.write(to: rig.app.folder.appending(path: "wall.usdz"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = try await connection.file(ofAsset: "wall.usdz", inProject: "p1", into: folder)
        #expect(try Data(contentsOf: file) == content)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["wall.usdz"])
        #expect(await kind { _ = try await connection.file(ofAsset: "missing", inProject: "p1", into: folder) } == .failed)
        #expect(try await connection.project().id == "p1")
    }

    @Test func requestsAndNewsShareAConnection() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        async let picture = connection.picture(ofAsset: "a1", inProject: "p1")
        async let project = connection.project()
        await rig.host.send(.projectChanged(project: "p1"))
        await rig.host.send(.jobChanged(project: "p1", job: rig.app.job(7, progress: 0.5)))
        var news = connection.events.makeAsyncIterator()
        #expect(try await news.next() == .projectChanged(project: "p1"))
        #expect(try await news.next() == .jobChanged(project: "p1", job: rig.app.job(7, progress: 0.5)))
        #expect(try await picture.data == FakeMac.png)
        #expect(try await project.id == "p1")
        connection.close()
        #expect(try await news.next() == nil)
    }
}
