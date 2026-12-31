import Darwin
import Foundation

/// Standard output and standard error of the program. FileHandle.write raises an exception that Swift cannot catch when they are closed or full.
public enum ProgramOutput {
    /// Call it before any file is opened. A closed standard stream would lend its number to the next file, and text would then land in that file.
    /// Opened for reading only, the number is taken and every write to it still fails.
    public static func holdClosedStreams() {
        for fd in STDIN_FILENO...STDERR_FILENO where fcntl(fd, F_GETFD) < 0 { _ = open("/dev/null", O_RDONLY) }
    }

    /// Writes everything, or says why not and ends the program with 1: whoever reads the answer must not take a part for the whole.
    public static func write(_ data: Data) {
        do { try write(data, to: STDOUT_FILENO) } catch {
            message(Data("error: The answer could not be written: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Nobody is left to tell when this fails, and the exit code still says how the command went.
    public static func message(_ data: Data) { try? write(data, to: STDERR_FILENO) }

    static func write(_ data: Data, to fd: Int32) throws {
        var rest = data[...]
        while !rest.isEmpty {
            let n = rest.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n > 0 { rest = rest.dropFirst(n); continue }
            let code = errno
            switch code {
            case EINTR: continue
            case EAGAIN:        // a pipe that someone else made non-blocking, and that is full now
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, -1)
            default: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
    }
}
