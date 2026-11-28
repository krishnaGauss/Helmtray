import SwiftUI

/// Monospaced `:3000` capsule; shows `+N` when a process listens on more ports.
struct PortPillView: View {
    let ports: [Int]

    var body: some View {
        HStack(spacing: 3) {
            Text(":\(ports.first.map(String.init) ?? "–")")
            if ports.count > 1 {
                Text("+\(ports.count - 1)")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(.quaternary, in: Capsule())
        .help(ports.map { ":\($0)" }.joined(separator: "  "))
    }
}
