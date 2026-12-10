import SwiftUI

/// Settings → "Kod yedekleri": every pre-write coding backup kept on this device, newest first. Each can be
/// restored to the car (when connected and ready) or deleted. Backups live only in the keychain on this device.
/// Restoring one re-sends the old value through the same guarded write path the per-module screen uses, after an
/// explicit confirmation. A backup is NEVER removed by restoring — only when the user deletes it, with confirmation —
/// so a backup (especially one that belongs to another car) can never be lost by a tap.
struct CodingBackupsView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    @Environment(\.colorScheme) private var scheme
    @State private var backups: [CodingBackupEntry] = []
    @State private var snapshots: [ModuleSnapshot] = []
    @State private var tab = 0
    @State private var busy: String?
    @State private var message: String?
    @State private var pendingRestore: CodingBackupEntry?
    @State private var pendingDelete: CodingBackupEntry?
    @State private var journal: CodingJournal?
    @State private var dropJournal = false

    private var theme: Palette { Palette(night: scheme == .dark) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Picker("", selection: $tab) {
                    Text(String(format: String(localized: "Kod yedekleri (%lld)"), backups.count)).tag(0)
                    Text(String(format: String(localized: "Modül yedekleri (%lld)"), snapshots.count)).tag(1)
                }
                .pickerStyle(.segmented)
                if let journal { journalCard(journal) }
                if let message {
                    Label(message, systemImage: "info.circle.fill").font(.footnote).foregroundStyle(theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if tab == 0 { codeList } else { snapshotList }
            }
            .padding(16)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Yedekler")
        .onAppear { reload() }
        .overlay {
            if let backup = pendingRestore {
                ConfirmDialog(
                    icon: "arrow.uturn.backward.circle.fill",
                    title: "Yedek geri yüklensin mi?",
                    message: restoreMessage(backup),
                    confirmTitle: "Geri yükle",
                    confirmColor: carMismatch(backup) ? .red : .blue,
                    onConfirm: { let b = backup; pendingRestore = nil; Task { await restore(b) } },
                    onCancel: { pendingRestore = nil })
            } else if let backup = pendingDelete {
                ConfirmDialog(
                    icon: "trash",
                    title: "Yedek silinsin mi?",
                    message: "\(backup.featureName) — \(ModuleName(backup.moduleName).title). " + String(localized: "Bu yedek cihazdan kalıcı olarak silinir, geri alınamaz."),
                    confirmTitle: "Sil",
                    onConfirm: { let b = backup; pendingDelete = nil; remove(b) },
                    onCancel: { pendingDelete = nil })
            }
        }
        .animation(.easeInOut(duration: 0.2), value: pendingRestore?.id)
        .animation(.easeInOut(duration: 0.2), value: pendingDelete?.id)
    }

    private func reload() {
        backups = CodingBackupStore.all()
        snapshots = ModuleSnapshotStore.all()
        journal = CodingJournalStore.load()
    }

    /// An unfinished multi-block write (the app stopped halfway): offer to put the written blocks back.
    private func journalCard(_ journal: CodingJournal) -> some View {
        card {
            Label("Yarım kalan yazma", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.bold)).foregroundStyle(theme.amber)
            Text(verbatim: "\(journal.feature) · \(ModuleName(journal.moduleName).title)").font(.subheadline.weight(.semibold))
            Text(String(format: String(localized: "%lld blok yazılırken işlem yarıda kaldı. Araç hazırken geri al; bloklar yazmadan önceki haline döner."), journal.blocks.count))
                .font(.caption).foregroundStyle(theme.muted)
            infoRow("clock.fill", journal.date.formatted(date: .long, time: .shortened))
            if !journal.vin.isEmpty { infoRow("number", journal.vin, mono: true) }
            HStack(spacing: 10) {
                Button {
                    Task {
                        busy = "journal"; message = nil
                        defer { busy = nil }
                        do {
                            let ok = try await app.recoverJournal(journal)
                            message = ok ? String(localized: "Yarım kalan yazma geri alındı.") : String(localized: "Bazı bloklar geri alınamadı; tekrar dene.")
                        } catch { message = error.localizedDescription }
                        reload()
                    }
                } label: {
                    Label("Geri al", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8).background(theme.amber, in: Capsule())
                }
                .disabled(busy != nil || !app.connected)
                if busy == "journal" { ProgressView().controlSize(.small) }
                Spacer()
                Button("Kaydı sil", role: .destructive) { dropJournal = true }
                    .font(.footnote.weight(.semibold)).disabled(busy != nil)
            }
            .buttonStyle(.borderless)
        }
        .confirmationDialog("Yarım yazma kaydı silinsin mi?", isPresented: $dropJournal, titleVisibility: .visible) {
            Button("Sil", role: .destructive) { CodingJournalStore.clear(); reload() }
        } message: {
            Text("Bloklar araçta olduğu gibi kalır; bu kayıt olmadan uygulama onları geri alamaz.")
        }
    }

    /// The car of a backup: what was stored with it, else the garage car with that VIN.
    private func carLine(vin: String, stored: String?, platform: String?) -> (car: String?, platform: String?) {
        let garage = app.garage.vehicles.first { ($0.vin ?? "").uppercased() == vin.uppercased() && !vin.isEmpty }
        let fallback = CodingBackupEntry.describe(garage)
        return (stored ?? fallback.vehicle, platform ?? fallback.platform)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(theme.border.opacity(0.6), lineWidth: 0.5))
    }

    private func infoRow(_ symbol: String, _ text: String, mono: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.caption2.weight(.semibold)).foregroundStyle(theme.muted).frame(width: 14)
            Text(verbatim: text).font(mono ? .caption.monospaced() : .caption).foregroundStyle(theme.muted).lineLimit(1)
        }
    }

    @ViewBuilder private var codeList: some View {
        if backups.isEmpty {
            card {
                Text("Henüz kod yedeği yok. Bir kodu değiştirdiğinizde, değişiklikten önceki değer otomatik olarak burada saklanır; istediğin zaman geri yükleyebilirsin.")
                    .font(.callout).foregroundStyle(theme.muted)
            }
        } else {
            Text("Yedekler yalnızca bu cihazda saklanır. Geri yüklemek için araca bağlı ve kodlamaya hazır olman gerekir. Geri yükleme yedeği silmez — yedek, sen 'Sil'e dokunana kadar korunur.")
                .font(.caption).foregroundStyle(theme.muted)
            ForEach(backups) { backup in codeCard(backup) }
        }
    }

    private func codeCard(_ backup: CodingBackupEntry) -> some View {
        let plain = ModuleName(backup.moduleName)
        let car = carLine(vin: backup.vin, stored: backup.vehicle, platform: backup.platform)
        return card {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: plain.system.symbol, color: plain.system.color(theme), size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: backup.featureName).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                    Text(verbatim: "\(plain.title) · \(backup.moduleName.replacingOccurrences(of: "_", with: " "))")
                        .font(.caption).foregroundStyle(theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if carMismatch(backup) {
                Label("Başka araca ait yedek", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.semibold)).foregroundStyle(theme.amber)
            }
            if let state = backup.stateLabel {
                Text(verbatim: String(format: String(localized: "Yedeklenen durum: %@"), state))
                    .font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(theme.accent.opacity(0.1), in: Capsule())
            }
            VStack(alignment: .leading, spacing: 4) {
                if let vehicle = car.car { infoRow("car.fill", vehicle) }
                if let platform = car.platform { infoRow("square.stack.3d.up.fill", String(format: String(localized: "Platform: %@"), platform)) }
                if !backup.vin.isEmpty { infoRow("number", backup.vin, mono: true) }
                infoRow("clock.fill", backup.date.formatted(date: .long, time: .shortened))
            }
            HStack(spacing: 10) {
                Button { pendingRestore = backup } label: {
                    Label("Geri yükle", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8).background(theme.accent, in: Capsule())
                }
                .disabled(busy != nil)
                if busy == backup.id {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button(role: .destructive) { pendingDelete = backup } label: {
                    Image(systemName: "trash").font(.footnote.weight(.semibold)).foregroundStyle(theme.red)
                        .frame(width: 34, height: 34).background(theme.red.opacity(0.1), in: Circle())
                }
                .disabled(busy != nil)
                .accessibilityLabel(Text("Sil"))
            }
            .buttonStyle(.borderless)
            .padding(.top, 2)
        }
    }

    @ViewBuilder private var snapshotList: some View {
        if snapshots.isEmpty {
            card {
                Text("Henüz tam modül yedeği yok. Bir modülün sayfasındaki \"Tam modül yedeği\" ile alabilirsin.")
                    .font(.callout).foregroundStyle(theme.muted)
            }
        } else {
            ForEach(snapshots) { snapshot in
                NavigationLink {
                    ModuleSnapshotView(app: app, account: account, module: snapshotModule(snapshot),
                                       list: ModuleBackupList(dids: snapshot.blocks.keys.sorted(), restorable: snapshot.restorable ?? false),
                                       snapshot: snapshot, onChange: { reload() })
                } label: { snapshotCard(snapshot) }
                .buttonStyle(.plain)
            }
        }
    }

    private func snapshotModule(_ snapshot: ModuleSnapshot) -> CodingModule {
        CodingModule(id: snapshot.moduleID, name: snapshot.moduleName, address: snapshot.address, response: snapshot.response,
                     features: 0, categories: [:], writable: snapshot.restorable ?? false, login: snapshot.login)
    }

    private func snapshotCard(_ snapshot: ModuleSnapshot) -> some View {
        let plain = ModuleName(snapshot.moduleName)
        let car = carLine(vin: snapshot.vin, stored: snapshot.vehicle, platform: snapshot.platform)
        let other = !snapshot.vin.isEmpty && !app.codingVIN.isEmpty && snapshot.vin.uppercased() != app.codingVIN.uppercased()
        return card {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: "externaldrive.fill", color: plain.system.color(theme), size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: plain.title).font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                    Text(verbatim: snapshot.moduleName.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(theme.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(theme.muted)
            }
            HStack(spacing: 6) {
                Text(verbatim: blockSummary(snapshot)).font(.caption2.weight(.semibold)).foregroundStyle(theme.accent)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(theme.accent.opacity(0.1), in: Capsule())
                if snapshot.first {
                    Text("İlk yedek").font(.caption2.weight(.bold)).foregroundStyle(theme.green)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(theme.green.opacity(0.12), in: Capsule())
                }
                if snapshot.beforeRestore {
                    Text("Geri yükleme öncesi").font(.caption2.weight(.bold)).foregroundStyle(theme.amber)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(theme.amber.opacity(0.12), in: Capsule())
                }
            }
            if other {
                Label("Başka araca ait yedek", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.semibold)).foregroundStyle(theme.amber)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let vehicle = car.car { infoRow("car.fill", vehicle) }
                if let platform = car.platform { infoRow("square.stack.3d.up.fill", String(format: String(localized: "Platform: %@"), platform)) }
                if !snapshot.vin.isEmpty { infoRow("number", snapshot.vin, mono: true) }
                infoRow("clock.fill", snapshot.date.formatted(date: .long, time: .shortened))
            }
        }
    }

    /// The backup was taken on a different car than the one selected now (different VIN).
    private func carMismatch(_ b: CodingBackupEntry) -> Bool {
        let current = app.codingVIN.uppercased()
        return !b.vin.isEmpty && !current.isEmpty && b.vin.uppercased() != current
    }

    private func restoreMessage(_ b: CodingBackupEntry) -> String {
        var m = "\(b.featureName) — \(b.moduleName)."
        if let s = b.stateLabel { m += " Yedeklenen durum: \(s)." }
        if carMismatch(b) {
            m += "\n\n⚠️ Bu yedek BAŞKA bir araca ait (VIN farklı). Bağlı araca yazılmaz; işlem reddedilir ve yedek korunur."
        } else {
            m += " Eski değer araca geri yazılacak. Yedek işlemden sonra da korunur."
        }
        return m
    }

    private func restore(_ backup: CodingBackupEntry) async {
        busy = backup.id; message = nil
        defer { busy = nil }
        do {
            _ = try await app.restoreCodingBackup(backup)
            // The backup is kept even after a successful restore, so it can never be lost by restoring; the user
            // removes it explicitly with "Sil".
            backups = CodingBackupStore.all()
            message = "\(backup.featureName): eski değere dönüldü. Yedek korundu."
        } catch {
            backups = CodingBackupStore.all()
            message = "\(backup.featureName): geri yüklenemedi, yedek korundu — \(error.localizedDescription)"
        }
    }

    private func remove(_ backup: CodingBackupEntry) {
        CodingBackupStore.remove(id: backup.id)
        backups = CodingBackupStore.all()
        message = "\(backup.featureName): " + String(localized: "yedek silindi.")
    }
}
