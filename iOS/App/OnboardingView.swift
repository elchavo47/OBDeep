import SwiftUI

/// First-launch introduction: a few premium, swipeable slides that explain what OBDeep does. Shown once (gated by
/// @AppStorage in OBDeepApp). "Atla" (skip) top-right and the final "Başla" both finish it via `onDone`.
struct OnboardingView: View {
    var onDone: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    private var theme: Palette { Palette(night: scheme == .dark) }

    private struct Slide: Identifiable {
        let id = UUID()
        var image: String? = nil
        var symbol: String = "car.fill"
        var color: (Palette) -> Color = { $0.accent }
        let title: String
        let message: String
    }

    private let slides: [Slide] = [
        Slide(image: "onboard-device",
              title: "OBDeep'e hoş geldin",
              message: "Aracının beynini cebine getir: profesyonel OBD2 arıza teşhisi ve gizli özellik kodlaması — tek uygulamada."),
        Slide(image: "onboard-connect",
              title: "Tak, bağlan, teşhis et",
              message: "Adaptörü aracının OBD soketine tak; bütün modülleri tek tek tara, arıza kodlarını oku ve sil."),
        Slide(symbol: "cpu", color: { $0.violet },
              title: "Araç kodlama",
              message: "Aracına özel binlerce doğrulanmış ayar. Selektörle sis farı, sıralı sinyal, Coming Home ve çok daha fazlası."),
        Slide(symbol: "lock.shield.fill", color: { $0.green },
              title: "Güvenli ve geri alınabilir",
              message: "Her yazmadan önce otomatik yedek alınır, sonuç araçtan doğrulanır. Airbag/ABS gibi güvenlik modülleri her zaman korumada."),
    ]

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            // A soft brand glow behind the content.
            theme.hero.opacity(scheme == .dark ? 0.22 : 0.12)
                .mask(RadialGradient(colors: [.black, .clear], center: .top, startRadius: 0, endRadius: 520))
                .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("Atla") { finish() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(theme.raised.opacity(0.6), in: Capsule())
                }
                .padding(.horizontal, 20).padding(.top, 8)

                TabView(selection: $index) {
                    ForEach(Array(slides.enumerated()), id: \.element.id) { i, slide in
                        slideView(slide).tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(reduceMotion ? nil : .easeInOut, value: index)

                dots
                    .padding(.top, 4)

                Button(action: advance) {
                    Text(index == slides.count - 1 ? "Başla" : "İleri")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
            }
        }
    }

    private func slideView(_ slide: Slide) -> some View {
        VStack(spacing: 26) {
            Spacer(minLength: 8)
            if let image = slide.image {
                Image(image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.18), radius: 22, y: 12)
                    .padding(.horizontal, 22)
                    .accessibilityHidden(true)
            } else {
                ZStack {
                    Circle()
                        .fill(slide.color(theme).opacity(0.14))
                        .frame(width: 148, height: 148)
                    Image(systemName: slide.symbol)
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(colors: [slide.color(theme).opacity(0.85), slide.color(theme)],
                                           startPoint: .top, endPoint: .bottom)
                        )
                        .accessibilityHidden(true)
                }
            }
            VStack(spacing: 12) {
                Text(verbatim: slide.title)
                    .font(.system(size: 27, weight: .bold)).tracking(-0.6)
                    .foregroundStyle(theme.text)
                    .multilineTextAlignment(.center)
                Text(verbatim: slide.message)
                    .font(.body)
                    .foregroundStyle(theme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 28)
            Spacer(minLength: 10)
        }
        .frame(maxWidth: .infinity)
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(slides.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? theme.accent : theme.muted.opacity(0.3))
                    .frame(width: i == index ? 22 : 8, height: 8)
                    .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: index)
            }
        }
    }

    private func advance() {
        if index < slides.count - 1 {
            withAnimation(reduceMotion ? nil : .easeInOut) { index += 1 }
        } else {
            finish()
        }
    }

    private func finish() {
        onDone()
    }
}
