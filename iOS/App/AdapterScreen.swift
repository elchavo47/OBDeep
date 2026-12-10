import SwiftUI

struct AdapterScreen: View {
    @ObservedObject var app: Session
    @ObservedObject var adapter: Adapter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var accessories = AccessoryLink.available()
    @State private var advanced = false
    /// The adapter the user just tapped: the sheet stays open and shows how that connection ends.
    @State private var attempt: String?
    @State private var failure: String?
    @State private var succeeded = false
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    status.id("status")
                    bluetooth
                    if !accessories.isEmpty { accessory }
                    wifi
                    protocolCard
                    demo
                    emulator
                }
                .padding(18).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }
            .onChange(of: attempt) { if $0 != nil { withAnimation { proxy.scrollTo("status", anchor: .top) } } }
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("OBD-II adaptörü")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Bitti") { dismiss() } } }
        }
        .tint(theme.accent)
        .onAppear { adapter.scan() }
        .onDisappear { adapter.stopScan() }
        .onChange(of: app.connected) { connected in
            guard connected, attempt != nil else { return }
            withAnimation { succeeded = true }
            Task {
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                dismiss()
            }
        }
        .onChange(of: app.working) { working in
            guard !working, attempt != nil else { return }
            // An automatic retry drops `working` for a moment; only a settled stop is a failure.
            Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !app.working, !app.connected, attempt != nil else { return }
                withAnimation {
                    failure = app.connectionError ?? String(localized: "Bağlantı kurulamadı. Adaptörün takılı ve açık olduğundan emin ol.")
                    attempt = nil
                }
                // The same reason was also posted as the global notice; drop only that one, not another message.
                if app.message == app.connectionError { app.message = nil }
            }
        }
    }

    private var statusTitle: String {
        if succeeded && app.connected { return String(localized: "Bağlandı") }
        if app.emulated { return String(localized: "Emülatör modu") }
        if app.connected { return String(localized: "Bağlı") }
        if app.waitingForIgnition { return String(localized: "Araç cevap vermiyor") }
        if app.working { return String(localized: "Bağlanıyor…") }
        if failure != nil { return String(localized: "Bağlanamadı") }
        return app.demo ? String(localized: "Demo modu") : String(localized: "Bağlı değil")
    }

    private var statusDetail: String {
        if app.connected {
            return app.protocolID.isEmpty ? app.adapterName : app.adapterName + " · " + String(format: String(localized: "Protokol %@"), app.protocolID)
        }
        if app.waitingForIgnition {
            return String(localized: "Adaptör bağlı. Kontağın açık olduğundan emin ol; araç cevap verince bağlantı kendiliğinden tamamlanır.")
        }
        if app.working, let attempt { return String(format: String(localized: "%@ · adaptör hazırlanıyor, araç aranıyor"), attempt) }
        if let failure { return failure }
        return String(localized: "Aşağıdan bir adaptör seç")
    }

    /// Stays on screen through the whole attempt: connecting → connected (then the sheet closes) or the reason it failed.
    private var status: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(.white.opacity(0.16))
                if app.working && !app.waitingForIgnition {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: app.connected ? "checkmark.seal.fill"
                          : (app.waitingForIgnition ? "key.fill" : (failure != nil ? "exclamationmark.triangle.fill" : "cable.connector.horizontal")))
                        .font(.system(size: 26, weight: .semibold))
                }
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: statusTitle).font(.title3.bold())
                Text(verbatim: statusDetail).font(.subheadline).opacity(0.85).lineLimit(4)
            }
            Spacer()
            if (app.connected && !succeeded) || app.working || app.demo {
                Button(app.demo ? "Demodan çık" : "Kes", role: .destructive) { attempt = nil; app.disconnect() }
                    .buttonStyle(.borderedProminent).tint(.white.opacity(0.22))
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .background {
            if app.connected {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(succeeded ? AnyShapeStyle(theme.green.gradient) : AnyShapeStyle(theme.hero))
            } else {
                // Not connected: the adapter artwork, darkened on the left where the text sits.
                ZStack {
                    Image("AdapterHero").resizable().scaledToFill()
                    LinearGradient(colors: [.black.opacity(0.78), .black.opacity(0.45), .black.opacity(0.1)], startPoint: .leading, endPoint: .trailing)
                    if failure != nil { theme.red.opacity(0.35) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .accessibilityHidden(true)
            }
        }
        .animation(.easeOut(duration: 0.25), value: statusTitle)
    }

    private func start(_ name: String, _ connect: () -> Void) {
        failure = nil
        succeeded = false
        attempt = name
        connect()
    }

    private var bluetooth: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeader(title: "Bluetooth LE", symbol: "antenna.radiowaves.left.and.right", color: theme.accent)
                Spacer()
                ProgressView().opacity(adapter.choices.isEmpty ? 1 : 0)
                Button { adapter.stopScan(); adapter.scan() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Adaptörleri tara")
            }
            Text(LocalizedStringKey(adapter.bluetooth)).font(.footnote).foregroundStyle(theme.muted)
            if adapter.choices.isEmpty {
                Text("Yakındaki adaptörler aranıyor…").font(.subheadline).foregroundStyle(theme.muted).padding(.vertical, 6)
            }
            ForEach(adapter.choices) { choice in
                Button { start(choice.name) { app.connectBLE(choice) } } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: choice.obd ? "car.fill" : "dot.radiowaves.right", color: choice.obd ? theme.green : theme.accent, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: choice.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if choice.obd {
                                    Text("OBD adaptörü").font(.caption2.weight(.bold)).foregroundStyle(theme.green)
                                        .padding(.horizontal, 6).padding(.vertical, 2).background(theme.green.opacity(0.14), in: Capsule())
                                }
                            }
                            if let rssi = choice.rssi {
                                Text(verbatim: "\(rssi) dBm").font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                            } else {
                                Text("Sinyal bilinmiyor").font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                        Spacer()
                        SignalBars(bars: choice.bars)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: choice.bars)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                    }
                    .padding(10)
                    .background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(app.working)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: adapter.choices.count)
        .panel()
    }

    private var accessory: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "MFi Bluetooth Classic", symbol: "link", color: theme.violet)
            ForEach(accessories) { item in
                Button { start(item.name) { app.connectAccessory(item) } } label: {
                    HStack {
                        Text(verbatim: item.name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                    }.padding(10).background(theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }.buttonStyle(.plain).disabled(app.working)
            }
        }.panel()
    }

    private var wifi: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Wi-Fi TCP", symbol: "wifi", color: theme.cyan)
            HStack(spacing: 10) {
                FieldBox { TextField("IP adresi", text: $app.garage.preferences.host).textInputAutocapitalization(.never).autocorrectionDisabled() }
                FieldBox { TextField("Port", text: $app.garage.preferences.port).keyboardType(.numberPad) }.frame(width: 100)
            }
            Button { start(app.garage.preferences.host) { app.connectTCP() } } label: {
                Text("Wi-Fi ile bağlan").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.borderedProminent).disabled(app.working)
        }.panel()
    }

    private var protocolCard: some View {
        DisclosureGroup(isExpanded: $advanced) {
            Picker("OBD protokolü", selection: Binding(
                get: { app.garage.preferences.protocolOverride ?? "0" },
                set: { app.garage.preferences.protocolOverride = $0 }
            )) {
                Text("Otomatik").tag("0")
                Text("SAE J1850 PWM").tag("1")
                Text("SAE J1850 VPW").tag("2")
                Text("ISO 9141-2").tag("3")
                Text("ISO 14230-4 · 5 baud").tag("4")
                Text("ISO 14230-4 · fast").tag("5")
                Text("CAN · 11 bit / 500 kbps").tag("6")
                Text("CAN · 29 bit / 500 kbps").tag("7")
                Text("CAN · 11 bit / 250 kbps").tag("8")
                Text("CAN · 29 bit / 250 kbps").tag("9")
            }
            .pickerStyle(.menu)
            .disabled(app.working || app.connected)
            .padding(.top, 8)
        } label: {
            SectionHeader(title: "Protokol", symbol: "slider.horizontal.3", color: theme.muted)
        }.panel()
    }

    private var demo: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Adaptörün yok mu?", symbol: "play.circle", color: theme.amber)
            Text("Demo modu, uygulamayı araca bağlanmadan simüle edilmiş canlı verilerle gösterir.")
                .font(.subheadline).foregroundStyle(theme.muted)
            Button {
                if app.demo { app.disconnect() } else { app.startDemo(); dismiss() }
            } label: {
                Text(app.demo ? "Demodan çık" : "Demo modunu başlat").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.bordered).disabled(app.working)
        }.panel()
    }

    private var emulator: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "ECU Emülatör (test)", symbol: "cpu", color: theme.violet)
            Text("Sanal bir modül, gerçek adaptör ve araç olmadan kodlama oku/yaz/geri yükle akışını birebir çalıştırır. Yaptığın değişiklikler araca gitmez; sadece denemek içindir.")
                .font(.subheadline).foregroundStyle(theme.muted)
            Button {
                if app.emulated { app.disconnect() } else { app.startEmulator(); dismiss() }
            } label: {
                Text(app.emulated ? "Emülatörü kapat" : "ECU Emülatörü başlat").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.bordered).disabled(app.working || (app.connected && !app.emulated))
        }.panel()
    }
}
