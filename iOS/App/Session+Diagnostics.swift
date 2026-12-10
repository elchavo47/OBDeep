import Foundation
import SwiftUI
import UIKit

extension Session {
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

    func saveReport(_ result: Report) {
        report = result
        garage.reports[historyKey] = Array(([result] + history).prefix(50))
    }

    func readReport(_ token: UUID) async throws -> Report {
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

    func scanCheck(_ token: UUID) throws {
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
        moduleScanLog = ""
        let modules = DiagModule.forBrand(vehicle?.brand ?? "")
        moduleProgress = (0, modules.count, "")
        job = Task {
            await currentPoller?.value
            // ATCFC1 turns ON CAN auto flow control: without it the adapter never sends the flow-control frame, so a
            // multi-frame 19 02 reply (a module with several DTCs — e.g. BCM 09 with 5, dashboard 17 with 2) stalls
            // after the first frame and the module looks empty, while single-DTC modules (single frame) still read.
            for setting in ["ATAL", "ATCAF1", "ATCFC1"] { _ = try? await adapter.command(setting, seconds: 3) }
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
                let filter = (try? await adapter.command("ATCRA " + module.response, seconds: 3)) ?? "(yanıt yok)"
                _ = try? await adapter.command("ATFCSH " + module.request, seconds: 3)
                // Flow-control mode 1 only after its header (ATFCSH) and data (ATFCSD) exist: an adapter refuses
                // ATFCSM 1 while no FC header is defined. Sent once at scan start, that refusal left the FIRST scan
                // with automatic flow control (sent to response-8, which VAG modules ignore), so every multi-frame
                // 19 02 reply stopped after its first frame and only single-frame modules showed faults; a second
                // scan worked because the header from the first one was still set.
                let flow = (try? await adapter.command("ATFCSM 1", seconds: 3)) ?? "(yanıt yok)"
                // Open an extended diagnostic session, then read DTCs with status mask 0xAE — NOT 0xFF. Several
                // VAG modules report nothing to 0xFF but return their faults to 0xAE, and some answer 19 02 only
                // inside 10 03. Example: the climate ECU (714->7B0) replies 59 02 19 05 06 06 09 to 19 02 AE but
                // is silent to 19 02 FF.
                let session = (try? await adapter.command("10 03", seconds: 4)) ?? "(yanıt yok)"
                var reply = try? await adapter.command("19 02 AE", seconds: 6)
                var note = ""
                // A multi-frame reply that arrived short (fewer bytes than its length header) is asked for once more.
                if let first = reply, Self.incompleteMultiFrame(first) {
                    note = "  eksik geldi, tekrar istendi: \(Self.oneLine(first))\n"
                    _ = try? await adapter.command("ATFCSM 1", seconds: 3)
                    reply = try? await adapter.command("19 02 AE", seconds: 6)
                }
                moduleScanLog += "\n[\(module.code)] \(module.name) \(module.request)→\(module.response)\n"
                    + "  ATCRA: \(Self.oneLine(filter))  ATFCSM 1: \(Self.oneLine(flow))\n  10 03: \(Self.oneLine(session))\n" + note
                    + "  19 02 AE: \(reply.map(Self.oneLine) ?? "(zaman aşımı)")\(reply.map { Self.incompleteMultiFrame($0) } == true ? "  (EKSİK)" : "")\n"
                guard let raw = reply else { continue }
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
            // Last known engine speed (the poller pauses during the scan): shows whether the engine was running.
            let rpm = samples[12].map { "\(Int($0.value))" } ?? "?"
            moduleScanLog = "OBDeep ham modül taraması · \(Date().formatted(date: .abbreviated, time: .standard)) · devir: \(rpm)\n" + moduleScanLog
            moduleProgress = nil
            working = false
            startPolling(token)
        }
    }

    /// Clears the stored trouble codes of ONE module found by `scanModules` (UDS 14 FF FF FF — clear all groups),
    /// then re-reads 19 02 AE to show what remains. This is the piece the module scan was missing: the scan is
    /// read-only, so faults could be seen but not cleared per module. A standard clear needs no SecurityAccess —
    /// ignition on is enough — but a live fault or a permanent (kalıcı) DTC can come straight back, which the
    /// result message makes explicit.
    func clearModuleFaults(_ module: DiagModule) {
        if demo {
            moduleResults = moduleResults.map { $0.module.code == module.code ? ModuleScanResult(module: $0.module, codes: []) : $0 }
            message = "\(module.name): hatalar silindi (demo)."
            return
        }
        guard connected, !working else { return }
        let token = epoch
        let currentPoller = poller
        currentPoller?.cancel()
        working = true
        cancelScan = false
        moduleProgress = (0, 1, module.name)
        job = Task {
            await currentPoller?.value
            // ATCFC1 turns ON CAN auto flow control: without it the adapter never sends the flow-control frame, so a
            // multi-frame 19 02 reply (a module with several DTCs — e.g. BCM 09 with 5, dashboard 17 with 2) stalls
            // after the first frame and the module looks empty, while single-DTC modules (single frame) still read.
            for setting in ["ATAL", "ATCAF1", "ATCFC1"] { _ = try? await adapter.command(setting, seconds: 3) }
            // Same addressing the scan uses, including the BMW gateway's extended-address byte on flow control.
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
            _ = try? await adapter.command("ATFCSM 1", seconds: 3) // only valid once ATFCSH/ATFCSD are set
            // Many modules only accept the clear inside an extended session.
            _ = try? await adapter.command("10 03", seconds: 4)
            let clearRaw = try? await adapter.command("14 FF FF FF", seconds: 8)
            let cleared = clearRaw.map { UDS.cleared($0) } ?? false
            // Confirm by re-reading the module's DTCs the same way the scan does.
            _ = try? await adapter.command("10 03", seconds: 4)
            var remaining: [UDSTroubleCode]?
            if let reread = try? await adapter.command("19 02 AE", seconds: 6) {
                remaining = UDS.troubleCodes(reread)
            }
            for command in ["ATCEA", "ATFCSM 0", "ATCRA", "ATSH 7DF"] { _ = try? await adapter.command(command, seconds: 3) }
            guard token == epoch else { return }
            if let remaining {
                moduleResults = moduleResults.map { $0.module.code == module.code ? ModuleScanResult(module: $0.module, codes: remaining) : $0 }
            }
            if cleared {
                message = (remaining?.isEmpty ?? true)
                    ? "\(module.name): hatalar silindi."
                    : "\(module.name): silme kabul edildi ama bazı hatalar hâlâ var (aktif/kalıcı arıza olabilir)."
            } else {
                message = "\(module.name): modül silmeyi kabul etmedi."
            }
            moduleProgress = nil
            working = false
            startPolling(token)
        }
    }

    // MARK: Demo mode

    /// Simulated DTC scan / clear. Builds a report from `demoCodes` without touching an ECU or the saved history.
    func demoScan(clear: Bool) {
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
    func demoStep(_ t: Double) {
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
        voltageAt = Date()
        lastLatency = 0
    }

    /// A raw adapter reply on one line, for the shareable scan log ("\r" frames joined with " | ").
    static func oneLine(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: " | ").replacingOccurrences(of: "\n", with: " | ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " |>"))
    }

    /// True when an ELM multi-frame reply is shorter than its own length header (e.g. "013" = 19 bytes but only frame
    /// "0:" arrived): the module's consecutive frames were not received, so the message cannot be trusted.
    static func incompleteMultiFrame(_ raw: String) -> Bool {
        let lines = raw.uppercased().components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let header = lines.first(where: { $0.count == 3 && $0.allSatisfy(\.isHexDigit) }),
              let declared = Int(header, radix: 16) else { return false }
        var received = 0
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), line[..<colon].count == 1 else { continue }
            received += line[line.index(after: colon)...].filter(\.isHexDigit).count / 2
        }
        return received < declared
    }
}
