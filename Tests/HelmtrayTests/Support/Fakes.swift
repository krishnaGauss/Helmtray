import Foundation
import os
@testable import Helmtray

/// Shell runner that answers from a closure and records every call.
final class FakeShell: ShellRunning {
    typealias Handler = @Sendable (_ executable: String, _ arguments: [String]) -> ShellResult

    private let handler: Handler
    private let recorded = OSAllocatedUnfairLock(initialState: [[String]]())

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var calls: [[String]] { recorded.withLock { $0 } }

    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ShellResult {
        recorded.withLock { $0.append([executable] + arguments) }
        return handler(executable, arguments)
    }

    static func ok(_ stdout: String) -> ShellResult {
        ShellResult(stdout: stdout, stderr: "", exitCode: 0, timedOut: false)
    }
}

final class FakeScanner: PortScanning {
    private let state: OSAllocatedUnfairLock<Result<[DevServer], PortScanError>>

    init(_ servers: [DevServer]) {
        state = OSAllocatedUnfairLock(initialState: .success(servers))
    }

    func set(_ result: Result<[DevServer], PortScanError>) {
        state.withLock { $0 = result }
    }

    func scan() async throws -> [DevServer] {
        try state.withLock { $0 }.get()
    }
}

final class FakeProcessControl: ProcessControlling {
    private let outcomes: [Int32: TerminationOutcome]
    private let recorded = OSAllocatedUnfairLock(initialState: [Int32]())

    init(outcomes: [Int32: TerminationOutcome] = [:]) {
        self.outcomes = outcomes
    }

    var terminatedPIDs: [Int32] { recorded.withLock { $0 }.sorted() }

    func terminate(pid: Int32) async -> TerminationOutcome {
        recorded.withLock { $0.append(pid) }
        return outcomes[pid] ?? .terminated
    }

    func terminateAll(_ pids: [Int32]) async -> [Int32: TerminationOutcome] {
        var result: [Int32: TerminationOutcome] = [:]
        for pid in pids { result[pid] = await terminate(pid: pid) }
        return result
    }
}

@MainActor
final class FakeSystemActions: SystemActionsProviding {
    var openedURLs: [URL] = []
    var copied: [String] = []
    var revealed: [URL] = []
    var terminals: [URL] = []
    var confirmations: [ConfirmationRequest] = []
    /// Answer given to every confirmation alert.
    var confirmAnswer = false
    var chosenDirectory: URL?

    func open(_ url: URL) { openedURLs.append(url) }
    func copyToPasteboard(_ string: String) { copied.append(string) }
    func revealInFinder(_ url: URL) { revealed.append(url) }
    func openInTerminal(_ directory: URL) { terminals.append(directory) }

    func confirm(_ request: ConfirmationRequest) -> Bool {
        confirmations.append(request)
        return confirmAnswer
    }

    func chooseDirectory(prompt: String) -> URL? { chosenDirectory }
}

extension DevServer {
    static func fixture(
        pid: Int32,
        ports: [Int],
        framework: String = "Node.js",
        rssKilobytes: Int = 10_240,
        projectRoot: String? = nil,
        worktreeRoot: String? = nil
    ) -> DevServer {
        DevServer(
            pid: pid,
            ports: ports,
            processName: "node",
            command: "node server.js",
            framework: framework,
            rssKilobytes: rssKilobytes,
            workingDirectory: worktreeRoot ?? projectRoot,
            worktreeRoot: worktreeRoot ?? projectRoot,
            projectRoot: projectRoot
        )
    }
}
