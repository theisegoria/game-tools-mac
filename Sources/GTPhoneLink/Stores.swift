import Foundation
import Security
import Synchronization

/// Where the link keeps what must last: the paired phones or Macs, keys and the passphrase of the certificate. The app supplies the place.
public protocol PhoneLinkStore: Sendable {
    func read(_ item: String) throws -> Data?
    func write(_ data: Data, item: String) throws
    func delete(_ item: String) throws
}

/// For tests and previews. Nothing lasts.
public final class MemoryPhoneLinkStore: PhoneLinkStore {
    private let items = Mutex([String: Data]())
    public init() {}
    public func read(_ item: String) throws -> Data? { items.withLock { $0[item] } }
    public func write(_ data: Data, item: String) throws { items.withLock { $0[item] = data } }
    public func delete(_ item: String) throws { items.withLock { $0[item] = nil } }
}

/// The Keychain, on this device only: never synced, and of no use in a backup of another device.
public struct KeychainPhoneLinkStore: PhoneLinkStore {
    public let service: String
    public init(service: String) { self.service = service }

    private func query(_ item: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: item]
    }

    public func read(_ item: String) throws -> Data? {
        var query = query(item), result: CFTypeRef?
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PhoneLinkError(.storage, "The Keychain could not be read (\(status)).") }
        return data
    }

    public func write(_ data: Data, item: String) throws {
        var added = query(item)
        added[kSecValueData as String] = data
        added[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(added as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query(item) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw PhoneLinkError(.storage, "The Keychain could not be written (\(status)).") }
    }

    public func delete(_ item: String) throws {
        let status = SecItemDelete(query(item) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PhoneLinkError(.storage, "The Keychain item could not be removed (\(status)).") }
    }
}

/// A phone the Mac's user said yes to.
public struct PairedPhone: Codable, Hashable, Identifiable, Sendable {
    /// SHA-256 of the connection key, so no phone can take the place of another.
    public let id: String
    public let name: String
    /// Public keys, in X9.63 form.
    public let connectionKey: Data
    public let approvalKey: Data
    public let pairedAt: Date

    init(name: String, connectionKey: Data, approvalKey: Data, pairedAt: Date) {
        id = PairedPhone.id(of: connectionKey)
        self.name = name; self.connectionKey = connectionKey; self.approvalKey = approvalKey; self.pairedAt = pairedAt
    }
    static func id(of connectionKey: Data) -> String { PhoneLink.sha256(connectionKey) }
}

/// A Mac this phone has paired with, and the only certificate it accepts from it.
public struct PairedMac: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let certificate: String
    public let pairedAt: Date
}

/// The phone's list of Macs.
public struct PairedMacs: Sendable {
    private let list: SavedList<PairedMac>
    public init(store: any PhoneLinkStore) { list = SavedList(store: store, item: "paired-macs") }
    /// The newest first.
    public func all() throws -> [PairedMac] { try list.all().sorted { $0.pairedAt > $1.pairedAt } }
    func save(_ mac: PairedMac) throws { try list.save(mac) }
    /// Forgets the Mac here. The Mac keeps the phone in its own list until someone removes it there.
    public func remove(_ id: PairedMac.ID) throws { try list.remove(id) }
}

/// A list kept as one item. A damaged list is an error, not an empty list.
struct SavedList<Element: Codable & Identifiable & Sendable>: Sendable where Element.ID: Sendable {
    let store: any PhoneLinkStore
    let item: String

    func all() throws -> [Element] {
        guard let data = try store.read(item) else { return [] }
        do { return try JSONDecoder().decode([Element].self, from: data) }
        catch { throw PhoneLinkError(.storage, "The list of paired devices is damaged.") }
    }
    func save(_ element: Element) throws { try store.write(try Wire.encode(try all().filter { $0.id != element.id } + [element]), item: item) }
    func remove(_ id: Element.ID) throws { try store.write(try Wire.encode(try all().filter { $0.id != id }), item: item) }
}
