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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(app.vehicle?.title ?? "Gösterge paneli").font(.system(.largeTitle, design: .default).weight(.bold)).tracking(-1.25)
                Text(app.vehicle?.subtitle ?? "Canlı araç verileri").font(.subheadline).foregroundStyle(theme.muted)
            }
            HStack(spacing: 10) {
                Image(systemName: app.connected ? "dot.radiowaves.left.and.right" : "cable.connector")
                    .foregroundStyle(theme.accent).frame(width: 31)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.connected ? app.adapterName : (app.working ? "Adaptör hazırlanıyor" : "OBD-II bağlantısı yok")).font(.subheadline.bold())
                    if app.connected {
                        Text("Protokol \(app.protocolID) · \(app.lastLatency) ms").font(.caption).foregroundStyle(theme.muted)
                    } else {
                        Text("Canlı veriler için adaptör seç").font(.caption).foregroundStyle(theme.muted)
                    }
                }
                Spacer()
                Button(app.connected || app.working ? "Kes" : "Bağlan") {
                    if app.connected || app.working { app.disconnect() } else { pairing = true }
                }.buttonStyle(.bordered)
            }.panel()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { speed.frame(minWidth: 147); rpm.frame(minWidth: 147) }
                VStack(spacing: 12) { speed; rpm }
            }
            graph
            Text("Sensörler").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 10)], spacing: 10) {
                ForEach(PID.registry) { pid in
                    let current = value(pid.id).map { app.converted($0, unit: pid.unit) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(LocalizedStringKey(pid.title)).font(.caption.weight(.medium)).foregroundStyle(theme.muted)
                        if let current {
                            Text("\(current.0.formatted(.number.precision(.fractionLength(0...1)))) \(current.1)").font(.title3.monospacedDigit().weight(.semibold))
                        } else {
                            Text(app.connected ? (app.supported.contains(pid.id) ? "Veri alınamıyor" : "Desteklenmiyor") : "Bağlantı bekleniyor")
                                .font(.caption.weight(.semibold))
                        }
                    }.panel()
                }
                if let voltage = app.voltage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Adaptör voltajı").font(.caption).foregroundStyle(theme.muted)
                        Text("\(voltage.formatted(.number.precision(.fractionLength(0...2)))) V").font(.title3.monospacedDigit().weight(.semibold))
                    }.panel()
                }
            }
        }
    }
    private func value(_ pid: Int) -> Double? {
        guard let sample = app.samples[pid], Date().timeIntervalSince(sample.date) < 12 else { return nil }
        return sample.value
    }
    private var animate: Bool { !reduced && app.garage.preferences.animations }
    private var speed: some View {
        let speed = app.garage.preferences.speed
        return Dial(title: "HIZ", unit: speed, value: value(13).map { app.converted($0, unit: "km/h").0 },
                    maximum: speed == "mph" ? 160 : 260, divisor: 1, redline: nil, animate: animate).panel()
    }
    private var rpm: some View {
        let redline = app.vehicle.flatMap { Double($0.redline) }.flatMap { $0.isFinite && (1000...12000).contains($0) ? $0 : nil }
        let maximum = redline.map { max(4000, ceil(($0 + 500) / 1000) * 1000) } ?? 8000
        return Dial(title: "MOTOR DEVRİ", unit: "rpm", value: value(12), maximum: maximum, divisor: 1000,
                    redline: redline, animate: animate).panel()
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
                    LineMark(x: .value("Zaman", sample.time), y: .value("Ölçüm", sample.value)).foregroundStyle(theme.accent)
                }.frame(height: 125)
                if let minimum = values.min(), let maximum = values.max() {
                    Text("Min \(minimum.formatted(.number.precision(.fractionLength(0...1))))  ·  Maks \(maximum.formatted(.number.precision(.fractionLength(0...1))))  ·  Ort \((values.reduce(0, +) / Double(values.count)).formatted(.number.precision(.fractionLength(0...1))))")
                        .font(.caption.monospacedDigit()).foregroundStyle(theme.muted)
                }
            }
        }.panel()
    }
}

struct Dial: View {
    let title: LocalizedStringKey
    let unit: String
    let value: Double?
    let maximum: Double
    let divisor: Double
    let redline: Double?
    let animate: Bool
    @Environment(\.colorScheme) private var scheme
    var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        VStack(spacing: 3) {
            Text(title).font(.caption2.weight(.heavy)).tracking(1.4).foregroundStyle(theme.muted)
            ZStack {
                Circle().fill(.linearGradient(colors: [theme.muted, theme.raised, theme.muted.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().fill(.radialGradient(colors: [theme.panel, theme.raised], center: .topLeading, startRadius: 0, endRadius: 220)).padding(4)
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2
                    let marks = divisor == 1000 ? Int(maximum / 1000) * 4 : Int(maximum / 5)
                    func point(_ index: Int, _ distance: Double) -> CGPoint {
                        let angle = (135 + Double(index) * 270 / Double(marks)) * .pi / 180
                        return CGPoint(x: center.x + cos(angle) * radius * distance, y: center.y + sin(angle) * radius * distance)
                    }
                    for index in 0...marks {
                        let major = index % 4 == 0 || index == marks
                        let fraction = Double(index) / Double(marks)
                        let high = redline.map { fraction * maximum >= $0 } ?? false
                        var tick = Path()
                        tick.move(to: point(index, 0.88))
                        tick.addLine(to: point(index, major ? 0.76 : 0.82))
                        context.stroke(tick, with: .color(high ? theme.red : (major ? theme.text : theme.muted)), lineWidth: major ? 1.6 : 0.65)
                        if major && (index != marks || marks.isMultiple(of: 4)) {
                            context.draw(Text(String(Int((fraction * maximum / divisor).rounded()))).font(.system(size: max(8, radius * 0.115), weight: .semibold, design: .monospaced)).foregroundStyle(theme.text), at: point(index, 0.65))
                        }
                    }
                }
                Needle(fraction: min(1, max(0, (value ?? 0) / maximum)))
                    .fill(theme.red)
                    .shadow(color: theme.red.opacity(scheme == .dark ? 0.65 : 0.23), radius: 3)
                    .opacity(value == nil ? 0 : 1)
                    .animation(animate ? .easeOut(duration: 0.22) : nil, value: value)
                Circle().fill(.linearGradient(colors: [theme.muted, theme.panel], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 13, height: 13)
                VStack(spacing: 1) {
                    Text(value.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—")
                        .font(.system(.title3, design: .monospaced).weight(.bold)).contentTransition(.identity)
                    Text(unit).font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
                }.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 15)
            }.aspectRatio(1, contentMode: .fit)
        }
        .accessibilityElement(children: .combine)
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
