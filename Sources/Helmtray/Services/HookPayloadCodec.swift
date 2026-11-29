import Foundation

/// Claude Code hook events Helmtray registers for.
enum HookEvent: String, CaseIterable, Sendable {
    case permissionRequest = "PermissionRequest"
    case preSkillShellCommand = "PreSkillShellCommand"
    case elicitation = "Elicitation"
    case notification = "Notification"
    case stop = "Stop"
    case stopFailure = "StopFailure"
    case sessionEnd = "SessionEnd"

    /// Blocking events hold the HTTP request open until the user decides.
    var isBlocking: Bool {
        switch self {
        case .permissionRequest, .preSkillShellCommand, .elicitation: true
        case .notification, .stop, .stopFailure, .sessionEnd: false
        }
    }
}

/// Fields every hook input shares.
struct HookContext: Equatable, Sendable {
    var event: HookEvent
    var sessionID: String
    var cwd: String
    var transcriptPath: String?
}

/// A hook input, decoded into what Helmtray acts on.
enum DecodedHook: Equatable, Sendable {
    case permission(HookContext, ToolInvocation)
    case skillShell(HookContext, command: String, skillName: String?)
    case elicitation(HookContext, ElicitationRequest)
    /// `Notification`, `Stop`, `StopFailure`, `SessionEnd`: answered immediately.
    case informational(HookContext, title: String?, message: String?)

    var context: HookContext {
        switch self {
        case let .permission(context, _), let .skillShell(context, _, _), let .elicitation(context, _),
             let .informational(context, _, _): context
        }
    }
}

enum HookPayloadError: Error, Equatable, LocalizedError {
    case notJSONObject
    case unknownEvent(String)
    case missingField(String)

    var errorDescription: String? {
        switch self {
        case .notJSONObject: "Hook body isn't a JSON object"
        case let .unknownEvent(name): "Unsupported hook event \"\(name)\""
        case let .missingField(name): "Hook body is missing \"\(name)\""
        }
    }
}

/// Pure parser for Claude Code HTTP hook inputs and serializer for the exact decision outputs.
enum HookPayloadCodec {
    // MARK: Decoding

    static func decode(_ data: Data) throws -> DecodedHook {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw HookPayloadError.notJSONObject
        }
        return try decode(root)
    }

    static func decode(_ root: [String: Any]) throws -> DecodedHook {
        guard let name = root["hook_event_name"] as? String else { throw HookPayloadError.missingField("hook_event_name") }
        guard let event = HookEvent(rawValue: name) else { throw HookPayloadError.unknownEvent(name) }
        let context = HookContext(
            event: event,
            sessionID: root["session_id"] as? String ?? "",
            cwd: root["cwd"] as? String ?? "",
            transcriptPath: root["transcript_path"] as? String
        )

        switch event {
        case .permissionRequest:
            guard let toolName = root["tool_name"] as? String else { throw HookPayloadError.missingField("tool_name") }
            let input = root["tool_input"] as? [String: Any] ?? [:]
            return .permission(context, toolInvocation(name: toolName, input: input))

        case .preSkillShellCommand:
            // Shape varies by version: accept `tool_input.command` or a top-level `command`.
            let input = root["tool_input"] as? [String: Any] ?? [:]
            guard let command = input["command"] as? String ?? root["command"] as? String else {
                throw HookPayloadError.missingField("command")
            }
            let skill = input["skill_name"] as? String ?? root["skill_name"] as? String ?? root["skill"] as? String
            return .skillShell(context, command: command, skillName: skill)

        case .elicitation:
            let modeName = root["mode"] as? String ?? (root["url"] != nil ? "url" : "form")
            let mode = ElicitationRequest.Mode(rawValue: modeName) ?? .form
            let schema = root["requested_schema"] ?? root["elicitation_schema"] ?? root["requestedSchema"]
            let request = ElicitationRequest(
                serverName: root["mcp_server_name"] as? String ?? root["server_name"] as? String ?? "MCP server",
                message: root["message"] as? String ?? "",
                mode: mode,
                schema: ElicitationSchema.parse(schema),
                url: (root["url"] as? String).flatMap(URL.init(string:))
            )
            return .elicitation(context, request)

        case .notification, .stop, .stopFailure, .sessionEnd:
            let message = root["message"] as? String
                ?? root["error"] as? String
                ?? root["reason"] as? String
                ?? root["last_assistant_message"] as? String
            return .informational(context, title: root["title"] as? String, message: message)
        }
    }

    static func toolInvocation(name: String, input: [String: Any]) -> ToolInvocation {
        switch name {
        case "Bash":
            return .bash(command: input["command"] as? String ?? "", description: input["description"] as? String)
        case "Edit":
            return .edit(filePath: input["file_path"] as? String ?? "",
                         oldString: input["old_string"] as? String ?? "",
                         newString: input["new_string"] as? String ?? "")
        case "Write":
            return .write(filePath: input["file_path"] as? String ?? "", content: input["content"] as? String ?? "")
        case "Read":
            return .read(filePath: input["file_path"] as? String ?? "")
        default:
            let json = prettyJSON(input)
            if name.hasPrefix("mcp__") { return .mcp(name: name, argumentsJSON: json) }
            let paths = ["file_path", "path", "notebook_path"].compactMap { input[$0] as? String }
            return .other(name: name, argumentsJSON: json, paths: paths)
        }
    }

    static func prettyJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: JSONConfigFile.writeOptions)
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Encoding

    /// The exact response body for `decision` on a hook of `kind`.
    static func encode(_ decision: HookDecision, for kind: ApprovalKind) -> Data {
        serialize(responseObject(decision, for: kind))
    }

    /// `{}`: no decision; Claude Code falls back to its own prompt. Also the reply to non-blocking events.
    static let emptyResponse = Data("{}".utf8)

    static func responseObject(_ decision: HookDecision, for kind: ApprovalKind) -> [String: Any] {
        if decision == .deferToTerminal { return [:] }
        switch kind {
        case .permission:
            let decisionObject: [String: Any]
            switch decision {
            case .allow, .elicitationAccept:
                decisionObject = ["behavior": "allow"]
            case let .deny(reason):
                decisionObject = ["behavior": "deny", "message": Self.denyMessage(reason)]
            case .elicitationDecline, .elicitationCancel:
                decisionObject = ["behavior": "deny", "message": Self.denyMessage(nil)]
            case .deferToTerminal:
                return [:]
            }
            return ["hookSpecificOutput": ["hookEventName": HookEvent.permissionRequest.rawValue, "decision": decisionObject]]

        case .skillShell:
            switch decision {
            case .allow, .elicitationAccept, .deferToTerminal:
                return [:]
            case let .deny(reason):
                return ["decision": "block", "reason": Self.denyMessage(reason)]
            case .elicitationDecline, .elicitationCancel:
                return ["decision": "block", "reason": Self.denyMessage(nil)]
            }

        case .elicitation:
            var output: [String: Any] = ["hookEventName": HookEvent.elicitation.rawValue]
            switch decision {
            case let .elicitationAccept(content):
                output["action"] = "accept"
                output["content"] = content.mapValues(\.jsonObject)
            case .allow:
                output["action"] = "accept"
                output["content"] = [String: Any]()
            case .elicitationDecline, .deny:
                output["action"] = "decline"
            case .elicitationCancel:
                output["action"] = "cancel"
            case .deferToTerminal:
                return [:]
            }
            return ["hookSpecificOutput": output]
        }
    }

    static func denyMessage(_ reason: String?) -> String {
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Denied in Helmtray" : trimmed
    }

    static func serialize(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? emptyResponse
    }
}
