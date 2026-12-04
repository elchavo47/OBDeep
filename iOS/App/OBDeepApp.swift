import SwiftUI

@main
struct OBDeepApp: App {
    @StateObject private var app = Session()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                MainView(app: app).toolbar(.hidden, for: .navigationBar)
            }
                .preferredColorScheme(scheme)
                .environment(\.locale, Locale(identifier: app.garage.preferences.language ?? "tr"))
                .onChange(of: phase) { app.active($0 == .active) }
                .task { app.connectOnLaunch() }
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
    func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

struct Panel: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let theme = Palette(night: scheme == .dark)
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(theme.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

extension View { func panel() -> some View { modifier(Panel()) } }

enum Page: String, CaseIterable, Identifiable {
    case home = "Ana Sayfa", diagnostics = "DTC", coding = "Kodlama", settings = "Ayarlar"
    var id: String { rawValue }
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = Page.home
    @State private var pairing = false
    @State private var revealed = false
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image("Brand").resizable().scaledToFit().frame(width: 39, height: 39).clipShape(RoundedRectangle(cornerRadius: 10))
                Text("OBDeep").font(.system(size: 24, weight: .bold)).tracking(-0.9)
                Spacer()
                Button {
                    pairing = true
                } label: {
                    Label(app.connected ? "ECU bağlı" : "Bağlan", systemImage: app.connected ? "link" : "link.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(theme.raised, in: Capsule())
                }
            }.padding(.horizontal, 22).padding(.vertical, 10)
            ScrollView {
                Group {
                    switch page {
                    case .home: Dashboard(app: app, pairing: $pairing)
                    case .diagnostics: DiagnosticsScreen(app: app)
                    case .coding: CodingScreen(app: app)
                    case .settings: SettingsScreen(app: app, pairing: $pairing)
                    }
                }
                .frame(maxWidth: 900)
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 18)
                .frame(maxWidth: .infinity)
            }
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
                        app.feedback()
                        withAnimation(reduceMotion || !app.garage.preferences.animations ? nil : .easeInOut(duration: 0.18)) { page = tab }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.symbol).font(.system(size: 19, weight: .semibold))
                            Text(LocalizedStringKey(tab.rawValue)).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .foregroundStyle(tab == page ? theme.accent : theme.muted)
                        .background(tab == page ? theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 15))
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == page ? .isSelected : [])
                }
            }.padding(.horizontal, 12).padding(.vertical, 6).background(theme.panel)
        }
        .tint(theme.accent).foregroundStyle(theme.text)
        .background(theme.background.ignoresSafeArea())
        .sheet(isPresented: $pairing) { AdapterScreen(app: app, adapter: app.adapter) }
        .overlay {
            if !revealed {
                theme.background.ignoresSafeArea()
                    .overlay { Image("Brand").resizable().scaledToFit().frame(width: 100).clipShape(RoundedRectangle(cornerRadius: 20)) }
                    .transition(.opacity).accessibilityHidden(true)
            }
        }
        .task {
            withAnimation(reduceMotion || !app.garage.preferences.animations ? nil : .easeOut(duration: 0.3)) { revealed = true }
        }
    }
}
