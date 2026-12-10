import Foundation
import SwiftUI
import UIKit

struct Measurement: Identifiable {
    let id = UUID()
    let date = Date()
    let value: Double
}

@MainActor
final class Session: ObservableObject {
    @Published var garage: Garage { didSet { persist() } }
    @Published var samples: [Int: Measurement] = [:]
    @Published var series: [Int: [Measurement]] = [:]
    @Published var supported: Set<Int> = []
    /// True after a connection whose car did not report its fuel type (PID 51): the dashboard asks the user to pick it.
    @Published var fuelUnknown = false
    @Published var connected = false
    @Published var working = false
    @Published var adapterName = ""
    @Published var protocolID = ""
    @Published var lastLatency = 0
    @Published var stage = 0
    @Published var scanTitle: String?
    /// VAG module scan (UDS 19 02 on every known address): modules that answered, with their trouble codes.
    @Published var moduleResults: [ModuleScanResult] = []
    @Published var moduleProgress: (done: Int, total: Int, name: String)?
    @Published var moduleScanDate: Date?
    /// Raw adapter exchange of the last module scan (per module: filter setup and the 19 02 reply), shareable from the
    /// DTC screen so a code that looks wrong can be traced to the exact bytes the module sent.
    @Published var moduleScanLog = ""
    var saveError: Error?
    @Published var voltage: Double?
    /// When `voltage` was last read, so coding can reject a stale reading (fail-closed).
    @Published var voltageAt: Date?
    @Published var report: Report?
    @Published var message: String? = nil
    /// Why the last connection attempt failed (nil while connecting / connected). Kept apart from `message`, so the
    /// adapter screen can show it without touching other global notices.
    @Published var connectionError: String?
    /// A confirmation shown over the whole app window (not inside a scrolling screen, where it would sit mid-list).
    @Published var dialog: AppDialog?
    /// Simulated live data with no adapter. Never true together with `connected`.
    @Published var demo = false
    /// The adapter answers but the car does not (ignition off is the usual cause): the connection stays open and keeps
    /// probing until the car answers, instead of failing with "ECU veri döndürmedi".
    @Published var waitingForIgnition = false
    /// The VIN read from the car on this connection. Not stored in the garage unless the user saves it, but coding
    /// can use it so a recognised car does not have to be identified by hand again.
    @Published var sessionVIN: String?
    /// VIN for coding: the one saved on the active car, else the one read on this connection.
    var codingVIN: String { (vehicle?.vin).flatMap { $0.isEmpty ? nil : $0 } ?? sessionVIN ?? "" }
    /// A virtual ECU is answering instead of a real car. `connected` is true (the coding flow is gated on it), but
    /// this flag keeps the UI honest and lets `codingReadiness` skip the live speed/RPM/voltage preconditions.
    @Published var emulated = false
    var demoTask: Task<Void, Never>?
    /// Demo trouble codes, seeded on startDemo and cleared on exit. Never saved to real scan history.
    var demoCodes: [DiagnosticCode] = []
    let adapter = Adapter()
    /// Coding modules whose identification was already read on this connection, with part number and dataset.
    var identified = Set<Int>()
    var identities: [Int: (part: String?, dataset: String?)] = [:]
    let codingAccount = CodingAccount()
    let store: URL
    var poller: Task<Void, Never>?
    var codingActive = false // serialises codingSession so overlapping adapter commands don't throw busy
    var job: Task<Void, Never>?
    var epoch = UUID()
    var cancelScan = false
    var clearInProgress = false
    var target: Target?
    var foreground = true
    var didCheckLaunchConnection = false
    var isSTN = false // adapter answers STI → STN-based, can segment long ISO-TP writes in hardware (STPX)
    var stpxUnsupported = false // set when an adapter's firmware rejects STPX ("?"), so we stop trying it
    /// Set after the adapter returns a clear firmware error (ERRxx/BUFFER/?) for a long request. Retrying the
    /// same native path can leave another incomplete ISO-TP transfer in the ECU and make the manual fallback end
    /// in 7F 2E 24. Keep the capability result for this adapter connection and go straight to manual ISO-TP.
    var nativeLongWriteUnsupported = false
    var stiReply = "" // raw STI reply, kept for the coding log so the adapter type is visible in the field
    var p2StarMillis = 5000 // P2*_server_max from the extended-session (10 03) reply; how long to wait out a 0x78
    enum Target { case tcp(String, UInt16), ble(UUID, String), accessory(AccessoryChoice) }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let file = base.appendingPathComponent("OBDeep/garage.json")
        store = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Garage.self, from: data) {
            garage = saved
        } else {
            garage = Garage()
            if FileManager.default.fileExists(atPath: file.path) {
                message = "Araç profili dosyası okunamadı."
            }
        }
    }

    var vehicle: Vehicle? { garage.vehicles.first { $0.id == garage.active } }
    var historyKey: String { garage.active?.uuidString ?? "unassigned" }
    var history: [Report] { garage.reports[historyKey] ?? [] }

    func activate(_ id: UUID) {
        guard garage.active != id else { return }
        // The adapter link is a physical connection to the car, not tied to the chosen profile, so switching
        // profiles keeps it live. Only drop it when the brand changes, where the protocol/module context differs.
        let newBrand = garage.vehicles.first { $0.id == id }?.brand
        if (connected || working), let current = vehicle?.brand, !current.isEmpty, newBrand != current { disconnect() }
        garage.active = id
    }

    func saveVehicle(_ vehicle: Vehicle) {
        if let index = garage.vehicles.firstIndex(where: { $0.id == vehicle.id }) {
            let brandChanged = garage.vehicles[index].brand != vehicle.brand
            garage.vehicles[index] = vehicle
            // Editing the active profile keeps the live connection unless its brand changed.
            if garage.active == vehicle.id, brandChanged, (connected || working) { disconnect() }
        } else {
            garage.vehicles.append(vehicle)
            activate(vehicle.id)
        }
    }

    func deleteVehicle(_ vehicle: Vehicle) {
        if garage.active == vehicle.id { disconnect(); garage.active = nil }
        garage.vehicles.removeAll { $0.id == vehicle.id }
        garage.reports.removeValue(forKey: vehicle.id.uuidString)
    }

    func writeGarage() throws {
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(garage).write(to: store, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func persist() {
        do {
            try writeGarage()
            saveError = nil
        } catch {
            saveError = error
            message = "Ayarlar kaydedilemedi."
        }
    }

    func connectOnLaunch() {
        guard !didCheckLaunchConnection else { return }
        didCheckLaunchConnection = true
        guard !working, !connected else { return }
        if garage.preferences.autoConnectAdapter != false, let saved = garage.preferences.lastAdapter, let id = UUID(uuidString: saved) {
            begin(.ble(id, garage.preferences.lastAdapterName ?? "OBD-II BLE"))
        } else if garage.preferences.autoConnect == true {
            connectTCP()
        }
    }

    func resetPreferences() {
        disconnect()
        garage.preferences = Preferences()
    }

    func connectTCP() {
        guard let port = UInt16(garage.preferences.port), port > 0 else { message = "Port 1–65535 arasında olmalı."; return }
        let host = garage.preferences.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { message = "Adaptör adresi gerekli."; return }
        begin(.tcp(host, port))
    }

    func connectAccessory(_ item: AccessoryChoice) { begin(.accessory(item)) }

    func connectBLE(_ item: AdapterChoice) { begin(.ble(item.id, item.name)) }

    func begin(_ destination: Target, attempts: Int = 0) {
        disconnect()
        connectionError = nil
        target = destination
        let token = epoch
        working = true
        job = Task {
            if attempts > 0 {
                do { try await Task.sleep(nanoseconds: UInt64(1 << attempts) * 1_000_000_000) }
                catch { return }
            }
            do {
                switch destination {
                case .tcp(let host, let port):
                    adapterName = host + ":" + String(port)
                    try await adapter.openTCP(host: host, port: port)
                case .ble(let id, let name):
                    adapterName = name
                    try await adapter.openBLE(id)
                case .accessory(let item):
                    adapterName = item.name
                    try adapter.openAccessory(item)
                }
                try check(token)
                do {
                    try await handshake(token)
                } catch OBDError.noData {
                    try await waitForCar(token)
                }
                var base = 0
                while base <= 0x40 {
                    try check(token)
                    let request = String(format: "01%02X", base)
                    let blocks = try await payloads(request, [0x41, UInt8(base)], seconds: 12)
                    for block in blocks { supported.formUnion(try ELM.supported(block, base: base)) }
                    base += 0x20
                    if !supported.contains(base) { break }
                }
                let protocolResponse = try await adapter.command("ATDPN")
                try check(token)
                protocolID = ELM.rows(protocolResponse, request: "ATDPN").first ?? ""
                try await detectFuel(token)
                connected = true
                working = false
                if case .ble(let id, let name) = destination {
                    garage.preferences.lastAdapter = id.uuidString
                    garage.preferences.lastAdapterName = name
                }
                startPolling(token)
                autoIdentifyVehicle()
            } catch {
                guard epoch == token else { return }
                adapter.close()
                supported = []
                if foreground, garage.preferences.reconnect, attempts < 3 {
                    begin(destination, attempts: attempts + 1)
                } else {
                    message = error.localizedDescription
                    connectionError = error.localizedDescription
                    working = false
                }
            }
        }
    }

    /// ELM327 setup that also works with cheap clones: the first command after connecting is often lost,
    /// ATZ can answer with any banner ("OBDII v1.5", "Vgate", nothing at all) and v1.x clones answer "?"
    /// to ATS0/ATL0. Only echo-off and the protocol must succeed.
    /// ELM start-up, same sequence as otosinyal's runHandshake: ATZ, a pause for BLE bridges, quiet settings
    /// (unsupported ones are tolerated), automatic protocol search with a real 0100 probe, then the standard
    /// protocols one by one for clones whose ATSP0 search is broken. Headers stay off (ATH0): our decoder reads
    /// header-less replies.
    func handshake(_ token: UUID) async throws {
        nativeLongWriteUnsupported = false
        let reset = (try? await adapter.command("ATZ", seconds: 7)) ?? ""
        try check(token)
        guard !reset.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !reset.contains("?") else { throw OBDError.timeout }
        // ATZ restarts the ELM; on BLE bridges a command sent right after it is often lost.
        try await Task.sleep(nanoseconds: 900_000_000)
        try check(token)
        for command in ["ATE0", "ATL0", "ATS0", "ATH0"] {
            _ = try? await adapter.command(command, seconds: 5)
            try check(token)
        }
        // STN-based adapters (OBDLink and many Vgate units) answer STI with a firmware version; plain ELM clones
        // reply "?". STN can segment a long ISO-TP write in hardware (STPX) where ELM firmware returns ERR75.
        let sti = (try? await adapter.command("STI", seconds: 3)) ?? ""
        stiReply = sti.trimmingCharacters(in: .whitespacesAndNewlines)
        isSTN = !sti.contains("?") && sti.uppercased().contains("STN")
        stpxUnsupported = sti.contains("?") || stiReply.isEmpty // a "?" to STI means a plain ELM clone: never try STPX
        try check(token)
        // A protocol chosen in settings is tried first, but never the only one: a wrong choice (e.g. J1850 on a
        // CAN car) must not make a working adapter look broken.
        let fixed = garage.preferences.protocolOverride.flatMap { $0 == "0" ? nil : $0 }
        if let fixed {
            _ = try? await adapter.command("ATSP" + fixed, seconds: 5)
            try check(token)
            if await probeECU(seconds: 10) { return }
            try check(token)
        }
        _ = try? await adapter.command("ATSP0", seconds: 5)
        try check(token)
        if await probeECU(seconds: 20) { return }
        try check(token)
        for code in ["6", "7", "8", "9", "5", "4", "3", "2", "1"] where code != fixed {
            let answer = (try? await adapter.command("ATSP" + code, seconds: 5)) ?? ""
            try check(token)
            if answer.contains("?") { continue }
            try await Task.sleep(nanoseconds: 350_000_000)
            if await probeECU(seconds: 10) { return }
            try check(token)
        }
        throw OBDError.noData
    }

    /// The adapter is fine but no ECU answered any protocol: keep the link, tell the user to switch the ignition on, and
    /// probe with automatic protocol search every few seconds until the car answers (or the user disconnects).
    func waitForCar(_ token: UUID) async throws {
        waitingForIgnition = true
        defer { if epoch == token { waitingForIgnition = false } }
        adapter.note("ARAÇ CEVAP VERMİYOR — kontak bekleniyor")
        _ = try? await adapter.command("ATSP0", seconds: 5)
        while true {
            try check(token)
            try await Task.sleep(nanoseconds: 3_000_000_000)
            try check(token)
            if await probeECU(seconds: 12) {
                adapter.note("ARAÇ CEVAP VERDİ — bağlantı tamamlanıyor")
                return
            }
        }
    }

    /// True when the car answers Mode 01 PID 00 (41 00 …) on the selected protocol.
    func probeECU(seconds: UInt64) async -> Bool {
        guard let raw = try? await adapter.command("0100", seconds: seconds) else { return false }
        return !((try? ELM.payloads(raw, request: "0100", prefix: [0x41, 0x00])) ?? []).isEmpty
    }

    func readVIN() async throws -> String {
        guard connected, !working else { throw OBDError.disconnected }
        let token = epoch
        let previous = poller
        working = true
        previous?.cancel()
        await previous?.value
        defer {
            if token == epoch {
                working = false
                startPolling(token)
            }
        }
        try check(token)
        // Primary: OBD Mode 09 PID 02 (functional broadcast). Many VAG modules answer this.
        if let vin = try? await readVINAttempt("0902", prefix: [0x49, 0x02], header: nil, token: token), ELM.isVIN(vin) {
            return vin
        }
        try check(token)
        // Fallback: UDS 22 F190 on the engine ECU (7E0 -> 7E8). Cars that refuse Mode 09 still answer this, which
        // keeps VIN-dependent flows (coding) working instead of dead-ending when 0902 returns nothing.
        let vin = try await readVINAttempt("22 F1 90", prefix: [0x62, 0xF1, 0x90], header: ("7E0", "7E8"), token: token)
        guard ELM.isVIN(vin) else { throw OBDError.invalid }
        return vin
    }

    /// One VIN read attempt, optionally on a specific ECU header. Restores the broadcast header afterwards so the
    /// next poll is unaffected.
    private func readVINAttempt(_ request: String, prefix: [UInt8], header: (set: String, recv: String)?, token: UUID) async throws -> String {
        if let header {
            _ = try? await adapter.command("ATSH " + header.set)
            _ = try? await adapter.command("ATCRA " + header.recv)
        }
        let data: [[UInt8]]
        do {
            data = try await payloads(request, prefix, seconds: 8)
        } catch {
            if header != nil { _ = try? await adapter.command("ATSH 7DF"); _ = try? await adapter.command("ATCRA") }
            throw error
        }
        if header != nil { _ = try? await adapter.command("ATSH 7DF"); _ = try? await adapter.command("ATCRA") }
        try check(token)
        return try ELM.vin(data)
    }

    func disconnect() {
        waitingForIgnition = false
        sessionVIN = nil
        identified.removeAll()
        identities.removeAll()
        if demo {
            adapterName = ""
            demoCodes = []
            report = nil // drop the simulated report so demo data never lingers
        }
        demoTask?.cancel()
        demoTask = nil
        demo = false
        if clearInProgress { message = "Silme sonucu belirsiz. Bağlantıyı doğrulayıp yeniden tara." }
        clearInProgress = false
        scanTitle = nil
        moduleProgress = nil
        epoch = UUID()
        job?.cancel()
        poller?.cancel()
        adapter.emulator = nil
        emulated = false
        adapter.close()
        connected = false
        working = false
        stage = 0
        supported = []
        fuelUnknown = false
        samples = [:]
        series = [:]
        voltage = nil
        voltageAt = nil
        report = nil
        protocolID = ""
        nativeLongWriteUnsupported = false
        target = nil
    }

    /// Brings up the virtual ECU so the whole coding read/write/restore flow can be walked with no adapter and no
    /// car. `connected` goes true because every coding step is gated on it; `emulated` keeps the UI honest and makes
    /// `codingReadiness` skip the live preconditions. Mutually exclusive with a real connection and with demo.
    func startEmulator() {
        guard !connected else { return }
        demoTask?.cancel(); demoTask = nil; demo = false
        adapter.recording = true
        adapter.emulator = ECUEmulator()
        emulated = true
        connected = true
        adapterName = String(localized: "ECU Emülatör")
        protocolID = "EMÜLATÖR"
        adapter.note("ECU EMÜLATÖR açık — sanal modül yanıt veriyor (araç yok)")
    }

    func stopEmulator() {
        guard emulated else { return }
        adapter.emulator = nil
        emulated = false
        connected = false
        adapterName = ""
        protocolID = ""
        adapter.note("ECU Emülatör kapatıldı")
    }

    func active(_ active: Bool) {
        foreground = active
        if active, connected, !working { startPolling(epoch) }
        if !active { poller?.cancel() }
    }

    func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == epoch else { throw CancellationError() }
    }

    /// Reads the fuel type (mode 01 PID 51) into the active profile when the car supports it. A car that does not
    /// report it leaves `fuelUnknown` set, so the user is asked once (unless they already chose one by hand).
    private func detectFuel(_ token: UUID) async throws {
        fuelUnknown = false
        guard let index = garage.vehicles.firstIndex(where: { $0.id == garage.active }) else { return }
        var kind: String?
        if supported.contains(0x51), let block = try? await payloads("0151", [0x41, 0x51], seconds: 4).first, let code = block.first {
            kind = ELM.fuelKind(code)
        }
        try check(token)
        if let kind {
            if garage.vehicles[index].fuelDetected != kind { garage.vehicles[index].fuelDetected = kind }
        } else {
            fuelUnknown = garage.vehicles[index].fuelType == nil
        }
    }

    func payloads(_ command: String, _ prefix: [UInt8], seconds: UInt64 = 5) async throws -> [[UInt8]] {
        let start = Date()
        let raw = try await adapter.command(command, seconds: seconds)
        try Task.checkCancellation()
        lastLatency = Int(Date().timeIntervalSince(start) * 1000)
        return try ELM.payloads(raw, request: command, prefix: prefix)
    }

    func startPolling(_ token: UUID) {
        guard foreground, token == epoch else { return }
        let previous = poller
        previous?.cancel()
        poller = Task {
            await previous?.value
            var cycle = 0
            let primary = PID.registry.filter { [12, 13].contains($0.id) && supported.contains($0.id) }
            let secondary = PID.registry.filter { ![12, 13].contains($0.id) && supported.contains($0.id) }
            while !Task.isCancelled {
                do {
                    try check(token)
                    var batch = primary
                    if !secondary.isEmpty { batch.append(secondary[cycle % secondary.count]) }
                    for pid in batch {
                        try check(token)
                        do {
                            let data = try await payloads(pid.request, [0x41, UInt8(pid.id)])
                            let values = try data.map { try pid.value($0) }
                            guard let value = values.first, values.allSatisfy({ $0 == value }) else { continue }
                            let sample = Measurement(value: value)
                            samples[pid.id] = sample
                            series[pid.id, default: []].append(sample)
                            if let count = series[pid.id]?.count, count > 150 {
                                series[pid.id]?.removeFirst(count - 150)
                            }
                        } catch OBDError.noData {} catch OBDError.invalid {}
                    }
                    if cycle % 12 == 0 {
                        let raw = try await adapter.command("ATRV")
                        try check(token)
                        if let v = ELM.rows(raw, request: "ATRV").first.flatMap({ Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "V"))) }), v.isFinite {
                            voltage = v
                            voltageAt = Date()
                        }
                    }
                    cycle = (cycle + 1) % 120_000
                    try await Task.sleep(nanoseconds: 140_000_000)
                } catch {
                    guard !Task.isCancelled, token == epoch else { return }
                    let destination = target
                    disconnect()
                    if foreground, garage.preferences.reconnect, let destination { begin(destination, attempts: 1) }
                    else { message = error.localizedDescription }
                    return
                }
            }
        }
    }

    func converted(_ value: Double, unit: String) -> (Double, String) {
        let settings = garage.preferences
        switch unit {
        case "km/h" where settings.speed == "mph": return (value / 1.609344, "mph")
        case "°C" where settings.temperature == "°F": return (value * 1.8 + 32, "°F")
        case "kPa" where settings.pressure == "bar": return (value / 100, "bar")
        case "kPa" where settings.pressure == "PSI": return (value / 6.894757, "PSI")
        default: return (value, unit)
        }
    }

    func feedback() {
        if garage.preferences.haptics { UISelectionFeedbackGenerator().selectionChanged() }
    }

    func clearHistory() {
        garage.reports.removeValue(forKey: historyKey)
        report = nil
    }
}
