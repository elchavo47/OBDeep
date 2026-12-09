import SwiftUI

/// Maps a catalogue make name to a bundled brand logo (Assets.xcassets/Brands) and renders it as a premium badge.
/// Logos are matched by a slug of the make (accent/space/‑ folded), with a few aliases for makes that share another
/// brand's badge. Falls back to a neutral car glyph when no logo is bundled.
enum BrandLogo {
    /// Slugs present in Assets.xcassets/Brands (one imageset per name).
    static let available: Set<String> = [
        "alfa-romeo", "audi", "bmw", "chevrolet", "chrysler", "citroen", "dacia", "daewoo", "dodge", "fiat",
        "ford", "honda", "hummer", "hyundai", "infiniti", "jaguar", "jeep", "kia", "land-rover", "lexus",
        "mazda", "mercedes-benz", "mini", "mitsubishi", "nissan", "opel", "peugeot", "porsche", "renault",
        "rover", "saab", "seat", "skoda", "smart", "subaru", "suzuki", "toyota", "volkswagen", "volvo",
    ]

    /// Makes with no badge of their own that borrow a related brand's.
    private static let aliases: [String: String] = ["tofas": "fiat"]

    /// The asset name for a make, or nil when none is bundled (the badge then shows a car glyph).
    static func asset(for make: String) -> String? {
        let key = slug(make)
        if available.contains(key) { return key }
        return aliases[key]
    }

    private static func slug(_ make: String) -> String {
        let folded = make.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en")).lowercased()
        var out = ""
        for ch in folded {
            if ch.isLetter || ch.isNumber { out.append(ch) }
            else if ch == " " || ch == "_" || ch == "-" { out.append("-") }
        }
        while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

/// A rounded, light tile holding the brand logo (so colored/dark logos stay legible in dark mode), or a car glyph.
struct BrandBadge: View {
    let make: String
    var size: CGFloat = 34
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Color.white)
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            if let asset = BrandLogo.asset(for: make) {
                Image(asset).resizable().scaledToFit().padding(size * 0.16)
            } else {
                Image(systemName: "car.fill").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(theme.muted)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
