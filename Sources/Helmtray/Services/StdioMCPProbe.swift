import Darwin
import Foundation
import os

/// Launches a stdio MCP server just long enough to read its `tools/list`.
///
/// The server runs in its own process group (so `npx`/`uvx` wrappers and their children are covered),
/// with stdin/stdout piped and stderr discarded. However the probe ends — success, error, timeout or
/// cancellation — the whole group gets SIGTERM, then SIGKILL, and the child is reaped: no orphans.
enum StdioMCPProbe {
    /// Extra directories searched after `PATH`: apps launched from Finder get a minimal `PATH`.
    static let fallbackSearchPaths = [
        "/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.bun/bin", "~/.cargo/bin", "~/.volta/bin",
        "/usr/bin", "/bin", "/usr/sbin", "/sbin",
    ]
    static let termGracePeriod: Duration = .milliseconds(300)

    static func listTools(
        command: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String?,
        timeout: Duration
    ) async throws -> MCPToolsListing {
        let cancellation = Cancellation()
        let deadline = ContinuousClock.now + timeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try run(command: command, arguments: arguments, environment: environment,
                                workingDirectory: workingDirectory, deadline: deadline, cancellation: cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    // MARK: Environment

    /// Current environment, `PATH` extended with common tool locations, then the server's `env` on top.
    static func mergedEnvironment(
        _ configured: [String: String],
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment = base
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = (base["PATH"] ?? "").split(separator: ":").map(String.init)
        for extra in fallbackSearchPaths.map({ $0.replacingOccurrences(of: "~", with: home) }) where !path.contains(extra) {
            path.append(extra)
        }
        environment["PATH"] = path.joined(separator: ":")
        environment.merge(configured) { _, new in new }
        return environment
    }

    static func resolveExecutable(_ command: String, path: String) -> String? {
        let expanded = (command as NSString).expandingTildeInPath
        if expanded.contains("/") {
            return access(expanded, X_OK) == 0 ? expanded : nil
        }
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/\(expanded)"
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
               !isDirectory.boolValue, access(candidate, X_OK) == 0 {
                return candidate
            }
        }
        return nil
    }

    // MARK: Session

    private static func run(
        command: String,
        arguments: [String],
        environment configured: [String: String],
        workingDirectory: String?,
        deadline: ContinuousClock.Instant,
        cancellation: Cancellation
    ) throws -> MCPToolsListing {
        var environment = mergedEnvironment(configured)
        guard let executable = resolveExecutable(command, path: environment["PATH"] ?? "") else {
            throw MCPProbeError.commandNotFound(command)
        }
        // Script shims (`#!/usr/bin/env node`) need their own directory on PATH, e.g. an nvm install.
        let executableDirectory = (executable as NSString).deletingLastPathComponent
        environment["PATH"] = "\(executableDirectory):\(environment["PATH"] ?? "")"

        let child = try ChildProcess.spawn(
            executable: executable, arguments: arguments, environment: environment,
            workingDirectory: workingDirectory
        )
        defer { child.terminateGroup(grace: termGracePeriod) }

        let channel = LineChannel(child: child, deadline: deadline, cancellation: cancellation)
        try channel.send(MCPJSONRPC.initialize(id: 1))
        try MCPJSONRPC.checkError(try channel.receive(id: 1))
        try channel.send(MCPJSONRPC.notification(method: "notifications/initialized"))

        var tools: [Any] = []
        var cursor: String?
        var id = 2
        repeat {
            try channel.send(MCPJSONRPC.toolsList(id: id, cursor: cursor))
            let page = try MCPJSONRPC.toolsPage(from: try channel.receive(id: id))
            tools += page.tools
            cursor = page.nextCursor
            id += 1
        } while cursor != nil && id - 2 < MCPJSONRPC.maxPages
        return MCPJSONRPC.estimate(tools: tools)
    }

    final class Cancellation: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)
        var isCancelled: Bool { flag.withLock { $0 } }
        func cancel() { flag.withLock { $0 = true } }
    }
}

// MARK: - Child process

/// A `posix_spawn`ed child leading its own process group, with our ends of its stdin/stdout pipes.
private struct ChildProcess {
    let pid: pid_t
    let stdinFD: Int32
    let stdoutFD: Int32

    static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String?
    ) throws -> ChildProcess {
        var stdinPipe: [Int32] = [-1, -1]
        var stdoutPipe: [Int32] = [-1, -1]
        guard pipe(&stdinPipe) == 0 else { throw MCPProbeError.launchFailed(String(cString: strerror(errno))) }
        guard pipe(&stdoutPipe) == 0 else {
            close(stdinPipe[0]); close(stdinPipe[1])
            throw MCPProbeError.launchFailed(String(cString: strerror(errno)))
        }
        for fd in stdinPipe + stdoutPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        if let workingDirectory, FileManager.default.fileExists(atPath: workingDirectory) {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Own process group (pgid = child pid); inherit no other fds; clean signal state.
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        ))
        posix_spawnattr_setpgroup(&attributes, 0)
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        posix_spawnattr_setsigmask(&attributes, &emptyMask)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaults)

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(stdinPipe[0])
        close(stdoutPipe[1])
        guard status == 0 else {
            close(stdinPipe[1]); close(stdoutPipe[0])
            throw MCPProbeError.launchFailed(String(cString: strerror(status)))
        }
        // Writing after the server quits must fail with EPIPE, not kill Helmtray with SIGPIPE.
        _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)
        return ChildProcess(pid: pid, stdinFD: stdinPipe[1], stdoutFD: stdoutPipe[0])
    }

    /// Closes the pipes, SIGTERMs the group, SIGKILLs whatever is left after `grace`, then reaps the leader.
    /// The leader stays an unreaped zombie until the SIGKILL, so its pgid can't be recycled in between.
    func terminateGroup(grace: Duration) {
        close(stdinFD)
        close(stdoutFD)
        guard pid > 1 else { return } // never signal our own group or launchd
        kill(-pid, SIGTERM)
        let deadline = ContinuousClock.now + grace
        while ContinuousClock.now < deadline, !hasExited() {
            usleep(20_000)
        }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    }

    /// Whether the leader has exited, without reaping it.
    private func hasExited() -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }
}

// MARK: - Newline-delimited JSON-RPC over the pipes

private final class LineChannel {
    private let child: ChildProcess
    private let deadline: ContinuousClock.Instant
    private let cancellation: StdioMCPProbe.Cancellation
    private var buffer = Data()

    init(child: ChildProcess, deadline: ContinuousClock.Instant, cancellation: StdioMCPProbe.Cancellation) {
        self.child = child
        self.deadline = deadline
        self.cancellation = cancellation
    }

    func send(_ message: Data) throws {
        var line = message
        line.append(0x0A)
        try line.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var remaining = raw.count
            while remaining > 0 {
                let written = write(child.stdinFD, pointer, remaining)
                if written < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    throw MCPProbeError.serverExited
                }
                remaining -= written
                pointer = pointer.advanced(by: written)
            }
        }
    }

    /// Reads lines until the response with `id` arrives; skips logs, notifications and server requests.
    func receive(id: Int) throws -> [String: Any] {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if let response = MCPJSONRPC.response(in: Data(line), id: id) { return response }
            }
            if cancellation.isCancelled { throw CancellationError() }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { throw MCPProbeError.timedOut }

            // Short slices so cancellation is noticed promptly.
            let sliceMs = Int32(min(100, max(1, remaining.components.seconds * 1000 + remaining.components.attoseconds / 1_000_000_000_000_000)))
            var descriptor = pollfd(fd: child.stdoutFD, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, sliceMs)
            if ready < 0 {
                if errno == EINTR { continue }
                throw MCPProbeError.serverExited
            }
            guard ready > 0 else { continue }

            let count = read(child.stdoutFD, &chunk, chunk.count)
            if count == 0 { throw MCPProbeError.serverExited }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                throw MCPProbeError.serverExited
            }
            buffer.append(chunk, count: count)
            guard buffer.count <= MCPJSONRPC.maxResponseBytes else { throw MCPProbeError.responseTooLarge }
        }
    }
}
