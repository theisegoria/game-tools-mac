import Darwin
import Foundation

/// The folder for what is shared by all projects on this Mac.
enum StateFolder {
    static func url(_ environment: [String: String]) -> URL {
        if let path = environment["GAMETOOLS_STATE_DIR"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return URL.applicationSupportDirectory.appending(path: "GameTools", directoryHint: .isDirectory)
    }
}

/// Which files outside a project it may read on this Mac. The list is kept in the state folder, like the one of the jobs that may start:
/// a project can be copied, received or edited, and must not be able to say of itself that a person agreed.
/// One entry allows one path for one project folder.
struct LinkApprovals: Sendable {
    private struct Entry: Encodable { let project: String; let file: String; let allowed: Date }
    private let list: String

    init(_ environment: [String: String]) { list = StateFolder.url(environment).appending(path: "links").path(percentEncoded: false) }

    func allows(_ file: String, in project: String) -> Bool { (try? Disk.item(entry(file, project)))??.isFile == true }

    func allow(_ file: String, in project: String) throws {
        try FileManager.default.createDirectory(atPath: list, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let place = try ProjectStore.realPath(URL(filePath: list)) + "/" + name(file, project)
        try Disk.replaceFile(place, with: encoder.encode(Entry(project: project, file: file, allowed: .now)), temporary: place + ".new", full: true)   // for people. Only the name counts.
    }

    func forget(_ file: String, in project: String) { unlink(entry(file, project)) }

    private func entry(_ file: String, _ project: String) -> String { list + "/" + name(file, project) }
    /// A path never holds a zero byte, so the parts can't run into each other.
    private func name(_ file: String, _ project: String) -> String { FileHash.sha256(Data("\(project)\0\(file)".utf8)) + ".json" }

    /// The full path of an asset's content. Everything that reads an asset, here and in the worker, gets its path from this one place:
    /// project.json is untrusted and could name any file of this user. Throws "asset.notAllowed" for a file outside the project
    /// that no person on this Mac allowed, and "project.unsafePath" for a path that leaves the project in another way.
    func path(of asset: Asset, in project: String) throws -> String {
        guard asset.isLinked else {
            guard asset.path.hasPrefix("Assets/"), ProjectPath.isPlain(asset.path), try ProjectPath.hasNoLinks(root: project, asset.path) else { throw ProjectPath.unsafe(asset.path) }
            return project + "/" + asset.path
        }
        // A link on the way would lead to another file than the one that was agreed to.
        guard ProjectPath.isPlain(String(asset.path.dropFirst())), allows(asset.path, in: project), try ProjectPath.hasNoLinks(root: "", asset.path) else {
            throw CommandError("asset.notAllowed", "\(asset.name) is a file outside the project, and nobody on this Mac has allowed the project to read it.",
                               next: "See its path with asset.inspect. If it is right, a person can allow it with asset.allow.")
        }
        return asset.path
    }

    /// Checks a file that a person wants to link or allow, without reading it. Gives its real path.
    static func check(_ url: URL, _ kind: AssetKind?, project: String) throws -> String {
        let path = try ProjectStore.realPath(url), name = (path as NSString).lastPathComponent
        // The person agrees to what the question shows.
        guard !path.unicodeScalars.contains(where: { $0.properties.isBidiControl || [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }) else {
            throw CommandError("asset.unclearPath", "The path has characters that would hide or change what a question shows.", next: "Rename the file or its folder.")
        }
        guard let kind, (name as NSString).pathExtension.lowercased() == kind.fileExtension.lowercased(), let item = try Disk.item(path),
              kind.isFolder ? item.isFolder : item.isFile else {
            throw CommandError("asset.wrongKind", "\(name) is not a file of a kind that the tools here know.", next: "Link only the tools' own files.")
        }
        let key = path.lowercased() + "/"
        guard !key.hasPrefix(project.lowercased() + "/") else {
            throw CommandError("asset.insideProject", "\(name) is inside the project folder.", next: "Copy it in with asset.import.")
        }
        // Each user's temporary folder is below /private/var too.
        let isSystem = ["/system/", "/library/", "/usr/", "/bin/", "/sbin/", "/dev/", "/cores/", "/private/etc/", "/private/var/"].contains { key.hasPrefix($0) }
        guard !isSystem || key.hasPrefix("/private/var/folders/") else {
            throw CommandError("asset.systemFolder", "\(name) is in a folder of the system, so it can't be linked.", next: "Copy it in with asset.import.")
        }
        return path
    }
}
