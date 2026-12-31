import Foundation
import Security

/// The Mac's self-signed certificate and its private key. Paired phones accept this certificate and no other.
public struct HostIdentity: @unchecked Sendable {   // SecIdentity never changes
    let identity: SecIdentity
    /// SHA-256 of the certificate in DER form, in lowercase hexadecimal.
    public let certificate: String

    /// Reads PKCS#12 bytes without adding anything to a keychain.
    static func read(_ data: Data, passphrase: String) throws -> HostIdentity {
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: passphrase, kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let found = (items as? [[String: Any]])?.first?[kSecImportItemIdentity as String],
              CFGetTypeID(found as CFTypeRef) == SecIdentityGetTypeID() else {
            throw PhoneLinkError(.certificate, "The Mac's certificate could not be read (\(status)).")
        }
        let identity = unsafeDowncast(found as AnyObject, to: SecIdentity.self)
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
            throw PhoneLinkError(.certificate, "The Mac's certificate could not be read.")
        }
        return HostIdentity(identity: identity, certificate: PhoneLink.sha256(SecCertificateCopyData(certificate) as Data))
    }

    #if os(macOS)
    private static let item = "certificate-passphrase"
    private static let fileName = "phone-link.p12"

    /// Loads the certificate from `folder`, making it on first use. This runs `/usr/bin/openssl` and can take some seconds.
    /// The passphrase is saved before the file appears, so a crash never leaves a file nobody can open.
    public static func loadOrCreate(folder: URL, store: any PhoneLinkStore) throws -> HostIdentity {
        let fm = FileManager.default, file = folder.appending(path: fileName)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fm.fileExists(atPath: file.path) {
            guard let saved = try store.read(item) else {
                throw PhoneLinkError(.certificate, "The Mac's certificate is there, but its passphrase is missing. Reset pairing to make a new one.")
            }
            return try read(Data(contentsOf: file), passphrase: String(decoding: saved, as: UTF8.self))
        }
        let work = folder.appending(path: ".making-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let key = work.appending(path: "key.pem"), certificate = work.appending(path: "certificate.pem")
        let secret = work.appending(path: "passphrase"), archive = work.appending(path: fileName)
        let passphrase = PhoneLink.hex(PhoneLink.random32())
        guard fm.createFile(atPath: secret.path, contents: Data(passphrase.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw PhoneLinkError(.storage, "The Mac's certificate could not be made.")
        }
        // Anyone on the network can read the subject, so it names no person and no Mac.
        try openssl(["req", "-newkey", "rsa:3072", "-x509", "-sha256", "-days", "3650", "-nodes", "-subj", "/CN=Game Tools",
                     "-keyout", key.path, "-out", certificate.path])
        try openssl(["pkcs12", "-export", "-inkey", key.path, "-in", certificate.path, "-out", archive.path, "-passout", "file:\(secret.path)"])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        let made = try read(Data(contentsOf: archive), passphrase: passphrase)
        try store.write(Data(passphrase.utf8), item: item)
        try fm.moveItem(at: archive, to: file)
        return made
    }

    /// Forgets the certificate. Every phone must pair again.
    public static func reset(folder: URL, store: any PhoneLinkStore) throws {
        let file = folder.appending(path: fileName)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        try store.delete(item)
    }

    private static func openssl(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/openssl")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw PhoneLinkError(.certificate, "The Mac's certificate could not be made.") }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PhoneLinkError(.certificate, "The Mac's certificate could not be made (openssl ended with \(process.terminationStatus)).")
        }
    }
    #endif
}
