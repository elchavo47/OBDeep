import SwiftUI

/// Light channel ("Leuchte") editor of an MQB central electronics module: the 35 output channels of the BCM, each with
/// its load type, light functions A–H, brightness values and raw control bytes. Every field is written through the
/// normal coding sheet (backup, server-computed write, re-read verification, rollback).
struct LeuchteEditorView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let catalog: LeuchteCatalog
    @State private var query = ""

    private struct ChannelGroup: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let range: ClosedRange<Int>
    }

    private let groups = [
        ChannelGroup(id: "front", title: "Ön aydınlatma", range: 0...17),
        ChannelGroup(id: "rear", title: "Arka aydınlatma", range: 18...29),
        ChannelGroup(id: "interior", title: "İç aydınlatma", range: 30...34),
    ]

    private func matches(_ channel: LeuchteCatalog.Channel) -> Bool {
        query.isEmpty || channel.name.localizedCaseInsensitiveContains(query) || channel.hint.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        List {
            Section {
                Label {
                    Text("Her kanal bir çıkışı yönetir: lamba tipi, hangi durumda yanacağı (A–H fonksiyonları) ve parlaklığı. Değişiklikten önce yedek alınır, yazılan değer araçtan geri okunarak doğrulanır.")
                        .font(.caption).foregroundStyle(.secondary)
                } icon: { Image(systemName: "lightbulb.fill").foregroundStyle(.tint) }
                if !catalog.writable {
                    Label("Bu modül şu an yalnızca görüntülenebilir.", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(groups) { group in
                let channels = catalog.channels.filter { group.range.contains($0.index) && matches($0) }
                if !channels.isEmpty {
                    Section {
                        ForEach(channels) { channel in
                            NavigationLink {
                                LeuchteChannelView(app: app, account: account, module: module, catalog: catalog, channel: channel)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(verbatim: "\(channel.index)")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .frame(width: 28, height: 28)
                                        .background(Circle().fill(Color.accentColor.opacity(0.15)))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: channel.hint).font(.subheadline.weight(.semibold))
                                        Text(verbatim: channel.name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: { Text(group.title) }
                }
            }
        }
        .searchable(text: $query, prompt: "Kanal ara")
        .navigationTitle("Leuchte editörü")
        .toolbar(.visible, for: .navigationBar)
    }
}

/// One channel: reads its data block once, shows every field's current value, and opens the write sheet for a field.
struct LeuchteChannelView: View {
    @ObservedObject var app: Session
    @ObservedObject var account: CodingAccount
    let module: CodingModule
    let catalog: LeuchteCatalog
    let channel: LeuchteCatalog.Channel
    @State private var block: [UInt8] = []
    @State private var reading = false
    @State private var problem: String?
    @State private var editing: CodingFeature?

    private struct FieldGroup: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let keys: [String]
    }

    private let sections = [
        FieldGroup(id: "main", title: "Temel", keys: ["type", "fa", "fb", "dab"]),
        FieldGroup(id: "cd", title: "Fonksiyon C / D", keys: ["fc", "fd", "dcd"]),
        FieldGroup(id: "ef", title: "Fonksiyon E / F", keys: ["fe", "ff", "def"]),
        FieldGroup(id: "gh", title: "Fonksiyon G / H", keys: ["fg", "fh", "dgh"]),
        FieldGroup(id: "raw", title: "Gelişmiş (ham baytlar)", keys: ["cab", "rcd", "ref", "rgh"]),
    ]

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: channel.hint).font(.title3.weight(.semibold))
                    Text(verbatim: "\(channel.name) · DID \(channel.did)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                if reading {
                    HStack(spacing: 10) { ProgressView(); Text("Kanal araçtan okunuyor…").font(.subheadline).foregroundStyle(.secondary) }
                } else if let problem {
                    Text(verbatim: problem).font(.caption).foregroundStyle(.orange)
                    Button("Tekrar oku") { Task { await read() } }
                } else if block.isEmpty {
                    Text("Araca bağlanınca kanalın mevcut ayarları burada görünür.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(sections) { section in
                let fields = section.keys.compactMap { key in catalog.fields.first(where: { $0.key == key }) }
                if !fields.isEmpty {
                    Section {
                        ForEach(fields) { field in
                            Button { editing = catalog.feature(channel: channel, field: field) } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: field.label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        Text(verbatim: block.isEmpty ? "—" : catalog.valueText(field, in: block))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: catalog.writable ? "slider.horizontal.3" : "eye").foregroundStyle(.tint)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    } header: { Text(section.title) } footer: {
                        if section.id == "raw" {
                            Text("Işık kontrolü ve karartma yönü baytları ham değer olarak yazılır. Ne yaptığından emin değilsen değiştirme.")
                        }
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: "Leuchte \(channel.index)"))
        .toolbar(.visible, for: .navigationBar)
        .refreshable { await read() }
        .task { if block.isEmpty { await read() } }
        .sheet(item: $editing, onDismiss: { Task { await read() } }) { feature in
            FeatureWriteSheet(app: app, account: account, module: module, feature: feature)
        }
    }

    private func read() async {
        guard app.connected, !reading else { return }
        reading = true
        problem = nil
        defer { reading = false }
        do {
            block = try await app.codingRead(module: module, read: "22 \(channel.did.prefix(2)) \(channel.did.suffix(2))", did: channel.did)
        } catch {
            problem = error.localizedDescription
        }
    }
}
