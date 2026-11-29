import Foundation

/// Three-tier risk of letting an agent run something. Ordered, so `max` picks the worst.
enum RiskLevel: Int, Comparable, CaseIterable, Sendable {
    case low
    case medium
    case high

    static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .low: "Low Risk"
        case .medium: "Review"
        case .high: "High Risk"
        }
    }
}

/// A classifier verdict: the level plus short, developer-readable reasons (`"Force push"`,
/// `"Touches .env.production"`). Only reasons at the winning level are kept, so the strip a
/// developer reads always explains *why* the card has its colour.
struct RiskAssessment: Equatable, Sendable {
    var level: RiskLevel
    var reasons: [String]

    init(level: RiskLevel, reasons: [String] = []) {
        self.level = level
        self.reasons = reasons
    }

    static let low = RiskAssessment(level: .low)

    /// Combines findings: highest level wins, its reasons de-duplicated in first-seen order.
    static func combine(_ findings: [RiskAssessment]) -> RiskAssessment {
        guard let top = findings.map(\.level).max() else { return .low }
        var seen = Set<String>()
        let reasons = findings
            .filter { $0.level == top }
            .flatMap(\.reasons)
            .filter { seen.insert($0).inserted }
        return RiskAssessment(level: top, reasons: reasons)
    }

    /// `Touches .env · Bash` — the one-line strip shown above a command.
    func summary(toolName: String?) -> String {
        (reasons + [toolName].compactMap { $0 }).joined(separator: " · ")
    }
}

/// User overrides from `~/Library/Application Support/Helmtray/risk-rules.json`.
struct RiskRuleSet: Equatable, Sendable, Codable {
    /// Sub-commands starting with these words (e.g. `rm -rf dist`) are capped at `.medium`.
    /// Path checks (secrets, outside repo, protected paths) still apply on top.
    var safeCommandPrefixes: [String] = []
    /// Any path containing one of these fragments (e.g. `migrations/`) is `.high`.
    var extraHighRiskPaths: [String] = []

    static let empty = RiskRuleSet()

    init(safeCommandPrefixes: [String] = [], extraHighRiskPaths: [String] = []) {
        self.safeCommandPrefixes = safeCommandPrefixes
        self.extraHighRiskPaths = extraHighRiskPaths
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        safeCommandPrefixes = try container.decodeIfPresent([String].self, forKey: .safeCommandPrefixes) ?? []
        extraHighRiskPaths = try container.decodeIfPresent([String].self, forKey: .extraHighRiskPaths) ?? []
    }
}
