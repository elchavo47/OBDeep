import SwiftUI

struct SignalBars: View {
    let bars: Int
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let theme = Palette(night: scheme == .dark)
        let color = bars >= 3 ? theme.green : (bars == 2 ? theme.amber : theme.red)
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(1...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(level <= bars ? color : theme.border)
                    .frame(width: 4.5, height: 5 + CGFloat(level) * 3.5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Sinyal gücü"))
        .accessibilityValue(Text(verbatim: "\(bars)/4"))
    }
}

/// Text field styled as a filled, rounded box — used across the premium screens.
struct FieldBox<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(Palette(night: scheme == .dark).raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// How a coding feature fits the module in the car (server-side, from its part number and dataset).
struct FitBadge: View {
    let fit: String?
    var body: some View {
        switch fit ?? "" {
        case "match": badge("Aracına uygun", .green)
        case "verified": badge("Doğrulanmış", .blue)
        case "other": badge("Başka modül sürümü", .secondary)
        default: badge("Doğrulanmamış", .orange)
        }
    }

    private func badge(_ text: LocalizedStringKey, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
