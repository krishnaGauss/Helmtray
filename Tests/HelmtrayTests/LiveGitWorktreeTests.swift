import Foundation
import Testing
@testable import Helmtray

/// Runs the real `git` against a throwaway repository with linked worktrees.
@Suite("Live git worktrees", .serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/git")))
struct LiveGitWorktreeTests {
    private let base: URL
    private let repo: URL
    private let shell = ShellRunner()

    init() async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("helmtray-git-\(UUID().uuidString)")
        repo = base.appendingPathComponent("main repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await git(["init", "-q", "-b", "main"])
        try await git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init"])
        try await git(["worktree", "add", "-q", "../clean", "-b", "clean"])
        try await git(["worktree", "add", "-q", "../dirty", "-b", "dirty"])
        try Data("wip".utf8).write(to: base.appendingPathComponent("dirty/notes.txt"))
    }

    @discardableResult
    private func git(_ arguments: [String]) async throws -> ShellResult {
        let result = try await shell.run("/usr/bin/git", ["-C", repo.path] + arguments)
        guard result.succeeded else { throw GitWorktreeError.commandFailed(result.stderr) }
        return result
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: base.appendingPathComponent(name).path)
    }

    @Test("Lists real worktrees with resolved paths and dirty state; guarded removal")
    func listAndRemove() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let service = GitWorktreeService()
        let worktrees = try await service.worktrees(repoRoot: repo.path)

        #expect(worktrees.map(\.name) == ["main repo", "clean", "dirty"])
        #expect(worktrees.allSatisfy { $0.path.hasPrefix("/private/") }, "symlinks resolved to match lsof cwds")
        let clean = try #require(worktrees.first { $0.name == "clean" })
        let dirty = try #require(worktrees.first { $0.name == "dirty" })
        #expect(worktrees[0].isMain && clean.isDirty == false)
        #expect(dirty.isDirty == true && dirty.changedFileCount == 1)

        // git itself refuses a dirty tree without --force; Helmtray never adds it on its own.
        await #expect(throws: GitWorktreeError.self) { try await service.remove(dirty, force: false) }
        #expect(exists("dirty/notes.txt"))

        try await service.remove(clean, force: false)
        #expect(!exists("clean"))
        try await service.remove(dirty, force: true)
        #expect(!exists("dirty"))

        let branches = try await git(["branch", "--format=%(refname:short)"]).stdout
        #expect(branches.contains("clean") && branches.contains("dirty"), "branches are kept")
    }

    @Test("A deleted worktree folder shows as prunable and prune clears it")
    func prunable() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.removeItem(at: base.appendingPathComponent("clean"))
        let service = GitWorktreeService()

        let stale = try #require(try await service.worktrees(repoRoot: repo.path).first { $0.name == "clean" })
        #expect(stale.isPrunable && stale.isDirty == nil)

        try await service.prune(repoRoot: repo.path)
        #expect(try await service.worktrees(repoRoot: repo.path).map(\.name) == ["main repo", "dirty"])
    }
}
