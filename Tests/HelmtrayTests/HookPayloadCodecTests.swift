import Foundation
import Testing
@testable import Helmtray

@Suite("Hook payload codec")
struct HookPayloadCodecTests {
    private func decode(_ json: String) throws -> DecodedHook {
        try HookPayloadCodec.decode(Data(json.utf8))
    }

    private func expectJSON(_ data: Data, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try jsonEqual(data, Data(expected.utf8)), "\(String(decoding: data, as: UTF8.self))", sourceLocation: sourceLocation)
    }

    @Test("PermissionRequest: Bash, Edit, Write and MCP tool inputs")
    func permissionRequest() throws {
        let bash = try decode("""
        {"session_id":"s1","cwd":"/code/app","hook_event_name":"PermissionRequest","tool_name":"Bash",
         "tool_input":{"command":"npm test","description":"Run tests"},"permission_suggestions":[]}
        """)
        #expect(bash == .permission(HookContext(event: .permissionRequest, sessionID: "s1", cwd: "/code/app"),
                                    .bash(command: "npm test", description: "Run tests")))

        let edit = try decode("""
        {"session_id":"s1","cwd":"/c","hook_event_name":"PermissionRequest","tool_name":"Edit",
         "tool_input":{"file_path":"/c/a.swift","old_string":"let a = 1","new_string":"let a = 2"}}
        """)
        guard case let .permission(_, .edit(path, old, new)) = edit else { Issue.record("not an edit"); return }
        #expect(path == "/c/a.swift" && old == "let a = 1" && new == "let a = 2")

        let write = try decode(#"{"hook_event_name":"PermissionRequest","tool_name":"Write","tool_input":{"file_path":"x","content":"y"}}"#)
        guard case .permission(_, .write(filePath: "x", content: "y")) = write else { Issue.record("not a write"); return }

        let mcp = try decode(#"{"hook_event_name":"PermissionRequest","tool_name":"mcp__github__create_issue","tool_input":{"title":"Bug"}}"#)
        guard case let .permission(_, .mcp(name, json)) = mcp else { Issue.record("not mcp"); return }
        #expect(name == "mcp__github__create_issue")
        #expect(json.contains("\"title\" : \"Bug\""))
    }

    @Test("PermissionRequest decisions are the exact hookSpecificOutput shapes")
    func permissionOutputs() throws {
        try expectJSON(HookPayloadCodec.encode(.allow, for: .permission),
                       #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
        try expectJSON(HookPayloadCodec.encode(.deny(reason: "Not on main"), for: .permission),
                       #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Not on main"}}}"#)
        try expectJSON(HookPayloadCodec.encode(.deny(reason: "  "), for: .permission),
                       #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied in Helmtray"}}}"#)
        #expect(HookPayloadCodec.encode(.deferToTerminal, for: .permission) == Data("{}".utf8))
    }

    @Test("PreSkillShellCommand: parsed from tool_input or top level; allow {} / deny block")
    func skillShell() throws {
        let nested = try decode(#"{"hook_event_name":"PreSkillShellCommand","session_id":"s","cwd":"/c","tool_input":{"command":"make deploy","skill_name":"ship"}}"#)
        #expect(nested == .skillShell(HookContext(event: .preSkillShellCommand, sessionID: "s", cwd: "/c"),
                                      command: "make deploy", skillName: "ship"))
        let flat = try decode(#"{"hook_event_name":"PreSkillShellCommand","command":"ls","skill_name":"x"}"#)
        guard case .skillShell(_, command: "ls", skillName: "x") = flat else { Issue.record("flat shape"); return }
        #expect(throws: HookPayloadError.missingField("command")) {
            try decode(#"{"hook_event_name":"PreSkillShellCommand"}"#)
        }

        #expect(HookPayloadCodec.encode(.allow, for: .skillShell) == Data("{}".utf8))
        try expectJSON(HookPayloadCodec.encode(.deny(reason: "nope"), for: .skillShell), #"{"decision":"block","reason":"nope"}"#)
    }

    @Test("Elicitation form mode: schema fields, required, enum labels")
    func elicitationForm() throws {
        let hook = try decode("""
        {"hook_event_name":"Elicitation","session_id":"s","cwd":"/c","mcp_server_name":"deploy","message":"Pick a target",
         "mode":"form","requested_schema":{"type":"object","required":["env"],"properties":{
           "env":{"type":"string","title":"Environment","enum":["staging","prod"],"enumNames":["Staging","Production"]},
           "replicas":{"type":"integer","minimum":1,"maximum":5,"default":2},
           "notify":{"type":"boolean","default":true},
           "note":{"type":"string","maxLength":10}}}}
        """)
        guard case let .elicitation(_, request) = hook else { Issue.record("not elicitation"); return }
        #expect(request.serverName == "deploy")
        #expect(request.mode == .form)
        #expect(request.schema.fields.map(\.name) == ["env", "note", "notify", "replicas"], "required first, then by name")
        let env = request.schema.fields[0]
        #expect(env.isRequired)
        #expect(env.kind == .enumeration(options: ["staging", "prod"], labels: ["Staging", "Production"]))
        #expect(request.schema.fields[3].defaultValue == .integer(2))

        let ok = request.schema.validate(["env": "prod", "replicas": "3", "notify": "true"])
        #expect(ok == .success(["env": .string("prod"), "replicas": .integer(3), "notify": .boolean(true)]))
        guard case let .failure(errors) = request.schema.validate(["replicas": "9", "note": "far too long text"]) else {
            Issue.record("expected errors"); return
        }
        #expect(errors.fieldErrors["env"] == "Required")
        #expect(errors.fieldErrors["replicas"] == "≤ 5")
        #expect(errors.fieldErrors["note"] == "At most 10 characters")
    }

    @Test("Elicitation URL mode and the three distinct actions")
    func elicitationURLAndOutputs() throws {
        let hook = try decode(#"{"hook_event_name":"Elicitation","server_name":"auth","message":"Sign in","mode":"url","url":"https://login.example.com/oauth?x=1"}"#)
        guard case let .elicitation(_, request) = hook else { Issue.record("not elicitation"); return }
        #expect(request.mode == .url)
        #expect(request.urlHost == "login.example.com")

        try expectJSON(HookPayloadCodec.encode(.elicitationAccept(content: ["env": .string("prod"), "n": .integer(2)]), for: .elicitation),
                       #"{"hookSpecificOutput":{"hookEventName":"Elicitation","action":"accept","content":{"env":"prod","n":2}}}"#)
        try expectJSON(HookPayloadCodec.encode(.elicitationDecline, for: .elicitation),
                       #"{"hookSpecificOutput":{"hookEventName":"Elicitation","action":"decline"}}"#)
        try expectJSON(HookPayloadCodec.encode(.elicitationCancel, for: .elicitation),
                       #"{"hookSpecificOutput":{"hookEventName":"Elicitation","action":"cancel"}}"#)
        #expect(HookPayloadCodec.encode(.deferToTerminal, for: .elicitation) == Data("{}".utf8))
    }

    @Test("Informational events and bad input")
    func informationalAndErrors() throws {
        let stop = try decode(#"{"hook_event_name":"Stop","session_id":"s","cwd":"/c"}"#)
        #expect(stop == .informational(HookContext(event: .stop, sessionID: "s", cwd: "/c"), title: nil, message: nil))
        #expect(!HookEvent.sessionEnd.isBlocking && HookEvent.elicitation.isBlocking)
        #expect(throws: HookPayloadError.notJSONObject) { try HookPayloadCodec.decode(Data("[1]".utf8)) }
        #expect(throws: HookPayloadError.unknownEvent("Future")) { try decode(#"{"hook_event_name":"Future"}"#) }
    }

    @Test("Factory builds a classified, diffed request with repo and branch")
    func factory() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("helmtray-factory-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: repo) }
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("ref: refs/heads/feature/inbox\n".utf8).write(to: repo.appendingPathComponent(".git/HEAD"))
        try Data("one\ntwo\nthree\n".utf8).write(to: repo.appendingPathComponent("a.txt"))

        let hook = DecodedHook.permission(HookContext(event: .permissionRequest, sessionID: "s", cwd: repo.path),
                                          .edit(filePath: "a.txt", oldString: "two", newString: "TWO"))
        let request = try #require(ApprovalRequestFactory().make(hook, rules: .empty))
        #expect(request.repoName == repo.lastPathComponent)
        #expect(request.branch == "feature/inbox")
        #expect(request.risk.level == .low)
        guard case let .diff(diff) = request.payload else { Issue.record("no diff"); return }
        #expect(diff.lines.first?.text == "@@ -2,1 +2,1 @@", "numbered from the snippet's line in the file")
        #expect(ApprovalRequestFactory.parseHead("0123456789abcdef\n") == "0123456")
    }
}

@Suite("Diff builder")
struct DiffBuilderTests {
    @Test("Unified hunks with context, markers and line numbers")
    func unified() {
        let old = (1...10).map { "line \($0)" }.joined(separator: "\n")
        var newLines = (1...10).map { "line \($0)" }
        newLines[4] = "line five"
        newLines.insert("inserted", at: 8)
        let diff = DiffBuilderService.diff(old: old, new: newLines.joined(separator: "\n"), filePath: "/x/a.txt")
        #expect(diff.addedCount == 2)
        #expect(diff.removedCount == 1)
        #expect(diff.unifiedText == """
        @@ -2,9 +2,10 @@
         line 2
         line 3
         line 4
        -line 5
        +line five
         line 6
         line 7
         line 8
        +inserted
         line 9
         line 10
        """)
        let removed = diff.lines.first { $0.kind == .removed }
        #expect(removed?.oldNumber == 5 && removed?.newNumber == nil)
        #expect(diff.statsLabel == "+2 −1")
    }

    @Test("Distant changes get separate hunks; identical input has none")
    func separateHunks() {
        let old = (1...30).map(String.init).joined(separator: "\n")
        var new = (1...30).map(String.init)
        new[1] = "two"
        new[27] = "twenty-eight"
        let diff = DiffBuilderService.diff(old: old, new: new.joined(separator: "\n"), filePath: "f")
        #expect(diff.lines.filter { $0.kind == .hunk }.map(\.text) == ["@@ -1,5 +1,5 @@", "@@ -25,6 +25,6 @@"])
        #expect(DiffBuilderService.diff(old: "a\nb", new: "a\nb", filePath: "f").lines.isEmpty)
    }

    @Test("Write to a new file is all additions; edit offsets line numbers")
    func writeAndEdit() {
        let created = DiffBuilderService.writeDiff(filePath: "new.swift", content: "a\nb\n", existingContents: nil)
        #expect(created.isNewFile)
        #expect(created.unifiedText == "@@ -0,0 +1,2 @@\n+a\n+b")

        let edit = DiffBuilderService.editDiff(filePath: "f", oldString: "c", newString: "C\nD", fileContents: "a\nb\nc\nd")
        #expect(edit.unifiedText == "@@ -3,1 +3,2 @@\n-c\n+C\n+D")
    }
}
