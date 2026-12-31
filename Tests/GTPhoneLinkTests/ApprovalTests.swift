import Foundation
import Testing
@testable import GTPhoneLink

@Suite(.timeLimit(.minutes(1))) struct ApprovalTests {
    /// Signs `request` as the phone would, with any part changed, and sends it as the approval of what was asked.
    private func attempt(_ rig: Rig, _ channel: Channel, _ request: ApprovalRequest, keys: SoftwareKeys? = nil, certificate: String? = nil, mac: UUID? = nil,
                         phone: String? = nil, project: String? = nil, job: Int? = nil, digest: Data? = nil, nonce: Data? = nil,
                         sign: Bool = true) async throws -> PhoneLinkError.Kind? {
        let keys = keys ?? rig.keys, known = try Certificates.first.get().certificate
        let statement = Statement.approve(certificate: certificate ?? known, mac: (mac ?? rig.id).uuidString,
                                          phone: phone ?? PairedPhone.id(of: rig.keys.connectionKey), project: project ?? request.project,
                                          job: job ?? request.job, request: digest ?? request.description.digest, nonce: nonce ?? request.nonce)
        let signature = sign ? try await keys.signApproval(statement, reason: "") : Data()
        return try await channel.refusal(of: .ask(.approveJob(SignedApproval(project: request.project, job: request.job, nonce: request.nonce, signature: signature))))
    }

    @Test func approvesTheJobThatWasShown() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        #expect(request.description.lines.map(\.value) == ["1000"])
        #expect(rig.app.approved.isEmpty)
        try await connection.approve(request, reason: "Approve the training")
        #expect(rig.app.approved == [7])
        try await connection.declineJob(8, inProject: "p1")
        try await connection.cancelJob(9, inProject: "p1")
        #expect(rig.app.state.withLock { $0.declined == [8] && $0.canceled == [9] && $0.approved == [7] })
    }

    @Test func aSignatureForAnythingElseApprovesNothing() async throws {
        let rig = try await Rig(), connection = try await rig.pair(), channel = try await rig.rawPaired()
        func ask() async throws -> ApprovalRequest { try await connection.approvalRequest(forJob: 7, inProject: "p1") }
        #expect(try await attempt(rig, channel, ask(), job: 8) == .signature)
        #expect(try await attempt(rig, channel, ask(), project: "p2") == .signature)
        #expect(try await attempt(rig, channel, ask(), mac: UUID()) == .signature)
        #expect(try await attempt(rig, channel, ask(), certificate: Certificates.second.get().certificate) == .signature)
        #expect(try await attempt(rig, channel, ask(), phone: PairedPhone.id(of: SoftwareKeys().connectionKey)) == .signature)
        #expect(try await attempt(rig, channel, ask(), digest: PhoneLink.random32()) == .signature)
        #expect(try await attempt(rig, channel, ask(), nonce: PhoneLink.random32()) == .signature)
        #expect(try await attempt(rig, channel, ask(), keys: SoftwareKeys()) == .signature)
        #expect(try await attempt(rig, channel, ask(), sign: false) == .signature)
        #expect(rig.app.approved.isEmpty)
        // The same call with nothing changed works, so each refusal above had the reason it names.
        #expect(try await attempt(rig, channel, ask()) == nil)
        #expect(rig.app.approved == [7])
    }

    /// The signature is right for job 7, and the message claims that it is for job 8.
    @Test func theMessageCantNameAnotherJob() async throws {
        let rig = try await Rig(), connection = try await rig.pair(), channel = try await rig.rawPaired()
        let asked = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        for (project, job) in [("p1", 8), ("p2", 7)] {
            let claimed = ApprovalRequest(project: project, job: job, description: asked.description, nonce: asked.nonce, secondsLeft: 1)
            #expect(try await attempt(rig, channel, claimed, project: "p1", job: 7) == .signature)
        }
        #expect(rig.app.approved.isEmpty)
    }

    @Test func theConnectionKeyCantApprove() async throws {
        let rig = try await Rig(), connection = try await rig.pair(), channel = try await rig.rawPaired()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        let statement = Statement.approve(certificate: try Certificates.first.get().certificate, mac: rig.id.uuidString, phone: PairedPhone.id(of: rig.keys.connectionKey),
                                          project: "p1", job: 7, request: request.description.digest, nonce: request.nonce)
        let approval = SignedApproval(project: "p1", job: 7, nonce: request.nonce, signature: try rig.keys.signConnection(statement))
        #expect(try await channel.refusal(of: .ask(.approveJob(approval))) == .signature)
        #expect(rig.app.approved.isEmpty)
    }

    @Test func aNonceWorksOnce() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        try await connection.approve(request, reason: "")
        #expect(await kind { try await connection.approve(request, reason: "") } == .signature)
        #expect(rig.app.approved == [7])
        // A wrong try uses it up too.
        let next = try await connection.approvalRequest(forJob: 8, inProject: "p1"), channel = try await rig.rawPaired()
        #expect(try await attempt(rig, channel, next, sign: false) == .signature)
        #expect(await kind { try await connection.approve(next, reason: "") } == .signature)
        #expect(rig.app.approved == [7])
    }

    @Test func aNonceExpires() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        rig.clock.advance(PhoneLink.approvalSeconds + 1)
        #expect(await kind { try await connection.approve(request, reason: "") } == .timedOut)
        #expect(rig.app.approved.isEmpty)
    }

    @Test func aNonceBelongsToOnePhone() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        let other = PhoneLinkClient(keys: SoftwareKeys(), macs: PairedMacs(store: MemoryPhoneLinkStore()), name: "Other")
        let second = try await other.pair(with: await rig.host.newPairingCode(), at: rig.endpoint)
        #expect(await kind { try await second.approve(request, reason: "") } == .signature)
        #expect(rig.app.approved.isEmpty)
        try await connection.approve(request, reason: "")   // the other phone could not use it up
        #expect(rig.app.approved == [7])
    }

    @Test func aJobThatChangedIsNotApproved() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        rig.app.state.withLock { $0.request = "scale 3" }
        #expect(await kind { try await connection.approve(request, reason: "") } == .failed)
        #expect(rig.app.approved.isEmpty)
    }

    @Test func aMessageWithoutASignatureEndsTheConnection() async throws {
        let rig = try await Rig(), connection = try await rig.pair(), channel = try await rig.rawPaired()
        let request = try await connection.approvalRequest(forJob: 7, inProject: "p1")
        let json = #"{"ask":{"_0":{"approveJob":{"_0":{"project":"p1","job":7,"nonce":"\#(request.nonce.base64EncodedString())"}}}}}"#
        try await channel.send(.json(Data(json.utf8)))
        guard case .refused(let reason) = try await channel.receive(HostMessage.self, limit: PhoneLink.answerLimit) else { Issue.record("not refused"); return }
        #expect(reason.kind == .message)
        #expect(rig.app.approved.isEmpty)
    }

    @Test func statementsKeepTheirPartsApart() {
        func signed(_ project: String, _ job: Int) -> Data {
            Statement.approve(certificate: "c", mac: "m", phone: "f", project: project, job: job, request: Data([1]), nonce: Data([2]))
        }
        #expect(signed("p1", 7) != signed("p", 17))
        let one = JobDescription(title: "T", lines: [.init(name: "ab", value: "c")], requestSHA256: "h")
        #expect(one.digest != JobDescription(title: "T", lines: [.init(name: "a", value: "bc")], requestSHA256: "h").digest)
        #expect(one.digest != JobDescription(title: "T", lines: one.lines, requestSHA256: "i").digest)
    }
}
