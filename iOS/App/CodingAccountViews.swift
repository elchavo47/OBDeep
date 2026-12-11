import SwiftUI

/// Shown instead of the coding screen while the server is in maintenance (with the panel's note) or coding is paused.
struct ServiceNoticeCard: View {
    enum Kind { case maintenance, paused, quota, updateRequired, integrityBlocked }
    let kind: Kind
    let note: String
    let retry: () async -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var checking = false

    var body: some View {
        switch kind {
        case .maintenance: artCard(image: "MaintenanceHero", symbol: "wrench.and.screwdriver.fill", tint: Palette(night: true).amber)
        case .paused: artCard(image: "CodingPausedHero", symbol: "lock.fill", tint: Palette(night: true).red)
        case .quota: artCard(image: "CodingPausedHero", symbol: "hourglass", tint: Palette(night: true).amber)
        case .integrityBlocked: artCard(image: "CodingPausedHero", symbol: "exclamationmark.shield.fill", tint: Palette(night: true).red)
        default: classicCard
        }
    }

    /// Maintenance / coding paused: the artwork fills the card's width uncropped and fades into the dark text area.
    private func artCard(image: String, symbol: String, tint: Color) -> some View {
        let night = Palette(night: true)
        let base = Color(red: 0.008, green: 0.04, blue: 0.1)
        return VStack(alignment: .leading, spacing: 0) {
            Image(image).resizable().aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [base.opacity(0), base], startPoint: .top, endPoint: .bottom).frame(height: 110)
                }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 8) {
                        Image(systemName: symbol).font(.caption.weight(.bold))
                        Text(LocalizedStringKey(kind == .maintenance ? "Bakım modu" : (kind == .quota ? "Günlük limit" : (kind == .integrityBlocked ? "Güvenlik uyarısı" : "Kodlama kapalı")))).font(.caption.weight(.bold))
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().strokeBorder(tint.opacity(0.5), lineWidth: 1))
                    .padding(16)
                    .scaleEffect(pulse ? 1.03 : 1)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                Text(LocalizedStringKey(kind == .maintenance ? "Bakım çalışması" : (kind == .quota ? "Günlük kodlama hakkın doldu" : (kind == .integrityBlocked ? "Güvenlik uyarısı" : "Kodlama kısa bir süre kapalı"))))
                    .font(.title2.bold()).foregroundStyle(.white)
                if kind == .maintenance, !note.isEmpty {
                    Text(verbatim: note).font(.body).foregroundStyle(.white)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                } else {
                    Text(LocalizedStringKey(kind == .maintenance ? "Hizmeti iyileştirmek için kısa bir bakım yapıyoruz." : (kind == .quota ? "Bugünlük kodlama açma hakkını kullandın. Hakkın yarın sıfırlanır; canlı veri ve arıza kodları çalışmaya devam ediyor." : (kind == .integrityBlocked ? "Bu cihazda güvenlik açısından riskli bir durum algılandığı için kodlama kapatıldı." : "Kodlama geçici olarak durduruldu. Canlı veri ve arıza kodları çalışmaya devam ediyor."))))
                        .font(.body).foregroundStyle(.white.opacity(0.85))
                }
                Text(LocalizedStringKey(kind == .maintenance ? "Bakım bittiğinde bu ekran kendiliğinden kapanır. Canlı veri ve arıza kodları çalışmaya devam eder." : (kind == .quota ? "Hakkın yarın otomatik yenilenir." : (kind == .integrityBlocked ? "Cihaz güvenli bir duruma döndüğünde tekrar denenebilir." : "Tekrar açıldığında bu ekran kendiliğinden kapanır."))))
                    .font(.footnote).foregroundStyle(night.muted)
                Button {
                    guard !checking else { return }
                    checking = true
                    Task { await retry(); checking = false }
                } label: {
                    HStack(spacing: 8) {
                        if checking { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "arrow.clockwise") }
                        Text("Şimdi kontrol et")
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(.white.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(PressScale())
                .disabled(checking)
                .padding(.top, 4)
            }
            .padding(.horizontal, 18).padding(.bottom, 20).padding(.top, 2)
        }
        .background(base)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    @ViewBuilder private var classicCard: some View {
        let theme = Palette(night: scheme == .dark)
        let tint: Color = { switch kind { case .maintenance: return theme.amber; case .updateRequired: return theme.red; case .integrityBlocked: return theme.red; case .paused: return theme.accent; case .quota: return theme.amber } }()
        let symbol: String = { switch kind { case .maintenance: return "wrench.and.screwdriver.fill"; case .updateRequired: return "arrow.down.circle.fill"; case .integrityBlocked: return "exclamationmark.shield.fill"; case .paused: return "pause.circle.fill"; case .quota: return "hourglass" } }()
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(tint.opacity(0.12)).frame(width: 132, height: 132)
                    .scaleEffect(pulse ? 1.08 : 0.92).opacity(pulse ? 0.55 : 1)
                Circle().fill(tint.opacity(0.18)).frame(width: 96, height: 96)
                Image(systemName: symbol)
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .top, endPoint: .bottom))
                    .rotationEffect(.degrees(pulse && kind == .maintenance ? -8 : 0))
            }
            .padding(.top, 8)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(LocalizedStringKey({ switch kind { case .maintenance: return "Bakım çalışması"; case .updateRequired: return "Güncelleme gerekli"; case .integrityBlocked: return "Güvenlik uyarısı"; case .paused: return "Kodlama kısa bir süre kapalı"; case .quota: return "Günlük kodlama hakkın doldu" } }()))
                    .font(.title2.bold()).multilineTextAlignment(.center)
                if kind == .maintenance, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.body).foregroundStyle(theme.text).multilineTextAlignment(.center)
                        .padding(14).frame(maxWidth: .infinity)
                        .background(theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else if kind == .updateRequired {
                    Text(verbatim: "Bu uygulama sürümü artık desteklenmiyor. Kodlamayı kullanmak için App Store’dan güncelle" + (note.isEmpty ? "." : " (gerekli sürüm: \(note))."))
                        .font(.body).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                } else if kind == .integrityBlocked {
                    Text(verbatim: "Bu cihazda güvenlik açısından riskli bir durum algılandığı için kodlama kapatıldı.")
                        .font(.body).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                } else {
                    Text(LocalizedStringKey(kind == .maintenance ? "Hizmeti iyileştirmek için kısa bir bakım yapıyoruz." : "Kodlama geçici olarak durduruldu. Canlı veri ve arıza kodları çalışmaya devam ediyor."))
                        .font(.body).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                }
                Text(LocalizedStringKey({ switch kind { case .maintenance: return "Bakım bittiğinde bu ekran kendiliğinden kapanır. Canlı veri ve arıza kodları çalışmaya devam eder."; case .updateRequired: return "Güncelledikten sonra bu ekran kendiliğinden kapanır."; case .integrityBlocked: return "Cihaz güvenli bir duruma döndüğünde tekrar denenebilir."; case .paused: return "Tekrar açıldığında bu ekran kendiliğinden kapanır."; case .quota: return "Hakkın yarın otomatik yenilenir." } }()))
                    .font(.footnote).foregroundStyle(theme.muted).multilineTextAlignment(.center)
            }

            Button {
                guard !checking else { return }
                checking = true
                Task { await retry(); checking = false }
            } label: {
                HStack(spacing: 8) {
                    if checking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                    Text("Şimdi kontrol et")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 18).padding(.vertical, 11)
                .background(theme.raised, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(checking)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .panel(22)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

/// Signed-in account: name, membership and the device allowance the server reports.
struct AccountCard: View {
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDevices = false
    @State private var confirmLogout = false
    @State private var appeared = false

    private static let gold = Color(red: 0.85, green: 0.69, blue: 0.36)

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(spacing: 0) {
            hero(theme)
            footer(theme)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(theme.border.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.14), radius: 18, x: 0, y: 10)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 10)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.85)) { appeared = true } }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86), value: showDevices)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: account.devices)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: account.premiumUntil)
        .confirmationDialog(Text("Çıkış yapılsın mı?"), isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Çıkış yap", role: .destructive) { Task { await account.logout() } }
            Button("Vazgeç", role: .cancel) {}
        }
    }

    // MARK: Hero — a rich gradient header: avatar with ring, name, premium badge, membership status.

    private func hero(_ theme: Palette) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                avatar()
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: account.name.isEmpty ? "—" : account.name)
                        .font(.title3.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    badge()
                }
                Spacer(minLength: 8)
                menuButton(theme, onHero: true)
            }
            membershipLine()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The crown artwork for every account, anchored top right so the crown stays in view.
        .background { HeroArtwork(name: "PremiumHero", anchor: .topTrailing, shade: 0.72) }
        .clipped()
    }

    /// Prominent membership status on the hero: unlimited, days left, or a prompt to go premium.
    private func membershipLine() -> some View {
        HStack(spacing: 10) {
            Image(systemName: account.premium ? "infinity.circle.fill" : "lock.circle.fill")
                .font(.system(size: 22)).foregroundStyle(account.premium ? Self.gold : .white.opacity(0.75))
            VStack(alignment: .leading, spacing: 1) {
                if unlimited {
                    Text("Sınırsız üyelik").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text("Süresiz premium").font(.caption).foregroundStyle(.white.opacity(0.65))
                } else if let until = account.premiumUntil, account.premium {
                    Text(verbatim: (daysLeft.map { "\($0) gün kaldı" } ?? "Premium"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white).contentTransition(.numericText())
                    Text(until, format: .dateTime.day().month(.abbreviated).year())
                        .font(.caption).foregroundStyle(.white.opacity(0.65))
                } else {
                    Text("Premium yok").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text("Kodlama için gerekli").font(.caption).foregroundStyle(.white.opacity(0.65))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }

    private func footer(_ theme: Palette) -> some View {
        VStack(spacing: 12) {
            devicesStat(theme)
            if showDevices, !account.devices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(account.devices) { device in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone").foregroundStyle(device.current ? theme.accent : theme.muted)
                            Text(verbatim: device.name.isEmpty ? "—" : device.name).font(.subheadline).lineLimit(1)
                            Spacer()
                            if device.current {
                                Text("Bu cihaz").font(.caption2.weight(.semibold)).foregroundStyle(theme.accent)
                                    .padding(.horizontal, 8).padding(.vertical, 3).background(theme.accent.opacity(0.12), in: Capsule())
                            } else {
                                Text(Date(timeIntervalSince1970: TimeInterval(device.last_seen)), style: .date)
                                    .font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(colors: [theme.panel, theme.raised.opacity(0.72)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func menuButton(_ theme: Palette, onHero: Bool) -> some View {
        Menu {
            Button(role: .destructive) { confirmLogout = true } label: {
                Label("Çıkış yap", systemImage: "rectangle.portrait.and.arrow.right")
            }
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.bold))
                .foregroundStyle(onHero ? Color.white : theme.muted)
                .frame(width: 36, height: 36)
                .background(onHero ? Color.white.opacity(0.18) : theme.raised, in: Circle())
        }
        .accessibilityLabel(Text("Hesap seçenekleri"))
    }

    private var initials: String {
        let letters = account.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2).compactMap(\.first)
        let text = String(letters.isEmpty ? Array(account.name.prefix(1)) : letters).uppercased()
        return text.isEmpty ? "?" : text
    }

    /// Big circular avatar on the gradient, with a gold ring for premium members.
    private func avatar() -> some View {
        Text(verbatim: initials)
            .font(.system(size: 22, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 58, height: 58)
            .background(.white.opacity(0.16), in: Circle())
            .overlay(
                Circle().strokeBorder(
                    account.premium
                        ? AnyShapeStyle(LinearGradient(colors: [Self.gold, Self.gold.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                        : AnyShapeStyle(Color.white.opacity(0.3)),
                    lineWidth: 2)
            )
            .accessibilityHidden(true)
    }

    private func badge() -> some View {
        HStack(spacing: 5) {
            Image(systemName: account.premium ? "crown.fill" : "person.fill").font(.system(size: 10, weight: .bold))
            Text(LocalizedStringKey(account.premium ? "PREMIUM" : "STANDART")).font(.caption2.weight(.bold)).tracking(0.5)
        }
        .foregroundStyle(account.premium ? Self.gold : .white.opacity(0.9))
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background((account.premium ? Self.gold : Color.white).opacity(account.premium ? 0.16 : 0.14), in: Capsule())
        .overlay(Capsule().strokeBorder((account.premium ? Self.gold : Color.white).opacity(0.3), lineWidth: 0.5))
    }

    private var daysLeft: Int? {
        guard let until = account.premiumUntil, account.premium else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                      to: Calendar.current.startOfDay(for: until)).day ?? 0)
    }

    /// A far-future expiry is the server's way of saying the membership never ends — show it as unlimited, not a date.
    private var unlimited: Bool {
        guard let until = account.premiumUntil else { return false }
        return until.timeIntervalSinceNow > 50 * 365.25 * 86400
    }


    private func devicesStat(_ theme: Palette) -> some View {
        Button { if !account.devices.isEmpty { showDevices.toggle() } } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Cihazlar", systemImage: "iphone").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                    Spacer(minLength: 0)
                    if !account.devices.isEmpty {
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(theme.muted)
                            .rotationEffect(.degrees(showDevices ? 180 : 0))
                    }
                }
                if let limit = account.maxDevices, limit > 0 {
                    Text(verbatim: "\(account.devicesUsed) / \(limit)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.border)
                        GeometryReader { geo in
                            Capsule().fill(account.devicesUsed >= limit ? theme.amber : theme.accent)
                                .frame(width: max(5, geo.size.width * min(1, Double(account.devicesUsed) / Double(limit))))
                        }
                    }
                    .frame(height: 5)
                } else {
                    Text(verbatim: "—").font(.subheadline.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Hesaptaki cihazları göster"))
    }
}

/// One card for both flows; the server decides whether sign-up is open. Validation mirrors the server's rules.
struct AuthCard: View {
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modeSpace
    @State private var mode = Mode.login
    @State private var name = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var reveal = false
    @FocusState private var focus: Field?

    enum Mode { case login, register }
    enum Field { case name, password, confirm }

    private var nameValid: Bool { name.range(of: "^[a-z0-9][a-z0-9_.-]{2,31}$", options: .regularExpression) != nil }
    private var lengthOK: Bool { password.count >= 8 && password.count <= 200 }
    private var mixOK: Bool { password.contains(where: \.isLetter) && password.contains(where: \.isNumber) }
    private var matchOK: Bool { !confirm.isEmpty && confirm == password }
    private var canSubmit: Bool {
        guard !account.busy else { return false }
        switch mode {
        case .login: return !name.isEmpty && !password.isEmpty
        case .register: return nameValid && lengthOK && mixOK && matchOK
        }
    }

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 0) {
            banner
            form(theme)
        }
        .background(theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(theme.border, lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.08), radius: 14, y: 5)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86), value: mode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: account.error)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: account.notice)
        .onChange(of: account.registrationOpen) { open in if !open { mode = .login } }
    }

    /// Artwork header: the phone, adapter and car picture with the sign-in / sign-up title over its dark side.
    private var banner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.shield.fill")
                    .font(.caption.weight(.bold))
                Text("OBDeep hesabı")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.white.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.7))
            .accessibilityHidden(true)
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                Image(systemName: mode == .login ? "person.crop.circle.fill" : "person.crop.circle.badge.plus")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Text(LocalizedStringKey(mode == .login ? "Hesabına giriş yap" : "Hesap oluştur"))
                    .font(.title2.weight(.bold))
            }
            Text(LocalizedStringKey(mode == .login ? "Kodlama için hesabınla devam et." : "Birkaç saniyede ücretsiz hesabını aç."))
                .font(.subheadline).opacity(0.85)
                .frame(maxWidth: 230, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .background {
            HeroArtwork(name: "AuthHero", anchor: .center, shade: 0.78)
                .overlay(LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.62)], startPoint: .top, endPoint: .bottom))
        }
        .clipped()
    }

    private func form(_ theme: Palette) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill").font(.caption.weight(.bold)).foregroundStyle(theme.green)
                Text("Güvenli hesap erişimi").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                Spacer()
                Text(mode == .login ? "GİRİŞ" : "KAYIT")
                    .font(.caption2.weight(.heavy)).tracking(0.8).foregroundStyle(theme.accent)
            }

            if let notice = account.notice { noticeView(notice, theme) }

            if account.registrationOpen { modePicker(theme) }

            VStack(spacing: 10) {
                field(theme, symbol: "person.fill") {
                    TextField(LocalizedStringKey(mode == .login ? "Kullanıcı adı" : "Kullanıcı adı seç"), text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.username).keyboardType(.asciiCapable)
                        .focused($focus, equals: .name).submitLabel(.next)
                        .onSubmit { focus = .password }
                        .onChange(of: name) { value in
                            let lowered = value.lowercased()
                            if mode == .register, lowered != value { name = lowered }
                        }
                }
                field(theme, symbol: "lock.fill") {
                    HStack {
                        Group {
                            if reveal { TextField("Parola", text: $password) } else { SecureField("Parola", text: $password) }
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(mode == .login ? .password : .newPassword)
                        .focused($focus, equals: .password)
                        .submitLabel(mode == .login ? .go : .next)
                        .onSubmit { if mode == .login { submit() } else { focus = .confirm } }
                        Button { reveal.toggle() } label: {
                            Image(systemName: reveal ? "eye.slash.fill" : "eye.fill").foregroundStyle(theme.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(reveal ? Text("Parolayı gizle") : Text("Parolayı göster"))
                    }
                }
                if mode == .register {
                    field(theme, symbol: "checkmark.shield.fill") {
                        Group {
                            if reveal { TextField("Parola tekrar", text: $confirm) } else { SecureField("Parola tekrar", text: $confirm) }
                        }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.newPassword)
                        .focused($focus, equals: .confirm).submitLabel(.go)
                        .onSubmit(submit)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    VStack(alignment: .leading, spacing: 6) {
                        rule("3–32 karakter; harf, rakam, nokta, alt çizgi ya da tire", ok: nameValid, theme)
                        rule("En az 8 karakterlik parola", ok: lengthOK, theme)
                        rule("Parolada harf ve rakam", ok: mixOK, theme)
                        rule("Parolalar aynı", ok: matchOK, theme)
                    }
                    .padding(.horizontal, 4)
                    .transition(.opacity)
                }
            }

            if let error = account.error {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(theme.red)
                    Text(error).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(theme.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            Button(action: submit) {
                HStack(spacing: 8) {
                    if account.busy { ProgressView().tint(.white) }
                    Text(LocalizedStringKey(mode == .login ? "Giriş yap" : "Hesabı oluştur")).font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 52)
                .background(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing),
                            in: Capsule())
                .shadow(color: theme.accent.opacity(canSubmit ? 0.35 : 0), radius: 10, y: 4)
                .opacity(canSubmit || account.busy ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .padding(18)
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        let submitted = password
        password = ""
        confirm = ""
        Task {
            if mode == .login { await account.login(name: name, password: submitted) }
            else { await account.register(name: name, password: submitted) }
        }
    }

    private func modePicker(_ theme: Palette) -> some View {
        HStack(spacing: 4) {
            ForEach([Mode.login, Mode.register], id: \.self) { item in
                Button {
                    guard mode != item else { return }
                    mode = item
                    account.error = nil
                    password = ""; confirm = ""
                } label: {
                    Label(LocalizedStringKey(item == .login ? "Giriş yap" : "Hesap oluştur"),
                          systemImage: item == .login ? "person.fill" : "person.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(mode == item ? theme.text : theme.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.panel)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.08), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "mode", in: modeSpace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(theme.border.opacity(0.7), lineWidth: 0.7))
    }

    private func field<Content: View>(_ theme: Palette, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(theme.muted).frame(width: 20)
            content()
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.border.opacity(0.65), lineWidth: 0.7))
    }

    private func rule(_ text: LocalizedStringKey, ok: Bool, _ theme: Palette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ok ? theme.green : theme.muted)
            Text(text).font(.caption).foregroundStyle(ok ? theme.text : theme.muted)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: ok)
    }

    private func noticeView(_ notice: AccountNotice, _ theme: Palette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: notice.symbol).font(.title3.weight(.semibold)).foregroundStyle(theme.amber)
                    .frame(width: 40, height: 40).background(theme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(notice.title).font(.subheadline.weight(.bold))
                    Text(notice.detail).font(.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button { account.notice = nil } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                }.buttonStyle(.plain).accessibilityLabel(Text("Kapat"))
            }
            if !account.support.isEmpty, let mail = URL(string: "mailto:" + account.support) {
                Link(destination: mail) {
                    Label("Destek ile iletişime geç", systemImage: "envelope.fill").font(.caption.weight(.semibold))
                }
            }
        }
        .padding(14)
        .background(theme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.amber.opacity(0.3), lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
