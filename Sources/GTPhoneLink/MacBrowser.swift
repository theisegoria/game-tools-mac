import Foundation
import Network

/// A Mac that runs Game Tools on this network. Anyone can claim to be one: trust comes only from the certificate.
public struct NearbyMac: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let endpoint: NWEndpoint
}

public final class MacBrowser: Sendable {
    private let browser = NWBrowser(for: .bonjourWithTXTRecord(type: PhoneLink.serviceType, domain: nil), using: NWParameters())
    private let queue = DispatchQueue(label: "gametools.phone-link.browser")

    public init() {}

    /// Calls `update` with the whole list whenever it changes. Call this once.
    public func start(_ update: @escaping @Sendable ([NearbyMac]) -> Void) {
        browser.browseResultsChangedHandler = { results, _ in
            update(results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      let id = record["mac"].flatMap(UUID.init) else { return nil }
                return NearbyMac(id: id, name: name, endpoint: result.endpoint)
            }.sorted { $0.name < $1.name })
        }
        browser.start(queue: queue)
    }

    public func stop() { browser.cancel() }

    static func find(_ mac: UUID, seconds: Double = 10) async throws -> NWEndpoint {
        let browser = MacBrowser(), race = Race<NWEndpoint>()
        defer { browser.stop() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.begin(continuation)
                browser.start { macs in
                    if let found = macs.first(where: { $0.id == mac }) { race.finish(.success(found.endpoint)) }
                }
                let timer = Task {
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    race.finish(.failure(PhoneLinkError(.timedOut, "The Mac was not found. Game Tools must be open on it, both must be on the same network, and Local Network must be allowed in Settings.")))
                }
                race.whenFinished { timer.cancel() }
            }
        } onCancel: { race.finish(.failure(PhoneLinkError(.cancelled, "This was cancelled."))) }
    }
}
