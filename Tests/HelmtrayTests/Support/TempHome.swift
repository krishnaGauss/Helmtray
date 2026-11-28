import Foundation
@testable import Helmtray

/// A throwaway fake home directory so tests never touch real client configs.
struct TempHome {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("helmtray-home-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    var vaultURL: URL { url.appendingPathComponent("Library/Application Support/Helmtray/vault.json") }

    func makeService() -> MCPConfigService {
        MCPConfigService(home: url, vault: MCPVaultStore(fileURL: vaultURL))
    }

    @discardableResult
    func write(_ json: String, for client: MCPClient, permissions: Int = 0o600) throws -> URL {
        let file = client.configURL(home: url)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        return file
    }

    func read(_ client: MCPClient) throws -> Data {
        try Data(contentsOf: client.configURL(home: url))
    }

    func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Semantic JSON equality (key order and whitespace ignored).
func jsonEqual(_ lhs: Data, _ rhs: Data) throws -> Bool {
    let left = try JSONSerialization.jsonObject(with: lhs) as? NSDictionary
    let right = try JSONSerialization.jsonObject(with: rhs) as? NSDictionary
    return left != nil && left == right
}

func jsonObject(_ data: Data) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
}
