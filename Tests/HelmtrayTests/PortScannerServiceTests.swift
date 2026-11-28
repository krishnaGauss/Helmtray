import Testing
@testable import Helmtray

@Suite("Port scanner")
struct PortScannerServiceTests {
    private static func shell() -> FakeShell {
        FakeShell { executable, arguments in
            if executable == PortScannerService.psPath {
                return FakeShell.ok("""
                  567  81168 /System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter
                 4242 204800 /usr/local/bin/node /work/shop/node_modules/.bin/next dev
                 9001  51200 /opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var
                """)
            }
            if arguments.contains("cwd") {
                return FakeShell.ok("p567\nfcwd\nn/\np4242\nfcwd\nn/work/shop-feature/web\np9001\nfcwd\nn/opt/homebrew/var\n")
            }
            return FakeShell.ok(LsofParserTests.listenFixture)
        }
    }

    @Test("Builds enriched servers from lsof + ps + cwd")
    func buildsServers() async throws {
        let shell = Self.shell()
        let scanner = PortScannerService(shell: shell, excludedPIDs: [584], locateRepo: { path in
            path.hasPrefix("/work/shop-feature")
                ? RepoLocation(worktreeRoot: "/work/shop-feature", projectRoot: "/work/shop")
                : nil
        }, canonicalize: { $0 })

        let servers = try await scanner.scan()
        #expect(servers.map(\.pid) == [567, 4242, 9001], "own/excluded PID 584 is filtered")

        let next = try #require(servers.first { $0.pid == 4242 })
        #expect(next.framework == "Next.js")
        #expect(next.ports == [3000, 24678])
        #expect(next.rssKilobytes == 204_800)
        #expect(next.workingDirectory == "/work/shop-feature/web")
        #expect(next.worktreeRoot == "/work/shop-feature")
        #expect(next.projectRoot == "/work/shop")
        #expect(next.locationName == "shop-feature")

        let control = try #require(servers.first { $0.pid == 567 })
        #expect(control.framework == "ControlCenter")
        #expect(control.projectRoot == nil)
        #expect(control.locationName == nil)

        #expect(servers.first { $0.pid == 9001 }?.framework == "Postgres")
    }

    @Test("Batches detail lookups into a fixed number of subprocesses")
    func batchesCalls() async throws {
        let shell = Self.shell()
        let scanner = PortScannerService(shell: shell, excludedPIDs: []) { _ in nil }
        _ = try await scanner.scan()

        #expect(shell.calls.count == 3)
        let psCall = try #require(shell.calls.first { $0[0] == PortScannerService.psPath })
        #expect(psCall.last == "567,584,4242,9001")
    }

    @Test("Nothing listening skips the follow-up commands")
    func emptyListing() async throws {
        let shell = FakeShell { _, _ in ShellResult(stdout: "", stderr: "", exitCode: 1, timedOut: false) }
        let scanner = PortScannerService(shell: shell, excludedPIDs: []) { _ in nil }
        #expect(try await scanner.scan().isEmpty)
        #expect(shell.calls.count == 1)
    }

    @Test("Timed-out lsof surfaces an error")
    func timeout() async {
        let shell = FakeShell { _, _ in ShellResult(stdout: "", stderr: "", exitCode: 15, timedOut: true) }
        let scanner = PortScannerService(shell: shell, excludedPIDs: []) { _ in nil }
        await #expect(throws: PortScanError.self) { try await scanner.scan() }
    }
}
