import Foundation

/// Which queued jobs may start on this Mac. The list is kept in the state folder, outside every project, because a project can be
/// copied, received or edited, and must not be able to say of itself that a person agreed.
/// One entry allows one request, with one number, in one folder, to start once. The worker takes it back when it begins.
struct JobApprovals: Sendable {
    private struct Entry: Encodable { let project: String; let job: Int; let command: String; let allowed: Date }
    private let list: URL

    init(_ environment: [String: String]) throws {
        list = try LaneLock.stateDirectory(environment).appending(path: "approvals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: list, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func allow(_ project: URL, _ id: Int, _ request: JobRequest) throws {
        let root = try ProjectStore.realPath(project), encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let entry = try encoder.encode(Entry(project: root, job: id, command: request.command, allowed: .now))   // for people. Only the name counts.
        try JobFolder.replace(file(root, id, request), with: entry, durable: true)
    }

    func allows(_ project: URL, _ id: Int, _ request: JobRequest) -> Bool {
        guard let root = try? ProjectStore.realPath(project), let file = try? file(root, id, request) else { return false }
        return (try? Disk.item(file.path))??.isFile == true
    }

    func forget(_ project: URL, _ id: Int, _ request: JobRequest) {
        guard let root = try? ProjectStore.realPath(project), let file = try? file(root, id, request) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    private func file(_ root: String, _ id: Int, _ request: JobRequest) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // A path never holds a zero byte, so the parts can't run into each other.
        return list.appending(path: FileHash.sha256(Data("\(root)\0\(id)\0".utf8) + (try encoder.encode(request))) + ".json")
    }
}
