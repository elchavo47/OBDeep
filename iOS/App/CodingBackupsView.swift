import SwiftUI

/// Settings → "Kod yedekleri": every pre-write coding backup kept on this device, newest first. Each can be
/// restored to the car (when connected and ready) or deleted. Backups live only in the keychain on this device.
/// Restoring one re-sends the old value through the same guarded write path the per-module screen uses, after an
/// explicit confirmation. A backup is NEVER removed by restoring — only when the user deletes it, with confirmation —
/// so a backup (especially one that belongs to another car) can never be lost by a tap.
struct CodingBackupsView: View {
    @ObservedObject var app: Session
    @State private var backups: [CodingBackupEntry] = []
    @State private var busy: String?
    @State private var message: String?
    @State private var pendingRestore: CodingBackupEntry?
    @State private var pendingDelete: CodingBackupEntry?

    var body: some View {
        List {
            Section {
                if backups.isEmpty {
                    Text("Henüz kod yedeği yok. Bir kodu değiştirdiğinizde, değişiklikten önceki değer otomatik olarak burada saklanır; istediğin zaman geri yükleyebilirsin.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Yedekler yalnızca bu cihazda saklanır. Geri yüklemek için araca bağlı ve kodlamaya hazır olman gerekir. Geri yükleme yedeği silmez — yedek, sen 'Sil'e dokunana kadar korunur.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(backups) { backup in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: backup.featureName).font(.subheadline.weight(.semibold))
                    Text(verbatim: backup.moduleName).font(.caption).foregroundStyle(.secondary)
                    if carMismatch(backup) {
                        Label("Başka araca ait yedek", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                    }
                    if let state = backup.stateLabel {
                        Text(verbatim: "Yedeklenen durum: \(state)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(backup.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Button { pendingRestore = backup } label: {
                            Label("Geri yükle", systemImage: "arrow.uturn.backward.circle.fill")
                        }
                        .disabled(busy != nil)
                        Spacer()
                        Button(role: .destructive) { pendingDelete = backup } label: {
                            Label("Sil", systemImage: "trash")
                        }
                        .disabled(busy != nil)
                    }
                    // Borderless: in a List row, bordered/plain buttons share the row's tap, so one tap fired BOTH
                    // (restore dialog first, then delete after cancelling). Borderless keeps each tap to its button.
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium)).padding(.top, 3)
                    if busy == backup.id {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Geri yükleniyor…").font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .navigationTitle("Kod yedekleri")
        .onAppear { backups = CodingBackupStore.all() }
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
                    message: "\(backup.featureName) — \(backup.moduleName). Bu yedek cihazdan kalıcı olarak silinir, geri alınamaz.",
                    confirmTitle: "Sil",
                    onConfirm: { let b = backup; pendingDelete = nil; remove(b) },
                    onCancel: { pendingDelete = nil })
            }
        }
        .animation(.easeInOut(duration: 0.2), value: pendingRestore?.id)
        .animation(.easeInOut(duration: 0.2), value: pendingDelete?.id)
    }

    /// The backup was taken on a different car than the one selected now (different VIN).
    private func carMismatch(_ b: CodingBackupEntry) -> Bool {
        let current = (app.vehicle?.vin ?? "").uppercased()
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
        message = "\(backup.featureName): yedek silindi."
    }
}
