import Foundation
import Network
import Synchronization

/// The phone's side: pairs with a Mac, and connects to it again later.
public struct PhoneLinkClient: Sendable {
    private let keys: any PhoneKeys
    private let macs: PairedMacs
    private let name: String

    /// `name` is what the Mac calls this phone.
    public init(keys: any PhoneKeys, macs: PairedMacs, name: String) { self.keys = keys; self.macs = macs; self.name = name }

    /// Pairs with the Mac that showed the code, and stays connected. Returns when the person at the Mac has said yes.
    /// Without an endpoint the Mac is looked for on the network.
    public func pair(with code: PairingCode, at endpoint: NWEndpoint? = nil) async throws -> MacConnection {
        let mac = PairedMac(id: code.mac, name: PhoneLink.shown(code.name, or: "Mac"), certificate: code.certificate, pairedAt: Date())
        let channel = try await open(mac, at: endpoint)
        do {
            let hello = try await Self.greeting(of: mac, on: channel)
            let statement = Statement.pair(certificate: mac.certificate, mac: mac.id.uuidString, challenge: hello.challenge, token: code.token, name: name,
                                           connectionKey: keys.connectionKey, approvalKey: keys.approvalKey)
            let message = PairMessage(token: code.token, name: name, connectionKey: keys.connectionKey, approvalKey: keys.approvalKey,
                                      signature: try keys.signConnection(statement))
            try await channel.send(PhoneMessage.pair(message), limit: PhoneLink.greetingLimit)
            try await Self.welcome(on: channel, seconds: PhoneLink.confirmationSeconds + 30)
            try macs.save(mac)
        } catch { channel.close(); throw error }
        return MacConnection(mac: mac, channel: channel, keys: keys)
    }

    /// Connects to a paired Mac. An error of the kind `notPaired` means that the Mac removed this phone.
    public func connect(to mac: PairedMac, at endpoint: NWEndpoint? = nil) async throws -> MacConnection {
        let channel = try await open(mac, at: endpoint)
        do {
            let hello = try await Self.greeting(of: mac, on: channel), phone = PairedPhone.id(of: keys.connectionKey)
            let statement = Statement.connect(certificate: mac.certificate, mac: mac.id.uuidString, challenge: hello.challenge, phone: phone)
            try await channel.send(PhoneMessage.connect(ConnectMessage(phone: phone, signature: try keys.signConnection(statement))))
            try await Self.welcome(on: channel, seconds: PhoneLink.greetingSeconds)
        } catch { channel.close(); throw error }
        return MacConnection(mac: mac, channel: channel, keys: keys)
    }

    private func open(_ mac: PairedMac, at endpoint: NWEndpoint?) async throws -> Channel {
        let endpoint = if let endpoint { endpoint } else { try await MacBrowser.find(mac.id) }
        return try await Self.open(certificate: mac.certificate, at: endpoint)
    }

    static func open(certificate: String, at endpoint: NWEndpoint) async throws -> Channel {
        let queue = DispatchQueue(label: "gametools.phone-link.client")
        let channel = Channel(NWConnection(to: endpoint, using: LinkTLS.client(certificate: certificate, queue: queue)), queue: queue)
        do { try await channel.open(seconds: PhoneLink.greetingSeconds) } catch { channel.close(); throw error }
        return channel
    }

    private static func message(on channel: Channel, seconds: Double) async throws -> HostMessage {
        let message = try await channel.deadline(seconds, PhoneLinkError(.timedOut, "The Mac did not answer in time.")) {
            try await channel.receive(HostMessage.self, limit: PhoneLink.greetingLimit)
        }
        if case .refused(let reason) = message { throw reason }
        return message
    }

    static func greeting(of mac: PairedMac, on channel: Channel) async throws -> Hello {
        guard case .hello(let hello) = try await message(on: channel, seconds: PhoneLink.greetingSeconds) else { throw Wire.notUnderstood }
        guard hello.version == PhoneLink.version else { throw Wire.wrongVersion }
        guard hello.mac == mac.id.uuidString, hello.challenge.count == 32 else { throw PhoneLinkError(.certificate, "This is not the Mac you paired with.") }
        return hello
    }

    static func welcome(on channel: Channel, seconds: Double) async throws {
        guard case .welcome = try await message(on: channel, seconds: seconds) else { throw Wire.notUnderstood }
    }
}

/// An open connection to a paired Mac. Requests run one after the other, so open a second connection for a large file while others go on.
/// Cancelling the task of a running request closes the connection.
public final class MacConnection: Sendable {
    public let mac: PairedMac
    /// News from the Mac, for one reader. It ends when this side closes, and throws the reason when the Mac or the network did.
    public let events: AsyncThrowingStream<PhoneLinkEvent, any Error>
    private let channel: Channel
    private let keys: any PhoneKeys
    private let inbox = Inbox()
    private let turn = Turn()
    private let isClosed = Atomic(false)

    init(mac: PairedMac, channel: Channel, keys: any PhoneKeys) {
        self.mac = mac; self.channel = channel; self.keys = keys
        let (events, news) = AsyncThrowingStream.makeStream(of: PhoneLinkEvent.self, bufferingPolicy: .bufferingNewest(PhoneLink.waitingEventLimit))
        self.events = events
        // It holds no reference to the connection object, so letting go of that closes the connection.
        Task { [channel, inbox, weak self] in
            do {
                while true {
                    switch try await channel.receive(limit: PhoneLink.answerLimit) {
                    case .piece(let data): await inbox.put(.piece(data))
                    case .json(let data):
                        switch try Wire.decode(HostMessage.self, data) {
                        case .event(let event): news.yield(event)
                        case .reply(let reply): await inbox.put(.reply(reply))
                        case .refused(let reason): throw reason
                        case .hello, .welcome: throw Wire.notUnderstood
                        }
                    }
                }
            } catch {
                channel.close()
                await inbox.fail(error)
                if self?.isClosed.load(ordering: .acquiring) == false { news.finish(throwing: error) } else { news.finish() }
            }
        }
    }

    deinit { channel.close() }

    public func close() {
        isClosed.store(true, ordering: .releasing)
        channel.close()
    }

    // MARK: Project

    public func project() async throws -> ProjectSummary {
        guard case .project(let project) = try await ask(.project) else { throw Wire.notUnderstood }
        return project
    }

    public func picture(ofAsset asset: String, inProject project: String) async throws -> AssetPicture {
        try await taking { [self] in
            guard case .stream(_, let bytes) = try await ask(.picture(project: project, asset: asset), alone: false) else { throw broken() }
            guard bytes >= 0, bytes <= PhoneLink.pictureLimit else { throw broken(PhoneLinkError(.tooLarge, "The picture is larger than 8 MiB.")) }
            var data = Data()
            while data.count < bytes { data.append(try await piece()) }
            guard case .finished(let hash) = try await reply(), hash == PhoneLink.sha256(data) else { throw broken(PhoneLinkError(.damaged, "The picture did not arrive whole.")) }
            return try AssetPicture(data: data)
        }
    }

    /// Fetches the asset's file into `folder` under the name it has on the Mac, and returns where it is. Nothing there is replaced.
    public func file(ofAsset asset: String, inProject project: String, into folder: URL) async throws -> URL {
        try await taking { [self] in
            guard case .stream(let name, let bytes) = try await ask(.file(project: project, asset: asset), alone: false) else { throw broken() }
            do {
                guard PhoneLink.isSafe(name: name) else { throw PhoneLinkError(.unsafePath, "The file has a name that is not allowed.") }
                guard bytes >= 0, bytes <= PhoneLink.fileLimit else { throw PhoneLinkError(.tooLarge, "\(name) is larger than 1 GiB.") }
                let destination = folder.appending(path: name, directoryHint: .notDirectory)
                try await Files.place(at: destination) { url in
                    let hash = try await Files.write(url, bytes: bytes) { try await self.piece() }
                    guard case .finished(let sent) = try await self.reply(), hash == sent else { throw PhoneLinkError(.damaged, "\(name) did not arrive whole.") }
                }
                return destination
            } catch { throw broken(error) }   // the rest of the file may still be coming
        }
    }

    // MARK: Jobs

    public func jobs(inProject project: String) async throws -> [JobSummary] {
        guard case .jobs(let jobs) = try await ask(.jobs(project: project)) else { throw Wire.notUnderstood }
        return jobs
    }

    public func cancelJob(_ job: Int, inProject project: String) async throws { _ = try await ask(.cancelJob(project: project, job: job)) }

    public func declineJob(_ job: Int, inProject project: String) async throws { _ = try await ask(.declineJob(project: project, job: job)) }

    /// Asks the Mac what exactly the job will do. Show the whole description before calling `approve`.
    public func approvalRequest(forJob job: Int, inProject project: String) async throws -> ApprovalRequest {
        guard case .approval(let request) = try await ask(.approval(project: project, job: job)), request.project == project, request.job == job else {
            throw Wire.notUnderstood
        }
        return request
    }

    /// Approves what `request` describes. The phone asks the person to confirm with Face ID, Touch ID or the passcode; `reason` is shown there.
    public func approve(_ request: ApprovalRequest, reason: String) async throws {
        let statement = Statement.approve(certificate: mac.certificate, mac: mac.id.uuidString, phone: PairedPhone.id(of: keys.connectionKey),
                                          project: request.project, job: request.job, request: request.description.digest, nonce: request.nonce)
        let signature = try await keys.signApproval(statement, reason: reason)
        _ = try await ask(.approveJob(SignedApproval(project: request.project, job: request.job, nonce: request.nonce, signature: signature)))
    }

    // MARK: Captures

    /// Sends the files of `offer` from `folder`. When this returns, the Mac has checked them and put the capture in its place.
    /// The kind `alreadyThere` means that an earlier try had worked.
    public func send(_ offer: CaptureOffer, from folder: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        try offer.validate()
        try await taking { [self] in
            guard case .ready = try await ask(.capture(offer), alone: false) else { throw broken() }
            // The answer is awaited while the files go out, so that a refusal stops them.
            let answered = Flag()
            let answer = Task { defer { answered.set() }; return try await reply(seconds: nil) }
            var failure: (any Error)?
            do {
                var sent: Int64 = 0
                let total = Double(max(offer.totalBytes, 1))
                files: for file in offer.files {
                    let outgoing = try Outgoing(folder.appending(path: file.path), missing: "\(file.path) can't be read.")
                    guard outgoing.bytes == file.bytes else { throw PhoneLinkError(.damaged, "\(file.path) changed since it was listed.") }
                    while let piece = try outgoing.next() {
                        if answered.isSet { break files }
                        try await channel.deadline(PhoneLink.answerSeconds, PhoneLinkError(.timedOut, "The Mac stopped reading.")) { try await self.channel.send(.piece(piece)) }
                        sent += Int64(piece.count)
                        progress?(Double(sent) / total)
                    }
                }
            } catch {
                failure = error
                // If the Mac hung up, its reason may still be on the way. If the trouble is here, there is nothing to wait for.
                if (error as? PhoneLinkError)?.kind != .closed { channel.close() }
            }
            do {
                let last = try await channel.deadline(PhoneLink.answerSeconds, Self.late) { try await answer.value }
                guard failure == nil, case .done = last else { throw failure ?? Wire.notUnderstood }
            } catch {
                let isReason = (error as? PhoneLinkError)?.kind != .closed
                throw broken(isReason ? error : failure ?? error)
            }
        }
    }

    // MARK: Asking

    private static let late = PhoneLinkError(.timedOut, "The Mac did not answer in time.")

    /// Closes the connection, because the two sides may no longer agree on what comes next.
    private func broken(_ error: any Error = Wire.notUnderstood) -> any Error { channel.close(); return error }

    private func taking<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        await turn.take()
        defer { turn.give() }
        try Task.checkCancellation()
        return try await work()
    }

    private func ask(_ request: PhoneRequest, alone: Bool = true) async throws -> HostReply {
        if alone { return try await taking { try await ask(request, alone: false) } }
        do { try await channel.send(PhoneMessage.ask(request), limit: PhoneLink.requestLimit) } catch {
            // The Mac may have said why it hung up.
            throw (error as? PhoneLinkError)?.kind == .closed ? await inbox.failure ?? error : error
        }
        return try await reply()
    }

    private func reply(seconds: Double? = PhoneLink.answerSeconds) async throws -> HostReply {
        guard case .reply(let reply) = try await next(seconds) else { throw broken() }
        if case .failed(let reason) = reply { throw reason }
        return reply
    }

    private func piece() async throws -> Data {
        switch try await next(PhoneLink.answerSeconds) {
        case .piece(let data): return data
        case .reply(.failed(let reason)): throw reason
        case .reply: throw broken()
        }
    }

    private func next(_ seconds: Double?) async throws -> Inbox.Item {
        guard let seconds else { return try await inbox.take() }
        return try await channel.deadline(seconds, Self.late) { [inbox] in try await inbox.take() }
    }
}

/// Hands one item at a time from the reader to the request that waits for it. The reader stops while an item lies here,
/// so a slow disk slows the network down and doesn't fill the memory.
actor Inbox {
    enum Item: Sendable { case reply(HostReply), piece(Data) }
    private var item: Item?
    private var putter: CheckedContinuation<Void, Never>?
    private var taker: CheckedContinuation<Item, any Error>?
    private(set) var failure: (any Error)?

    func put(_ item: Item) async {
        if let taker { self.taker = nil; taker.resume(returning: item); return }
        self.item = item
        await withCheckedContinuation { putter = $0 }
    }

    func take() async throws -> Item {
        if let item {
            self.item = nil
            putter?.resume()
            putter = nil
            return item
        }
        if let failure { throw failure }
        return try await withCheckedThrowingContinuation { taker = $0 }
    }

    func fail(_ error: any Error) {
        failure = error
        taker?.resume(throwing: error)
        taker = nil
    }
}

/// Lets one request through at a time, in the order they came.
final class Turn: Sendable {
    private let state = Mutex((isTaken: false, waiting: [CheckedContinuation<Void, Never>]()))

    func take() async {
        await withCheckedContinuation { continuation in
            let isFree = state.withLock { state in
                if state.isTaken { state.waiting.append(continuation); return false }
                state.isTaken = true
                return true
            }
            if isFree { continuation.resume() }
        }
    }

    func give() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiting.isEmpty { state.isTaken = false; return nil }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}

private final class Flag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .acquiring) }
    func set() { value.store(true, ordering: .releasing) }
}
