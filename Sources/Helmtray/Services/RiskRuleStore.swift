import Foundation

/// Optional user overrides for the risk classifier at
/// `~/Library/Application Support/Helmtray/risk-rules.json`.
///
/// JSON has no comments, so the template documents itself with `"//"`-prefixed keys, which are ignored.
/// The file is re-read only when its modification date changes, so classification stays well under 1 ms.
actor RiskRuleStore {
    static let shared = RiskRuleStore()

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Helmtray/risk-rules.json")
    }

    static let template = """
    {
      "//": "Helmtray risk rules. Edit, save, and the next agent request uses them. Delete this file to reset.",
      "// safeCommandPrefixes": "Sub-commands starting with these words are capped at Review (amber) instead of High Risk. Secret, protected-path and outside-repo checks still apply.",
      "safeCommandPrefixes": [
        "rm -rf dist",
        "rm -rf .next",
        "rm -rf node_modules",
        "rm -rf build"
      ],
      "// extraHighRiskPaths": "Any path containing one of these fragments is always High Risk (\\"Custom protected path\\").",
      "extraHighRiskPaths": [
        "migrations/",
        "prod.config"
      ]
    }

    """

    let fileURL: URL
    private var cached: RiskRuleSet = .empty
    private var cachedModificationDate: Date?
    private(set) var lastError: String?

    init(fileURL: URL = RiskRuleStore.defaultURL) {
        self.fileURL = fileURL
    }

    /// Current rules; `.empty` when the file is missing or unreadable (the error is kept in `lastError`).
    func rules() -> RiskRuleSet {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let modified = attributes?[.modificationDate] as? Date else {
            cached = .empty
            cachedModificationDate = nil
            lastError = nil
            return .empty
        }
        if modified == cachedModificationDate { return cached }
        cachedModificationDate = modified
        do {
            let data = try Data(contentsOf: fileURL)
            cached = try JSONDecoder().decode(RiskRuleSet.self, from: data)
            lastError = nil
        } catch {
            cached = .empty
            lastError = "risk-rules.json is invalid: \(error.localizedDescription)"
        }
        return cached
    }

    /// Writes the commented template if no rules file exists yet. Never overwrites user edits.
    /// - Returns: the file's URL, ready to open.
    @discardableResult
    func ensureTemplate() throws -> URL {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: fileURL.path) else { return fileURL }
        try manager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try JSONConfigFile.atomicWrite(Data(Self.template.utf8), to: fileURL, permissions: 0o644)
        return fileURL
    }
}
