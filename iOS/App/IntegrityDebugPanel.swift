#if DEBUG
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Debug-only entry point. The collector is read-only and deliberately does not feed any production gate.
struct IntegrityDebugLauncher: View {
    @Environment(\.colorScheme) private var scheme
    @State private var presented = false

    var body: some View {
        let theme = Palette(night: scheme == .dark)
        Button { presented = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg.rectangle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.violet)
                    .frame(width: 42, height: 42)
                    .background(theme.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Integrity Debug Panel").font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                    Text("Executable region ve provenance teşhisi").font(.caption).foregroundStyle(theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
            }
            .padding(14)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(theme.border, lineWidth: 0.8))
        }
        .buttonStyle(PressScale())
        .sheet(isPresented: $presented) { IntegrityDebugPanel() }
        .accessibilityHint(Text("Yalnızca debug build teşhis ekranını açar"))
    }
}

struct IntegrityDebugPanel: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var snapshot: IntegrityGuard.DebugSnapshot?
    @State private var selectedRegion: IntegrityGuard.DebugRegion?
    @State private var loading = false
    @State private var copied = false

    private var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let snapshot {
                        summary(snapshot)
                        suspicious(snapshot)
                        executableRegions(snapshot)
                        loadedImages(snapshot)
                    } else if loading {
                        ProgressView("Memory haritası okunuyor…").frame(maxWidth: .infinity).padding(.vertical, 48)
                    } else {
                        Text("Tanı verisini yüklemek için Yenile’ye dokun.")
                            .font(.subheadline).foregroundStyle(theme.muted)
                            .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 44)
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Integrity Debug")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Kapat") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { refresh() } label: {
                        Image(systemName: loading ? "hourglass" : "arrow.clockwise")
                    }
                    .disabled(loading)
                    .accessibilityLabel(Text("Yenile"))
                }
            }
            .sheet(item: $selectedRegion) { region in
                IntegrityDebugRegionDetail(region: region)
            }
        }
        .task { if snapshot == nil { refresh() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "ladybug.fill")
                    .font(.title2.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .background(LinearGradient(colors: [theme.accent, theme.violet], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Yalnızca teşhis").font(.headline).foregroundStyle(theme.text)
                    Text("Bu panel hiçbir allowlist, severity veya write-gate kararını değiştirmez.")
                        .font(.caption).foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button { refresh() } label: {
                    Label("Yenile", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                Button { copyDiagnostic() } label: {
                    Label(copied ? "Kopyalandı" : "Tanıyı kopyala", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: 44)
                }
                .buttonStyle(.bordered)
                .disabled(snapshot == nil || loading)
            }
        }
        .padding(16)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(theme.border, lineWidth: 0.8))
    }

    private func summary(_ snapshot: IntegrityGuard.DebugSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("Cihaz ve imza")
            keyValue("Model", snapshot.deviceModel)
            keyValue("iOS", snapshot.operatingSystem)
            keyValue("Uygulama", "\(snapshot.appVersion) (\(snapshot.build))")
            ForEach(snapshot.signing.lines, id: \.self) { line in
                Text(verbatim: line).font(.caption.monospaced()).foregroundStyle(theme.muted).textSelection(.enabled)
            }
            Divider()
            sectionTitle("Detector reason")
            ForEach(snapshot.detectorReasons, id: \.self) { reason in
                Text(verbatim: reason).font(.caption.monospaced()).foregroundStyle(theme.text).textSelection(.enabled)
            }
        }
        .panel(18)
    }

    private func suspicious(_ snapshot: IntegrityGuard.DebugSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Şüpheli executable region’lar", color: theme.red)
            if snapshot.suspiciousRegions.isEmpty {
                Text("Bu snapshot’ta writable veya backing path’siz executable region bulunmadı.")
                    .font(.caption).foregroundStyle(theme.muted)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(snapshot.suspiciousRegions) { regionRow($0, highlighted: true) }
                }
            }
        }
        .panel(18)
    }

    private func executableRegions(_ snapshot: IntegrityGuard.DebugSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Tüm executable region’lar", color: theme.accent)
            Text("ADDRESS | SIZE | R/W/X | PATH | DYLD IMAGE | TRUST | REASON")
                .font(.caption2.monospaced()).foregroundStyle(theme.muted)
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(snapshot.regions) { regionRow($0, highlighted: false) }
            }
        }
        .panel(18)
    }

    private func regionRow(_ region: IntegrityGuard.DebugRegion, highlighted: Bool) -> some View {
        Button { selectedRegion = region } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: "\(region.addressText) | \(region.sizeText) | \(region.protectionText)")
                        .font(.caption.monospaced().weight(.semibold)).foregroundStyle(highlighted ? theme.red : theme.text)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(theme.muted)
                }
                Text(verbatim: "\(region.backingPath) | \(region.dyldImage) | \(region.trust)")
                    .font(.caption2.monospaced()).foregroundStyle(theme.muted).lineLimit(2)
                Text(verbatim: region.reason).font(.caption2).foregroundStyle(highlighted ? theme.red : theme.muted).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background((highlighted ? theme.red : theme.raised).opacity(highlighted ? 0.08 : 0.55), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder((highlighted ? theme.red : theme.border).opacity(0.45), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
    }

    private func loadedImages(_ snapshot: IntegrityGuard.DebugSnapshot) -> some View {
        DisclosureGroup {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(snapshot.images) { image in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: image.path).font(.caption.monospaced()).foregroundStyle(theme.text).textSelection(.enabled)
                        Text(verbatim: "header=0x\(String(image.header, radix: 16)) slide=\(image.slide) range=\(image.range) trust=\(image.trust) backing=\(image.backingPath)")
                            .font(.caption2.monospaced()).foregroundStyle(theme.muted).textSelection(.enabled)
                        Text(verbatim: image.manifestSummary)
                            .font(.caption2.monospaced()).foregroundStyle(theme.text).textSelection(.enabled)
                        Text(verbatim: "reason=\(image.reason)")
                            .font(.caption2).foregroundStyle(theme.muted).textSelection(.enabled)
                    }
                    .padding(9)
                    .background(theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }
            .padding(.top, 8)
        } label: {
            sectionTitle("Loaded dyld images (\(snapshot.images.count))", color: theme.violet)
        }
        .panel(18)
    }

    private func sectionTitle(_ title: String, color: Color? = nil) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(color ?? theme.accent).frame(width: 4, height: 16)
            Text(verbatim: title).font(.headline).foregroundStyle(theme.text)
        }
    }

    private func keyValue(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: key).font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
            Spacer(minLength: 8)
            Text(verbatim: value).font(.caption.monospaced()).foregroundStyle(theme.text).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private func refresh() {
        guard !loading else { return }
        loading = true
        copied = false
        Task {
            let value = await Task.detached(priority: .userInitiated) { IntegrityGuard.debugSnapshot() }.value
            snapshot = value
            loading = false
        }
    }

    private func copyDiagnostic() {
        guard let snapshot else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = snapshot.fullDiagnostic
        #endif
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}

private struct IntegrityDebugRegionDetail: View {
    let region: IntegrityGuard.DebugRegion
    @Environment(\.colorScheme) private var scheme
    private var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    detail("Range", "0x\(String(region.start, radix: 16))-0x\(String(region.end, radix: 16)) (size \(region.size))")
                    detail("Protection", "current=\(region.protection) \(region.protectionText), max=\(region.maxProtection) \(region.maxProtectionText)")
                    detail("Flags", "readable=\(region.readable), writable=\(region.writable), executable=\(region.executable)")
                    detail("VM metadata", "user_tag=\(region.userTag), share_mode=\(region.shareMode), inheritance=\(region.inheritance), depth=\(region.depth), submap=\(region.isSubmap)")
                    detail("proc_regionfilename", region.backingPath)
                    detail("dyld image", "\(region.dyldImage) · header=\(region.dyldHeader) · range=\(region.dyldRange)")
                    detail("provenance", region.trust)
                    detail("reason", region.reason)
                    Text("dladdr samples").font(.headline).foregroundStyle(theme.text).padding(.top, 6)
                    ForEach(region.dladdr, id: \.address) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            detail("address", "0x\(String(item.address, radix: 16)) resolved=\(item.resolved ? "true" : "false")")
                            detail("dli_fname", item.file)
                            detail("dli_fbase", item.base)
                            detail("dli_sname", item.symbol)
                            detail("dli_saddr", item.symbolAddress)
                        }
                        .padding(11)
                        .background(theme.raised.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(16)
            }
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("Region details")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func detail(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: key).font(.caption.weight(.semibold)).foregroundStyle(theme.muted)
            Text(verbatim: value).font(.caption.monospaced()).foregroundStyle(theme.text).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(theme.border, lineWidth: 0.7))
    }
}
#endif
