import SwiftUI

@main
struct OBDeepApp: App {
    @StateObject private var app = Session()
    @Environment(\.scenePhase) private var phase
    @State private var showSplash = true
    @State private var showOnboarding = false
    /// Set once the intro has been seen; bump the suffix to show a refreshed intro on a future release.
    @AppStorage("obdeep.onboarded.v1") private var onboarded = false

    var body: some Scene {
        WindowGroup {
            ZStack {
                // Above every screen, pushed ones included: demo data and the emulator are never a real car. The strip sits
                // in the stack (not a safe-area inset), so the app below it starts under it instead of behind it.
                VStack(spacing: 0) {
                    if app.demo || app.emulated {
                        SimulationStrip(emulated: app.emulated).transition(.move(edge: .top).combined(with: .opacity))
                    }
                    NavigationStack {
                        MainView(app: app).toolbar(.hidden, for: .navigationBar)
                    }
                }
                .animation(.easeOut(duration: 0.25), value: app.demo || app.emulated)
                if showOnboarding {
                    OnboardingView { onboarded = true; withAnimation(.easeOut(duration: 0.4)) { showOnboarding = false } }
                        .transition(.opacity).zIndex(2)
                }
                if showSplash { SplashView().transition(.opacity).zIndex(3) }
            }
                .preferredColorScheme(scheme)
                .environment(\.locale, Locale(identifier: app.garage.preferences.language ?? "tr"))
                .onChange(of: phase) { app.active($0 == .active) }
                .task { app.connectOnLaunch() }
                .task {
                    if !onboarded { showOnboarding = true } // ready behind the splash, revealed as it fades
                    try? await Task.sleep(nanoseconds: 1_700_000_000)
                    withAnimation(.easeOut(duration: 0.45)) { showSplash = false }
                }
        }
    }

    private var scheme: ColorScheme? {
        switch app.garage.preferences.theme {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

/// Launch splash: the brand image edge to edge with a gentle breathing glow, shown briefly at startup.
struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathe = false
    var body: some View {
        ZStack {
            Color.black
            Image("SplashLogo")
                .resizable()
                .scaledToFit()
                .opacity(breathe ? 1 : 0.82)
                .scaleEffect(breathe ? 1.02 : 1.0)
        }
        .ignoresSafeArea()
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { breathe = true }
        }
    }
}

struct Palette {
    let night: Bool
    var background: Color { night ? hex(0x080B12) : hex(0xF4F6F9) }
    var panel: Color { night ? hex(0x111722) : .white }
    var raised: Color { night ? hex(0x192231) : hex(0xE9EDF3) }
    var text: Color { night ? hex(0xF8FAFC) : hex(0x101827) }
    var muted: Color { night ? hex(0x94A3B8) : hex(0x64748B) }
    var accent: Color { night ? hex(0x60A5FA) : hex(0x2563EB) }
    var border: Color { night ? hex(0x263244) : hex(0xE2E8F0) }
    var red: Color { hex(0xE54652) }
    var green: Color { night ? hex(0x34D399) : hex(0x059669) }
    var amber: Color { night ? hex(0xFBBF24) : hex(0xD97706) }
    var cyan: Color { night ? hex(0x22D3EE) : hex(0x0891B2) }
    var violet: Color { night ? hex(0xA78BFA) : hex(0x7C3AED) }
    var hero: LinearGradient {
        LinearGradient(colors: night ? [hex(0x0F1B33), hex(0x1E3A8A)] : [hex(0x1D4ED8), hex(0x0EA5E9)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

struct Panel: ViewModifier {
    var padding: CGFloat = 16
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let theme = Palette(night: scheme == .dark)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(theme.border, lineWidth: 1).allowsHitTesting(false) }
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.05), radius: 12, y: 4)
    }
}

extension View { func panel(_ padding: CGFloat = 16) -> some View { modifier(Panel(padding: padding)) } }

/// Rounded, tinted square behind an SF Symbol — used as the leading icon of premium rows and section headers.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 30
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [color.opacity(0.8), color], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    let symbol: String
    let color: Color
    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, color: color, size: 28)
            Text(title).font(.headline)
        }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case home = "Ana Sayfa", diagnostics = "DTC", coding = "Kodlama", settings = "Ayarlar"
    var id: String { rawValue }
    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    var symbol: String {
        switch self {
        case .home: return "speedometer"
        case .diagnostics: return "waveform.path.ecg"
        case .coding: return "cpu"
        case .settings: return "gearshape"
        }
    }
}

struct MainView: View {
    @ObservedObject var app: Session
    @ObservedObject private var codingAccount: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = Page.home
    @State private var forward = true
    @State private var pairing = false
    @State private var revealed = false
    @Namespace private var tabs
    var theme: Palette { Palette(night: scheme == .dark) }
    private var motion: Bool { !reduceMotion && app.garage.preferences.animations }

    init(app: Session) {
        self.app = app
        self._codingAccount = ObservedObject(wrappedValue: app.codingAccount)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image("Brand").resizable().scaledToFit().frame(width: 39, height: 39).clipShape(RoundedRectangle(cornerRadius: 10))
                Text("OBDeep").font(.system(size: 24, weight: .bold)).tracking(-0.9)
                Spacer()
                Button {
                    pairing = true
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(app.emulated || app.demo ? theme.amber : (app.connected ? theme.green : theme.muted)).frame(width: 8, height: 8)
                        Text(app.emulated ? "Emülatör" : (app.connected ? "ECU bağlı" : (app.demo ? "Demo modu" : "Bağlan")))
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(theme.raised, in: Capsule())
                }
            }.padding(.horizontal, 22).padding(.vertical, 10)
            ZStack {
                ScrollView {
                    Group {
                        switch page {
                        case .home: Dashboard(app: app, pairing: $pairing)
                        case .diagnostics: DiagnosticsScreen(app: app)
                        case .coding: CodingScreen(app: app, openSettings: { forward = true; withAnimation(motion ? .spring(response: 0.38, dampingFraction: 0.86) : nil) { page = .settings } })
                        case .settings: SettingsScreen(app: app, pairing: $pairing)
                        }
                    }
                    .frame(maxWidth: 900)
                    .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 18)
                    .frame(maxWidth: .infinity)
                }
                .id(page)
                .transition(motion ? .asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
                ) : .identity)
            }
            .clipped()
            if let message = app.message {
                HStack {
                    Text(message).font(.footnote.weight(.medium))
                    Spacer()
                    Button { app.message = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Kapat")
                }.padding(12).background(theme.raised)
            }
            HStack(spacing: 3) {
                ForEach(Page.allCases) { tab in
                    Button {
                        guard tab != page else { return }
                        app.feedback()
                        forward = tab.index > page.index
                        withAnimation(motion ? .spring(response: 0.38, dampingFraction: 0.86) : nil) { page = tab }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.symbol).font(.system(size: 19, weight: .semibold))
                                .scaleEffect(tab == page && motion ? 1.08 : 1)
                            Text(LocalizedStringKey(tab.rawValue)).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .foregroundStyle(tab == page ? theme.accent : theme.muted)
                        .background {
                            if tab == page {
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(theme.accent.opacity(0.13))
                                    .matchedGeometryEffect(id: "selection", in: tabs)
                            }
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == page ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(theme.panel.shadow(.drop(color: .black.opacity(scheme == .dark ? 0.4 : 0.06), radius: 10, y: -2)))
        }
        .tint(theme.accent).foregroundStyle(theme.text)
        .background(theme.background.ignoresSafeArea())
        .sheet(isPresented: $pairing) { AdapterScreen(app: app, adapter: app.adapter) }
        .overlay {
            if let dialog = app.dialog {
                ConfirmDialog(icon: dialog.icon, title: dialog.title, message: dialog.message, confirmTitle: dialog.confirmTitle,
                              confirmColor: dialog.confirmColor,
                              onConfirm: { app.dialog = nil; dialog.onConfirm() },
                              onCancel: { app.dialog = nil })
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.dialog?.id)
        .overlay {
            if !revealed {
                theme.background.ignoresSafeArea()
                    .overlay { Image("Brand").resizable().scaledToFit().frame(width: 100).clipShape(RoundedRectangle(cornerRadius: 20)) }
                    .transition(.opacity).accessibilityHidden(true)
            }
        }
        .alert("Güvenlik uyarısı", isPresented: Binding(
            get: { codingAccount.notice == .securityLogout },
            set: { presented in if !presented { showSecurityLogin() } }
        )) {
            Button("Tamam") { showSecurityLogin() }
        } message: {
            Text("Güvenlik nedeniyle hesabınızdan çıkış yapıldı")
        }
        .task {
            withAnimation(reduceMotion || !app.garage.preferences.animations ? nil : .easeOut(duration: 0.3)) { revealed = true }
        }
    }

    private func showSecurityLogin() {
        codingAccount.notice = nil
        guard page != .settings else { return }
        forward = true
        withAnimation(motion ? .spring(response: 0.38, dampingFraction: 0.86) : nil) { page = .settings }
    }
}

/// Thin amber strip shown above every screen while the data does not come from a real car (demo or ECU emulator).
struct SimulationStrip: View {
    let emulated: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: emulated ? "cpu" : "play.rectangle.fill").font(.caption.weight(.bold))
            Text(emulated ? "EMÜLATÖR" : "DEMO").font(.caption.weight(.heavy)).tracking(0.8)
            Text(emulated ? "Sanal modül · gerçek araç değil, yedek kaydedilmez" : "Simüle veriler · gerçek araç değil")
                .font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.black.opacity(0.85))
        .padding(.horizontal, 16).padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.98, green: 0.75, blue: 0.14).ignoresSafeArea(edges: .top))
        .accessibilityElement(children: .combine)
    }
}

/// A photo backdrop for a hero card: fills the card, anchored where the picture's subject is (the crown at the top
/// right, the adapter at the bottom right), darkened from the left so white text on it stays readable.
struct HeroArtwork: View {
    let name: String
    var anchor: Alignment = .center
    var shade: Double = 0.75

    var body: some View {
        GeometryReader { geo in
            Image(name).resizable().scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height, alignment: anchor)
                .clipped()
                .overlay(LinearGradient(colors: [.black.opacity(shade), .black.opacity(shade * 0.55), .black.opacity(shade * 0.12)],
                                        startPoint: .leading, endPoint: .trailing))
        }
        .accessibilityHidden(true)
    }
}
