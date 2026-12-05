import SwiftUI

/// Shown instead of the coding screen while the server is in maintenance (with the panel's note) or coding is paused.
struct ServiceNoticeCard: View {
    enum Kind { case maintenance, paused }
    let kind: Kind
    let note: String
    let retry: () async -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var checking = false

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        let tint = kind == .maintenance ? theme.amber : theme.accent
        VStack(spacing: 22) {
            ZStack {
                Circle().fill(tint.opacity(0.12)).frame(width: 132, height: 132)
                    .scaleEffect(pulse ? 1.08 : 0.92).opacity(pulse ? 0.55 : 1)
                Circle().fill(tint.opacity(0.18)).frame(width: 96, height: 96)
                Image(systemName: kind == .maintenance ? "wrench.and.screwdriver.fill" : "pause.circle.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .top, endPoint: .bottom))
                    .rotationEffect(.degrees(pulse && kind == .maintenance ? -8 : 0))
            }
            .padding(.top, 8)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(LocalizedStringKey(kind == .maintenance ? "Bakım çalışması" : "Kodlama kısa bir süre kapalı"))
                    .font(.title2.bold()).multilineTextAlignment(.center)
                if kind == .maintenance, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.body).foregroundStyle(theme.text).multilineTextAlignment(.center)
                        .padding(14).frame(maxWidth: .infinity)
                        .background(theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    Text(LocalizedStringKey(kind == .maintenance ? "Hizmeti iyileştirmek için kısa bir bakım yapıyoruz." : "Kodlama geçici olarak durduruldu. Canlı veri ve arıza kodları çalışmaya devam ediyor."))
                        .font(.body).foregroundStyle(theme.muted).multilineTextAlignment(.center)
                }
                Text(LocalizedStringKey(kind == .maintenance ? "Bakım bittiğinde bu ekran kendiliğinden kapanır. Canlı veri ve arıza kodları çalışmaya devam eder." : "Tekrar açıldığında bu ekran kendiliğinden kapanır."))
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

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        VStack(alignment: .leading, spacing: 16) {
            header(theme)

            HStack(spacing: 10) {
                membershipStat(theme)
                devicesStat(theme)
            }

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
        .panel()
        .opacity(appeared || reduceMotion ? 1 : 0)
        .offset(y: appeared || reduceMotion ? 0 : 8)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.85)) { appeared = true } }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86), value: showDevices)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: account.devices)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: account.premiumUntil)
        .confirmationDialog(Text("Çıkış yapılsın mı?"), isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Çıkış yap", role: .destructive) { Task { await account.logout() } }
            Button("Vazgeç", role: .cancel) {}
        }
    }

    /// Premium members get a VIP gradient banner with a gold badge; standard members keep the plain header.
    @ViewBuilder private func header(_ theme: Palette) -> some View {
        if account.premium {
            HStack(spacing: 14) {
                avatar(theme)
                    .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(.white.opacity(0.4), lineWidth: 1.5))
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: account.name.isEmpty ? "—" : account.name)
                        .font(.headline).lineLimit(1).foregroundStyle(.white)
                    HStack(spacing: 4) {
                        Image(systemName: "crown.fill").font(.system(size: 9, weight: .bold))
                        Text(verbatim: "PREMIUM ÜYE").font(.caption2.weight(.heavy)).tracking(0.5)
                    }
                    .foregroundStyle(theme.hex(0x3A2800))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(LinearGradient(colors: [theme.hex(0xFCD34D), theme.hex(0xF59E0B)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                }
                Spacer(minLength: 8)
                menuButton(theme, onHero: true)
            }
            .padding(14)
            .background(theme.hero, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(theme.amber.opacity(0.55), lineWidth: 1))
        } else {
            HStack(spacing: 14) {
                avatar(theme)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: account.name.isEmpty ? "—" : account.name).font(.headline).lineLimit(1)
                    badge(theme)
                }
                Spacer(minLength: 8)
                menuButton(theme, onHero: false)
            }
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

    private func avatar(_ theme: Palette) -> some View {
        Text(verbatim: initials)
            .font(.system(size: 19, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 52, height: 52)
            .background(theme.hero, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if account.premium {
                    Image(systemName: "crown.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(theme.amber, in: Circle())
                        .overlay(Circle().strokeBorder(theme.panel, lineWidth: 2))
                        .offset(x: 5, y: 5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .accessibilityHidden(true)
    }

    private func badge(_ theme: Palette) -> some View {
        let tint = account.premium ? theme.amber : theme.muted
        return HStack(spacing: 4) {
            Image(systemName: account.premium ? "crown.fill" : "person.fill").font(.system(size: 9, weight: .bold))
            Text(LocalizedStringKey(account.premium ? "Premium üye" : "Standart üye")).font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(tint.opacity(0.13), in: Capsule())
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

    private func membershipStat(_ theme: Palette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Üyelik", systemImage: "calendar").font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
            if unlimited {
                Text("Sınırsız").font(.subheadline.weight(.semibold))
                Text("Süresiz üyelik").font(.caption).foregroundStyle(theme.muted)
            } else if let until = account.premiumUntil, account.premium {
                Text(until, format: .dateTime.day().month(.abbreviated).year()).font(.subheadline.weight(.semibold))
                if let daysLeft {
                    Text("\(daysLeft) gün kaldı").font(.caption).foregroundStyle(daysLeft <= 7 ? theme.amber : theme.muted)
                        .contentTransition(.numericText())
                }
            } else {
                Text("Premium yok").font(.subheadline.weight(.semibold))
                Text("Kodlama için gerekli").font(.caption).foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                    HStack(spacing: 4) {
                        ForEach(0..<min(limit, 10), id: \.self) { index in
                            Capsule().fill(index < account.devicesUsed ? (account.devicesUsed >= limit ? theme.amber : theme.accent) : theme.border)
                                .frame(height: 5)
                        }
                    }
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
        VStack(alignment: .leading, spacing: 16) {
            if let notice = account.notice { noticeView(notice, theme) }

            HStack(spacing: 12) {
                IconTile(symbol: mode == .login ? "person.crop.circle.fill" : "person.crop.circle.badge.plus", color: theme.accent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(mode == .login ? "Hesabına giriş yap" : "Hesap oluştur")).font(.headline)
                    Text(LocalizedStringKey(mode == .login ? "Kodlama için hesabınla devam et." : "Birkaç saniyede ücretsiz hesabını aç."))
                        .font(.subheadline).foregroundStyle(theme.muted)
                }
            }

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
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(theme.hero, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .opacity(canSubmit || account.busy ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .panel(18)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86), value: mode)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: account.error)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: account.notice)
        .onChange(of: account.registrationOpen) { open in if !open { mode = .login } }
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
                    Text(LocalizedStringKey(item == .login ? "Giriş yap" : "Hesap oluştur"))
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
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func field<Content: View>(_ theme: Palette, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(theme.muted).frame(width: 20)
            content()
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .background(theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
