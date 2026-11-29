import SwiftUI

/// Form mode: a dynamic SwiftUI form built from the MCP schema. URL mode: a consent card with the
/// destination host highlighted; the link is opened only on an explicit click (never pre-fetched).
/// Accept / Decline / Cancel stay strictly separate actions.
struct ElicitationFormView: View {
    let request: ElicitationRequest
    /// Returns field errors; empty means submitted.
    let onSubmit: ([String: String]) -> [String: String]
    let onOpenURL: () -> Void
    let onDecline: () -> Void
    let onCancel: () -> Void

    @State private var values: [String: String] = [:]
    @State private var errors: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: request.mode == .url ? "link" : "list.bullet.rectangle")
                    .foregroundStyle(.secondary)
                Text(request.serverName)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                Text("asks")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Text(request.message.isEmpty ? "The server needs a response." : request.message)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)

            switch request.mode {
            case .form: form
            case .url: urlConsent
            }
        }
        .onAppear(perform: seedDefaults)
    }

    // MARK: Form mode

    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            if request.schema.fields.isEmpty {
                Text("No fields requested — Accept sends an empty response.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            ForEach(request.schema.fields) { field in
                fieldRow(field)
            }
            HStack(spacing: 6) {
                Button("Cancel", action: onCancel)
                    .help("Dismiss without answering (the server may ask again)")
                Spacer(minLength: 4)
                Button("Decline", action: onDecline)
                    .help("Explicitly refuse this request")
                Button("Accept") { errors = onSubmit(values) }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func fieldRow(_ field: ElicitationField) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text(field.title).font(.system(size: 10.5, weight: .medium))
                if field.isRequired { Text("*").foregroundStyle(.red) }
                Spacer(minLength: 0)
                if let error = errors[field.name] {
                    Text(error).font(.system(size: 9.5)).foregroundStyle(.red)
                }
            }
            control(for: field)
            if let description = field.description {
                Text(description)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func control(for field: ElicitationField) -> some View {
        switch field.kind {
        case .boolean:
            Toggle(isOn: Binding(
                get: { values[field.name] == "true" },
                set: { values[field.name] = $0 ? "true" : "false" }
            )) { EmptyView() }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        case let .enumeration(options, labels):
            Picker(field.title, selection: binding(field.name)) {
                if !field.isRequired { Text("—").tag("") }
                ForEach(Array(zip(options, labels)), id: \.0) { option, label in
                    Text(label).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
        case let .number(isInteger, minimum, maximum):
            TextField(numberPlaceholder(isInteger: isInteger, minimum: minimum, maximum: maximum), text: binding(field.name))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, design: .monospaced))
                .controlSize(.small)
        case let .string(format, _, _):
            TextField(format.map { "\($0)…" } ?? "", text: binding(field.name))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .controlSize(.small)
        }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0; errors[name] = nil })
    }

    private func numberPlaceholder(isInteger: Bool, minimum: Double?, maximum: Double?) -> String {
        let kind = isInteger ? "Whole number" : "Number"
        switch (minimum, maximum) {
        case let (min?, max?): return "\(kind) \(Self.format(min))–\(Self.format(max))"
        case let (min?, nil): return "\(kind) ≥ \(Self.format(min))"
        case let (nil, max?): return "\(kind) ≤ \(Self.format(max))"
        default: return kind
        }
    }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }

    private func seedDefaults() {
        guard values.isEmpty else { return }
        for field in request.schema.fields {
            if let value = field.defaultValue { values[field.name] = value.displayText }
            else if case let .enumeration(options, _) = field.kind, field.isRequired, let first = options.first {
                values[field.name] = first
            }
        }
    }

    // MARK: URL mode

    private var urlConsent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let url = request.url {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: url.scheme == "https" ? "lock.fill" : "lock.open.fill")
                            .foregroundStyle(url.scheme == "https" ? Color.green : Color.red)
                        Text(request.urlHost ?? "Unknown host")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                    Text(highlighted(url))
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.orange.opacity(0.35)))
                Text("Helmtray hasn't loaded this link. Check the domain before opening it.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            } else {
                Label("The server didn't send a valid URL.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 6) {
                Button("Cancel", action: onCancel)
                Spacer(minLength: 4)
                Button("Decline", action: onDecline)
                Button("Open \(request.urlHost ?? "link")", action: onOpenURL)
                    .buttonStyle(.borderedProminent)
                    .disabled(request.url == nil)
            }
            .controlSize(.small)
        }
    }

    /// Full URL with the host bold and tinted so look-alike domains stand out.
    private func highlighted(_ url: URL) -> AttributedString {
        var text = AttributedString(url.absoluteString)
        text.foregroundColor = .secondary
        if let host = url.host(), let range = text.range(of: host) {
            text[range].foregroundColor = .orange
            text[range].font = .system(size: 10, weight: .bold, design: .monospaced)
        }
        return text
    }
}
