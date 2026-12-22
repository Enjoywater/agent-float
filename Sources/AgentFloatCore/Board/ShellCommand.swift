import Darwin
import Foundation
import Synchronization

/// Run one user-typed command line with a deadline and an output cap.
/// ProcessCommandRunner has neither and signals only its direct child, which here is just the shell;
/// give the command its own process group so everything it started can be stopped together.
public struct ShellCommand: Sendable {
    private let timeout: Duration
    private let outputLimit: Int

    public init(timeout: Duration = .seconds(20), outputLimit: Int = 1 << 20) {
        self.timeout = timeout
        self.outputLimit = outputLimit
    }

    /// Return stdout of a command that exited with 0. The process is already gone when this returns or throws.
    public func run(_ command: String) async throws -> Data {
        let run = ShellRun()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The run blocks its thread while waiting, so keep it off the cooperative pool.
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try run.run(command, timeout: timeout, outputLimit: outputLimit) })
                }
            }
        } onCancel: {
            run.cancel()
        }
    }
}

private final class ShellRun: Sendable {
    private struct State {
        /// Also the process group; zero before launch and after reaping, when the number may belong to others.
        var pid: pid_t = 0
        var cancelled = false
    }

    private static let pollInterval: Duration = .milliseconds(50)
    /// A background descendant may hold the pipe open forever; stop waiting for it soon after the shell exits.
    private static let drainGrace: Duration = .milliseconds(500)
    private static let killDelay: Duration = .seconds(2)

    private let state = Mutex(State())

    /// Signal from the caller's thread so quitting the app still reaches the command.
    func cancel() {
        state.withLock {
            $0.cancelled = true
            if $0.pid > 0 { kill(-$0.pid, SIGTERM) }
        }
    }

    func run(_ command: String, timeout: Duration, outputLimit: Int) throws -> Data {
        var pipe: [Int32] = [0, 0]
        guard Darwin.pipe(&pipe) == 0 else { throw BoardReadError.launchFailed }
        let (reader, writer) = (pipe[0], pipe[1])
        defer { close(reader) }
        for descriptor in pipe { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(reader, F_SETFL, O_NONBLOCK)
        do {
            // Close our writer after launch so the command's exit produces EOF.
            defer { close(writer) }
            try launch(command, stdout: writer)
        }
        do {
            let output = try collect(from: reader, until: ContinuousClock.now + timeout, limit: outputLimit)
            // Helpers left running by a successful command may be intended.
            reap()
            return output
        } catch {
            stop()
            throw error
        }
    }

    private func launch(_ command: String, stdout: Int32) throws {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Dispatch threads block most signals and children inherit that mask; without a reset SIGTERM would be ignored.
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT
        ))

        let arguments = Self.cStrings(["sh", "-c", command])
        let environment = Self.cStrings(ProcessInfo.processInfo.environment.map { "\($0)=\($1)" })
        defer { (arguments + environment).forEach { free($0) } }
        try state.withLock { state in
            guard !state.cancelled else { throw CancellationError() }
            guard posix_spawn(&state.pid, "/bin/sh", &actions, &attributes, arguments, environment) == 0 else {
                state.pid = 0
                throw BoardReadError.launchFailed
            }
        }
    }

    private static func cStrings(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] {
        strings.map { string -> UnsafeMutablePointer<CChar>? in strdup(string) } + [nil]
    }

    private func collect(from reader: Int32, until deadline: ContinuousClock.Instant, limit: Int) throws -> Data {
        var output = Data()
        var isOpen = true
        var drainDeadline: ContinuousClock.Instant?
        while true {
            // Check exit before reading, so the final read cannot miss bytes written just before it.
            let succeeded = exitedCleanly
            if isOpen { isOpen = try drain(reader, into: &output, limit: limit) }
            if state.withLock({ $0.cancelled }) { throw CancellationError() }
            let now = ContinuousClock.now
            if let succeeded {
                guard succeeded else { throw BoardReadError.exited }
                let drained = drainDeadline ?? now + Self.drainGrace
                drainDeadline = drained
                if !isOpen || now >= drained { return output }
            } else if now >= deadline {
                throw BoardReadError.timedOut
            }
            wait(for: isOpen ? reader : -1)
        }
    }

    /// Return false once the pipe reached EOF.
    private func drain(_ reader: Int32, into output: inout Data, limit: Int) throws -> Bool {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(reader, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer[0..<count])
                guard output.count <= limit else { throw BoardReadError.tooLarge }
            } else if count == 0 {
                return false
            } else if errno != EINTR {
                return errno == EAGAIN
            }
        }
    }

    /// Wake early for output; poll ignores a negative descriptor and then only sleeps.
    private func wait(for reader: Int32) {
        var descriptor = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
        _ = poll(&descriptor, 1, Int32(Self.pollInterval / .milliseconds(1)))
    }

    /// Whether the shell exited with 0; nil while it runs.
    /// Observe without reaping: the pid must stay reserved while the group can still be signalled.
    private var exitedCleanly: Bool? {
        var info = siginfo_t()
        let pid = state.withLock { $0.pid }
        guard waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid else { return nil }
        return info.si_code == CLD_EXITED && info.si_status == 0
    }

    private func stop() {
        let pid = state.withLock { $0.pid }
        guard pid > 0 else { return }
        kill(-pid, SIGTERM)
        let deadline = ContinuousClock.now + Self.killDelay
        // Signal 0 fails once nothing but the unreaped shell is left; descendants can outlive it.
        while kill(-pid, 0) == 0, ContinuousClock.now < deadline { wait(for: -1) }
        kill(-pid, SIGKILL)
        reap()
    }

    private func reap() {
        state.withLock { state in
            while waitpid(state.pid, nil, 0) < 0, errno == EINTR {}
            state.pid = 0
        }
    }
}
