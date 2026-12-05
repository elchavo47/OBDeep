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
    @Published private(set) var samples: [Int: Measurement] = [:]
    @Published private(set) var series: [Int: [Measurement]] = [:]
    @Published private(set) var supported: Set<Int> = []
    @Published private(set) var connected = false
    @Published private(set) var working = false
    @Published private(set) var adapterName = ""
    @Published private(set) var protocolID = ""
    @Published private(set) var lastLatency = 0
    @Published private(set) var stage = 0
    @Published private(set) var scanTitle: String?
    /// VAG module scan (UDS 19 02 on every known address): modules that answered, with their trouble codes.
    @Published private(set) var moduleResults: [ModuleScanResult] = []
    @Published private(set) var moduleProgress: (done: Int, total: Int, name: String)?
    @Published private(set) var moduleScanDate: Date?
    private var saveError: Error?
    @Published private(set) var voltage: Double?
    @Published private(set) var report: Report?
    @Published var message: String? = nil
    /// Simulated live data with no adapter. Never true together with `connected`.
    @Published private(set) var demo = false
    private var demoTask: Task<Void, Never>?
    /// Demo trouble codes, seeded on startDemo and cleared on exit. Never saved to real scan history.
    private var demoCodes: [DiagnosticCode] = []
    let adapter = Adapter()
    /// Coding modules whose identification was already read on this connection, with part number and dataset.
    private var identified = Set<Int>()
    private(set) var identities: [Int: (part: String?, dataset: String?)] = [:]
    let codingAccount = CodingAccount()
    private let store: URL
    private var poller: Task<Void, Never>?
    private var codingActive = false // serialises codingSession so overlapping adapter commands don't throw busy
    private var job: Task<Void, Never>?
    private var epoch = UUID()
    private var cancelScan = false
    private var clearInProgress = false
    private var target: Target?
    private var foreground = true
    private var didCheckLaunchConnection = false
    private enum Target { case tcp(String, UInt16), ble(UUID, String), accessory(AccessoryChoice) }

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
    private var historyKey: String { garage.active?.uuidString ?? "unassigned" }
    var history: [Report] { garage.reports[historyKey] ?? [] }

    func activate(_ id: UUID) {
        guard garage.active != id else { return }
        disconnect()
        garage.active = id
    }

    func saveVehicle(_ vehicle: Vehicle) {
        if let index = garage.vehicles.firstIndex(where: { $0.id == vehicle.id }) {
            garage.vehicles[index] = vehicle
            if garage.active == vehicle.id { disconnect() }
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

    private func writeGarage() throws {
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(garage).write(to: store, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func persist() {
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

    private func begin(_ destination: Target, attempts: Int = 0) {
        disconnect()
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
                try await handshake(token)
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
                connected = true
                working = false
                if case .ble(let id, let name) = destination {
                    garage.preferences.lastAdapter = id.uuidString
                    garage.preferences.lastAdapterName = name
                }
                startPolling(token)
            } catch {
                guard epoch == token else { return }
                adapter.close()
                supported = []
                if foreground, garage.preferences.reconnect, attempts < 3 {
                    begin(destination, attempts: attempts + 1)
                } else {
                    message = error.localizedDescription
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
    private func handshake(_ token: UUID) async throws {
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

    /// True when the car answers Mode 01 PID 00 (41 00 …) on the selected protocol.
    private func probeECU(seconds: UInt64) async -> Bool {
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
        let data = try await payloads("0902", [0x49, 0x02], seconds: 8)
        try check(token)
        return try ELM.vin(data)
    }

    func disconnect() {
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
        adapter.close()
        connected = false
        working = false
        stage = 0
        supported = []
        samples = [:]
        series = [:]
        voltage = nil
        report = nil
        protocolID = ""
        target = nil
    }

    func active(_ active: Bool) {
        foreground = active
        if active, connected, !working { startPolling(epoch) }
        if !active { poller?.cancel() }
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == epoch else { throw CancellationError() }
    }

    private func payloads(_ command: String, _ prefix: [UInt8], seconds: UInt64 = 5) async throws -> [[UInt8]] {
        let start = Date()
        let raw = try await adapter.command(command, seconds: seconds)
        try Task.checkCancellation()
        lastLatency = Int(Date().timeIntervalSince(start) * 1000)
        return try ELM.payloads(raw, request: command, prefix: prefix)
    }

    private func startPolling(_ token: UUID) {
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
                        voltage = ELM.rows(raw, request: "ATRV").first.flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "V"))) }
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

    func diagnosticScan(clear: Bool = false) {
        if demo { demoScan(clear: clear); return }
        guard connected, !working else { return }
        let token = epoch
        let currentPoller = poller
        currentPoller?.cancel()
        working = true
        cancelScan = false
        scanTitle = clear ? "Silme öncesi" : "DTC taraması"
        stage = 0
        job = Task {
            await currentPoller?.value
            var clearAttempted = false
            do {
                try check(token)
                let clearID: UUID? = clear ? UUID() : nil
                if clear {
                    var before = try await readReport(token)
                    before.phase = .beforeClear
                    before.clearID = clearID
                    saveReport(before)
                    if let saveError { throw saveError }
                    stage = 0
                    for id in [12, 13] {
                        guard supported.contains(id), let pid = PID.registry.first(where: { $0.id == id }) else { throw OBDError.unsafe }
                        let responses = try await payloads(pid.request, [0x41, UInt8(pid.id)])
                        guard try responses.allSatisfy({ try pid.value($0) == 0 }) else { throw OBDError.unsafe }
                    }
                    try scanCheck(token)
                    guard foreground else { throw OBDError.unsafe }
                    clearAttempted = true
                    clearInProgress = true
                    scanTitle = "Silme sonrası doğrulama"
                    let acknowledgements = try await payloads("04", [0x44])
                    guard acknowledgements.allSatisfy({ $0.allSatisfy { $0 == 0 } }) else { throw OBDError.invalid }
                }
                var result = try await readReport(token)
                result.phase = clear ? .afterClear : nil
                result.clearID = clearID
                saveReport(result)
                stage = 4
                if clear {
                    clearInProgress = false
                    message = result.unavailable.contains("Kayıtlı") ? "ECU komutu aldı. Kayıtlı kodlar doğrulanamadı." :
                        (result.codes.contains { $0.status == "Kayıtlı" } ? "ECU yanıt verdi. Kayıtlı kodlar hâlâ mevcut." : "Silme onaylandı. Tekrar taramada kayıtlı kod dönmedi.")
                }
            } catch {
                guard token == epoch else { return }
                if clearAttempted { message = "Silme sonucu belirsiz. Bağlantıyı doğrulayıp yeniden tara." }
                else if !(error is CancellationError) { message = error.localizedDescription }
                if (error as? OBDError).map({ value in
                    switch value { case .timeout, .disconnected: return true; default: return false }
                }) == true {
                    let status = message
                    disconnect()
                    message = status
                    return
                }
            }
            guard token == epoch else { return }
            scanTitle = nil
            clearInProgress = false
            working = false
            startPolling(token)
        }
    }

    private func saveReport(_ result: Report) {
        report = result
        garage.reports[historyKey] = Array(([result] + history).prefix(50))
    }

    private func readReport(_ token: UUID) async throws -> Report {
        var result = Report()
        if let monitors = try? await payloads("0101", [0x41, 0x01]), !monitors.isEmpty,
           monitors.allSatisfy({ $0.count == 4 }) {
            result.mil = monitors.contains { $0[0] & 0x80 != 0 }
            result.monitors = monitors.map(ELM.readiness).reduce(into: [:]) { combined, monitor in
                for (key, ready) in monitor { combined[key] = (combined[key] ?? true) && ready }
            }
            result.readiness = monitors.map { $0.map { String(format: "%02X", $0) }.joined(separator: " ") }.joined(separator: " / ")
        }
        let normalized = protocolID.hasPrefix("A") && protocolID.count > 1 ? String(protocolID.dropFirst()) : protocolID
        let can = ["6", "7", "8", "9"].contains(normalized)
        for (index, step) in [("03", UInt8(0x43), "Kayıtlı"), ("07", 0x47, "Bekleyen"), ("0A", 0x4A, "Kalıcı")].enumerated() {
            try scanCheck(token)
            do {
                guard can || ["1", "2", "3", "4", "5"].contains(normalized) else { throw OBDError.invalid }
                let values = try await payloads(step.0, [step.1])
                let codes = try values.flatMap { try ELM.codes($0, can: can) }
                result.codes += Set(codes).sorted().map { DiagnosticCode(code: $0, status: step.2) }
            } catch OBDError.noData { result.unavailable.append(step.2) }
              catch OBDError.invalid { result.unavailable.append(step.2) }
            stage = index + 1
        }
        try scanCheck(token)
        if let frames = try? await payloads("020200", [0x42, 0x02, 0x00]),
           frames.count == 1, let frame = frames.first, frame.count == 2 {
            result.freezeCode = try ELM.codes(frame, can: false).first
        }
        if result.freezeCode != nil {
            var readings: [FreezeReading] = []
            for pid in PID.registry where [4, 5, 12, 13, 15, 17].contains(pid.id) {
                try scanCheck(token)
                let request = String(format: "02%02X00", pid.id)
                do {
                    let frames = try await payloads(request, [0x42, UInt8(pid.id), 0x00])
                    let values = try frames.map { try pid.value($0) }
                    guard let value = values.first, values.allSatisfy({ $0 == value }) else { continue }
                    readings.append(FreezeReading(id: pid.id, label: pid.title, unit: pid.unit, value: value))
                } catch OBDError.noData {} catch OBDError.invalid {}
            }
            result.freezeReadings = readings
        }
        try scanCheck(token)
        return result
    }

    private func scanCheck(_ token: UUID) throws {
        try check(token)
        if cancelScan { throw CancellationError() }
    }

    func cancelDiagnostics() { cancelScan = true }

    struct ModuleScanResult: Identifiable {
        let module: DiagModule
        /// nil when the module answered but refused 19 02 (e.g. needs another session).
        let codes: [UDSTroubleCode]?
        var id: String { module.code }
    }

    /// Asks every module of the vehicle's make (plus the standard OBD-II IDs) for its stored trouble codes
    /// (UDS 19 02 FF, read-only: no session change, no clearing), as VCDS/OBDeleven-style apps do.
    func scanModules() {
        guard connected, !working else { return }
        let token = epoch
        let currentPoller = poller
        currentPoller?.cancel()
        working = true
        cancelScan = false
        moduleResults = []
        let modules = DiagModule.forBrand(vehicle?.brand ?? "")
        moduleProgress = (0, modules.count, "")
        job = Task {
            await currentPoller?.value
            for setting in ["ATAL", "ATCAF1", "ATFCSD 30 00 00", "ATFCSM 1"] { _ = try? await adapter.command(setting, seconds: 3) }
            var found: [ModuleScanResult] = []
            for (index, module) in modules.enumerated() {
                guard token == epoch, !cancelScan, !Task.isCancelled else { break }
                moduleProgress = (index, modules.count, module.name)
                // BMW: the gateway (6F1) routes by an extended address byte; flow control must carry it too.
                if let ext = module.extended {
                    _ = try? await adapter.command("ATCEA " + ext, seconds: 3)
                    _ = try? await adapter.command("ATFCSD " + ext + " 30 00 00", seconds: 3)
                } else {
                    _ = try? await adapter.command("ATCEA", seconds: 3)
                    _ = try? await adapter.command("ATFCSD 30 00 00", seconds: 3)
                }
                _ = try? await adapter.command("ATSH " + module.request, seconds: 3)
                _ = try? await adapter.command("ATCRA " + module.response, seconds: 3)
                _ = try? await adapter.command("ATFCSH " + module.request, seconds: 3)
                guard let raw = try? await adapter.command("19 02 FF", seconds: 4) else { continue }
                if let codes = UDS.troubleCodes(raw) {
                    found.append(ModuleScanResult(module: module, codes: codes))
                } else if UDS.refused(raw, service: 0x19) {
                    found.append(ModuleScanResult(module: module, codes: nil))
                }
                moduleResults = found
            }
            for command in ["ATCEA", "ATFCSM 0", "ATCRA", "ATSH 7DF"] { _ = try? await adapter.command(command, seconds: 3) }
            guard token == epoch else { return }
            moduleResults = found
            moduleScanDate = Date()
            moduleProgress = nil
            working = false
            startPolling(token)
        }
    }

    // MARK: Demo mode

    /// Simulated DTC scan / clear. Builds a report from `demoCodes` without touching an ECU or the saved history.
    private func demoScan(clear: Bool) {
        guard !working else { return }
        let token = epoch
        working = true
        cancelScan = false
        scanTitle = clear ? "Silme sonrası doğrulama" : "DTC taraması"
        stage = 0
        job = Task {
            for step in 1...4 {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard token == epoch, !cancelScan else { working = false; scanTitle = nil; return }
                stage = step
            }
            if clear { demoCodes = [] }
            var result = Report()
            result.mil = !demoCodes.isEmpty
            result.codes = demoCodes
            result.readiness = "Demo"
            result.monitors = ["Tekleme izleme": true, "Katalizör": demoCodes.isEmpty, "Oksijen sensörü": true, "Buhar emisyon sistemi": false]
            if let misfire = demoCodes.first(where: { $0.code == "P0301" }) {
                result.freezeCode = misfire.code
                result.freezeReadings = [
                    FreezeReading(id: 12, label: "Motor devri", unit: "rpm", value: 2480),
                    FreezeReading(id: 13, label: "Hız", unit: "km/h", value: 64),
                    FreezeReading(id: 5, label: "Soğutma suyu", unit: "°C", value: 89),
                ]
            }
            result.phase = clear ? .afterClear : nil
            // Demo reports are shown live but never written to garage.reports (real history stays clean).
            report = result
            stage = 4
            if clear { message = "Demo: kodlar silindi. Tekrar taramada kayıtlı kod dönmedi." }
            scanTitle = nil
            working = false
        }
    }

    func startDemo() {
        disconnect()
        demo = true
        adapterName = "Demo"
        protocolID = "DEMO"
        supported = Set(PID.registry.map(\.id))
        demoCodes = [
            DiagnosticCode(code: "P0301", status: "Kayıtlı"),
            DiagnosticCode(code: "P0420", status: "Kayıtlı"),
            DiagnosticCode(code: "P0171", status: "Bekleyen"),
            DiagnosticCode(code: "U0100", status: "Kalıcı"),
        ]
        let started = Date()
        demoTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.foreground { self.demoStep(Date().timeIntervalSince(started)) }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    /// One frame of a repeating 60 s city/highway cycle with a cold start warming up over a few minutes.
    private func demoStep(_ t: Double) {
        func ease(_ x: Double) -> Double { x <= 0 ? 0 : (x >= 1 ? 1 : x * x * (3 - 2 * x)) }
        func noise(_ amount: Double) -> Double { Double.random(in: -amount...amount) }
        let p = t.truncatingRemainder(dividingBy: 60)
        let speed: Double
        let throttle: Double
        switch p {
        case ..<15: speed = 112 * ease(p / 15); throttle = 48 - p
        case ..<35: speed = 112 + 6 * sin((p - 15) / 20 * 2 * .pi); throttle = 19 + 4 * sin(p)
        case ..<48: speed = 112 * (1 - ease((p - 35) / 13)); throttle = 0
        default: speed = 0; throttle = 0
        }
        let ratios: [Double] = [120, 68, 46, 35, 28]
        let gear = min(ratios.count - 1, Int(speed / 24))
        let rpm = speed < 2 ? 790 + noise(25) : max(1150, speed * ratios[gear]) + noise(40)
        let maf = rpm / 1000 * 2.6 + throttle * 0.22
        let readings: [Int: Double] = [
            0x0D: max(0, speed.rounded()),
            0x0C: rpm,
            0x05: 24 + 66 * (1 - exp(-t / 95)) + noise(0.3),
            0x5C: 22 + 76 * (1 - exp(-t / 170)) + noise(0.3),
            0x04: min(100, 18 + throttle * 1.3 + noise(2)),
            0x11: max(0, throttle + noise(1)),
            0x0F: 27 + 4 * sin(t / 40) + noise(0.4),
            0x0B: 31 + throttle * 1.1 + noise(1.5),
            0x10: maf,
            0x2F: max(5, 64 - t / 900),
            0x1F: t.rounded(),
            0x42: 14.1 + noise(0.08),
            0x33: 101,
            0x46: 18,
            0x0A: 380 + noise(6),
            0x06: 2.5 * sin(t * 1.7) + noise(0.6),
            0x07: 1.6,
            0x5E: maf * 0.33,
            0x14: 0.45 + 0.38 * sin(t * 5.3)
        ]
        for (id, value) in readings {
            let sample = Measurement(value: value)
            samples[id] = sample
            series[id, default: []].append(sample)
            if let count = series[id]?.count, count > 150 { series[id]?.removeFirst(count - 150) }
        }
        voltage = 14.1 + noise(0.05)
        lastLatency = 0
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

    // MARK: Coding write (car side)

    struct CodingConditions {
        let speed: Int
        let rpm: Int
        let millivolts: Int
    }

    enum CodingAccessError: LocalizedError {
        case wrongCode, lockedOut, wait, sfd, notEnough, denied, noModule, noService, slowAdapter
        case unknownData(String)
        var errorDescription: String? {
            switch self {
            case .slowAdapter: return String(localized: "Bu adaptör uzun kodlama yazmayı desteklemiyor olabilir. Daha hızlı bir adaptörle tekrar dene. Değer değiştirilmedi.")
            case .unknownData(let did): return String(localized: "Modül bu özelliğin verisini (DID \(did)) tanımıyor. Aracındaki modül sürümünde bu özellik olmayabilir.")
            case .noModule: return String(localized: "Modül cevap vermedi. Kontağın açık olduğundan emin ol; bu araçta modül farklı bir adreste olabilir.")
            case .noService: return String(localized: "Modül bu okuma isteğini desteklemiyor.")
            case .wrongCode: return String(localized: "Login kodu kabul edilmedi. Kodu kontrol et; birkaç yanlış denemeden sonra modül bir süre kilitlenir.")
            case .lockedOut: return String(localized: "Çok fazla yanlış kod denendi. Modül şu an yeni deneme kabul etmiyor; kontağı kapatıp açtıktan sonra 10 dakika bekle.")
            case .wait: return String(localized: "Modül yeni deneme için bekleme süresinde. Birkaç dakika sonra tekrar dene.")
            case .sfd: return String(localized: "Bu modül SFD (araç teşhis koruması) ile kilitli. 2020 sonrası VAG araçlarda bu kilit yalnızca üreticinin çevrimiçi onayıyla açılır; OBDeep bunu açamaz. Değer değiştirilmedi.")
            case .notEnough: return String(localized: "Modül, login koduna rağmen yazmayı reddetti. Bu ayar farklı bir kod istiyor olabilir ya da modül SFD korumalıdır. Değer değiştirilmedi.")
            case .denied: return String(localized: "Modül yazmayı güvenlik nedeniyle reddetti. Değer değiştirilmedi.")
            }
        }
    }

    enum CodingReadiness {
        case ok(CodingConditions)
        case blocked(String)
    }

    /// Returns the live preconditions, or a reason when coding must not proceed.
    func codingReadiness() -> CodingReadiness {
        guard connected, !working else { return .blocked(String(localized: "Önce araca bağlan.")) }
        func live(_ pid: Int) -> Double? {
            guard let sample = samples[pid], Date().timeIntervalSince(sample.date) < 6 else { return nil }
            return sample.value
        }
        let speed = Int((live(13) ?? 0).rounded())
        let rpm = Int((live(12) ?? 0).rounded())
        guard speed == 0 else { return .blocked(String(localized: "Araç hareket halinde. Kodlama için araç durmalı.")) }
        guard rpm == 0 else { return .blocked(String(localized: "Motor çalışıyor. Kontağı aç, motoru kapat.")) }
        let mv = Int(((voltage ?? 0) * 1000).rounded())
        guard (11500...15500).contains(mv) else { return .blocked(String(localized: "Akü voltajı kodlama için uygun değil.")) }
        return .ok(CodingConditions(speed: speed, rpm: rpm, millivolts: mv))
    }

    /// Reads one data identifier from a module. Pauses live polling, sets the module header, restores it after.
    func codingRead(module: CodingModule, read: String, did: String) async throws -> [UInt8] {
        try await codingSession(module: module) {
            self.adapter.note("Oku: DID \(did) (\(read))")
            let raw = try await self.adapter.command(read, seconds: 6)
            switch UDS.negative(raw, service: 0x22) {
            case 0x31?: throw CodingAccessError.unknownData(did)
            case 0x33?: throw CodingAccessError.denied
            case 0x11?, 0x7F?: throw CodingAccessError.noService
            default: break
            }
            if ELM.rows(raw, request: read).contains(where: { $0.contains("NODATA") }) { throw CodingAccessError.noModule }
            return try UDS.payload(raw, service: 0x62, did: did)
        }
    }

    /// Reads the module's part number and ASAM dataset (once per connection) so the server can sort the features.
    func codingIdentity(module: CodingModule) async -> (part: String?, dataset: String?)? {
        if let known = identities[module.id] { return known }
        guard connected, !working else { return nil }
        _ = try? await codingSession(module: module) { () }
        return identities[module.id]
    }

    /// Opens VAG login access when a code is given, sends the server's write command, re-reads, and returns the
    /// observed bytes. A refusal is explained: wrong code, lock-out, or a module that wants more than a login code
    /// (SFD-protected units drop the classic login entirely).
    func codingWrite(module: CodingModule, command: String, did: String, login: UInt32? = nil) async throws -> [UInt8] {
        try await codingSession(module: module) {
            var loginOffered = true
            var reply = ""
            // A multi-frame write can draw 7F 2E 24 (requestSequenceError) transiently; the module also wants the
            // block read in-session before the write. So: security, re-read the block, write — and on a sequence
            // error retry once from a fresh extended session.
            for attempt in 0..<2 {
                if attempt > 0 { _ = try? await self.adapter.command("10 03", seconds: 3) }
                if let login { loginOffered = try await self.securityLogin(code: login) }
                _ = try? await self.adapter.command(UDS.read(did: did), seconds: 6)
                reply = try await self.sendCodingWrite(command)
                // An adapter-side error (ERR/BUFFER FULL/?) means the adapter couldn't send the long write; an ECU
                // reply (6E or 7F 2E xx) is handled below and never blamed on the adapter.
                let up = reply.uppercased()
                if up.contains("ERR") || up.contains("BUFFER") || up.contains("?") { throw CodingAccessError.slowAdapter }
                if UDS.negative(reply, service: 0x2E) == 0x24, attempt == 0 { continue }
                break
            }
            if UDS.negative(reply, service: 0x2E) == 0x33 {
                guard login != nil else { throw CodingAccessError.denied }
                throw loginOffered ? CodingAccessError.notEnough : CodingAccessError.sfd
            }
            _ = try UDS.payload(reply, service: 0x6E, did: did) // positive 6E or throws .rejected(reason)
            let back = try await self.adapter.command(UDS.read(did: did), seconds: 6)
            return try UDS.payload(back, service: 0x62, did: did)
        }
    }

    /// Sends a UDS write. A short write (≤7 payload bytes) goes in one command. A long write is first handed to the
    /// adapter whole: with auto-formatting and auto flow control on (set in `codingSession`), the adapter's own
    /// firmware builds the First Frame, consumes the ECU's flow control and streams the consecutive frames at the
    /// right timing — the reliable path on capable adapters, and what the reference app uses here. Only if the
    /// adapter can't (ERR75/?/BUFFER FULL/no reply) do we frame it by hand. Reply normalised to a plain 6E/7F line.
    private func sendCodingWrite(_ command: String) async throws -> String {
        let bytes = command.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        guard bytes.count > 7 else { return try await adapter.command(command, seconds: 8) }
        let native = try await adapter.command(command, seconds: 10)
        if Self.ecuAnswered(native) { return native }
        return try await sendManualMultiFrame(bytes)
    }

    /// True when a reply is a real ECU answer to a 0x2E write (a positive 6E or a 7F 2E negative) rather than an
    /// adapter-side error, so the by-hand fallback is only taken when the adapter genuinely couldn't send the write.
    private static func ecuAnswered(_ reply: String) -> Bool {
        let up = reply.uppercased()
        if up.contains("ERR") || up.contains("BUFFER") || up.contains("?") || up.contains("NO DATA") || up.contains("STOPPED") { return false }
        if UDS.negative(reply, service: 0x2E) != nil { return true }
        return UDS.messages(reply).contains { $0.first == 0x6E }
    }

    /// By-hand ISO-TP transmit with CAN auto-formatting off, for adapters that can't frame a long write themselves.
    /// The consecutive frames go out back to back with responses suppressed (ATR0) so they stay inside the module's
    /// inter-frame window; responses come back on for the final frame and at each block-size boundary.
    private func sendManualMultiFrame(_ bytes: [UInt8]) async throws -> String {
        guard let frames = UDS.isotpFrames(bytes) else { return try await adapter.command(UDS.request(bytes), seconds: 8) }
        _ = try? await adapter.command("ATCAF0", seconds: 3)
        _ = try? await adapter.command("ATFCSM0", seconds: 3) // by-hand TX manages flow control itself (as CarCoding does)
        func restore() async {
            _ = try? await adapter.command("ATR1", seconds: 3)
            _ = try? await adapter.command("ATFCSM 1", seconds: 3)
            _ = try? await adapter.command("ATCAF1", seconds: 3)
        }
        do {
            // First frame: the ECU answers with a flow-control frame (3x). 0x32 means it cannot accept the message.
            let flow = UDS.flowControl(try await adapter.command(frames[0], seconds: 5))
            if flow?.flag == 0x2 { await restore(); throw OBDError.rejected(UDS.reason(0x22)) }
            let blockSize = flow?.blockSize ?? 0
            let consecutive = Array(frames.dropFirst())
            var reply = ""
            var responsesOn = true
            for (index, frame) in consecutive.enumerated() {
                let last = index == consecutive.count - 1
                let boundary = blockSize > 0 && !last && (index + 1) % blockSize == 0
                let wantResponses = last || boundary
                if wantResponses != responsesOn {
                    _ = try? await adapter.command(wantResponses ? "ATR1" : "ATR0", seconds: 2)
                    responsesOn = wantResponses
                }
                reply = try await adapter.command(frame, seconds: last ? 8 : 2)
                if boundary, UDS.flowControl(reply)?.flag == 0x2 { await restore(); throw OBDError.rejected(UDS.reason(0x22)) }
            }
            await restore()
            // The write reply arrives as a raw single frame; strip its ISO-TP PCI to a plain 6E/7F line.
            return UDS.singleFrame(reply).map(UDS.hex) ?? reply
        } catch {
            await restore()
            throw error
        }
    }

    /// VAG login: UDS SecurityAccess level 3, key = seed + code. Returns false when the module offers no login
    /// (as on SFD-protected units), so a later refusal can be explained; throws for a wrong code or a lock-out.
    private func securityLogin(code: UInt32) async throws -> Bool {
        let raw = try await adapter.command("27 03", seconds: 4)
        if let nrc = UDS.negative(raw, service: 0x27) {
            switch nrc {
            case 0x36: throw CodingAccessError.lockedOut
            case 0x37: throw CodingAccessError.wait
            case 0x11, 0x12, 0x7E, 0x7F: return false
            default: throw OBDError.rejected(UDS.reason(nrc))
            }
        }
        guard let seed = UDS.security(raw, level: 0x03) else { throw OBDError.noData }
        if seed.allSatisfy({ $0 == 0 }) { return true } // already unlocked in this session
        let reply = try await adapter.command(UDS.request([0x27, 0x04] + UDS.loginKey(seed: seed, code: code)), seconds: 4)
        if let nrc = UDS.negative(reply, service: 0x27) {
            switch nrc {
            case 0x35: throw CodingAccessError.wrongCode
            case 0x36: throw CodingAccessError.lockedOut
            case 0x37: throw CodingAccessError.wait
            default: throw OBDError.rejected(UDS.reason(nrc))
            }
        }
        guard UDS.security(reply, level: 0x04) != nil else { throw OBDError.noData }
        return true
    }

    /// Back to the default session and functional addressing for live data (as otosinyal: 10 01, then reset).
    private func endCodingSession() async {
        for command in ["10 01", "ATFCSM 0", "ATCRA", "ATSH 7DF"] {
            _ = try? await adapter.command(command, seconds: 3)
        }
    }

    /// Sets the module request/response header for the duration of `work`, then restores functional addressing.
    private func codingSession<T>(module: CodingModule, _ work: () async throws -> T) async throws -> T {
        guard connected else { throw OBDError.disconnected }
        let address = (module.address ?? "").filter(\.isHexDigit)
        guard address.count == 3 else { throw OBDError.unsupported } // 11-bit ISO 15765-4; 29-bit needs on-car work
        // One coding session at a time: the screen can open identity, read and write tasks together, and overlapping
        // adapter commands throw "busy". Wait for any running session to finish (no suspension between the check and
        // the claim, so on the main actor this can't double-claim).
        while codingActive {
            try await Task.sleep(nanoseconds: 120_000_000)
            try Task.checkCancellation()
            guard connected else { throw OBDError.disconnected }
        }
        codingActive = true
        defer { codingActive = false }
        poller?.cancel()
        adapter.recording = true
        adapter.note("— Modül \(module.name) · adres \(address)→\(module.response ?? "?")")
        defer {
            adapter.recording = false
            if foreground, connected { startPolling(epoch) }
        }
        _ = try await adapter.command("ATSH " + address, seconds: 3)
        if let response = module.response?.filter(\.isHexDigit), response.count == 3 {
            _ = try await adapter.command("ATCRA " + response, seconds: 3)
        }
        // As otosinyal: long messages and CAN auto-formatting on, and ISO-TP flow control sent to the module's own
        // request ID (VAG pairs like 70E/778 are not the ELM's default "response − 8"), so long-coding reads and
        // writes travel in full.
        for setting in ["ATAL", "ATCAF1", "ATCFC1", "ATFCSH " + address, "ATFCSD 30 00 00", "ATFCSM 1"] {
            _ = try? await adapter.command(setting, seconds: 3)
        }
        // Many ECUs accept WriteDataByIdentifier only after an extended diagnostic session (UDS 0x10 0x03).
        // Best-effort: a module that is happy in the default session may reject this, which is fine.
        _ = try? await adapter.command("10 03", seconds: 3)
        // Once per module and connection: log what the module is (part number, software, ASAM dataset), so a
        // feature the module refuses can be matched against the right module variant.
        if !identified.contains(module.id) {
            identified.insert(module.id)
            var identity: (part: String?, dataset: String?) = (nil, nil)
            for (did, label) in [("F187", "Parça no"), ("F189", "Yazılım"), ("F191", "Donanım"), ("F19E", "ASAM veri seti"), ("F1A2", "ASAM sürümü")] {
                guard let raw = try? await adapter.command(UDS.read(did: did), seconds: 3) else { continue }
                if let data = try? UDS.payload(raw, service: 0x62, did: did) {
                    let text = String(decoding: data.filter { (32...126).contains($0) }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    adapter.note("ℹ︎ \(label) (\(did)): \(text.isEmpty ? UDS.hex(data) : text)")
                    if did == "F187", !text.isEmpty { identity.part = text.replacingOccurrences(of: " ", with: "") }
                    if did == "F19E", !text.isEmpty { identity.dataset = text }
                }
            }
            identities[module.id] = identity
        }
        let result: T
        do { result = try await work() }
        catch {
            adapter.note("✗ \(error.localizedDescription)")
            await endCodingSession()
            throw error
        }
        await endCodingSession()
        return result
    }
}
