import Foundation
import Network
import Security
import Synchronization

/// One frame: 4 bytes with the length of the content, big-endian, one byte with its kind, then the content.
enum Frame: Sendable {
    case json(Data)     // kind 1
    case piece(Data)    // kind 2, part of a file
}

/// Reads and writes frames on one TLS connection.
final class Channel: Sendable {
    private struct Opening { var state = NWConnection.State.setup; var waiter: CheckedContinuation<Void, any Error>? }
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let opening = Mutex(Opening())

    init(_ connection: NWConnection, queue: DispatchQueue) { self.connection = connection; self.queue = queue }

    /// Starts the connection and returns when TLS is up. Call it once.
    func open(seconds: Double) async throws {
        connection.stateUpdateHandler = { [weak self] found in
            guard let self else { return }
            var next = found
            // These never get better by waiting: a refused certificate, and a Mac where nothing listens.
            if case .waiting(let error) = found {
                if case .tls = error { next = .failed(error) }
                if case .posix(.ECONNREFUSED) = error { next = .failed(error) }
            }
            let waiter = opening.withLock { opening -> CheckedContinuation<Void, any Error>? in
                if case .failed = opening.state { return nil }
                opening.state = next
                switch next {
                case .ready, .failed, .cancelled: defer { opening.waiter = nil }; return opening.waiter
                default: return nil
                }
            }
            if case .failed = next { connection.cancel() }
            if let waiter { Channel.resume(waiter, next) }
        }
        connection.start(queue: queue)
        let late = PhoneLinkError(.timedOut, "The other device did not answer. Both must be on the same network, and Local Network must be allowed in Settings.")
        try await deadline(seconds, late) {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, any Error>) in
                let settled = self.opening.withLock { opening -> NWConnection.State? in
                    switch opening.state {
                    case .ready, .failed, .cancelled: return opening.state
                    default: opening.waiter = waiter; return nil
                    }
                }
                if let settled { Channel.resume(waiter, settled) }
            }
        }
    }

    private static func resume(_ waiter: CheckedContinuation<Void, any Error>, _ state: NWConnection.State) {
        switch state {
        case .ready: waiter.resume()
        case .failed(.tls): waiter.resume(throwing: PhoneLinkError(.certificate, "This is not the Mac you paired with: its certificate is a different one. Pair again if you reset it."))
        case .failed: waiter.resume(throwing: PhoneLinkError(.closed, "The Mac could not be reached."))
        default: waiter.resume(throwing: closed)
        }
    }

    static let closed = PhoneLinkError(.closed, "The connection was closed.")

    func close() { connection.cancel() }

    /// Runs `work`, and throws `error` if it takes longer than `seconds`. The wait ends then even when `work` doesn't, such as a person deciding.
    /// Unless `closes` is false the connection closes too, because half a message may be on its way. Cancelling the task always closes it.
    func deadline<T: Sendable>(_ seconds: Double, _ error: PhoneLinkError, closes: Bool = true,
                               _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = Race<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.begin(continuation)
                let worker = Task {
                    do { race.finish(.success(try await work())) } catch { race.finish(.failure(error)) }
                }
                let timer = Task { [connection] in
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    if race.finish(.failure(error)), closes { connection.cancel() }
                }
                race.whenFinished { worker.cancel(); timer.cancel() }
            }
        } onCancel: {
            if race.finish(.failure(PhoneLinkError(.cancelled, "This was cancelled."))) { connection.cancel() }
        }
    }

    // MARK: Sending

    /// Frames from different tasks don't mix: each goes out in one piece.
    func send(_ frame: Frame) async throws {
        let (kind, content): (UInt8, Data) = switch frame { case .json(let data): (1, data); case .piece(let data): (2, data) }
        var bytes = withUnsafeBytes(of: UInt32(content.count).bigEndian) { Data($0) }
        bytes.append(kind)
        bytes.append(content)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if error == nil { continuation.resume() } else { continuation.resume(throwing: Channel.closed) }
            })
        }
    }

    func send(_ message: some Encodable & Sendable, limit: Int = PhoneLink.answerLimit) async throws {
        let data = try Wire.encode(message)
        guard data.count <= limit else { throw PhoneLinkError(.tooLarge, "This is too much to send at once.") }
        try await deadline(PhoneLink.answerSeconds, PhoneLinkError(.timedOut, "The other device stopped reading.")) { try await self.send(.json(data)) }
    }

    // MARK: Receiving

    /// A length outside the limits ends the connection before any of the content is read.
    func receive(limit: Int) async throws -> Frame {
        let head = try await receive(exactly: 5)
        let length = head.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        switch head.last {
        case 1:
            guard length >= 2, length <= limit else { throw PhoneLinkError(.tooLarge, "A message was larger than allowed.") }
            return .json(try await receive(exactly: length))
        case 2:
            guard length >= 1, length <= PhoneLink.pieceLimit else { throw PhoneLinkError(.tooLarge, "A piece of a file was larger than allowed.") }
            return .piece(try await receive(exactly: length))
        default: throw Wire.notUnderstood
        }
    }

    func receive<T: Decodable>(_ type: T.Type, limit: Int) async throws -> T {
        guard case .json(let data) = try await receive(limit: limit) else { throw Wire.notUnderstood }
        return try Wire.decode(type, data)
    }

    func receivePiece() async throws -> Data {
        guard case .piece(let data) = try await receive(limit: PhoneLink.greetingLimit) else { throw Wire.notUnderstood }
        return data
    }

    private func receive(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                if let data, data.count == count { continuation.resume(returning: data) } else { continuation.resume(throwing: Channel.closed) }
            }
        }
    }

    /// Reads and drops what still comes, until the other side closes, so that the last message isn't lost to a reset.
    func drain(seconds: Double) async {
        _ = try? await deadline(seconds, Channel.closed) { [connection] in
            while await withCheckedContinuation({ (continuation: CheckedContinuation<Bool, Never>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
                    continuation.resume(returning: data != nil && !complete && error == nil)
                }
            }) {}
        }
    }
}

/// The first result wins. Later ones are dropped.
final class Race<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, any Error>?
        var early: Result<T, any Error>?
        var done = false
        var cleanup: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    func begin(_ continuation: CheckedContinuation<T, any Error>) {
        let early = state.withLock { state in
            if state.early == nil { state.continuation = continuation }
            return state.early
        }
        if let early { continuation.resume(with: early) }
    }

    @discardableResult func finish(_ result: Result<T, any Error>) -> Bool {
        let (won, waiting, cleanup) = state.withLock { state -> (Bool, CheckedContinuation<T, any Error>?, (@Sendable () -> Void)?) in
            if state.done { return (false, nil, nil) }
            state.done = true
            if state.continuation == nil { state.early = result }
            defer { state.continuation = nil; state.cleanup = nil }
            return (true, state.continuation, state.cleanup)
        }
        waiting?.resume(with: result)
        cleanup?()
        return won
    }

    func whenFinished(_ work: @escaping @Sendable () -> Void) {
        let done = state.withLock { state in
            if !state.done { state.cleanup = work }
            return state.done
        }
        if done { work() }
    }
}

enum LinkTLS {
    /// Accepts exactly the certificate with this SHA-256. It is checked before the phone sends anything of its own.
    static func client(certificate: String, queue: DispatchQueue) -> NWParameters {
        let tls = options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let trust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { complete(false); return }
            complete(PhoneLink.sha256(SecCertificateCopyData(leaf) as Data) == certificate)   // neither side is a secret
        }, queue)
        return parameters(tls)
    }

    static func server(_ identity: HostIdentity) throws -> NWParameters {
        let tls = options()
        guard let identity = sec_identity_create(identity.identity) else { throw PhoneLinkError(.certificate, "The Mac's certificate could not be used.") }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        return parameters(tls)
    }

    private static func options() -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        // Every connection checks the certificate again.
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
        return tls
    }

    private static func parameters(_ tls: NWProtocolTLS.Options) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // A phone that left the network is noticed after about a minute.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }
}
