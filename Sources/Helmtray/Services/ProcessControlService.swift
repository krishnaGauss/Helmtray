import Foundation

/// What happened when Helmtray tried to stop a process.
enum TerminationOutcome: Equatable, Sendable {
    /// Exited after SIGTERM within the grace period.
    case terminated
    /// Ignored SIGTERM and was killed with SIGKILL.
    case forceKilled
    /// Was already gone.
    case notRunning
    /// Owned by another user / protected by the system.
    case permissionDenied
    /// Helmtray refuses to signal this PID (launchd, kernel, itself).
    case refused
    case failed(errno: Int32)

    var isSuccess: Bool {
        switch self {
        case .terminated, .forceKilled, .notRunning: true
        default: false
        }
    }

    var failureDescription: String? {
        switch self {
        case .terminated, .forceKilled, .notRunning: nil
        case .permissionDenied: "Permission denied"
        case .refused: "Helmtray won't stop this process"
        case let .failed(code): String(cString: strerror(code))
        }
    }
}

protocol ProcessControlling: Sendable {
    func terminate(pid: Int32) async -> TerminationOutcome
    func terminateAll(_ pids: [Int32]) async -> [Int32: TerminationOutcome]
}

/// Graceful stop: SIGTERM, poll until exit or grace period, then SIGKILL.
struct ProcessControlService: ProcessControlling {
    var gracePeriod: Duration = .seconds(3)
    var pollInterval: Duration = .milliseconds(100)
    var protectedPIDs: Set<Int32> = [ProcessInfo.processInfo.processIdentifier]

    func terminate(pid: Int32) async -> TerminationOutcome {
        guard pid > 1, !protectedPIDs.contains(pid) else { return .refused }
        if kill(pid, SIGTERM) != 0 { return Self.outcome(forErrno: errno) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: gracePeriod)
        while clock.now < deadline {
            if !Self.isAlive(pid) { return .terminated }
            try? await Task.sleep(for: pollInterval)
            if Task.isCancelled { break }
        }
        if !Self.isAlive(pid) { return .terminated }

        if kill(pid, SIGKILL) != 0 {
            let code = errno
            return code == ESRCH ? .terminated : Self.outcome(forErrno: code)
        }
        return .forceKilled
    }

    func terminateAll(_ pids: [Int32]) async -> [Int32: TerminationOutcome] {
        await withTaskGroup(of: (Int32, TerminationOutcome).self) { group in
            for pid in Set(pids) {
                group.addTask { (pid, await terminate(pid: pid)) }
            }
            var results: [Int32: TerminationOutcome] = [:]
            for await (pid, outcome) in group {
                results[pid] = outcome
            }
            return results
        }
    }

    static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static func outcome(forErrno code: Int32) -> TerminationOutcome {
        switch code {
        case ESRCH: .notRunning
        case EPERM: .permissionDenied
        default: .failed(errno: code)
        }
    }
}
