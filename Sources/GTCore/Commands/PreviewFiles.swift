import CryptoKit
import Darwin
import Foundation

/// Pictures for people and agents to look at, in .gametools/previews. They are a cache: the name holds the content's hash, so the same
/// picture is never written twice, and the oldest ones go when there are too many. Unlike staging, the next command leaves them alone.
public enum PreviewFiles {
    static let folder = ".gametools/previews"

    public static func save(_ png: Data, label: String, _ project: any ProjectAccess) throws -> OutputFile {
        try save(png, label: label, project, keepFiles: 200, keepBytes: 200 << 20)
    }

    static func save(_ png: Data, label: String, _ project: any ProjectAccess, keepFiles: Int, keepBytes: Int64) throws -> OutputFile {
        let hash = FileHash.sha256(png), path = "\(folder)/\(label)-\(hash.prefix(16)).png"
        let root = try ProjectStore.realPath(project.root), place = root + "/" + path
        // The folder could have come with the project, as a link to somewhere else.
        guard try ProjectPath.hasNoLinks(root: root, path) else { throw ProjectPath.unsafe(folder) }
        if try Disk.item(place)?.isFile == true, (try? FileHash.sha256(of: URL(filePath: place))) == hash {
            utimes(place, nil)   // used again, so it counts as new
        } else {
            try Disk.makeFolder(root + "/" + folder)
            try png.write(to: URL(filePath: place), options: .atomic)
        }
        tidy(root + "/" + folder, keep: place, keepFiles, keepBytes)
        return OutputFile(path: path, size: png.count, sha256: hash)
    }

    /// Keeps the newest. What isn't a picture of ours stays.
    private static func tidy(_ folder: String, keep: String, _ files: Int, _ bytes: Int64) {
        let all = ((try? Disk.names(in: folder)) ?? []).filter { $0.hasSuffix(".png") }.compactMap { name -> (path: String, item: Disk.Item)? in
            let path = folder + "/" + name
            return (try? Disk.item(path)).flatMap { $0 }.flatMap { $0.isFile ? (path, $0) : nil }
        }.sorted { $0.path == keep || $1.path != keep && $0.item.modified > $1.item.modified }
        var size: Int64 = 0
        for (index, entry) in all.enumerated() {
            size += entry.item.size
            if index > 0, index >= files || size > bytes { unlink(entry.path) }
        }
    }
}
