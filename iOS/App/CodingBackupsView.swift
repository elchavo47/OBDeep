import SwiftUI

/// Settings → "Kod yedekleri": every pre-write coding backup kept on this device, newest first. Each can be
/// restored to the car (when connected and ready) or deleted. Backups live only in the keychain on this device;
/// restoring one re-sends the old value through the same guarded write path the per-module screen uses.
struct CodingBackupsView: View {
    @ObservedObject var app: Session
    @State private var backups: [CodingBackupEntry] = []
    @State private var busy: String?
    @State private var message: String?

    var body: some View {
        List {
            Section {
                if backups.isEmpty {
                    Text("Henüz kod yedeği yok. Bir kodu değiştirdiğinizde, değişiklikten önceki değer otomatik olarak burada saklanır; istediğin zaman geri yükleyebilirsin.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Yedekler yalnızca bu cihazda saklanır. Geri yüklemek için araca bağlı ve kodlamaya hazır olman gerekir.")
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
                    if let state = backup.stateLabel {
                        Text(verbatim: "Yedeklenen durum: \(state)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(backup.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Button { Task { await restore(backup) } } label: {
                            Label("Geri yükle", systemImage: "arrow.uturn.backward.circle.fill")
                        }
                        .disabled(busy != nil)
                        Spacer()
                        Button(role: .destructive) { remove(backup) } label: {
                            Label("Sil", systemImage: "trash")
                        }
                        .disabled(busy != nil)
                    }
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
    }

    private func restore(_ backup: CodingBackupEntry) async {
        busy = backup.id; message = nil
        defer { busy = nil }
        do {
            _ = try await app.restoreCodingBackup(backup)
            // Only a verified restore removes the backup. Everything above throws before touching it, so the entry is
            // dropped here and nowhere else.
            CodingBackupStore.remove(id: backup.id)
            backups = CodingBackupStore.all()
            message = "\(backup.featureName): eski değere dönüldü, yedek kaldırıldı."
        } catch {
            // Not connected, car not ready, or a read-back mismatch: keep the backup so it can be retried. It is never
            // lost on a failed restore.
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
