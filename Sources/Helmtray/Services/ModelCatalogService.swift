import Foundation

protocol ModelCataloging: Sendable {
    /// Cloud presets: the bundled catalog with the user's override merged over it by `id`.
    func cloudModels() -> [AIModelProfile]
}

/// Loads `Resources/models.json`, then `~/Library/Application Support/Helmtray/models.json` if present.
/// Override entries replace bundled ones with the same `id`; new ones are appended.
/// Accepts `{"models": [...]}` or a bare array. A bad file is skipped, never fatal.
struct ModelCatalogService: ModelCataloging {
    static let defaultModelID = "claude-sonnet-5-5"
    static let resourceBundleName = "Helmtray_Helmtray.bundle"

    static var defaultOverrideURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Helmtray/models.json")
    }

    /// Used only if the resource bundle can't be found (e.g. a hand-assembled `.app`).
    static let fallbackModels = [
        AIModelProfile(id: defaultModelID, name: "Claude Sonnet 5.5", shortName: "Sonnet 5.5",
                       provider: .anthropic, contextWindow: 1_000_000),
    ]

    let bundledURL: URL?
    let overrideURL: URL?

    init(bundledURL: URL? = ModelCatalogService.locateBundledCatalog(),
         overrideURL: URL? = ModelCatalogService.defaultOverrideURL) {
        self.bundledURL = bundledURL
        self.overrideURL = overrideURL
    }

    func cloudModels() -> [AIModelProfile] {
        var models = bundledURL.flatMap(Self.load) ?? Self.fallbackModels
        if let overrideURL, let overrides = Self.load(overrideURL) {
            for model in overrides {
                if let index = models.firstIndex(where: { $0.id == model.id }) {
                    models[index] = model
                } else {
                    models.append(model)
                }
            }
        }
        return models
    }

    static func load(_ url: URL) -> [AIModelProfile]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> [AIModelProfile]? {
        struct Catalog: Decodable { let models: [AIModelProfile] }
        let decoder = JSONDecoder()
        let models = (try? decoder.decode(Catalog.self, from: data).models)
            ?? (try? decoder.decode([AIModelProfile].self, from: data))
        return models?.filter { !$0.id.isEmpty && $0.contextWindow > 0 }
    }

    /// Finds the SwiftPM resource bundle without `Bundle.module`, which traps when it's missing.
    static func locateBundledCatalog() -> URL? {
        let candidates = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle.main.executableURL?.deletingLastPathComponent(),
        ].compactMap { $0 }
        for directory in candidates {
            let bundleURL = directory.appendingPathComponent(resourceBundleName)
            if let url = Bundle(url: bundleURL)?.url(forResource: "models", withExtension: "json") { return url }
        }
        return nil
    }
}
