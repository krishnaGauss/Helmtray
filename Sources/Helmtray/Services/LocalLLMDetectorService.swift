import Foundation

protocol LocalLLMDetecting: Sendable {
    /// Models currently loaded by local runners, with their live allocated context. Never throws.
    func detectLoadedModels() async -> [AIModelProfile]
}

/// Asks Ollama, LM Studio and llama.cpp on localhost what they have loaded, concurrently, with an
/// 800 ms budget each. A runner that isn't running (or answers with something else) is skipped silently.
struct LocalLLMDetectorService: LocalLLMDetecting {
    static let timeout: TimeInterval = 0.8
    static let ollamaURL = URL(string: "http://127.0.0.1:11434/api/ps")!
    static let lmStudioURL = URL(string: "http://127.0.0.1:1234/api/v0/models")!
    static let llamaCppURL = URL(string: "http://127.0.0.1:8080/props")!
    static let ollamaDefaultContext = 4096

    private let session: URLSession

    init(session: URLSession = LocalLLMDetectorService.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    func detectLoadedModels() async -> [AIModelProfile] {
        async let ollama = fetch(Self.ollamaURL).map(Self.parseOllama) ?? []
        async let lmStudio = fetch(Self.lmStudioURL).map(Self.parseLMStudio) ?? []
        async let llamaCpp = fetch(Self.llamaCppURL).map(Self.parseLlamaCpp) ?? []
        return await ollama + lmStudio + llamaCpp
    }

    private func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    // MARK: Pure parsers

    /// `GET /api/ps` → `{"models": [{"name", "model", "context_length"?}]}`.
    static func parseOllama(_ data: Data) -> [AIModelProfile] {
        struct Response: Decodable {
            struct Model: Decodable {
                let name: String?
                let model: String?
                let context_length: Int?
            }
            let models: [Model]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return (response.models ?? []).compactMap { model in
            guard let name = model.name ?? model.model, !name.isEmpty else { return nil }
            let context = model.context_length.flatMap { $0 > 0 ? $0 : nil } ?? ollamaDefaultContext
            return local(id: "ollama:\(name)", runner: "Ollama", model: name, provider: .ollama, context: context)
        }
    }

    /// `GET /api/v0/models` → `{"data": [{"id", "type", "state", "loaded_context_length"?, "max_context_length"?}]}`.
    /// Uses `loaded_context_length` (what's actually allocated) over `max_context_length` (the architecture's max).
    static func parseLMStudio(_ data: Data) -> [AIModelProfile] {
        struct Response: Decodable {
            struct Model: Decodable {
                let id: String
                let type: String?
                let state: String?
                let loaded_context_length: Int?
                let max_context_length: Int?
            }
            let data: [Model]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        return (response.data ?? []).compactMap { model in
            guard model.state?.lowercased() == "loaded", model.type?.lowercased() != "embeddings" else { return nil }
            let loaded = model.loaded_context_length.flatMap { $0 > 0 ? $0 : nil }
            guard let context = loaded ?? model.max_context_length, context > 0 else { return nil }
            return local(id: "lmstudio:\(model.id)", runner: "LM Studio", model: model.id,
                         provider: .lmStudio, context: context)
        }
    }

    /// `GET /props` → `{"default_generation_settings": {"n_ctx"}}` (older builds: top-level `n_ctx`).
    static func parseLlamaCpp(_ data: Data) -> [AIModelProfile] {
        struct Response: Decodable {
            struct Settings: Decodable { let n_ctx: Int? }
            let default_generation_settings: Settings?
            let n_ctx: Int?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let context = response.default_generation_settings?.n_ctx ?? response.n_ctx, context > 0
        else { return [] }
        let label = "llama.cpp (\(AIModelProfile.formatContext(context)))"
        return [AIModelProfile(id: "llamacpp", name: label, shortName: label, provider: .llamaCpp, contextWindow: context)]
    }

    private static func local(id: String, runner: String, model: String, provider: AIModelProfile.Provider,
                              context: Int) -> AIModelProfile {
        let contextLabel = AIModelProfile.formatContext(context)
        return AIModelProfile(id: id, name: "\(runner) · \(model) (\(contextLabel))",
                              shortName: "\(model) (\(contextLabel))", provider: provider, contextWindow: context)
    }
}
