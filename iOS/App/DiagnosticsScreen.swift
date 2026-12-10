import SwiftUI

struct DiagnosticsScreen: View {
    @ObservedObject var app: Session
    @State private var selectedReport: Report?
    /// Show stored-but-not-active ("archive") codes in the module scan. On by default, like a full report.
    @AppStorage("obdeep.dtc.showInactive") private var showInactive = true
    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }
    private var canScan: Bool { (app.connected || app.demo) && !app.working }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Arıza teşhisi").font(.largeTitle.bold()).tracking(-1)
            obdCard
            moduleScanPanel
            if let report = app.report { ReportView(report: report, previous: previousReport(for: report), brand: app.vehicle?.brand ?? "") }
            if !app.history.isEmpty { historyCard }
        }
        .sheet(item: $selectedReport) { report in
            NavigationStack {
                ScrollView { ReportView(report: report, previous: previousReport(for: report), brand: app.vehicle?.brand ?? "").padding() }.navigationTitle("Tarama sonucu")
            }
        }
    }

    /// A full-width primary action: gradient capsule with an icon.
    private func primaryButton(_ title: LocalizedStringKey, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 48)
                .background(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing), in: Capsule())
                .shadow(color: theme.accent.opacity(0.3), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }

    private func secondaryButton(_ title: LocalizedStringKey, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                .frame(maxWidth: .infinity).frame(height: 48)
                .background(tint.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func progressBlock(title: String?, done: Int, total: Int, detail: String, onDark: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold)) }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(onDark ? Color.white.opacity(0.18) : theme.raised)
                    Capsule().fill(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(done) / CGFloat(max(total, 1)))
                }
            }
            .frame(height: 8)
            HStack {
                Text(verbatim: detail).font(.caption.monospacedDigit()).foregroundStyle(onDark ? Color.white.opacity(0.75) : theme.muted).lineLimit(1)
                Spacer()
                Button("Taramayı durdur") { app.cancelDiagnostics() }.font(.caption.weight(.semibold)).foregroundStyle(onDark ? .white : theme.red)
            }
        }
    }

    /// OBD-II (engine / emissions) scan: status, MIL, scan and clear.
    /// OBD-II scan on the car artwork: status, MIL, scan, and — once a scan has run — clear.
    private var obdCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 1))
                VStack(alignment: .leading, spacing: 3) {
                    Text("OBD-II taraması").font(.headline)
                    Text(app.connected ? "Kayıtlı, bekleyen ve kalıcı hata kodlarını tara."
                         : (app.demo ? "Demo modu: örnek arıza kodları simüle edilir." : "Taramaya başlamak için adaptöre bağlan."))
                        .font(.caption).opacity(0.8)
                        .frame(maxWidth: 220, alignment: .leading)
                }
                Spacer(minLength: 6)
                if let mil = app.report?.mil {
                    Label(mil ? "MIL açık" : "MIL kapalı", systemImage: mil ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.caption2.weight(.bold)).foregroundStyle(mil ? theme.amber : theme.green)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.45), in: Capsule())
                }
            }
            Spacer(minLength: 24)
            if app.scanTitle != nil {
                progressBlock(title: app.scanTitle, done: app.stage, total: 4,
                              detail: String(format: String(localized: "Adım %lld/4"), app.stage), onDark: true)
            } else {
                HStack(spacing: 10) {
                    primaryButton(app.report == nil ? "Taramayı başlat" : "Tekrar tara", symbol: app.report == nil ? "play.fill" : "arrow.clockwise") {
                        app.feedback(); app.diagnosticScan()
                    }
                    // Clearing only makes sense once a scan has shown what is stored.
                    if app.report != nil {
                        Button { askClearAll() } label: {
                            Label("Kodları sil", systemImage: "trash")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 48)
                                .background(theme.red.opacity(0.85), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: 150)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .disabled(!canScan)
                .opacity(canScan ? 1 : 0.55)
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 210, alignment: .topLeading)
        .background { HeroArtwork(name: "DiagnosticsHero", anchor: .trailing, shade: 0.7) }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.15), radius: 14, y: 6)
        .animation(.easeOut(duration: 0.2), value: app.report == nil)
    }

    /// Every control module of the make asked for its own trouble codes (ABS, climate, body, …).
    private var moduleScanPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "square.stack.3d.up.fill", color: theme.violet, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tüm modüller").font(.headline)
                    Text("Motor, ABS, klima, merkezi elektronik ve diğer bütün modüllerin hata kodlarını tek tek okur.")
                        .font(.caption).foregroundStyle(theme.muted)
                }
            }
            if let progress = app.moduleProgress {
                progressBlock(title: nil, done: progress.done, total: progress.total,
                              detail: "\(progress.done)/\(progress.total)" + (progress.name.isEmpty ? "" : " · " + NSLocalizedString(progress.name, comment: "")))
            } else {
                primaryButton("Modülleri tara", symbol: "magnifyingglass") { app.feedback(); app.scanModules() }
                    .disabled(!app.connected || app.working)
                    .opacity(app.connected && !app.working ? 1 : 0.5)
            }
            Toggle(isOn: $showInactive) {
                Text("Etkin olmayan (arşiv) hataları göster").font(.subheadline)
            }
            .tint(theme.accent)
            if !app.moduleResults.isEmpty {
                let faulty = app.moduleResults.filter { !visible($0.codes ?? []).isEmpty }
                let unreadable = app.moduleResults.filter { $0.codes == nil }.count
                let clean = app.moduleResults.count - faulty.count - unreadable
                HStack(spacing: 8) {
                    statTile(value: faulty.count, label: "arızalı", color: faulty.isEmpty ? theme.green : theme.red)
                    statTile(value: clean, label: "temiz", color: theme.green)
                    statTile(value: unreadable, label: "yanıtsız", color: theme.muted)
                }
                ForEach(faulty) { faultyModuleCard($0) }
                HStack(spacing: 10) {
                    if let text = moduleScanText {
                        ShareLink(item: text) {
                            Label("Sonucu paylaş", systemImage: "square.and.arrow.up").font(.caption.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 8).background(theme.raised, in: Capsule())
                        }
                    }
                    if !app.moduleScanLog.isEmpty {
                        ShareLink(item: app.moduleScanLog) {
                            Label("Ham günlük", systemImage: "doc.text.magnifyingglass").font(.caption.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 8).background(theme.raised, in: Capsule())
                        }
                    }
                    Spacer()
                }
                .foregroundStyle(theme.text)
            }
        }
        .panel()
    }

    private func statTile(value: Int, label: LocalizedStringKey, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: "\(value)").font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(color)
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(theme.muted)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Tarama geçmişi", symbol: "clock.arrow.circlepath", color: theme.cyan)
            ForEach(app.history) { item in
                Button { selectedReport = item } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.codes.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(item.codes.isEmpty ? theme.green : theme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(item.label)).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                            Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(theme.muted)
                        }
                        Spacer()
                        Group {
                            if item.hasResponse && item.unavailable.isEmpty { Text("\(item.codes.count) kod") }
                            else { Text(item.hasResponse ? "Kısmi tarama" : "Yanıt yok") }
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
                    }
                    .padding(12)
                    .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .panel()
    }

    /// One DTC line: colored status dot, the code, its status label, and the offline Turkish description
    /// (loaded lazily from DTCCatalog) under the code when known.
    private struct DTCRow: View {
        let code: UDSTroubleCode
        let color: Color
        let label: LocalizedStringKey
        var brand = ""
        @State private var desc: (obd: String?, text: String)?

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 7, height: 7)
                    Text(verbatim: Self.isVAG(brand) ? code.vagNumber : code.display).font(.footnote.monospaced().weight(.semibold))
                    if let obd = desc?.obd {
                        Text(verbatim: obd).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    } else if code.raw != code.code {
                        Text(verbatim: code.raw).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(label).font(.caption2.weight(.medium)).foregroundStyle(color)
                }
                if let text = desc?.text {
                    Text(verbatim: text).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 15)
                }
            }
            .task { desc = await DTCCatalog.shared.describe(code.code, brand: brand) }
        }

        /// VAG group makes (and no brand at all, the common case for a VAG-first app) show the VAG fault number.
        static func isVAG(_ brand: String) -> Bool {
            let b = brand.lowercased()
            return b.isEmpty || ["volkswagen", "vw", "audi", "seat", "cupra", "skoda", "škoda", "porsche", "bentley"].contains { b.contains($0) }
        }
    }

    /// One faulty module as a card: the module, a fault count, its codes, and a small clear button.
    private func faultyModuleCard(_ result: Session.ModuleScanResult) -> some View {
        let codes = visible(result.codes ?? [])
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(verbatim: result.module.code).font(.caption.monospaced().weight(.bold)).foregroundStyle(theme.red)
                    .frame(width: 34, height: 34).background(theme.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Group {
                    if result.module.localized { Text(LocalizedStringKey(result.module.name)) } else { Text(verbatim: result.module.name) }
                }
                .font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Text(String(format: String(localized: "%lld hata"), codes.count)).font(.caption.weight(.bold)).foregroundStyle(theme.red)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(theme.red.opacity(0.12), in: Capsule())
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(codes, id: \.code) { code in
                    DTCRow(code: code, color: dtcColor(code), label: dtcLabel(code), brand: app.vehicle?.brand ?? "")
                }
            }
            HStack {
                Spacer()
                Button { askClear(result) } label: {
                    Label("Hataları sil", systemImage: "trash").font(.caption.weight(.semibold)).foregroundStyle(theme.red)
                        .padding(.horizontal, 12).padding(.vertical, 7).background(theme.red.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!app.connected || app.working)
            }
        }
        .padding(14)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(theme.red.opacity(0.18), lineWidth: 1))
    }

    private func scanSummaryLine(_ icon: String, _ color: Color, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.caption).foregroundStyle(color)
            Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// The codes to list: all of them, or only active ones (testFailed) when inactive/archive codes are hidden.
    private func visible(_ codes: [UDSTroubleCode]) -> [UDSTroubleCode] {
        showInactive ? codes : codes.filter(\.active)
    }

    private func dtcColor(_ c: UDSTroubleCode) -> Color {
        if c.active { return .red }
        if c.confirmed { return .orange }
        if c.pending { return .yellow }
        return .gray
    }
    private func dtcLabel(_ c: UDSTroubleCode) -> LocalizedStringKey {
        if c.active { return "Aktif" }
        if c.confirmed { return "Kayıtlı" }
        if c.pending { return "Bekleyen" }
        return "Geçmiş"
    }

    private var moduleScanText: String? {
        guard !app.moduleResults.isEmpty else { return nil }
        var lines = ["OBDeep modül taraması" + (app.moduleScanDate.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")]
        for result in app.moduleResults {
            let vag = DTCRow.isVAG(app.vehicle?.brand ?? "")
            let codes = result.codes.map { $0.isEmpty ? "hata yok" : $0.map { "\(vag ? $0.vagNumber : $0.display) (\($0.raw)) [\(String(format: "%02X", $0.status))]" }.joined(separator: ", ") } ?? "okunamadı"
            lines.append("\(result.module.code) \(result.module.name): \(codes)")
        }
        return lines.joined(separator: "\n")
    }

    private func askClearAll() {
        app.dialog = AppDialog(icon: "trash", title: "Arıza bilgileri silinsin mi?",
                               message: "Araç durmalı ve motor kapalı, kontak açık olmalı. Freeze Frame ve emisyon hazırlık bilgileri sıfırlanabilir. Fiziksel arıza onarılmaz. Kalıcı DTC’ler kalabilir.",
                               confirmTitle: "Sil ve tekrar tara") { [app] in app.feedback(); app.diagnosticScan(clear: true) }
    }

    private func askClear(_ result: Session.ModuleScanResult) {
        app.dialog = AppDialog(icon: "trash", title: "Bu modüldeki hata kodları silinsin mi?",
                               message: "Silme, modülün arıza hafızasını temizler. Arızanın kök nedeni hâlâ varsa kod kısa süre sonra tekrar gelebilir. Araç dursun, kontak açık olsun.",
                               confirmTitle: "Hataları sil") { [app] in app.feedback(); app.clearModuleFaults(result.module) }
    }

    private func previousReport(for report: Report) -> Report? {
        guard let index = app.history.firstIndex(where: { $0.id == report.id }) else { return nil }
        let older = app.history.dropFirst(index + 1)
        if report.phase == .afterClear, let id = report.clearID {
            return older.first { $0.clearID == id && $0.phase == .beforeClear }
        }
        return app.vehicle == nil ? nil : older.first
    }

}

struct ReportView: View {
    let report: Report
    let previous: Report?
    var brand: String = ""  // vehicle make, for the offline DTC pack's per-make texts (empty → generic set)

    /// Stored/pending/permanent map to the same colour language as the module scan.
    private func statusColor(_ status: String) -> Color {
        switch status {
        case "Kalıcı": return .red
        case "Kayıtlı": return .orange
        case "Bekleyen": return .yellow
        default: return .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(report.label)).font(.headline)
                Spacer()
                if let text = report.exportText {
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Raporu paylaş")
                }
            }

            HStack(spacing: 7) {
                ForEach(Report.groups, id: \.self) { group in
                    let off = report.unavailable.contains(group)
                    let count = report.codes.filter { $0.status == group }.count
                    let color = off ? Color.gray : statusColor(group)
                    HStack(spacing: 5) {
                        Circle().fill(color).frame(width: 6, height: 6)
                        Text(LocalizedStringKey(group)).font(.caption.weight(.medium))
                        Text(off ? "—" : "\(count)")
                            .font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(color)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(color.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 0)
            }

            if !report.hasResponse {
                Text("Hiçbir kod grubu doğrulanamadı.").font(.subheadline).foregroundStyle(.secondary)
            } else if report.codes.isEmpty {
                Label(report.unavailable.isEmpty ? "ECU arıza kodu bildirmedi." : "Yanıt veren gruplarda arıza kodu dönmedi.",
                      systemImage: "checkmark.seal.fill")
                    .font(.subheadline).foregroundStyle(.green)
            }

            if let previous {
                let change = report.changes(since: previous)
                if !change.added.isEmpty || !change.absent.isEmpty {
                    Divider()
                    Text("Önceki taramaya göre").font(.subheadline.bold())
                    ForEach(change.added) { diffRow($0, icon: "plus.circle.fill", color: .orange, note: "Yeni görüldü") }
                    ForEach(change.absent) { diffRow($0, icon: "minus.circle.fill", color: .green, note: "Bu taramada dönmedi") }
                }
            }

            ForEach(report.codes) { codeCard($0) }

            if !report.unavailable.isEmpty {
                Text("Yanıt alınamayan gruplar: \(report.unavailable.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if report.freezeCode != nil || !(report.freezeReadings?.isEmpty ?? true) { freezeBlock }

            if let monitors = report.monitors, !monitors.isEmpty { readinessBlock(monitors) }
        }.panel()
    }

    /// Description of an OBD-II code: the built-in Turkish text when there is one, else the offline pack's text for the
    /// vehicle's make (or the generic set), else "no local description".
    private struct GenericCodeText: View {
        let code: DiagnosticCode
        let brand: String
        @State private var text: String?

        var body: some View {
            Group {
                if let local = code.knownTitle {
                    Text(LocalizedStringKey(local))
                } else if let text {
                    Text(verbatim: text)
                } else {
                    Text("Yerel açıklama bulunamadı")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .task(id: code.code) {
                guard code.knownTitle == nil else { return }
                text = await DTCCatalog.shared.describe(code.code, brand: brand)?.text
            }
        }
    }

    /// One DTC as a compact tinted card: colour dot, code, status and family, with the description under it.
    private func codeCard(_ item: DiagnosticCode) -> some View {
        let color = statusColor(item.status)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(verbatim: item.code).font(.system(.subheadline, design: .monospaced).weight(.bold))
                Text(LocalizedStringKey(item.status)).font(.caption2.weight(.medium)).foregroundStyle(color)
                Spacer()
                Text(verbatim: item.category).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            GenericCodeText(code: item, brand: brand).padding(.leading, 15)
        }
        .padding(.vertical, 8).padding(.horizontal, 11)
        .background(color.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(color.opacity(0.16), lineWidth: 1))
    }

    private func diffRow(_ item: DiagnosticCode, icon: String, color: Color, note: LocalizedStringKey) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.caption).foregroundStyle(color)
            Text(verbatim: item.code).font(.caption.monospaced().weight(.semibold))
            Text(note).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text(LocalizedStringKey(item.status)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var freezeBlock: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "camera.viewfinder").font(.caption).foregroundStyle(.secondary)
                Text("Freeze Frame").font(.caption.weight(.semibold))
                if let freeze = report.freezeCode {
                    Text(verbatim: freeze).font(.caption.monospaced().weight(.bold)).foregroundStyle(.orange)
                }
                Spacer()
            }
            if let readings = report.freezeReadings, !readings.isEmpty {
                HStack(spacing: 7) {
                    ForEach(readings) { item in
                        VStack(spacing: 1) {
                            Text("\(item.value.formatted(.number.precision(.fractionLength(0...1)))) \(item.unit)")
                                .font(.caption.monospacedDigit().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            Text(verbatim: item.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func readinessBlock(_ monitors: [String: Bool]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Emisyon hazırlığı").font(.subheadline.bold())
            ForEach(monitors.keys.sorted(), id: \.self) { name in
                let ready = monitors[name] == true
                HStack(spacing: 8) {
                    Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.caption).foregroundStyle(ready ? .green : .orange)
                    Text(LocalizedStringKey(name)).font(.caption)
                    Spacer()
                    Text(ready ? "Hazır" : "Hazır değil").font(.caption.weight(.medium)).foregroundStyle(ready ? .green : .orange)
                }
            }
        }
    }
}

/// OBDeep's own centred confirmation dialog, used in place of the system action sheet (which appears awkwardly at the
/// top/bottom). A dimmed backdrop, an icon, title + message and a Cancel / destructive button row, styled with the app
/// palette. Tapping the backdrop or Cancel dismisses it.
/// What `MainView` shows over everything as a `ConfirmDialog` (see `Session.dialog`).
struct AppDialog: Identifiable {
    let id = UUID()
    var icon = "exclamationmark.triangle.fill"
    let title: String
    let message: String
    let confirmTitle: String
    var confirmColor: Color = .red
    let onConfirm: () -> Void
}

struct ConfirmDialog: View {
    var icon: String = "exclamationmark.triangle.fill"
    let title: String
    let message: String
    let confirmTitle: String
    var confirmColor: Color = .red
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        ZStack {
            Color.black.opacity(scheme == .dark ? 0.45 : 0.16).ignoresSafeArea().onTapGesture { onCancel() }
            VStack(spacing: 0) {
                VStack(spacing: 11) {
                    ZStack {
                        Circle().fill(theme.red.opacity(0.14)).frame(width: 54, height: 54)
                        Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(theme.red)
                    }.padding(.top, 22)
                    Text(LocalizedStringKey(title)).font(.headline).foregroundStyle(theme.text)
                        .multilineTextAlignment(.center)
                    Text(LocalizedStringKey(message)).font(.subheadline).foregroundStyle(theme.muted)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 22).padding(.bottom, 18)
                Divider()
                HStack(spacing: 0) {
                    Button(action: onCancel) {
                        Text("Vazgeç").font(.body.weight(.semibold)).foregroundStyle(theme.text)
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    Divider().frame(height: 52)
                    Button(action: onConfirm) {
                        Text(LocalizedStringKey(confirmTitle)).font(.body.weight(.bold)).foregroundStyle(confirmColor)
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                }
            }
            .frame(maxWidth: 330)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.12), radius: scheme == .dark ? 24 : 18, y: 8)
            .padding(32)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
    }
}
