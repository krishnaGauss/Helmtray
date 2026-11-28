import Testing
@testable import Helmtray

@Suite("Worktree porcelain parsing")
struct WorktreePorcelainParserTests {
    /// Captured from git 2.52 (`git worktree list --porcelain`), paths shortened.
    static let fixture = """
    worktree /code/main repo
    HEAD 2b7258bbb2041aab689de8d3b3a4c4c6343c0edc
    branch refs/heads/main

    worktree /code/detached
    HEAD 2b7258bbb2041aab689de8d3b3a4c4c6343c0edc
    detached

    worktree /code/feature
    HEAD 9f1c2d3e4b5a69788796a5b4c3d2e1f0a9b8c7d6
    branch refs/heads/feature/login

    worktree /code/gone
    HEAD 2b7258bbb2041aab689de8d3b3a4c4c6343c0edc
    branch refs/heads/gone
    prunable gitdir file points to non-existent location

    worktree /code/locked
    HEAD 2b7258bbb2041aab689de8d3b3a4c4c6343c0edc
    branch refs/heads/locked
    locked on usb


    """

    @Test("Parses main, detached, branch, prunable and locked worktrees")
    func parsesFixture() {
        let worktrees = WorktreePorcelainParser.parse(Self.fixture, repoRoot: "/code/main repo")
        #expect(worktrees.map(\.name) == ["main repo", "detached", "feature", "gone", "locked"])

        let main = worktrees[0]
        #expect(main.isMain && main.branch == "main" && main.path == "/code/main repo")
        #expect(!main.canRemove)

        #expect(worktrees[1].isDetached && worktrees[1].branch == nil)
        #expect(worktrees[1].displayBranch == "detached @ 2b7258b")

        #expect(worktrees[2].branch == "feature/login")
        #expect(worktrees[2].shortHead == "9f1c2d3")
        #expect(!worktrees[2].isMain && worktrees[2].canRemove)

        #expect(worktrees[3].isPrunable)
        #expect(worktrees[4].isLocked && worktrees[4].lockReason == "on usb" && !worktrees[4].canRemove)
        #expect(worktrees.allSatisfy { $0.repoRoot == "/code/main repo" && $0.isDirty == nil })
    }

    @Test("Bare repos and lock without reason")
    func bareAndBareLock() {
        let output = "worktree /srv/repo.git\nbare\n\nworktree /srv/wt\nHEAD abc\nbranch refs/heads/x\nlocked\n"
        let worktrees = WorktreePorcelainParser.parse(output, repoRoot: "/srv/repo.git")
        #expect(worktrees.count == 2)
        #expect(worktrees[0].isBare && worktrees[0].displayBranch == "(bare)" && !worktrees[0].canRemove)
        #expect(worktrees[1].isLocked && worktrees[1].lockReason == nil)
    }

    @Test("Empty and junk output yields nothing")
    func emptyOutput() {
        #expect(WorktreePorcelainParser.parse("", repoRoot: "/r").isEmpty)
        #expect(WorktreePorcelainParser.parse("HEAD abc\n\n", repoRoot: "/r").isEmpty)
    }

    @Test("Paths are passed through the resolver")
    func resolvesPaths() {
        let worktrees = WorktreePorcelainParser.parse("worktree /tmp/x\nHEAD a\n", repoRoot: "/tmp/x") {
            $0.replacingOccurrences(of: "/tmp", with: "/private/tmp")
        }
        #expect(worktrees.first?.path == "/private/tmp/x")
    }

    @Test("Status line counting")
    func statusCount() {
        #expect(WorktreePorcelainParser.changedFileCount(statusOutput: "") == 0)
        #expect(WorktreePorcelainParser.changedFileCount(statusOutput: " M a.swift\n?? b.txt\nR  c -> d\n") == 3)
    }

    @Test("Non-heads refs are kept as-is")
    func shortBranch() {
        #expect(WorktreePorcelainParser.shortBranch("refs/heads/feat/x") == "feat/x")
        #expect(WorktreePorcelainParser.shortBranch("refs/remotes/origin/x") == "refs/remotes/origin/x")
    }
}
