import SwiftUI

struct DiagnosticsScreen: View {
    @ObservedObject var app: Session
    @State private var confirm = false
    @State private var selectedReport: Report?
    @State private var moduleToClear: Session.ModuleScanResult?
    /// Show stored-but-not-active ("archive") codes in the module scan. On by default, like a full report.
    @AppStorage("obdeep.dtc.showInactive") private var showInactive = true
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Arıza teşhisi").font(.largeTitle.bold())
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Label("OBD-II taraması", systemImage: "waveform.path.ecg").font(.headline)
                    Spacer()
                    if let mil = app.report?.mil {
                        Text(mil ? "MIL açık" : "MIL kapalı").font(.caption.bold()).foregroundStyle(mil ? Color.orange : Color.secondary)
                    }
                }
                if let title = app.scanTitle {
                    Text(LocalizedStringKey(title)).font(.subheadline.bold())
                    ProgressView(value: Double(app.stage), total: 4)
                    Text("Tamamlanan adım \(app.stage)/4").font(.caption).foregroundStyle(.secondary)
                    Button("Taramayı durdur") { app.cancelDiagnostics() }
                } else {
                    Text(app.connected ? "Kayıtlı, bekleyen ve kalıcı hata kodlarını tara."
                         : (app.demo ? "Demo modu: örnek arıza kodları simüle edilir." : "Taramaya başlamak için adaptöre bağlan."))
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button("Taramayı başlat") { app.feedback(); app.diagnosticScan() }.buttonStyle(.borderedProminent)
                        Button("Kodları sil", role: .destructive) { confirm = true }.buttonStyle(.bordered)
                    }.disabled(!(app.connected || app.demo) || app.working)
                }
            }.panel()
            moduleScanPanel
            if let report = app.report { ReportView(report: report, previous: previousReport(for: report), brand: app.vehicle?.brand ?? "") }
            if !app.history.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Tarama geçmişi").font(.headline)
                    ForEach(app.history) { item in
                        Button {
                            selectedReport = item
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(LocalizedStringKey(item.label)).fontWeight(.medium)
                                    Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                }
                                Spacer()
                                if item.hasResponse && item.unavailable.isEmpty {
                                    Text("\(item.codes.count) kod").foregroundStyle(.secondary)
                                } else {
                                    Text(item.hasResponse ? "Kısmi tarama" : "Yanıt yok").foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right").font(.caption)
                            }.font(.subheadline)
                        }
                    }
                }.panel()
            }
        }
        .overlay {
            if confirm {
                ConfirmDialog(icon: "trash",
                              title: "Arıza bilgileri silinsin mi?",
                              message: "Araç durmalı ve motor kapalı, kontak açık olmalı. Freeze Frame ve emisyon hazırlık bilgileri sıfırlanabilir. Fiziksel arıza onarılmaz. Kalıcı DTC’ler kalabilir.",
                              confirmTitle: "Sil ve tekrar tara",
                              onConfirm: { confirm = false; app.feedback(); app.diagnosticScan(clear: true) },
                              onCancel: { confirm = false })
            } else if let target = moduleToClear {
                ConfirmDialog(icon: "trash",
                              title: "Bu modüldeki hata kodları silinsin mi?",
                              message: "Silme, modülün arıza hafızasını temizler. Arızanın kök nedeni hâlâ varsa kod kısa süre sonra tekrar gelebilir. Araç dursun, kontak açık olsun.",
                              confirmTitle: "Hataları sil",
                              onConfirm: { app.feedback(); app.clearModuleFaults(target.module); moduleToClear = nil },
                              onCancel: { moduleToClear = nil })
            }
        }
        .animation(.easeInOut(duration: 0.2), value: confirm)
        .animation(.easeInOut(duration: 0.2), value: moduleToClear != nil)
        .sheet(item: $selectedReport) { report in
            NavigationStack {
                ScrollView { ReportView(report: report, previous: previousReport(for: report), brand: app.vehicle?.brand ?? "").padding() }.navigationTitle("Tarama sonucu")
            }
        }
    }

    /// Every control module of the make asked for its own trouble codes (ABS, climate, body, …).
    private var moduleScanPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Tüm modüller", systemImage: "square.stack.3d.up.fill").font(.headline)
            if let progress = app.moduleProgress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                HStack {
                    Text(verbatim: "\(progress.done)/\(progress.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if !progress.name.isEmpty { Text(LocalizedStringKey(progress.name)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                    Button("Taramayı durdur") { app.cancelDiagnostics() }.font(.caption)
                }
            } else {
                Text("Motor, ABS, klima, merkezi elektronik ve diğer bütün modüllerin hata kodlarını tek tek okur.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Modülleri tara") { app.feedback(); app.scanModules() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!app.connected || app.working)
            }
            Toggle(isOn: $showInactive) {
                Text("Etkin olmayan (arşiv) hataları göster").font(.subheadline)
            }
            if !app.moduleResults.isEmpty {
                let faulty = app.moduleResults.filter { !visible($0.codes ?? []).isEmpty }
                let unreadable = app.moduleResults.filter { $0.codes == nil }.count
                let clean = app.moduleResults.count - faulty.count - unreadable
                HStack(spacing: 8) {
                    Image(systemName: faulty.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(faulty.isEmpty ? .green : .orange)
                    Text(faulty.isEmpty ? "\(app.moduleResults.count) modül tarandı · tümü temiz"
                                        : "\(faulty.count) modülde arıza · \(app.moduleResults.count) modül tarandı")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                ForEach(faulty) { faultyModuleCard($0) }
                if clean > 0 { scanSummaryLine("checkmark.circle.fill", .green, "\(clean) modül temiz") }
                if unreadable > 0 { scanSummaryLine("minus.circle", .gray, "\(unreadable) modül yanıt vermedi") }
                if let text = moduleScanText {
                    ShareLink(item: text) { Label("Sonucu paylaş", systemImage: "square.and.arrow.up").font(.subheadline) }
                        .padding(.top, 2)
                }
                if !app.moduleScanLog.isEmpty {
                    ShareLink(item: app.moduleScanLog) { Label("Ham tarama günlüğünü paylaş", systemImage: "doc.text.magnifyingglass").font(.subheadline) }
                }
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

    /// One faulty module as a compact card: the module, a fault count and its codes with a colored status dot each.
    private func faultyModuleCard(_ result: Session.ModuleScanResult) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(verbatim: result.module.code).font(.caption2.monospaced().weight(.bold))
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Color.orange.opacity(0.15), in: Capsule()).foregroundStyle(.orange)
                Group {
                    if result.module.localized { Text(LocalizedStringKey(result.module.name)) } else { Text(verbatim: result.module.name) }
                }.font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("\(visible(result.codes ?? []).count)").font(.caption.weight(.bold)).foregroundStyle(.orange)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Color.orange.opacity(0.15), in: Capsule())
            }
            ForEach(visible(result.codes ?? []), id: \.code) { code in
                DTCRow(code: code, color: dtcColor(code), label: dtcLabel(code), brand: app.vehicle?.brand ?? "")
            }
            Button(role: .destructive) { moduleToClear = result } label: {
                Label("Hataları sil", systemImage: "trash").font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .tint(.orange)
            .disabled(!app.connected || app.working)
            .padding(.top, 3)
        }
        .padding(11)
        .background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.18), lineWidth: 1))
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
