import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The phone's two P-256 keys. One proves who is connecting. The other approves jobs, and only after the person confirms.
public protocol PhoneKeys: Sendable {
    /// Public keys, in X9.63 form.
    var connectionKey: Data { get }
    var approvalKey: Data { get }
    /// ECDSA with SHA-256, as 64 raw bytes. Asks nothing.
    func signConnection(_ statement: Data) throws -> Data
    /// The same, after Face ID, Touch ID or the passcode. `reason` is shown to the person.
    func signApproval(_ statement: Data, reason: String) async throws -> Data
}

/// Keys that never leave the Secure Enclave. The store holds only encrypted copies that work on this device alone.
public struct SecureEnclavePhoneKeys: PhoneKeys {
    public let connectionKey: Data
    public let approvalKey: Data
    private let connection: Data
    private let approval: Data
    private static let items = (connection: "connection-key", approval: "approval-key")

    /// Loads the keys, making them on first use.
    public init(store: any PhoneLinkStore) throws {
        guard SecureEnclave.isAvailable else { throw PhoneLinkError(.keys, "This device has no Secure Enclave, so it can't pair.") }
        let first = try Self.load(Self.items.connection, store, accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, flags: .privateKeyUsage)
        let second = try Self.load(Self.items.approval, store, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags: [.privateKeyUsage, .userPresence])
        connection = first.dataRepresentation
        approval = second.dataRepresentation
        connectionKey = first.publicKey.x963Representation
        approvalKey = second.publicKey.x963Representation
    }

    /// Forgets both keys. Every Mac must be paired again.
    public static func reset(store: any PhoneLinkStore) throws {
        try store.delete(items.connection)
        try store.delete(items.approval)
    }

    private static func load(_ item: String, _ store: any PhoneLinkStore, accessible: CFString,
                             flags: SecAccessControlCreateFlags) throws -> SecureEnclave.P256.Signing.PrivateKey {
        if let saved = try store.read(item) {
            do { return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: saved) }
            catch { throw PhoneLinkError(.keys, "The keys of this device can't be used any more. Reset pairing, then pair again.") }
        }
        guard let access = SecAccessControlCreateWithFlags(nil, accessible, flags, nil) else {
            throw PhoneLinkError(.keys, "The keys of this device could not be made.")
        }
        do {
            let made = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            try store.write(made.dataRepresentation, item: item)
            return made
        } catch let error as PhoneLinkError { throw error } catch { throw PhoneLinkError(.keys, "The keys of this device could not be made.") }
    }

    public func signConnection(_ statement: Data) throws -> Data {
        do { return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: connection).signature(for: statement).rawRepresentation }
        catch { throw PhoneLinkError(.keys, "This device could not sign in to the Mac.") }
    }

    public func signApproval(_ statement: Data, reason: String) async throws -> Data {
        let approval = approval
        // Signing waits for the person, so it gets a thread of its own. The new context means that every approval asks.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let context = LAContext()
                context.localizedReason = reason
                do {
                    let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: approval, authenticationContext: context)
                    continuation.resume(returning: try key.signature(for: statement).rawRepresentation)
                } catch { continuation.resume(throwing: PhoneLinkError(.keys, "Nothing was approved, because it was not confirmed with Face ID, Touch ID or the passcode.")) }
            }
        }
    }
}
