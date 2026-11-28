import Foundation
import os

/// Captured result of a finished (or timed-out) child process.
struct ShellResult: Sendable, Equatable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
    let timedOut: Bool

    var succeeded: Bool { exitCode == 0 && !timedOut }
}

enum ShellError: Error, LocalizedError, Equatable {
    case launchFailed(executable: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .launchFailed(executable, reason):
            "Could not launch \(executable): \(reason)"
        }
    }
}

/// Runs external commands. Abstracted so services can be tested with canned output.
protocol ShellRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ShellResult
}

extension ShellRunning {
    func run(_ executable: String, _ arguments: [String]) async throws -> ShellResult {
        try await run(executable, arguments, timeout: .seconds(5))
    }
}

/// `Process` wrapper that never blocks the caller's actor. Executes on a utility
/// queue, drains stdout/stderr concurrently (no pipe-buffer deadlocks), and
/// terminates the child on timeout or task cancellation.
struct ShellRunner: ShellRunning {
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ShellResult {
        let control = ProcessControlBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try Self.execute(executable, arguments, timeout: timeout, control: control)
                    })
                }
            }
        } onCancel: {
            control.stop(timedOut: false)
        }
    }

    private static func execute(
        _ executable: String,
        _ arguments: [String],
        timeout: Duration,
        control: ProcessControlBox
    ) throws -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw ShellError.launchFailed(executable: executable, reason: error.localizedDescription)
        }
        control.didStart(pid: process.processIdentifier)

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout.timeInterval) {
            control.stop(timedOut: true)
        }

        let stderrData = OSAllocatedUnfairLock(initialState: Data())
        let stderrHandle = stderrPipe.fileHandleForReading
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderrHandle.readDataToEndOfFile()
            stderrData.withLock { $0 = data }
            group.leave()
        }
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        let timedOut = control.didFinish()

        return ShellResult(
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData.withLock { $0 }, as: UTF8.self),
            exitCode: process.terminationStatus,
            timedOut: timedOut
        )
    }
}

/// Thread-safe bookkeeping for stopping a child exactly once, and never after it exited
/// (which would risk signalling a recycled PID).
private final class ProcessControlBox: Sendable {
    private struct State {
        var pid: pid_t?
        var finished = false
        var stopRequested = false
        var timedOut = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func didStart(pid: pid_t) {
        let stopEarly = state.withLock { state -> Bool in
            state.pid = pid
            return state.stopRequested
        }
        if stopEarly { Self.signal(pid) }
    }

    func stop(timedOut: Bool) {
        let pid = state.withLock { state -> pid_t? in
            guard !state.finished, !state.stopRequested else { return nil }
            state.stopRequested = true
            state.timedOut = timedOut
            return state.pid
        }
        if let pid { Self.signal(pid) }
    }

    /// Marks the process finished; returns whether it was stopped by the timeout.
    func didFinish() -> Bool {
        state.withLock { state in
            state.finished = true
            return state.timedOut
        }
    }

    /// SIGTERM now, SIGKILL shortly after if it is still around.
    private static func signal(_ pid: pid_t) {
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
