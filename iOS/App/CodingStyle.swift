import SwiftUI

// Shared look of the coding screens (module settings, light channel editor, write sheet): a coloured hero with
// soft light shapes, glass chips on it, filter chips, lifted cards and a floating action bar.

/// The coloured header of a coding screen: an icon (or a short badge such as a channel number), an eyebrow line,
/// the title, an optional subtitle, and whatever the screen puts under it (status chips, a retry button).
struct CodingHero<Footer: View>: View {
    let tint: Color
    var symbol: String = "slider.horizontal.3"
    var badge: String? = nil
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var footer: () -> Footer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(0.18))
                    RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 1)
                    if let badge {
                        Text(verbatim: badge).font(.title2.weight(.heavy).monospacedDigit()).minimumScaleFactor(0.6)
                    } else {
                        Image(systemName: symbol).font(.system(size: 24, weight: .semibold))
                    }
                }
                .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: eyebrow).font(.caption2.weight(.heavy)).tracking(1.1).textCase(.uppercase).opacity(0.78)
                        .lineLimit(1)
                    Text(verbatim: title).font(.title3.weight(.bold)).lineLimit(3).minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle).font(.caption).opacity(0.82).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            footer()
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { CodingHeroBackground(tint: tint, second: theme.violet) }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .shadow(color: tint.opacity(scheme == .dark ? 0.35 : 0.3), radius: 18, y: 8)
    }
}

extension CodingHero where Footer == EmptyView {
    init(tint: Color, symbol: String = "slider.horizontal.3", badge: String? = nil, eyebrow: String, title: String, subtitle: String? = nil) {
        self.init(tint: tint, symbol: symbol, badge: badge, eyebrow: eyebrow, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Gradient with a few soft light shapes; clipped by whatever it is put behind.
struct CodingHeroBackground: View {
    let tint: Color
    let second: Color
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                LinearGradient(colors: [tint, tint.opacity(0.85), second.opacity(0.92)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(.white.opacity(0.16)).frame(width: 230, height: 230).blur(radius: 6)
                    .position(x: w - 40, y: -10)
                Circle().fill(.white.opacity(0.07)).frame(width: 170, height: 170)
                    .position(x: w - 10, y: h + 20)
                Circle().stroke(.white.opacity(0.1), lineWidth: 16).frame(width: 130, height: 130)
                    .position(x: 10, y: h + 30)
                LinearGradient(colors: [.white.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A small translucent capsule for the hero (status, counts, fit).
struct GlassChip: View {
    let symbol: String
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.caption2.weight(.bold))
            Text(verbatim: text).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.white.opacity(0.18), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.5))
    }
}

/// A selectable filter capsule; the selected one is filled with the accent gradient.
struct FilterChip: View {
    let title: String
    var symbol: String? = nil
    var count: Int? = nil
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.caption.weight(.bold)) }
                Text(verbatim: title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let count {
                    Text(verbatim: "\(count)").font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(selected ? Color.white.opacity(0.25) : theme.raised, in: Capsule())
                }
            }
            .foregroundStyle(selected ? .white : theme.text)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background {
                if selected {
                    Capsule().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing))
                        .shadow(color: theme.accent.opacity(0.3), radius: 6, y: 3)
                } else {
                    Capsule().fill(theme.panel)
                    Capsule().strokeBorder(theme.border, lineWidth: 1)
                }
            }
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lifted card surface: panel colour, hairline border (or a coloured one), soft shadow.
struct LiftedCard: ViewModifier {
    var radius: CGFloat = 20
    var highlight: Color? = nil
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let theme = Palette(night: scheme == .dark)
        content
            .background(theme.panel, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(highlight.map { $0.opacity(0.55) } ?? theme.border.opacity(0.8), lineWidth: highlight == nil ? 0.75 : 1.4)
                .allowsHitTesting(false))
            .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.06), radius: 12, y: 5)
    }
}

extension View {
    func liftedCard(radius: CGFloat = 20, highlight: Color? = nil) -> some View {
        modifier(LiftedCard(radius: radius, highlight: highlight))
    }

    /// A floating, frosted bar for the bottom action of a coding screen.
    func floatingActionBar() -> some View { modifier(FloatingActionBar()) }
}

struct FloatingActionBar: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.1 : 0.6), lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.14), radius: 20, y: 8)
            .padding(.horizontal, 12).padding(.bottom, 6)
    }
}

/// The main call to action: a gradient capsule (grey when disabled).
struct GradientCapsuleLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    var enabled = true
    var height: CGFloat = 52
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let theme = Palette(night: scheme == .dark)
        Label(title, systemImage: symbol)
            .font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: height)
            .background {
                if enabled {
                    Capsule().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing))
                        .shadow(color: theme.accent.opacity(0.35), radius: 10, y: 4)
                } else {
                    Capsule().fill(theme.muted.opacity(0.4))
                }
            }
    }
}

/// Slight shrink while pressed, for card-like buttons.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Section title above a group of cards: a coloured dot, the title and an optional count.
struct CodingSectionTitle: View {
    let title: String
    var color: Color
    var count: Int? = nil
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let theme = Palette(night: scheme == .dark)
        HStack(spacing: 8) {
            Capsule().fill(color).frame(width: 4, height: 16)
            Text(verbatim: title).font(.headline).foregroundStyle(theme.text)
            if let count {
                Text(verbatim: "\(count)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(theme.muted)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(theme.raised, in: Capsule())
            }
            Spacer()
        }
        .padding(.horizontal, 4).padding(.top, 4)
    }
}

extension Palette {
    /// Colour of a setting's fit to the car's module variant.
    func fitColor(_ fit: String?) -> Color {
        switch fit ?? "" {
        case "match": return green
        case "verified": return accent
        case "other": return muted
        default: return amber
        }
    }
}

enum CodingFit {
    static func text(_ fit: String?) -> String {
        switch fit ?? "" {
        case "match": return String(localized: "Aracına uygun")
        case "verified": return String(localized: "Doğrulanmış")
        case "other": return String(localized: "Başka modül sürümü")
        default: return String(localized: "Doğrulanmamış")
        }
    }

    static func symbol(_ fit: String?) -> String {
        switch fit ?? "" {
        case "match": return "checkmark.seal.fill"
        case "verified": return "checkmark.shield.fill"
        case "other": return "square.stack.3d.down.right"
        default: return "questionmark.diamond.fill"
        }
    }
}
