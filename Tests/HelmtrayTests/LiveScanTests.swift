import Foundation
import Testing
@testable import Helmtray

/// End-to-end check against the real `lsof`/`ps`: start a server inside a temporary
/// Git repo, confirm it is detected and grouped, then stop it.
@Suite("Live scan", .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
struct LiveScanTests {
    @Test("Detects, groups and stops a real dev server", .timeLimit(.minutes(1)))
    func detectsAndStops() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("helmtray-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: repo) }

        let port = Int.random(in: 49_200...49_900)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-m", "http.server", "\(port)", "--bind", "127.0.0.1"]
        process.currentDirectoryURL = repo
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let scanner = PortScannerService()
        var found: DevServer?
        for _ in 0..<40 where found == nil {
            found = try await scanner.scan().first { $0.ports.contains(port) }
            if found == nil { try await Task.sleep(for: .milliseconds(250)) }
        }

        let server = try #require(found, "server on :\(port) was not detected")
        #expect(server.framework == "Python")
        #expect(server.projectRoot == Paths.canonical(repo.path), "cwd canonicalized to /private/…")
        #expect(server.rssKilobytes > 0)

        let outcome = await ProcessControlService().terminate(pid: server.pid)
        #expect(outcome == .terminated)
        let after = try await scanner.scan()
        #expect(!after.contains { $0.ports.contains(port) })
    }
}
