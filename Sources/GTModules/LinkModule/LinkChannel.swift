import Darwin
import Foundation
import GTCore
import HapticComposerKit

/// One channel: the folder that a sender writes and one game reads. `StudioLink` does all the writing. This only looks,
/// and stops a send that would hurt another program. The files are described in STUDIOLINK.md of every studio.
struct LinkChannel: Sendable {
    /// Tests put their channels here, so that nothing reaches the folder a running game may be watching.
    @TaskLocal static var testRoot: URL?
    /// How long to wait for another sender. An agent must have its answer within 30 seconds.
    @TaskLocal static var patience: Duration = .seconds(10)
    /// The link keeps this many of each asset and removes older ones.
    static let kept = 32

    let name: String
    let root: URL
    /// The usual folder is made by the first send. One that was named must be there.
    private let mayMakeRoot: Bool
    var folder: URL { root.appending(path: name, directoryHint: .notDirectory) }

    init(_ name: String) throws {
        guard Self.isName(name) else {
            throw CommandError("usage.badName", "\"\(name)\" cannot be a channel. Use 1 to 64 of A-Z, a-z, 0-9, - and _.")
        }
        self.name = name
        // The same places as in StudioLink.
        if let given = Self.testRoot?.path ?? ProcessInfo.processInfo.environment["STUDIO_LINK_ROOT"] {
            guard given.hasPrefix("/") else { throw CommandError("link.badFolder", "STUDIO_LINK_ROOT must be a full path.") }
            (root, mayMakeRoot) = (URL(filePath: given, directoryHint: .notDirectory), false)
        } else {
            (root, mayMakeRoot) = (URL.applicationSupportDirectory.appending(path: "StudioLink", directoryHint: .notDirectory), true)
        }
    }

    static func isName(_ text: String) -> Bool { StudioLink.validName(text) }
    static func checksum(_ data: Data) -> UInt32 { StudioLink.checksum(data) }
    static func makePrivate(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    // MARK: Look

    /// Whether the channel's folder is there. A link or a folder that others can write to is refused, as in StudioLink.
    func exists() throws -> Bool {
        for place in [root, folder] {
            var info = stat()
            if lstat(place.path, &info) != 0 {
                guard errno == ENOENT else { throw CommandError("link.badFolder", "\(place.path) cannot be read: \(String(cString: strerror(errno))).") }
                if place == root, !mayMakeRoot { throw CommandError("link.badFolder", "There is no folder at \(root.path).", next: "Make it, or leave out STUDIO_LINK_ROOT.") }
                return false
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
                throw CommandError("link.badFolder", "\(place.path) must be a real folder of your own that nobody else can write to, not a link.")
            }
        }
        return true
    }

    struct Entry: Equatable { let seq: UInt64; let kind, id: String }

    /// What the channel holds, oldest first. The list is replaced in one step, so it is never half new.
    func entries() throws -> [Entry] {
        guard let (data, _) = try read("head", limit: 4096 * 104) else { return [] }
        let damaged = CommandError("link.damaged", "The list of the channel \(name) is damaged.", next: "Use another channel.")
        guard data.last == 10 else { throw damaged }
        return try String(decoding: data, as: UTF8.self).split(separator: "\n").map { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let seq = UInt64(parts[0]) else { throw damaged }
            return Entry(seq: seq, kind: parts[1], id: parts[2])
        }
    }

    func ticket(_ seq: UInt64) throws -> (LinkTicket, Date) {
        guard let (data, date) = try read("ticket-\(seq).json", limit: 1024), let ticket = try? JSONDecoder().decode(LinkTicket.self, from: data) else {
            throw CommandError("link.damaged", "Ticket \(seq) of the channel \(name) cannot be read.", next: "Send the asset again.")
        }
        return (ticket, date)
    }

    func isAnswered(_ seq: UInt64) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: "ack-\(seq).json").path, &info) == 0
    }

    func answer(_ seq: UInt64) throws -> (status: String, message: String)? {
        do { return try StudioLink.status(channel: name, sequence: seq, root: Self.testRoot).map { ($0.status, $0.message) } } catch {
            throw CommandError("link.damaged", "The game's answer cannot be read: \(error.localizedDescription)")
        }
    }

    /// nil when there is no such file. Links are not followed.
    private func read(_ file: String, limit: Int) throws -> (Data, Date)? {
        let fd = open(folder.appending(path: file).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else {
            throw CommandError("link.damaged", "\(file) in the channel \(name) is not an ordinary file.", next: "Use another channel.")
        }
        let time = info.st_mtimespec
        return (try handle.readToEnd() ?? Data(), Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9))
    }

    /// Programs of this user that have the folder open. The C header keeps it open for as long as a game listens, and the
    /// link has no other sign of a listener. A terminal or a Finder window in the folder shows up too, so this gives names.
    func programs() -> [String] {
        var ids = [pid_t](repeating: 0, count: 256)
        let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, folder.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &ids, Int32(ids.count * MemoryLayout<pid_t>.size))
        guard size > 0 else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<pid_t>.size).filter { $0 > 0 }.map { id in
            var text = [UInt8](repeating: 0, count: 256)
            let length = proc_name(id, &text, UInt32(text.count))
            return "\(length > 0 ? String(decoding: text.prefix(Int(length)), as: UTF8.self) : "?") (\(id))"
        }.sorted()
    }

    // MARK: Before a send

    /// StudioLink waits for another sender without end, so wait here first, for a limited time.
    func waitForTurn() async throws {
        let fd = open(folder.appending(path: ".writer").path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return }   // Nobody has sent yet. StudioLink reports anything else.
        defer { close(fd) }
        let end = ContinuousClock.now + Self.patience
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { return }
            guard .now < end else {
                throw CommandError("link.busy", "Another program is still sending to the channel \(name). Nothing was sent.", next: "Try again, or use another channel.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// A send removes all but the last 32 of the same asset. Stop when a game still has to answer one of those.
    func checkUnanswered(kind: String, id: String) throws {
        let same = try entries().filter { $0.kind == kind && $0.id == id }
        guard same.dropLast(Self.kept - 1).contains(where: { !isAnswered($0.seq) }), !programs().isEmpty else { return }
        throw CommandError("link.unanswered", "The game has not answered the last \(Self.kept) sends of \(id), and another one would remove the oldest. Nothing was sent.",
                           next: "Wait for the game, or use another channel.")
    }

    /// Asked before anything is written, and again after a failure, because StudioLink doesn't always say that the disk is full.
    /// A disk that fills up during a send leaves the channel as it was, because its list is written last.
    func hasRoom(for file: URL) -> Bool {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.pathComponents.count > 1 { place.deleteLastPathComponent() }
        guard let free = try? place.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else { return true }
        return Self.size(file) + (1 << 20) <= free
    }

    static func size(_ url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true { return values.fileSize ?? 0 }
        var total = 0
        for case let item as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) ?? .init() {
            total += (try? item.resourceValues(forKeys: keys))?.fileSize ?? 0
        }
        return total
    }

    // MARK: Errors

    static let diskFull = CommandError("link.diskFull", "There is not enough room on the disk. The game keeps what it has.", next: "Free some space, then send again.")

    /// A kit's error in this app's words.
    static func failure(_ error: any Error, _ asset: String) -> any Error {
        if error is CommandError || error is CancellationError { return error }
        var next: NSError? = error as NSError
        while let e = next {
            if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError || e.domain == NSPOSIXErrorDomain && [Int(ENOSPC), Int(EDQUOT)].contains(e.code) { return diskFull }
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return CommandError("link.cannotSend", "\"\(asset)\" was not sent: \(error.localizedDescription)", next: "The game keeps what it has. Check the asset, then try again.")
    }
}
