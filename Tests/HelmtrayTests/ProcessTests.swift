import Foundation
import Testing
@testable import Helmtray

@Suite("Shell runner")
struct ShellRunnerTests {
    @Test("Captures stdout, stderr and exit code")
    func capturesOutput() async throws {
        let result = try await ShellRunner().run("/bin/sh", ["-c", "echo out; echo err 1>&2; exit 3"])
        #expect(result.stdout == "out\n")
        #expect(result.stderr == "err\n")
        #expect(result.exitCode == 3)
        #expect(!result.timedOut)
        #expect(!result.succeeded)
    }

    @Test("Handles output larger than the pipe buffer")
    func largeOutput() async throws {
        let result = try await ShellRunner().run("/bin/sh", ["-c", "yes helmtray | head -n 50000"])
        #expect(result.succeeded)
        #expect(result.stdout.split(separator: "\n").count == 50_000)
    }

    @Test("Kills the child on timeout")
    func timesOut() async throws {
        let start = ContinuousClock.now
        let result = try await ShellRunner().run("/bin/sleep", ["10"], timeout: .milliseconds(200))
        #expect(result.timedOut)
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test("Missing executables throw launchFailed")
    func missingExecutable() async {
        await #expect(throws: ShellError.self) {
            try await ShellRunner().run("/nonexistent/tool", [])
        }
    }
}

@Suite("Process control", .serialized)
struct ProcessControlServiceTests {
    private func spawn(_ script: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try process.run()
        return process
    }

    @Test("SIGTERM stops a cooperative process")
    func terminates() async throws {
        let process = try spawn("exec /bin/sleep 30")
        let outcome = await ProcessControlService().terminate(pid: process.processIdentifier)
        #expect(outcome == .terminated)
        process.waitUntilExit()
        #expect(process.terminationReason == .uncaughtSignal)
    }

    @Test("Falls back to SIGKILL when SIGTERM is ignored")
    func forceKills() async throws {
        let process = try spawn("trap '' TERM; exec /bin/sleep 30")
        try await Task.sleep(for: .milliseconds(200))
        let service = ProcessControlService(gracePeriod: .milliseconds(300))
        let outcome = await service.terminate(pid: process.processIdentifier)
        #expect(outcome == .forceKilled)
        process.waitUntilExit()
        #expect(process.terminationStatus == SIGKILL)
    }

    @Test("Refuses launchd, PID 0 and protected PIDs")
    func refusesProtected() async {
        let service = ProcessControlService(protectedPIDs: [4242])
        #expect(await service.terminate(pid: 1) == .refused)
        #expect(await service.terminate(pid: 0) == .refused)
        #expect(await service.terminate(pid: 4242) == .refused)
        #expect(await ProcessControlService().terminate(pid: getpid()) == .refused)
    }

    @Test("Already-exited processes report notRunning")
    func notRunning() async throws {
        let process = try spawn("exit 0")
        process.waitUntilExit()
        #expect(await ProcessControlService().terminate(pid: process.processIdentifier) == .notRunning)
    }
}
