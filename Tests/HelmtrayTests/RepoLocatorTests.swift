import Foundation
import Testing
@testable import Helmtray

@Suite("Repo location")
struct RepoLocatorTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("helmtray-repo-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func makeDir(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Finds the repo root from a nested directory")
    func nestedDirectory() throws {
        let repo = try makeDir("app")
        _ = try makeDir("app/.git")
        let nested = try makeDir("app/packages/web/src")

        let location = RepoLocator.locate(from: nested.path, excludedRoots: ["/"])
        #expect(location == RepoLocation(worktreeRoot: repo.path, projectRoot: repo.path))
        #expect(location?.isLinkedWorktree == false)
    }

    @Test("Linked worktree resolves to its main repository")
    func linkedWorktree() throws {
        let main = try makeDir("main")
        _ = try makeDir("main/.git/worktrees/feature")
        let worktree = try makeDir("feature")
        try "gitdir: \(main.path)/.git/worktrees/feature\n"
            .write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        let location = RepoLocator.locate(from: worktree.path, excludedRoots: ["/"])
        #expect(location == RepoLocation(worktreeRoot: worktree.path, projectRoot: main.path))
        #expect(location?.isLinkedWorktree == true)
    }

    @Test("Directories outside any repo return nil")
    func outsideRepo() throws {
        let plain = try makeDir("plain/dir")
        #expect(RepoLocator.locate(from: plain.path, excludedRoots: [root.path, "/"]) == nil)
        #expect(RepoLocator.locate(from: "/") == nil)
        #expect(RepoLocator.locate(from: "relative/path") == nil)
    }

    @Test("Excluded roots (e.g. a dotfiles repo at ~) are never matched")
    func excludedRoot() throws {
        _ = try makeDir(".git")
        let child = try makeDir("projects/thing")
        #expect(RepoLocator.locate(from: child.path, excludedRoots: [root.path, "/"]) == nil)
    }

    @Test("gitdir parsing", arguments: [
        ("gitdir: /repo/.git/worktrees/wt", "/wt", "/repo"),
        ("gitdir: ../repo/.git/worktrees/wt", "/code/wt", "/code/repo"),
        ("gitdir: /repo/.git/modules/sub", "/repo/sub", "/repo/sub"),
        ("garbage", "/x", "/x"),
    ])
    func gitFileParsing(contents: String, worktreeRoot: String, expected: String) {
        #expect(RepoLocator.mainRoot(fromGitFile: contents, worktreeRoot: worktreeRoot) == expected)
    }
}

@Suite("Canonical paths")
struct PathsTests {
    @Test("realpath keeps /private so lsof, git and Helmtray agree")
    func keepsPrivate() {
        #expect(Paths.canonical("/tmp") == "/private/tmp")
        #expect(Paths.canonical("/private/tmp") == "/private/tmp")
        #expect(RepoLocator.locate(from: "/private/tmp/definitely-not-a-repo", excludedRoots: ["/"]) == nil)
    }

    @Test("Missing paths collapse . and .. lexically", arguments: [
        ("/nope/a/./b/../c", "/nope/a/c"),
        ("/private/var/missing/../x", "/private/var/x"),
        ("/../..", "/"),
    ])
    func collapse(path: String, expected: String) {
        #expect(Paths.canonical(path) == expected)
    }
}
