import Foundation

/// A value typed into an elicitation form, serialised into the hook's `content` object.
enum ElicitationValue: Equatable, Sendable {
    case string(String)
    case integer(Int)
    case number(Double)
    case boolean(Bool)

    var jsonObject: Any {
        switch self {
        case let .string(value): value
        case let .integer(value): value
        case let .number(value): value
        case let .boolean(value): value
        }
    }

    /// Text shown in a form field.
    var displayText: String {
        switch self {
        case let .string(value): value
        case let .integer(value): String(value)
        case let .number(value): String(value)
        case let .boolean(value): value ? "true" : "false"
        }
    }
}

/// One property of an MCP elicitation `requestedSchema` (flat object of primitives, per the spec).
struct ElicitationField: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable {
        case string(format: String?, minLength: Int?, maxLength: Int?)
        case number(isInteger: Bool, minimum: Double?, maximum: Double?)
        case boolean
        /// `options` are the raw values sent back; `labels` are what the user sees.
        case enumeration(options: [String], labels: [String])
    }

    let name: String
    let title: String
    let description: String?
    let kind: Kind
    let isRequired: Bool
    let defaultValue: ElicitationValue?

    var id: String { name }
}

/// Typed parser for MCP Elicitation form schemas.
struct ElicitationSchema: Equatable, Sendable {
    var fields: [ElicitationField]

    static let empty = ElicitationSchema(fields: [])

    /// Parses `{"type":"object","properties":{…},"required":[…]}`. Unknown property types are
    /// read as plain strings so a form is always renderable. Fields are ordered required-first,
    /// then by name (`JSONSerialization` doesn't keep key order).
    static func parse(_ object: Any?) -> ElicitationSchema {
        guard let schema = object as? [String: Any],
              let properties = schema["properties"] as? [String: Any]
        else { return .empty }
        let required = Set(schema["required"] as? [String] ?? [])

        let names = properties.keys.sorted { lhs, rhs in
            let (left, right) = (required.contains(lhs), required.contains(rhs))
            return left == right ? lhs < rhs : left
        }
        let fields = names.compactMap { name -> ElicitationField? in
            guard let property = properties[name] as? [String: Any] else { return nil }
            return field(name: name, property: property, isRequired: required.contains(name))
        }
        return ElicitationSchema(fields: fields)
    }

    private static func field(name: String, property: [String: Any], isRequired: Bool) -> ElicitationField {
        let type = property["type"] as? String ?? "string"
        let title = property["title"] as? String ?? name
        let description = property["description"] as? String
        let kind: ElicitationField.Kind
        var defaultValue: ElicitationValue?

        if let options = property["enum"] as? [String] {
            let labels = (property["enumNames"] as? [String]).flatMap { $0.count == options.count ? $0 : nil } ?? options
            kind = .enumeration(options: options, labels: labels)
            defaultValue = (property["default"] as? String).map(ElicitationValue.string)
        } else if let oneOf = property["oneOf"] as? [[String: Any]], !oneOf.isEmpty {
            let options = oneOf.compactMap { $0["const"] as? String }
            let labels = oneOf.compactMap { ($0["title"] as? String) ?? ($0["const"] as? String) }
            kind = .enumeration(options: options, labels: labels.count == options.count ? labels : options)
            defaultValue = (property["default"] as? String).map(ElicitationValue.string)
        } else {
            switch type {
            case "boolean":
                kind = .boolean
                defaultValue = (property["default"] as? Bool).map(ElicitationValue.boolean)
            case "number", "integer":
                let isInteger = type == "integer"
                kind = .number(isInteger: isInteger,
                               minimum: (property["minimum"] as? NSNumber)?.doubleValue,
                               maximum: (property["maximum"] as? NSNumber)?.doubleValue)
                if let number = property["default"] as? NSNumber {
                    defaultValue = isInteger ? .integer(number.intValue) : .number(number.doubleValue)
                }
            default:
                kind = .string(format: property["format"] as? String,
                               minLength: property["minLength"] as? Int,
                               maxLength: property["maxLength"] as? Int)
                defaultValue = (property["default"] as? String).map(ElicitationValue.string)
            }
        }
        return ElicitationField(name: name, title: title, description: description, kind: kind,
                                isRequired: isRequired, defaultValue: defaultValue)
    }

    /// Converts raw text input to typed values and validates it.
    /// - Returns: the typed `content` on success, or per-field error messages.
    func validate(_ input: [String: String]) -> Result<[String: ElicitationValue], ElicitationValidationError> {
        var content: [String: ElicitationValue] = [:]
        var errors: [String: String] = [:]

        for field in fields {
            let raw = (input[field.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                if case .boolean = field.kind {
                    content[field.name] = .boolean(false)
                } else if field.isRequired {
                    errors[field.name] = "Required"
                }
                continue
            }
            switch field.kind {
            case let .string(_, minLength, maxLength):
                if let minLength, raw.count < minLength { errors[field.name] = "At least \(minLength) characters" }
                else if let maxLength, raw.count > maxLength { errors[field.name] = "At most \(maxLength) characters" }
                else { content[field.name] = .string(raw) }
            case let .number(isInteger, minimum, maximum):
                guard let value = Double(raw), !isInteger || Int(raw) != nil else {
                    errors[field.name] = isInteger ? "Whole number" : "Number"
                    continue
                }
                if let minimum, value < minimum { errors[field.name] = "≥ \(Self.format(minimum))" }
                else if let maximum, value > maximum { errors[field.name] = "≤ \(Self.format(maximum))" }
                else { content[field.name] = isInteger ? .integer(Int(raw) ?? Int(value)) : .number(value) }
            case .boolean:
                content[field.name] = .boolean(raw == "true")
            case let .enumeration(options, _):
                if options.contains(raw) { content[field.name] = .string(raw) } else { errors[field.name] = "Pick an option" }
            }
        }
        return errors.isEmpty ? .success(content) : .failure(ElicitationValidationError(fieldErrors: errors))
    }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }
}

struct ElicitationValidationError: Error, Equatable, Sendable {
    let fieldErrors: [String: String]
}

/// An MCP server asking the user for input, via the `Elicitation` hook.
struct ElicitationRequest: Equatable, Sendable {
    enum Mode: String, Equatable, Sendable {
        case form
        case url
    }

    var serverName: String
    var message: String
    var mode: Mode
    var schema: ElicitationSchema
    /// Only for `.url` mode. Never fetched by Helmtray; opened only on an explicit click.
    var url: URL?

    /// The host the user is being sent to, shown highlighted on the consent card.
    var urlHost: String? { url?.host() }
}
