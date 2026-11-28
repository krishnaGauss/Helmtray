import SwiftUI

/// Small uppercase group header with an icon and trailing detail.
struct SectionHeader: View {
    let systemImage: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .frame(width: 12)
            Text(title.uppercased())
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(detail)
                .font(.system(size: 10, design: .monospaced))
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}
