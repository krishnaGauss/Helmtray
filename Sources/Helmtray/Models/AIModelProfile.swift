import Foundation

/// A model the context budget is measured against: a cloud preset, a live local runner, or a custom window.
struct AIModelProfile: Identifiable, Hashable, Sendable, Codable {
    enum Provider: String, Hashable, Sendable, Codable {
        case anthropic, openai, google
        case ollama, lmStudio = "lmstudio", llamaCpp = "llamacpp"
        case custom, other

        var displayName: String {
            switch self {
            case .anthropic: "Anthropic"
            case .openai: "OpenAI"
            case .google: "Google"
            case .ollama: "Ollama"
            case .lmStudio: "LM Studio"
            case .llamaCpp: "llama.cpp"
            case .custom: "Custom"
            case .other: "Other"
            }
        }

        var isLocal: Bool { self == .ollama || self == .lmStudio || self == .llamaCpp }

        init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Provider(rawValue: raw.lowercased()) ?? .other
        }
    }

    static let customIDPrefix = "custom:"

    let id: String
    let name: String
    /// Compact label for the picker pill (e.g. "Sonnet 5.5"); falls back to `name`.
    let shortName: String?
    let provider: Provider
    /// Context window in tokens.
    let contextWindow: Int
    /// USD per million input tokens, when known. Not shipped for the bundled presets.
    let inputPricePerMillion: Double?

    init(
        id: String,
        name: String,
        shortName: String? = nil,
        provider: Provider,
        contextWindow: Int,
        inputPricePerMillion: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.provider = provider
        self.contextWindow = contextWindow
        self.inputPricePerMillion = inputPricePerMillion
    }

    var pillTitle: String { shortName ?? name }

    var isLocal: Bool { provider.isLocal }

    /// A user-entered window, round-tripped through its ID (`custom:<tokens>`).
    static func custom(contextWindow: Int) -> AIModelProfile {
        let label = "Custom (\(formatContext(contextWindow)))"
        return AIModelProfile(
            id: "\(customIDPrefix)\(contextWindow)", name: label, shortName: label,
            provider: .custom, contextWindow: contextWindow
        )
    }

    static func custom(id: String) -> AIModelProfile? {
        guard id.hasPrefix(customIDPrefix),
              let tokens = Int(id.dropFirst(customIDPrefix.count)), tokens > 0 else { return nil }
        return custom(contextWindow: tokens)
    }

    /// `4096` → `4K`, `131072` → `128K`, `200000` → `200K`, `1048576` → `1M`, `1050000` → `1.05M`.
    static func formatContext(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            let millions = tokens % 1_048_576 == 0 ? Double(tokens) / 1_048_576 : Double(tokens) / 1_000_000
            return "\(trimmed(millions))M"
        }
        if tokens >= 1000 {
            let thousands = tokens % 1024 == 0 ? Double(tokens) / 1024 : Double(tokens) / 1000
            return "\(trimmed(thousands))K"
        }
        return "\(tokens)"
    }

    private static func trimmed(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%g", rounded)
    }
}
