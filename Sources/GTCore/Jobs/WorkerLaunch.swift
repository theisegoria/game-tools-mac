import Foundation

enum WorkerLaunch {
    static let lockVariable = "GAMETOOLS_JOB_LOCK_FD"

    /// Starts a worker in its own session, so it outlives this process. The worker inherits the job's lock,
    /// so there is no moment when a started job looks dead.
    static func start(_ executable: URL, folder: JobFolder, lock: FileLock, environment: [String: String]) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }

        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, folder.log.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addinherit_np(&actions, lock.fd)

        // Everything else is closed in the worker, and signals go back to normal.
        var defaults = sigset_t(), mask = sigset_t()
        sigfillset(&defaults); sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var variables = environment
        variables[lockVariable] = String(lock.fd)
        var arguments: [UnsafeMutablePointer<CChar>?] = [executable.path, "worker", folder.url.path].map { strdup($0) } + [nil]
        var pairs: [UnsafeMutablePointer<CChar>?] = variables.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (arguments + pairs).forEach { free($0) } }

        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable.path, &actions, &attributes, &arguments, &pairs)
        guard code == 0 else {
            throw CommandError("job.cannotStart", "The worker could not start: \(String(cString: strerror(code))).", log: folder.logPath)
        }
        return pid
    }
}
