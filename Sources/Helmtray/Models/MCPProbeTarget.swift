import CryptoKit
import Foundation

/// What Helmtray needs to launch or reach one MCP server for a `tools/list` probe.
/// Built from a server's raw config; servers with identical `command` + `args` + `url` share a hash
/// (and so one probe), even across clients.
struct MCPProbeTarget: Hashable, Sendable {
    enum Endpoint: Hashable, Sendable {
        case stdio(command: String, arguments: [String], environment: [String: String], workingDirectory: String?)
        case http(url: URL, headers: [String: String])
        /// Legacy HTTP+SSE transport, which Helmtray doesn't probe.
        case unsupported(reason: String)
    }

    let configHash: String
    let endpoint: Endpoint

    init(configHash: String, endpoint: Endpoint) {
        self.configHash = configHash
        self.endpoint = endpoint
    }

    /// - Parameter workingDirectory: where stdio servers start (the project root for `.mcp.json` servers).
    init?(entry: MCPServerEntry, workingDirectory: String? = nil) {
        guard let dict = (try? JSONSerialization.jsonObject(with: entry.rawConfig)) as? [String: Any] else { return nil }
        self.init(config: dict, transport: entry.transport, workingDirectory: workingDirectory)
    }

    init?(config dict: [String: Any], transport: MCPServerEntry.Transport, workingDirectory: String? = nil) {
        let command = (dict["command"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let arguments = (dict["args"] as? [Any])?.map { "\($0)" } ?? []
        let urlString = (dict["url"] as? String) ?? (dict["serverUrl"] as? String) ?? ""
        guard !command.isEmpty || !urlString.isEmpty else { return nil }

        configHash = Self.hash(command: command, arguments: arguments, url: urlString)

        switch transport {
        case .sse:
            endpoint = .unsupported(reason: "Legacy SSE transport isn't probed")
        case .http:
            guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                endpoint = .unsupported(reason: "Invalid server URL")
                return
            }
            endpoint = .http(url: url, headers: Self.stringMap(dict["headers"]))
        case .stdio:
            guard !command.isEmpty else {
                endpoint = .unsupported(reason: "No command configured")
                return
            }
            endpoint = .stdio(command: command, arguments: arguments,
                              environment: Self.stringMap(dict["env"]), workingDirectory: workingDirectory)
        }
    }

    var isProbeable: Bool {
        if case .unsupported = endpoint { return false }
        return true
    }

    /// SHA-256 of the canonical `{"args","command","url"}` JSON, hex-encoded.
    static func hash(command: String, arguments: [String], url: String) -> String {
        let canonical: [String: Any] = ["command": command, "args": arguments, "url": url]
        let data = (try? JSONSerialization.data(withJSONObject: canonical, options: [.sortedKeys, .withoutEscapingSlashes]))
            ?? Data("\(command)\u{0}\(arguments.joined(separator: "\u{0}"))\u{0}\(url)".utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stringMap(_ value: Any?) -> [String: String] {
        guard let dict = value as? [String: Any] else { return [:] }
        return dict.compactMapValues { value in
            switch value {
            case let string as String: string
            case let number as NSNumber: number.stringValue
            default: nil
            }
        }
    }
}
