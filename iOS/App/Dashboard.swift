import Charts
import SwiftUI

private struct ChartSample: Identifiable {
    let id: UUID
    let time: Date
    let value: Double
}

struct Dashboard: View {
    @ObservedObject var app: Session
    @Binding var pairing: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var theme: Palette { Palette(night: scheme == .dark) }
    /// The fourth dial's sensor (oil temperature by default); the user can pick another from the dial's menu.
    @AppStorage("obdeep.dash.fourth") private var fourthChoice = 0x5C
    var body: some View {
        content.environment(\.dialNeedle, NeedleStyle(rawValue: app.garage.preferences.needle ?? "") ?? .red)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(app.vehicle?.title ?? "Gösterge paneli").font(.system(.largeTitle, design: .default).weight(.bold)).tracking(-1.25)
                Text(app.vehicle?.subtitle ?? "Canlı araç verileri").font(.subheadline).foregroundStyle(theme.muted)
            }
            connectionCard
            if app.connected && app.fuelUnknown && app.vehicle?.fuelType == nil { fuelPrompt }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                speed; rpm; coolant; fourth
            }
            if let note = fourthNote {
                Label(note, systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(theme.muted)
            }
            graph
            Text("Sensörler").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 10)], spacing: 10) {
                ForEach(PID.registry) { pid in
                    SensorCard(title: pid.title,
                               reading: value(pid.id).map { app.converted($0, unit: pid.unit) },
                               placeholder: app.connected ? (app.supported.contains(pid.id) ? "Veri alınamıyor" : "Desteklenmiyor") : "Bağlantı bekleniyor",
                               tint: theme.accent)
                }
                if let voltage = app.voltage {
                    SensorCard(title: "Adaptör voltajı", reading: (voltage, "V"), placeholder: "", tint: theme.green)
                }
            }
        }
    }
    private func value(_ pid: Int) -> Double? {
        guard let sample = app.samples[pid], Date().timeIntervalSince(sample.date) < 12 else { return nil }
        return sample.value
    }
    /// Premium gradient status hero: green when connected, amber in demo, deep slate when offline.
    private var connectionCard: some View {
        let connecting = app.connected || app.working
        let grad: LinearGradient = app.connected
            ? LinearGradient(colors: [Color(red: 0.03, green: 0.20, blue: 0.14), Color(red: 0.05, green: 0.38, blue: 0.26), theme.green.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
            : app.demo
                ? LinearGradient(colors: [Color(red: 0.24, green: 0.16, blue: 0.02), Color(red: 0.42, green: 0.29, blue: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
                : LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.17), Color(red: 0.18, green: 0.21, blue: 0.28)], startPoint: .topLeading, endPoint: .bottomTrailing)
        return HStack(spacing: 14) {
            ZStack {
                Circle().fill(.white.opacity(0.16))
                Image(systemName: app.connected ? "dot.radiowaves.left.and.right" : (app.demo ? "play.fill" : (app.waitingForIgnition ? "key.fill" : "cable.connector")))
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.demo ? "Demo modu" : (app.connected ? app.adapterName : (app.waitingForIgnition ? "Araç cevap vermiyor" : (app.working ? "Adaptör hazırlanıyor" : "Bağlı değil"))))
                    .font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                Group {
                    if app.demo { Text("Simüle veriler · araç bağlı değil") }
                    else if app.connected { Text(verbatim: "Protokol \(app.protocolID) · \(app.lastLatency) ms") }
                    else if app.waitingForIgnition { Text("Kontağın açık olduğundan emin ol, bağlantı bekleniyor…") }
                    else if app.working { Text(verbatim: app.adapterName.isEmpty ? "Hazırlanıyor…" : app.adapterName) }
                    else { Text("Canlı veriler için adaptör seç") }
                }
                .font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                if app.demo || connecting { app.disconnect() } else { pairing = true }
            } label: {
                Text(app.demo ? "Çık" : (connecting ? "Kes" : "Bağlan"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(app.demo || connecting ? Color.white : Color(red: 0.06, green: 0.12, blue: 0.26))
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(app.demo || connecting ? AnyShapeStyle(Color.white.opacity(0.18)) : AnyShapeStyle(Color.white), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 92)
        .background {
            // Every "not connected" card shares the adapter artwork; connected and demo keep their colours.
            if app.connected || app.demo { grad } else { HeroArtwork(name: "AdapterHero", anchor: .bottomTrailing) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 14, x: 0, y: 8)
    }

    /// The car did not report its fuel type: one tap sets it on the profile (it decides the tachometer's red zone).
    private var fuelPrompt: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconTile(symbol: "fuelpump.fill", color: theme.amber, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Yakıt tipi araçtan okunamadı").font(.subheadline.weight(.bold))
                    Text("Devir göstergesinin kırmızı bölgesi buna göre ayarlanır.").font(.caption).foregroundStyle(theme.muted)
                }
            }
            HStack(spacing: 10) {
                fuelButton("Benzin", symbol: "drop.fill", value: "petrol")
                fuelButton("Dizel", symbol: "drop.triangle.fill", value: "diesel")
            }
        }
        .padding(16)
        .liftedCard(radius: 20, highlight: theme.amber)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func fuelButton(_ title: LocalizedStringKey, symbol: String, value: String) -> some View {
        Button {
            guard var vehicle = app.vehicle else { return }
            app.feedback()
            vehicle.fuel = value
            withAnimation(.easeOut(duration: 0.2)) { app.saveVehicle(vehicle); app.fuelUnknown = false }
        } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                .frame(maxWidth: .infinity).frame(height: 44)
                .background(theme.raised, in: Capsule())
        }
        .buttonStyle(PressScale())
    }

    private var animate: Bool { !reduced && app.garage.preferences.animations }
    private var speed: some View {
        let speed = app.garage.preferences.speed
        // Like a real speedometer: km/h numbered every 40 up to 280, mph every 20 up to 160; the top number is red.
        return Dial(title: "HIZ", unit: speed, value: value(13).map { app.converted($0, unit: "km/h").0 },
                    maximum: speed == "mph" ? 160 : 280, step: speed == "mph" ? 5 : 10, redline: nil, tint: theme.accent,
                    animate: animate, labelEvery: 4).panel(10)
    }
    private var rpm: some View {
        // Red zone: the profile's own start if set, else by fuel — diesel 4500 on a 0–6 scale, petrol 6500 on 0–8.
        let custom = app.vehicle.flatMap { Double($0.redline) }.flatMap { $0.isFinite && (1000...12000).contains($0) ? $0 : nil }
        let diesel = app.vehicle?.fuelType == "diesel"
        let redline = custom ?? (diesel ? 4500 : 6500)
        let maximum = max(4000, ceil((redline + 1000) / 1000) * 1000)
        return Dial(title: "MOTOR DEVRİ", unit: "rpm", value: value(12), maximum: maximum, step: 250, divisor: 1000,
                    redline: redline, tint: theme.violet, animate: animate).panel(10)
    }
    private var coolant: some View { temperature(title: "SU SICAKLIĞI", pid: 0x05, hotC: 110) }
    /// Sensors that read well on a dial, with their scale: the fourth dial shows one of these.
    private struct DialSpec {
        let pid: Int
        let minimum: Double
        let maximum: Double
        let step: Double
        let hot: Double?
    }
    private static let dialSpecs: [DialSpec] = [
        .init(pid: 0x5C, minimum: 40, maximum: 140, step: 5, hot: 130),   // engine oil °C
        .init(pid: 0x0F, minimum: -20, maximum: 80, step: 5, hot: 60),    // intake air °C
        .init(pid: 0x04, minimum: 0, maximum: 100, step: 5, hot: 90),     // engine load %
        .init(pid: 0x11, minimum: 0, maximum: 100, step: 5, hot: nil),    // throttle %
        .init(pid: 0x0B, minimum: 0, maximum: 260, step: 10, hot: nil),   // manifold pressure kPa
        .init(pid: 0x2F, minimum: 0, maximum: 100, step: 5, hot: nil),    // fuel level %
        .init(pid: 0x42, minimum: 8, maximum: 16, step: 0.5, hot: 15),    // ECU voltage V
        .init(pid: 0x46, minimum: -20, maximum: 50, step: 5, hot: nil),   // ambient °C
        .init(pid: 0x10, minimum: 0, maximum: 250, step: 10, hot: nil),   // air flow g/s
    ]

    /// True once the car has said which PIDs it supports (or in demo); before that nothing is replaced.
    private var knowsSupport: Bool { (app.connected || app.demo) && !app.supported.isEmpty }

    /// The chosen sensor, or — when the car does not support it — the first supported one, so a dead "Desteklenmiyor"
    /// dial never takes a quarter of the screen (e.g. no oil temperature on many Golfs).
    private var fourthSpec: DialSpec {
        let chosen = Self.dialSpecs.first { $0.pid == fourthChoice } ?? Self.dialSpecs[0]
        guard knowsSupport, !app.supported.contains(chosen.pid) else { return chosen }
        return Self.dialSpecs.first { app.supported.contains($0.pid) } ?? chosen
    }

    private var fourthNote: String? {
        let chosen = Self.dialSpecs.first { $0.pid == fourthChoice } ?? Self.dialSpecs[0]
        guard fourthSpec.pid != chosen.pid, let name = PID.registry.first(where: { $0.id == chosen.pid })?.title,
              let shown = PID.registry.first(where: { $0.id == fourthSpec.pid })?.title else { return nil }
        return String(format: String(localized: "%@ bu araçta desteklenmiyor; yerine %@ gösteriliyor."),
                      NSLocalizedString(name, comment: ""), NSLocalizedString(shown, comment: ""))
    }

    private var fourth: some View {
        let spec = fourthSpec
        let pid = PID.registry.first { $0.id == spec.pid }
        let unit = pid?.unit ?? ""
        let shownUnit = app.converted(0, unit: unit).1
        let convert: (Double) -> Double = { app.converted($0, unit: unit).0 }
        let scale = (convert(spec.maximum) - convert(spec.minimum)) / max(spec.maximum - spec.minimum, 1)
        return Dial(title: LocalizedStringKey(pid?.title ?? ""), unit: shownUnit,
                    value: value(spec.pid).map(convert),
                    minimum: convert(spec.minimum), maximum: convert(spec.maximum),
                    step: spec.step * scale,
                    redline: spec.hot.map(convert), tint: theme.cyan, animate: animate,
                    unsupported: knowsSupport && !app.supported.contains(spec.pid))
            .panel(10)
            .overlay(alignment: .topTrailing) {
                Menu {
                    Picker("Kadranda göster", selection: $fourthChoice) {
                        ForEach(Self.dialSpecs, id: \.pid) { spec in
                            if let item = PID.registry.first(where: { $0.id == spec.pid }) {
                                Label(LocalizedStringKey(item.title),
                                      systemImage: knowsSupport && !app.supported.contains(spec.pid) ? "xmark.circle" : "gauge.with.dots.needle.33percent")
                                    .tag(spec.pid)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill").font(.body).foregroundStyle(theme.muted)
                        .padding(8).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Kadranda göster"))
            }
    }

    /// Temperature dials run 40–140 °C (100–290 °F); the bar turns red past `hotC`.
    private func temperature(title: LocalizedStringKey, pid: Int, hotC: Double) -> some View {
        let fahrenheit = app.garage.preferences.temperature == "°F"
        return Dial(title: title, unit: fahrenheit ? "°F" : "°C",
                    value: value(pid).map { app.converted($0, unit: "°C").0 },
                    minimum: fahrenheit ? 100 : 40, maximum: fahrenheit ? 290 : 140, step: fahrenheit ? 10 : 5,
                    redline: app.converted(hotC, unit: "°C").0, tint: theme.cyan, animate: animate,
                    unsupported: (app.connected || app.demo) && !app.supported.contains(pid)).panel(10)
    }
    private var graph: some View {
        let selection = app.garage.preferences.sensor
        let pid = PID.registry.first { $0.id == selection }
        let points = app.series[selection] ?? []
        let values = points.map { app.converted($0.value, unit: pid?.unit ?? "").0 }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Canlı grafik").font(.headline)
                Spacer()
                Picker("Sensör", selection: $app.garage.preferences.sensor) {
                    ForEach(PID.registry) { Text(LocalizedStringKey($0.title)).tag($0.id) }
                }.labelsHidden()
            }
            if points.isEmpty {
                Text("Ölçüm bekleniyor").font(.subheadline).foregroundStyle(theme.muted).padding(.vertical, 14)
            } else {
                let chart = zip(points, values).map { ChartSample(id: $0.0.id, time: $0.0.date, value: $0.1) }
                Chart(chart) { sample in
                    AreaMark(x: .value("Zaman", sample.time), y: .value("Ölçüm", sample.value))
                        .foregroundStyle(.linearGradient(colors: [theme.accent.opacity(0.28), theme.accent.opacity(0)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Zaman", sample.time), y: .value("Ölçüm", sample.value))
                        .foregroundStyle(theme.accent).interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                }.frame(height: 125)
                if let minimum = values.min(), let maximum = values.max() {
                    Text("Min \(minimum.formatted(.number.precision(.fractionLength(0...1))))  ·  Maks \(maximum.formatted(.number.precision(.fractionLength(0...1))))  ·  Ort \((values.reduce(0, +) / Double(values.count)).formatted(.number.precision(.fractionLength(0...1))))")
                        .font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                }
            }
        }.panel()
    }
}

/// A live sensor readout card styled to match the dials: corner accent, large rounded value, and a thin fill bar
/// for percentage sensors. `reading` is the already-converted value + unit; nil shows the placeholder state.
struct SensorCard: View {
    let title: String
    let reading: (Double, String)?
    let placeholder: String
    var tint: Color = .blue
    @Environment(\.colorScheme) private var scheme
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title)).font(.caption2.weight(.heavy)).tracking(0.8).textCase(.uppercase)
                .foregroundStyle(theme.muted).lineLimit(1).minimumScaleFactor(0.75)
            if let reading {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(reading.0.formatted(.number.precision(.fractionLength(0...1))))
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(theme.text)
                    Text(LocalizedStringKey(reading.1)).font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                }
                if reading.1.contains("%") {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.raised).frame(height: 4)
                            Capsule().fill(tint).frame(width: max(4, geo.size.width * min(1, max(0, reading.0 / 100))), height: 4)
                        }
                    }.frame(height: 4)
                } else {
                    Capsule().fill(tint.opacity(0.55)).frame(width: 24, height: 3)
                }
            } else {
                Text(placeholder).font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                Capsule().fill(theme.raised).frame(width: 24, height: 3)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(.linearGradient(colors: [theme.panel, theme.raised.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 3).padding(.vertical, 14)
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.30 : 0.04), radius: 8, y: 3)
    }
}

struct Dial: View {
    let title: LocalizedStringKey
    let unit: String
    let value: Double?
    var minimum: Double = 0
    let maximum: Double
    /// Value between two minor ticks; every 4th tick is labelled.
    let step: Double
    var divisor: Double = 1
    let redline: Double?
    var tint: Color = .blue
    let animate: Bool
    var unsupported = false
    /// Minor ticks per numbered tick; a medium tick sits halfway. The last mark is always numbered (in red).
    var labelEvery = 4
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dialNeedle) private var needleChoice
    var theme: Palette { Palette(night: scheme == .dark) }

    private var span: Double { max(1, maximum - minimum) }
    private var fraction: Double { min(1, max(0, ((value ?? minimum) - minimum) / span)) }
    private var hot: Bool { value.map { v in redline.map { v >= $0 } ?? false } ?? false }
    private var needleColor: Color { needleChoice.color(theme) }

    var body: some View {
        VStack(spacing: 3) {
            Text(title).font(.caption2.weight(.heavy)).tracking(1.2).textCase(.uppercase).foregroundStyle(theme.muted).lineLimit(1).minimumScaleFactor(0.7)
            ZStack {
                Circle().fill(.radialGradient(colors: [theme.panel, theme.raised], center: .topLeading, startRadius: 0, endRadius: 220))
                // Brushed-metal bezel highlight: a light top edge fading to a dark bottom, like a real instrument ring.
                Circle().strokeBorder(.linearGradient(colors: [.white.opacity(scheme == .dark ? 0.12 : 0.55), .clear, .black.opacity(0.22)], startPoint: .top, endPoint: .bottom), lineWidth: 2)
                // Fill bar: track + animated arc over the same 270° sweep as the scale.
                GaugeArc(fraction: 1).stroke(theme.raised, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                // Redline zone: a dim red band from the redline to full scale, as on a real tachometer/temperature gauge.
                if let redline, redline > minimum, redline < maximum {
                    GaugeZone(from: (redline - minimum) / span, to: 1)
                        .stroke(theme.red.opacity(scheme == .dark ? 0.40 : 0.30), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                }
                GaugeArc(fraction: value == nil ? 0 : fraction)
                    .stroke(AngularGradient(colors: [tint.opacity(0.45), hot ? theme.red : tint], center: .center,
                                            startAngle: .degrees(135), endAngle: .degrees(405)),
                            style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .shadow(color: (hot ? theme.red : tint).opacity(scheme == .dark ? 0.6 : 0.25), radius: 5)
                    .animation(animate ? .easeOut(duration: 0.35) : nil, value: fraction)
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2
                    let marks = max(1, Int((span / step).rounded()))
                    func point(_ index: Int, _ distance: Double) -> CGPoint {
                        let angle = (135 + Double(index) * 270 / Double(marks)) * .pi / 180
                        return CGPoint(x: center.x + cos(angle) * radius * distance, y: center.y + sin(angle) * radius * distance)
                    }
                    let every = max(1, labelEvery)
                    let half = max(1, every / 2)
                    for index in 0...marks {
                        let last = index == marks
                        let major = index % every == 0 || last
                        let medium = !major && every > 2 && index % half == 0
                        let mark = minimum + Double(index) * step
                        let high = redline.map { mark >= $0 } ?? false
                        var tick = Path()
                        tick.move(to: point(index, 0.8))
                        tick.addLine(to: point(index, major ? 0.67 : (medium ? 0.715 : 0.75)))
                        context.stroke(tick, with: .color(high || last ? theme.red : (major ? theme.text : theme.muted)),
                                       lineWidth: major ? 1.8 : (medium ? 1.1 : 0.6))
                        // Numbers: every `labelEvery` mark and the last one; a regular number too close to the last is
                        // left out so the two never touch.
                        let crowded = !last && marks - index < max(2, half)
                        if major && !crowded {
                            let label = Text(String(Int((mark / divisor).rounded())))
                                .font(.system(size: max(8, radius * 0.125), weight: .bold, design: .rounded))
                                .foregroundColor(high || last ? theme.red : theme.text.opacity(0.8))
                            context.draw(label, at: point(index, 0.53))
                        }
                    }
                }
                // The needle is always drawn; with no data it rests at the start of the scale.
                Needle(fraction: fraction)
                    // The chosen colour shows with no data too (resting needle), just dimmer.
                    .fill(needleColor)
                    .shadow(color: needleColor.opacity(scheme == .dark ? 0.5 : 0.25), radius: 3)
                    .opacity(value == nil ? 0.55 : 1)
                    .animation(animate ? .easeOut(duration: 0.22) : nil, value: fraction)
                // Needle hub: a small machined cap with a soft rim, covering the needle's pivot.
                Circle().fill(.linearGradient(colors: [theme.text.opacity(0.55), theme.panel], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.2), radius: 2, y: 1)
                VStack(spacing: 1) {
                    Text(unsupported ? "—" : (value.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—"))
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(hot ? theme.red : theme.text)
                    Text(unsupported ? "Desteklenmiyor" : LocalizedStringKey(unit)).font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                }.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 8)
            }.aspectRatio(1, contentMode: .fit)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Needle colours the user can pick in Settings → Görünüm (stored in `Preferences.needle`, red by default).
enum NeedleStyle: String, CaseIterable, Identifiable {
    case red, orange, blue, violet, green, classic
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .red: return "Kırmızı"
        case .orange: return "Turuncu"
        case .blue: return "Mavi"
        case .violet: return "Mor"
        case .green: return "Yeşil"
        case .classic: return "Klasik"
        }
    }
    func color(_ theme: Palette) -> Color {
        switch self {
        case .red: return Color(red: 0.93, green: 0.16, blue: 0.2)
        case .orange: return Color(red: 1, green: 0.55, blue: 0.1)
        case .blue: return theme.accent
        case .violet: return theme.violet
        case .green: return theme.green
        case .classic: return theme.text
        }
    }
}

private struct DialNeedleKey: EnvironmentKey { static let defaultValue = NeedleStyle.red }
extension EnvironmentValues {
    var dialNeedle: NeedleStyle {
        get { self[DialNeedleKey.self] }
        set { self[DialNeedleKey.self] = newValue }
    }
}

/// A fixed arc segment between two fractions of the 270° sweep — used for the static redline zone.
struct GaugeZone: Shape {
    var from: Double
    var to: Double
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2 - 6
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius,
                    startAngle: .degrees(135 + 270 * max(0, min(1, from))), endAngle: .degrees(135 + 270 * max(0, min(1, to))),
                    clockwise: false)
        return path
    }
}

/// 270° arc starting bottom-left (135°), the same sweep the dial scale uses. Animatable for the fill bar.
struct GaugeArc: Shape {
    var fraction: Double
    var animatableData: Double { get { fraction } set { fraction = newValue } }
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2 - 6
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius,
                    startAngle: .degrees(135), endAngle: .degrees(135 + 270 * max(0.0001, fraction)), clockwise: false)
        return path
    }
}

struct Needle: Shape {
    var fraction: Double
    var animatableData: Double { get { fraction } set { fraction = newValue } }
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.37
        let radians = (135 + fraction * 270) * .pi / 180
        let dx = cos(radians), dy = sin(radians)
        var path = Path()
        path.move(to: CGPoint(x: center.x + dx * radius, y: center.y + dy * radius))
        path.addLine(to: CGPoint(x: center.x - dx * 8 - dy * 2.4, y: center.y - dy * 8 + dx * 2.4))
        path.addLine(to: CGPoint(x: center.x - dx * 8 + dy * 2.4, y: center.y - dy * 8 - dx * 2.4))
        path.closeSubpath()
        return path
    }
}
