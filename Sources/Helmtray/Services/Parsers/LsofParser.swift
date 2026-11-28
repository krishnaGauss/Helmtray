import Foundation

/// A PID and the TCP ports it is listening on, as reported by `lsof`.
struct ListeningProcess: Equatable, Sendable {
    let pid: Int32
    var name: String
    var ports: Set<Int>
}

/// Pure parsers for `lsof -F` field output (one field per line, first char is the field id).
enum LsofParser {
    /// Parses `lsof -iTCP -sTCP:LISTEN -nP -F pcn`. Results are sorted by PID; IPv4/IPv6
    /// duplicates of the same port collapse into one entry.
    static func parseListening(_ output: String) -> [ListeningProcess] {
        var byPID: [Int32: ListeningProcess] = [:]
        var current: Int32?

        for line in output.split(whereSeparator: \.isNewline) {
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())
            switch field {
            case "p":
                current = Int32(value)
                if let pid = current, byPID[pid] == nil {
                    byPID[pid] = ListeningProcess(pid: pid, name: "", ports: [])
                }
            case "c":
                if let pid = current { byPID[pid]?.name = value }
            case "n":
                if let pid = current, let port = port(fromAddress: value) {
                    byPID[pid]?.ports.insert(port)
                }
            default:
                continue
            }
        }
        return byPID.values
            .filter { !$0.ports.isEmpty }
            .sorted { $0.pid < $1.pid }
    }

    /// Extracts the port from `*:3000`, `127.0.0.1:5432`, `[::1]:8080`
    /// (ignoring any `->remote` suffix).
    static func port(fromAddress address: String) -> Int? {
        let local = address.components(separatedBy: "->").first ?? address
        guard let colon = local.lastIndex(of: ":") else { return nil }
        guard let port = Int(local[local.index(after: colon)...]), (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    /// Parses `lsof -a -p <pids> -d cwd -Fpn` into PID → working directory.
    static func parseWorkingDirectories(_ output: String) -> [Int32: String] {
        var result: [Int32: String] = [:]
        var current: Int32?
        var currentFD: String?

        for line in output.split(whereSeparator: \.isNewline) {
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())
            switch field {
            case "p":
                current = Int32(value)
                currentFD = nil
            case "f":
                currentFD = value
            case "n":
                guard let pid = current, currentFD == nil || currentFD == "cwd" else { continue }
                if result[pid] == nil, !value.isEmpty { result[pid] = value }
            default:
                continue
            }
        }
        return result
    }
}
