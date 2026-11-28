import Foundation

enum JSONConfigError: Error, LocalizedError, Equatable {
    case invalidJSON(path: String, reason: String)
    case notAnObject(path: String)
    case serversNotAnObject(path: String)
    case modifiedConcurrently(path: String)
    case serverNotFound(name: String)
    case ioFailed(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .invalidJSON(path, reason): "\(Self.short(path)) isn't valid JSON (\(reason)); left untouched"
        case let .notAnObject(path): "\(Self.short(path)) isn't a JSON object; left untouched"
        case let .serversNotAnObject(path): "\"mcpServers\" in \(Self.short(path)) isn't an object; left untouched"
        case let .modifiedConcurrently(path): "\(Self.short(path)) kept changing; try again"
        case let .serverNotFound(name): "Server \"\(name)\" no longer exists"
        case let .ioFailed(path, reason): "Couldn't write \(Self.short(path)): \(reason)"
        }
    }

    var isConcurrentModification: Bool {
        if case .modifiedConcurrently = self { return true }
        return false
    }

    private static func short(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

/// A parsed JSON config: the untouched original bytes plus a mutable root object.
/// Only ever used inside an actor; never shared across threads.
struct JSONConfigDocument {
    /// Symlink-resolved location, so edits land in the real file (dotfile managers stay intact).
    let url: URL
    let originalData: Data
    var root: [String: Any]
    let permissions: mode_t

    /// The `mcpServers` dictionary; missing is treated as empty, any other type is an error.
    func servers() throws -> [String: Any] {
        guard let value = root[MCPClient.serversKey] else { return [:] }
        guard let servers = value as? [String: Any] else {
            throw JSONConfigError.serversNotAnObject(path: url.path)
        }
        return servers
    }

    mutating func setServers(_ servers: [String: Any]) {
        root[MCPClient.serversKey] = servers
    }
}

/// Safe read/modify/write for user-owned JSON config files.
enum JSONConfigFile {
    static let writeOptions: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

    static func backupURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".helmtray.bak")
    }

    static func read(_ url: URL) throws -> JSONConfigDocument {
        let resolved = url.resolvingSymlinksInPath()
        let data: Data
        do {
            data = try Data(contentsOf: resolved)
        } catch {
            throw JSONConfigError.ioFailed(path: resolved.path, reason: error.localizedDescription)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path)
        let permissions = (attributes?[.posixPermissions] as? NSNumber).map { mode_t($0.uint16Value) } ?? 0o600

        let root: [String: Any]
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) {
            root = [:]
        } else {
            let object: Any
            do {
                object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            } catch {
                throw JSONConfigError.invalidJSON(path: resolved.path, reason: (error as NSError).debugDescription)
            }
            guard let dict = object as? [String: Any] else {
                throw JSONConfigError.notAnObject(path: resolved.path)
            }
            root = dict
        }
        return JSONConfigDocument(url: resolved, originalData: data, root: root, permissions: permissions)
    }

    /// Writes `document.root` back. Refuses if the file changed since it was read, optionally
    /// saves the original bytes to `<file>.helmtray.bak` first, and preserves POSIX permissions.
    /// - Returns: the backup URL if one was written.
    @discardableResult
    static func write(_ document: JSONConfigDocument, backup: Bool) throws -> URL? {
        let path = document.url.path
        let current = try? Data(contentsOf: document.url)
        guard current == document.originalData else {
            throw JSONConfigError.modifiedConcurrently(path: path)
        }

        var backupURL: URL?
        if backup {
            let target = Self.backupURL(for: document.url)
            try atomicWrite(document.originalData, to: target, permissions: document.permissions)
            backupURL = target
        }

        var output: Data
        do {
            output = try JSONSerialization.data(withJSONObject: document.root, options: writeOptions)
        } catch {
            throw JSONConfigError.ioFailed(path: path, reason: error.localizedDescription)
        }
        output.append(0x0A)
        try atomicWrite(output, to: document.url, permissions: document.permissions)
        return backupURL
    }

    /// Temp file + `rename(2)` in the same directory: readers see the old or new file, never a
    /// partial one. The temp file is created with the final permissions, so a `0600` secret
    /// file is never briefly world-readable (which `Data.write(options: .atomic)` would allow).
    static func atomicWrite(_ data: Data, to url: URL, permissions: mode_t) throws {
        let path = url.path
        let tempPath = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).helmtray-tmp").path

        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, permissions)
        guard fd >= 0 else { throw posixFailure(path) }
        var renamed = false
        defer { if !renamed { unlink(tempPath) } }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            fchmod(fd, permissions)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            throw JSONConfigError.ioFailed(path: path, reason: error.localizedDescription)
        }
        guard rename(tempPath, path) == 0 else { throw posixFailure(path) }
        renamed = true
    }

    private static func posixFailure(_ path: String) -> JSONConfigError {
        .ioFailed(path: path, reason: String(cString: strerror(errno)))
    }
}
