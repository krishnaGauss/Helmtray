import Foundation
import Testing
@testable import Helmtray

@Suite("Git worktree service")
struct GitWorktreeServiceTests {
    private static let listing = """
    worktree /code/app
    HEAD aaa
    branch refs/heads/main

    worktree /code/app-feature
    HEAD bbb
    branch refs/heads/feature

    worktree /code/app-slow
    HEAD ccc
    detached

    """

    private static func shell(removeSucceeds: Bool = true) -> FakeShell {
        FakeShell { _, arguments in
            if arguments.contains("list") { return FakeShell.ok(listing) }
            if arguments.contains("status") {
                if arguments.contains("/code/app-feature") { return FakeShell.ok(" M src/a.ts\n?? notes.md\n") }
                if arguments.contains("/code/app-slow") {
                    return ShellResult(stdout: "", stderr: "", exitCode: 15, timedOut: true)
                }
                return FakeShell.ok("")
            }
            if arguments.contains("remove") && !removeSucceeds {
                return ShellResult(stdout: "", stderr: "fatal: '/code/app-feature' contains modified or untracked files, use --force to delete it\n",
                                   exitCode: 128, timedOut: false)
            }
            return FakeShell.ok("")
        }
    }

    @Test("Lists worktrees and fills dirty state; unknown when status times out")
    func listsWithStatus() async throws {
        let shell = Self.shell()
        let worktrees = try await GitWorktreeService(shell: shell).worktrees(repoRoot: "/code/app")

        #expect(worktrees.map(\.name) == ["app", "app-feature", "app-slow"])
        #expect(worktrees[0].isDirty == false)
        #expect(worktrees[1].isDirty == true && worktrees[1].changedFileCount == 2)
        #expect(worktrees[2].isDirty == nil)
        #expect(worktrees[2].needsForceToRemove, "unknown state is treated as dirty")
    }

    @Test("Background reads never take optional locks")
    func noOptionalLocks() async throws {
        let shell = Self.shell()
        _ = try await GitWorktreeService(shell: shell).worktrees(repoRoot: "/code/app")
        #expect(shell.calls.count == 4)
        #expect(shell.calls.allSatisfy { $0[0] == GitWorktreeService.gitPath && $0[1] == "--no-optional-locks" })
        #expect(shell.calls[0] == ["/usr/bin/git", "--no-optional-locks", "-C", "/code/app", "worktree", "list", "--porcelain"])
    }

    @Test("Remove passes --force only when asked")
    func removeArguments() async throws {
        let shell = Self.shell()
        let service = GitWorktreeService(shell: shell)
        let worktree = try #require(try await service.worktrees(repoRoot: "/code/app").first { $0.name == "app-feature" })

        try await service.remove(worktree, force: false)
        try await service.remove(worktree, force: true)
        let removes = shell.calls.filter { $0.contains("remove") }
        #expect(removes == [
            ["/usr/bin/git", "-C", "/code/app", "worktree", "remove", "/code/app-feature"],
            ["/usr/bin/git", "-C", "/code/app", "worktree", "remove", "--force", "/code/app-feature"],
        ])
    }

    @Test("git's refusal is surfaced without the 'fatal:' prefix")
    func removeFailure() async throws {
        let service = GitWorktreeService(shell: Self.shell(removeSucceeds: false))
        let worktree = try #require(try await service.worktrees(repoRoot: "/code/app").first { $0.name == "app-feature" })
        await #expect(throws: GitWorktreeError.commandFailed(
            "'/code/app-feature' contains modified or untracked files, use --force to delete it"
        )) {
            try await service.remove(worktree, force: false)
        }
    }

    @Test("Main and locked worktrees are refused before running git")
    func refusesProtected() async throws {
        let shell = Self.shell()
        let service = GitWorktreeService(shell: shell)
        let main = try #require(try await service.worktrees(repoRoot: "/code/app").first)
        let locked = GitWorktree(path: "/code/l", repoRoot: "/code/app", head: nil, branch: "l", isMain: false,
                                 isBare: false, isDetached: false, isLocked: true, lockReason: "usb",
                                 isPrunable: false, isDirty: false)
        let callsBefore = shell.calls.count

        await #expect(throws: GitWorktreeError.self) { try await service.remove(main, force: true) }
        await #expect(throws: GitWorktreeError.notRemovable("Worktree is locked (usb)")) {
            try await service.remove(locked, force: true)
        }
        #expect(shell.calls.count == callsBefore)
    }

    @Test("A failing list surfaces git's message")
    func listFailure() async {
        let shell = FakeShell { _, _ in
            ShellResult(stdout: "", stderr: "fatal: not a git repository\n", exitCode: 128, timedOut: false)
        }
        await #expect(throws: GitWorktreeError.commandFailed("not a git repository")) {
            try await GitWorktreeService(shell: shell).worktrees(repoRoot: "/nope")
        }
    }
}
