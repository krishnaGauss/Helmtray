import Foundation

/// A user-defined group of MCP servers toggled together (e.g. "Frontend", "Research").
struct MCPCluster: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    /// Member IDs in `MCPServerEntry.id` form (`<client-id>/<server-name>`).
    var serverIDs: [String]

    init(id: UUID = UUID(), name: String, serverIDs: [String] = []) {
        self.id = id
        self.name = name
        self.serverIDs = serverIDs
    }

    enum State: Equatable, Sendable {
        case empty, on, off, mixed
    }

    /// Aggregate enabled state of the members that still exist.
    func state(in entries: [MCPServerEntry]) -> State {
        let members = entries.filter { serverIDs.contains($0.id) }
        guard !members.isEmpty else { return .empty }
        let enabled = members.filter(\.isEnabled).count
        if enabled == members.count { return .on }
        return enabled == 0 ? .off : .mixed
    }

    // MARK: Vault encoding (plain JSON so the vault stays one JSONSerialization document)

    var jsonObject: [String: Any] {
        ["id": id.uuidString, "name": name, "serverIDs": serverIDs]
    }

    init?(jsonObject: Any) {
        guard let dict = jsonObject as? [String: Any],
              let idString = dict["id"] as? String, let id = UUID(uuidString: idString),
              let name = dict["name"] as? String
        else { return nil }
        self.init(id: id, name: name, serverIDs: dict["serverIDs"] as? [String] ?? [])
    }
}
