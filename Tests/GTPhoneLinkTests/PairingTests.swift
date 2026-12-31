import Foundation
import Network
import Testing
@testable import GTPhoneLink

@Suite(.timeLimit(.minutes(1))) struct PairingTests {
    @Test func pairsOnceAndReconnectsAfterBothSidesRestart() async throws {
        let hostStore = MemoryPhoneLinkStore(), phoneStore = MemoryPhoneLinkStore(), keys = SoftwareKeys(), id = UUID()
        do {
            let rig = try await Rig(id: id, keys: keys, hostStore: hostStore, phoneStore: phoneStore)
            let connection = try await rig.pair()
            #expect(try await connection.project().name == "Meadow")
            #expect(rig.app.state.withLock { $0.asked } == ["Test Phone"])
            #expect(try await rig.host.phones().map(\.name) == ["Test Phone"])
            connection.close()
            await rig.host.stop()
        }
        let rig = try await Rig(id: id, keys: keys, hostStore: hostStore, phoneStore: phoneStore)
        let mac = try #require(try rig.macs.all().first)
        #expect(mac.id == id && mac.name == "Test Mac")
        let connection = try await rig.client.connect(to: mac, at: rig.endpoint)
        #expect(try await connection.jobs(inProject: "p1").map(\.id) == [7, 8])
        #expect(rig.app.state.withLock { $0.asked }.isEmpty)
    }

    @Test func codeSurvivesTheScanAndForeignCodesAreRefused() async throws {
        let code = await (try Rig()).host.newPairingCode()
        #expect(try PairingCode(scanned: code.encoded()) == code)
        #expect(await kind { _ = try PairingCode(scanned: Data("https://example.com".utf8)) } == .pairingCode)
        let text = String(decoding: try code.encoded(), as: UTF8.self)
        #expect(await kind { _ = try PairingCode(scanned: Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8)) } == .version)
        #expect(await kind { _ = try PairingCode(scanned: Data(text.replacingOccurrences(of: code.certificate, with: "abc").utf8)) } == .pairingCode)
    }

    @Test func refusesAnotherCertificate() async throws {
        let rig = try await Rig(), other = try Certificates.second.get()
        _ = try await rig.pair()
        let mac = try #require(try rig.macs.all().first)
        let wrong = PairedMac(id: mac.id, name: mac.name, certificate: other.certificate, pairedAt: mac.pairedAt)
        #expect(await kind { _ = try await rig.client.connect(to: wrong, at: rig.endpoint) } == .certificate)
        let code = PairingCode(certificate: other.certificate, token: PhoneLink.random32(), mac: rig.id, name: "Test Mac")
        #expect(await kind { _ = try await rig.client.pair(with: code, at: rig.endpoint) } == .certificate)
    }

    @Test func refusesExpiredUsedAndUnknownCodes() async throws {
        let rig = try await Rig()
        let old = await rig.host.newPairingCode()
        rig.clock.advance(PhoneLink.pairingSeconds + 1)
        await #expect(throws: PhoneLinkError(.pairingCode, "The pairing code has expired. Show a new one on the Mac.")) {
            _ = try await rig.client.pair(with: old, at: rig.endpoint)
        }
        let code = await rig.host.newPairingCode()
        _ = try await rig.client.pair(with: code, at: rig.endpoint)
        let second = PhoneLinkClient(keys: SoftwareKeys(), macs: PairedMacs(store: MemoryPhoneLinkStore()), name: "Second")
        await #expect(throws: PhoneLinkError(.pairingCode, "The pairing code has already been used. Show a new one on the Mac.")) {
            _ = try await second.pair(with: code, at: rig.endpoint)
        }
        let made = PairingCode(certificate: code.certificate, token: PhoneLink.random32(), mac: rig.id, name: "Test Mac")
        await #expect(throws: PhoneLinkError(.pairingCode, "This Mac does not know the pairing code. Show a new one on the Mac.")) {
            _ = try await second.pair(with: made, at: rig.endpoint)
        }
        let canceled = await rig.host.newPairingCode()
        await rig.host.cancelPairingCodes()
        #expect(await kind { _ = try await second.pair(with: canceled, at: rig.endpoint) } == .pairingCode)
        #expect(rig.app.state.withLock { $0.asked } == ["Test Phone"])
        #expect(try await rig.host.phones().count == 1)
    }

    @Test func aNoOrNoAnswerPairsNothing() async throws {
        let rig = try await Rig(confirmationSeconds: 0.2)
        rig.app.state.withLock { $0.answer = false }
        let code = await rig.host.newPairingCode()
        #expect(await kind { _ = try await rig.client.pair(with: code, at: rig.endpoint) } == .declined)
        #expect(await kind { _ = try await rig.client.pair(with: code, at: rig.endpoint) } == .pairingCode)
        rig.app.state.withLock { $0.answer = true; $0.answerDelay = 1 }
        #expect(await kind { _ = try await rig.pair() } == .timedOut)
        #expect(try await rig.host.phones().isEmpty)
        #expect(try rig.macs.all().isEmpty)
    }

    @Test func pairingNeedsTheKeyItNames() async throws {
        let rig = try await Rig(), code = await rig.host.newPairingCode(), (channel, hello) = try await rig.raw(), thief = SoftwareKeys()
        let statement = Statement.pair(certificate: code.certificate, mac: hello.mac, challenge: hello.challenge, token: code.token, name: "x",
                                       connectionKey: rig.keys.connectionKey, approvalKey: thief.approvalKey)
        let message = PairMessage(token: code.token, name: "x", connectionKey: rig.keys.connectionKey, approvalKey: thief.approvalKey,
                                  signature: try thief.signConnection(statement))
        #expect(try await channel.refusal(of: .pair(message)) == .signature)
        #expect(rig.app.state.withLock { $0.asked }.isEmpty)
    }

    @Test func refusesUnknownPhones() async throws {
        let rig = try await Rig()
        _ = try await rig.pair()
        let mac = try #require(try rig.macs.all().first)
        let stranger = PhoneLinkClient(keys: SoftwareKeys(), macs: rig.macs, name: "Stranger")
        #expect(await kind { _ = try await stranger.connect(to: mac, at: rig.endpoint) } == .notPaired)
        // Nor does it answer anything before the phone is known.
        let (channel, _) = try await rig.raw()
        #expect(try await channel.refusal(of: .ask(.project)) == .message)
    }

    @Test func removingAPhoneClosesItsConnection() async throws {
        let rig = try await Rig(), connection = try await rig.pair()
        let phone = try #require(try await rig.host.phones().first)
        #expect(await rig.host.connectedPhones() == [phone.id])
        try await rig.host.remove(phone.id)
        #expect(await rig.host.connectedPhones().isEmpty)
        #expect(await kind { for try await _ in connection.events {} } == .notPaired)
        #expect(await kind { _ = try await connection.project() } == .notPaired)
        #expect(await kind { _ = try await rig.client.connect(to: connection.mac, at: rig.endpoint) } == .notPaired)
    }

    @Test func aConnectionSignatureWorksOnceAndForOneCertificate() async throws {
        let rig = try await Rig()
        _ = try await rig.pair()
        let certificate = try Certificates.first.get().certificate
        let (first, hello) = try await rig.raw(), message = try rig.connectMessage(hello, certificate: certificate)
        #expect(try await first.refusal(of: message) == nil)
        let (second, next) = try await rig.raw()
        #expect(hello.challenge != next.challenge)
        #expect(try await second.refusal(of: message) == .signature)
        let (third, last) = try await rig.raw()
        #expect(try await third.refusal(of: try rig.connectMessage(last, certificate: Certificates.second.get().certificate)) == .signature)
    }

    @Test func aPhoneThatComesBackTakesTheOldestPlace() async throws {
        let rig = try await Rig(), first = try await rig.pair()
        let second = try await rig.client.connect(to: first.mac, at: rig.endpoint)
        let third = try await rig.client.connect(to: first.mac, at: rig.endpoint)
        #expect(await kind { for try await _ in first.events {} } == .closed)
        _ = try await second.project()
        _ = try await third.project()
    }

    @Test func aDamagedListIsNotAnEmptyList() async throws {
        let store = MemoryPhoneLinkStore()
        try store.write(Data("[{".utf8), item: "paired-macs")
        #expect(await kind { _ = try PairedMacs(store: store).all() } == .storage)
    }
}
