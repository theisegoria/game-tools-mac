import Darwin
import Foundation

/// Follows links and `..` the way the system does and returns the name as stored on disk, including letter case.
enum RealPath {
    /// nil when the file does not exist or cannot be reached.
    static func existing(_ path: String) -> String? {
        guard !path.utf8.contains(0), let c = realpath(path, nil) else { return nil }
        defer { free(c) }
        return String(cString: c)
    }

    /// The real path of a file that may not exist yet. nil when it cannot be decided safely: a missing folder
    /// followed by `..`, or a link that points nowhere.
    static func possiblyNew(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var tail: [String] = []
        while true {
            let head = "/" + parts.joined(separator: "/")
            if let real = existing(head) {
                if tail.isEmpty { return real }
                var info = stat()
                guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
                return (real == "/" ? "" : real) + "/" + tail.joined(separator: "/")
            }
            var info = stat()
            // Something is there but it has no real path: a dangling link, a loop or a closed folder.
            if lstat(head, &info) == 0 || (errno != ENOENT && errno != ENOTDIR) { return nil }
            guard let last = parts.popLast(), last != ".." else { return nil }
            if last != "." { tail.insert(last, at: 0) }
        }
    }

    /// Compares whole names byte by byte. Both must already be real paths.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        if path.utf8.elementsEqual(folder.utf8) { return true }
        return path.utf8.starts(with: (folder.hasSuffix("/") ? folder : folder + "/").utf8)
    }
}
