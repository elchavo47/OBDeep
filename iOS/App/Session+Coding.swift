import Foundation
import SwiftUI
import UIKit

extension Session {
    // MARK: Auto vehicle identification

    /// After a fresh connection, if the active vehicle has no catalogue match yet, read the VIN in the
    /// background and set the generation from a unique match — so the user never has to open the editor and
    /// run "find VIN" by hand. The VIN is NOT stored in the garage (privacy): it lives in `sessionVIN` for this connection
    /// only, so coding can use it; only the matched catalogue id/name are
    /// written, straight into the garage array to avoid `saveVehicle`'s active-vehicle disconnect. Silent on
    /// ambiguity or no match: the manual editor still covers those.
    func autoIdentifyVehicle() {
        guard connected, !emulated, let active = garage.active,
              let current = garage.vehicles.first(where: { $0.id == active }),
              current.catalogID == nil || (current.vin ?? "").isEmpty else { return }
        Task {
            guard let vin = try? await readVIN(), ELM.isVIN(vin) else { return }
            // Kept for this connection only, so coding works without a manual "find VIN" (cleared on disconnect).
            if connected, garage.active == active { sessionVIN = vin.uppercased() }
            guard current.catalogID == nil else { return }
            let matches = VINResolver.resolve(vin, in: await VehicleCatalog.shared.makes(),
                                              currentYear: Calendar.current.component(.year, from: Date())).matches
            guard matches.count == 1, let match = matches.first,
                  connected, garage.active == active,
                  let index = garage.vehicles.firstIndex(where: { $0.id == active }),
                  garage.vehicles[index].catalogID == nil else { return }
            garage.vehicles[index].brand = match.make
            garage.vehicles[index].model = match.model
            garage.vehicles[index].catalogID = match.generation.id
            garage.vehicles[index].catalogName = match.generation.name
            if garage.vehicles[index].year.isEmpty, let range = match.generation.range,
               range.lowerBound == range.upperBound {
                garage.vehicles[index].year = String(range.lowerBound)
            }
            adapter.note("Araç VIN ile otomatik tanındı: \(match.make) \(match.generation.name)")
        }
    }

    // MARK: Central backup restore

    /// VAG group car (or no brand set, the common case for this VAG-first app): the only make the legacy
    /// identification-block restore path is meant for.
    var isVAGCar: Bool {
        let b = (vehicle?.brand ?? "").lowercased()
        return b.isEmpty || ["volkswagen", "vw", "audi", "seat", "cupra", "skoda", "škoda", "porsche", "bentley"].contains { b.contains($0) }
    }

    /// Restores a backed-up coding value from the central Settings list onto the car it was taken from. A backup that
    /// carries its server operation is restored through the server (`prepareRestore`): signed plan, the ECU's own
    /// write recipe, server-side verification. Older backups without one fall back to the VAG path, VAG cars only.
    /// Returns the observed value; throws if it does not match the backup.
    func restoreCodingBackup(_ entry: CodingBackupEntry) async throws -> [UInt8] {
        guard connected else { throw OBDError.disconnected }
        // Bind the restore to the car the backup was taken from: never write one car's saved value onto another, even
        // if the same module/DID exists on both. The current VIN must match the backup's VIN (OB-01).
        let currentVin = codingVIN.uppercased()
        guard !entry.vin.isEmpty, currentVin == entry.vin.uppercased() else {
            throw OBDError.rejected("Bu yedek başka bir araca ait. Yalnızca yedeğin alındığı araçta geri yüklenebilir.")
        }
        guard case .ok(let c) = codingReadiness() else { throw OBDError.rejected("Araç kodlamaya hazır değil") }
        guard let identifier = ELM.hex(entry.did), identifier.count == 2 else { throw OBDError.invalid }
        let module = CodingModule(id: entry.moduleID, name: entry.moduleName, address: entry.address,
                                  response: entry.response, login: entry.login)
        let login = entry.login.flatMap { UInt32($0) }
        if let operation = entry.operation {
            let read = "22 \(entry.did.prefix(2)) \(entry.did.suffix(2))"
            let current = try await codingRead(module: module, read: read, did: entry.did)
            guard current != entry.value else { return current }
            adapter.note("YEDEKTEN GERİ YÜKLEME (sunucu planı): \(entry.moduleName) · DID \(entry.did)")
            let plan = try await codingAccount.prepareRestore(operation: operation, current: UDS.hex(current), vin: currentVin,
                                                              speed: c.speed, rpm: c.rpm, millivolts: c.millivolts)
            var observed: [UInt8]?
            do {
                observed = try await codingWrite(module: module, command: plan.command, did: entry.did, login: login, profile: plan.profile)
            } catch {
                _ = try? await codingAccount.confirmWrite(operation: plan.operation, observed: nil)
                throw error
            }
            let state = try await codingAccount.confirmWrite(operation: plan.operation, observed: observed.map(UDS.hex))
            guard state == "verified", let observed, observed == entry.value else {
                throw OBDError.rejected("Geri okunan değer yedekle uyuşmuyor")
            }
            return observed
        }
        guard isVAGCar else {
            throw OBDError.rejected(String(localized: "Bu yedek sunucu planı olmadan alınmış; VAG dışı araçta doğrudan geri yüklenemez."))
        }
        let command = UDS.request([0x2E] + identifier + entry.value)
        adapter.note("YEDEKTEN GERİ YÜKLEME: \(entry.moduleName) · DID \(entry.did) · hedef=\(UDS.hex(entry.value))")
        let observed = try await codingWriteTest(module: module, command: command, did: entry.did,
                                                 login: login, mode: .vagFingerprintSecure)
        guard observed == entry.value else { throw OBDError.rejected("Geri okunan değer yedekle uyuşmuyor") }
        return observed
    }

    // MARK: Coding write (car side)

    /// Explicit transport/session combinations exposed only by the coding test buttons. The normal write button
    /// keeps using `codingWrite` and its automatic recovery path unchanged.
    enum CodingWriteTestMode: String, Equatable {
        case nativeReadFirst
        case manualReadFirst
        case manualDirect
        case vagFingerprintSecure
        case vagFingerprintNoLogin

        var logName: String {
            switch self {
            case .nativeReadFirst: return "Native ELM · okuma → login → 2E"
            case .manualReadFirst: return "Manuel ISO-TP · okuma → login → 2E"
            case .manualDirect: return "Manuel ISO-TP · temiz oturum → login → 2E"
            case .vagFingerprintSecure: return "VAG hazırlık · login → F199 → F198 → 2E"
            case .vagFingerprintNoLogin: return "VAG hazırlık · F199 → F198 → 2E (loginsiz)"
            }
        }
    }

    struct CodingConditions {
        let speed: Int
        let rpm: Int
        let millivolts: Int
    }

    enum CodingAccessError: LocalizedError {
        case wrongCode, lockedOut, wait, sfd, notEnough, denied, noModule, noService, slowAdapter
        case integrityBlocked
        case unknownData(String)
        var errorDescription: String? {
            switch self {
            case .integrityBlocked: return String(localized: "Güvenlik kontrolü başarısız. Fiziksel yazma durduruldu.")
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

    /// Returns the live preconditions, or a reason when coding must not proceed. `engineMayRun` is for light channel
    /// (Leuchte) writes, which the BCM accepts with the engine idling: the car must still stand still (the server
    /// enforces the same, up to idle-range RPM).
    func codingReadiness(engineMayRun: Bool = false) -> CodingReadiness {
        guard connected, !working else { return .blocked(String(localized: "Önce araca bağlan.")) }
        // The virtual ECU has no live bus; treat its preconditions as satisfied so the flow can be walked offline.
        if emulated { return .ok(CodingConditions(speed: 0, rpm: 0, millivolts: 12400)) }
        // Fail-closed: a precondition that cannot be read live, fresh and finite blocks the write. A missing reading
        // is NOT treated as zero (that would let a write through when the bus is silent or the car is moving but the
        // PID did not arrive). Values are checked unrounded so a small positive speed/RPM is never rounded down to 0.
        // Fail-closed: a reading must be finite AND fresh — its age in [0, 6). A future timestamp (negative age) is
        // treated as not-fresh, so a bad clock or stale/garbage sample can't be accepted as live.
        func fresh(_ pid: Int) -> Double? {
            guard let sample = samples[pid], sample.value.isFinite else { return nil }
            let age = Date().timeIntervalSince(sample.date)
            guard age >= 0, age < 6 else { return nil }
            return sample.value
        }
        guard let speed = fresh(13) else { return .blocked(String(localized: "Hız verisi okunamıyor. Kodlama için canlı hız gerekli.")) }
        guard speed >= 0 else { return .blocked(String(localized: "Hız verisi geçersiz. Kodlama için güvenilir hız gerekli.")) }
        guard speed <= 0 else { return .blocked(String(localized: "Araç hareket halinde. Kodlama için araç durmalı.")) }
        guard let rpm = fresh(12) else { return .blocked(String(localized: "Devir verisi okunamıyor. Kodlama için canlı devir gerekli.")) }
        guard rpm >= 0 else { return .blocked(String(localized: "Devir verisi geçersiz. Kodlama için güvenilir devir gerekli.")) }
        guard engineMayRun || rpm <= 0 else { return .blocked(String(localized: "Motor çalışıyor. Kontağı aç, motoru kapat.")) }
        guard !engineMayRun || rpm <= 2000 else { return .blocked(String(localized: "Devir çok yüksek. Motor rölantideyken ya da kapalıyken yaz.")) }
        guard let v = voltage, let at = voltageAt, case let voltageAge = Date().timeIntervalSince(at), voltageAge >= 0, voltageAge < 6, v.isFinite else {
            return .blocked(String(localized: "Akü voltajı okunamıyor. Kodlama için güncel voltaj gerekli."))
        }
        let mv = Int((v * 1000).rounded())
        guard (11500...15500).contains(mv) else { return .blocked(String(localized: "Akü voltajı kodlama için uygun değil.")) }
        return .ok(CodingConditions(speed: Int(speed.rounded()), rpm: Int(rpm.rounded()), millivolts: mv))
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
    func codingWrite(module: CodingModule, command: String, did: String, login: UInt32? = nil,
                     profile: CodingWriteProfile? = nil) async throws -> [UInt8] {
        try await codingSession(module: module) {
            if !self.emulated {
                let gate = IntegrityGuard.quickWriteGate()
                if let report = gate.report {
                    Task { _ = await self.codingAccount.reportIntegrity(kind: report.threat.rawValue, detail: report.detail) }
                }
                if (IntegrityGuard.scan()?.threat.hardBlock ?? false) || gate.blocksWrite {
                    throw CodingAccessError.integrityBlocked
                }
            }
            if let profile {
                return try await self.codingWriteProfiled(command: command, did: did, login: login, profile: profile)
            }
            var loginOffered = true
            var reply = ""
            let want = command.split(separator: " ").compactMap { UInt8($0, radix: 16) }.dropFirst(3).map { $0 }
            // Order VAG clusters accept: extended session, read the block in-session, then the F199/F198 workshop
            // fingerprint with NO SecurityAccess, then the coding 2E. No 27 login anywhere. So stage 0 = read →
            // fingerprint (no login) → 2E. Only if the module actually refuses (7F 2E 33/35 security, or 24
            // sequence) does stage 1 add a login before the same steps.
            for stage in 0..<2 {
                if stage > 0 {
                    _ = try? await self.adapter.command("10 01", seconds: 3)
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    _ = try? await self.adapter.command("10 03", seconds: 3)
                }
                _ = try? await self.adapter.command(UDS.read(did: did), seconds: 6)
                if stage >= 1, let login { loginOffered = try await self.securityLogin(code: login) }
                try? await self.sendVagCodingFingerprint()
                reply = try await self.sendCodingWrite(command, did: did)
                let up = reply.uppercased()
                if up.contains("ERR") || up.contains("BUFFER") || up.contains("?") { throw CodingAccessError.slowAdapter }
                let neg = UDS.negative(reply, service: 0x2E)
                if neg == 0x24 || neg == 0x33 || neg == 0x35 {
                    if await self.writeLanded(did: did, want: want) { reply = "6E " + String(did.prefix(2)) + " " + String(did.suffix(2)); break }
                    if stage < 1 { continue } // escalate: add a login, then the same fingerprint + 2E
                }
                break
            }
            reply = try await self.resolvePendingWrite(reply, did: did, want: want)
            if UDS.negative(reply, service: 0x2E) == 0x33 {
                guard login != nil else { throw CodingAccessError.denied }
                throw loginOffered ? CodingAccessError.notEnough : CodingAccessError.sfd
            }
            _ = try UDS.payload(reply, service: 0x6E, did: did) // positive 6E or throws .rejected(reason)
            let back = try await self.adapter.command(UDS.read(did: did), seconds: 6)
            return try UDS.payload(back, service: 0x62, did: did)
        }
    }

    /// Executes an OEM/ECU-specific recipe supplied in the encrypted and signed write plan.  This is intentionally
    /// data-driven: a Ford, BMW or Stellantis ECU can select its own session, SecurityAccess level, prerequisite
    /// routines and transport without adding another make-specific `if` to the app. Legacy plans never enter here.
    private func codingWriteProfiled(command: String, did: String, login: UInt32?,
                                     profile: CodingWriteProfile) async throws -> [UInt8] {
        // The server sends the 2E spaced ("2E 06 00 …"); ELM.hex only reads packed hex.
        guard let target = ELM.hex(command.filter { !$0.isWhitespace }), target.count >= 4, target.count <= 4095,
              target[0] == 0x2E, UDS.hex(Array(target[1...2])).caseInsensitiveCompare(did) == .orderedSame else {
            throw OBDError.invalid
        }
        if let expected = profile.expectedDataLength, target.count - 3 != expected {
            adapter.note("✗ Profil veri uzunluğu uyuşmuyor · beklenen=\(expected) gelen=\(target.count - 3)")
            throw OBDError.invalid
        }

        let session = try validatedProfileCommand(profile.sessionCommand ?? "10 03", allowedServices: [0x10])
        adapter.note("YAZMA PROFİLİ: \(profile.name ?? "özel ECU") · oturum=\(UDS.request(session)) · taşıma=\(profile.transport.rawValue)")
        var lastReply = ""
        var needsFingerprint = false
        for attempt in 0...profile.retries {
            if attempt > 0 { adapter.note("Profil yeniden deneme \(attempt + 1)/\(profile.retries + 1) · temiz oturum") }
            _ = try? await adapter.command("10 01", seconds: 3)
            try? await Task.sleep(nanoseconds: 80_000_000)
            let sessionReply = try await adapter.command(UDS.request(session), seconds: 5)
            try validatePositive(sessionReply, request: session, expected: nil)

            if profile.readBeforeSecurity {
                adapter.note("Profil sırası: DID oku → güvenlik → ön adımlar → yaz")
                let read = try await adapter.command(UDS.read(did: did), seconds: 6)
                _ = try UDS.payload(read, service: 0x62, did: did)
            } else {
                adapter.note("Profil sırası: güvenlik → ön adımlar → yaz")
            }

            if let security = profile.security {
                try await executeProfileSecurity(security, fallbackCode: login)
            } else if let login {
                _ = try await securityLogin(code: login)
            }
            try await executeProfileSteps(profile.preWrite, phase: "yazma öncesi")
            // Safety net: a module still answering 0x24 is usually missing the workshop fingerprint; add it on retry.
            if needsFingerprint { try? await sendVagCodingFingerprint() }

            lastReply = try await sendProfiledWrite(target, did: did, transport: profile.transport)
            if UDS.negative(lastReply, service: 0x2E) == 0x24, attempt < profile.retries {
                if await writeLanded(did: did, want: Array(target.dropFirst(3))) { break }
                needsFingerprint = true
                continue
            }
            break
        }

        lastReply = await resolvePendingWrite(lastReply, did: did, want: Array(target.dropFirst(3)))
        if UDS.negative(lastReply, service: 0x2E) == 0x33 { throw CodingAccessError.notEnough }
        _ = try UDS.payload(lastReply, service: 0x6E, did: did)
        try await executeProfileSteps(profile.postWrite, phase: "yazma sonrası")
        let back = try await adapter.command(UDS.read(did: did), seconds: 6)
        return try UDS.payload(back, service: 0x62, did: did)
    }

    private func validatedProfileCommand(_ command: String, allowedServices: Set<UInt8>? = nil) throws -> [UInt8] {
        // Profiles carry spaced hex ("10 03", the server accepts both forms); ELM.hex only reads packed hex.
        let packed = command.filter { !$0.isWhitespace }
        guard let bytes = ELM.hex(packed), !bytes.isEmpty, bytes.count <= 4095,
              allowedServices?.contains(bytes[0]) ?? true else { throw OBDError.invalid }
        return bytes
    }

    private func executeProfileSecurity(_ security: CodingWriteProfile.Security,
                                        fallbackCode: UInt32?) async throws {
        switch security.algorithm.lowercased() {
        case "none", "":
            adapter.note("Profil güvenliği: yok")
        case "vag_additive":
            guard let code = security.code ?? fallbackCode else { throw CodingAccessError.wrongCode }
            let level = security.level ?? 0x03
            guard level & 1 == 1, level < 0x7F else { throw OBDError.invalid }
            adapter.note("Profil güvenliği: 27 \(String(format: "%02X", level))/\(String(format: "%02X", level + 1)) · vag_additive")
            _ = try await securityLogin(code: code, level: level)
        default:
            adapter.note("✗ Desteklenmeyen güvenlik algoritması: \(security.algorithm)")
            throw OBDError.unsupported
        }
    }

    private func executeProfileSteps(_ steps: [CodingWriteProfile.Step], phase: String) async throws {
        for (index, step) in steps.enumerated() {
            do {
                let request = try validatedProfileCommand(step.command)
                // Second safety boundary next to the server's: a signed profile may only run the services a coding
                // step needs (no extra 2E, no routines, no programming session) — see UDS.profileStepAllowed.
                guard UDS.profileStepAllowed(request, postWrite: phase == "yazma sonrası") else {
                    adapter.note("✗ Profil \(phase) adımı izinli değil: \(UDS.request(request))")
                    throw OBDError.rejected(String(localized: "Yazma profili izinli olmayan bir komut içeriyor; yazma yapılmadı."))
                }
                adapter.note("Profil \(phase) \(index + 1)/\(steps.count): \(UDS.request(request))")
                let response: String
                if request.count > 7 {
                    response = try await sendManualMultiFrame(request)
                } else {
                    response = try await adapter.command(UDS.request(request), seconds: UInt64((step.timeoutMs + 999) / 1000))
                }
                let expected = try step.expect.map { try validatedProfileCommand($0) }
                try validatePositive(response, request: request, expected: expected)
                if step.delayAfterMs > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(step.delayAfterMs) * 1_000_000)
                }
            } catch {
                if step.optional {
                    adapter.note("Profil \(phase) \(index + 1): opsiyonel adım reddedildi · \(error.localizedDescription)")
                    continue
                }
                throw error
            }
        }
    }

    /// Validates the positive response using an explicit prefix when supplied, otherwise the UDS service's standard
    /// echo fields. A negative response is always surfaced with its NRC instead of being mistaken for transport loss.
    private func validatePositive(_ raw: String, request: [UInt8], expected: [UInt8]?) throws {
        // 0x78 only means "response pending". Some adapters buffer it together with the final answer, so never
        // turn a valid final positive response into a false failure merely because the pending frame came first.
        if let negative = UDS.messages(raw).first(where: {
            $0.count >= 3 && $0[0] == 0x7F && $0[1] == request[0] && $0[2] != 0x78
        }) {
            throw OBDError.rejected(UDS.reason(negative[2]))
        }
        let prefix: [UInt8]
        if let expected, !expected.isEmpty {
            prefix = expected
        } else {
            let sid = request[0] &+ 0x40
            switch request[0] {
            case 0x10, 0x11, 0x27, 0x28, 0x3E, 0x85 where request.count >= 2:
                prefix = [sid, request[1] & 0x7F]
            case 0x22, 0x2E, 0x2F where request.count >= 3:
                prefix = [sid, request[1], request[2]]
            case 0x31 where request.count >= 4:
                prefix = [sid, request[1] & 0x7F, request[2], request[3]]
            default:
                prefix = [sid]
            }
        }
        guard UDS.messages(raw).contains(where: { Array($0.prefix(prefix.count)) == prefix }) else { throw OBDError.noData }
    }

    private func sendProfiledWrite(_ bytes: [UInt8], did: String,
                                   transport: CodingWriteProfile.Transport) async throws -> String {
        switch transport {
        case .automatic:
            return try await sendCodingWrite(UDS.request(bytes), did: did)
        case .manualISOtp:
            adapter.note("profil taşıma: Manuel ISO-TP")
            return bytes.count > 7 ? try await sendManualMultiFrame(bytes) : try await adapter.command(UDS.request(bytes), seconds: 8)
        case .nativeELM:
            adapter.note("profil taşıma: Native ELM")
            let reply = try await adapter.command(UDS.request(bytes), seconds: 12)
            let upper = reply.uppercased()
            if upper.contains("ERR") || upper.contains("BUFFER") || upper.contains("?") { throw CodingAccessError.slowAdapter }
            return reply
        case .stpx:
            guard bytes.count > 7 else { return try await adapter.command(UDS.request(bytes), seconds: 8) }
            adapter.note("profil taşıma: STPX")
            let hex = UDS.hex(bytes)
            _ = try? await adapter.command("STCSEGT1", seconds: 3)
            let reply = try await adapter.command("STPX d:\(hex), t:500", seconds: 15)
            if reply.contains("?") || reply.uppercased().contains("ERR") { throw CodingAccessError.slowAdapter }
            return reply
        }
    }

    /// Runs one deliberately fixed write route so an adapter/ECU combination can be diagnosed on the car. This is
    /// separate from `codingWrite`: the normal automatic button and its fallback/retry behaviour stay untouched.
    /// Every test starts from default session, enters extended session and then follows exactly the selected order.
    func codingWriteTest(module: CodingModule, command: String, did: String, login: UInt32? = nil,
                         mode: CodingWriteTestMode) async throws -> [UInt8] {
        try await codingSession(module: module) {
            if !self.emulated {
                let gate = IntegrityGuard.quickWriteGate()
                if let report = gate.report {
                    Task { _ = await self.codingAccount.reportIntegrity(kind: report.threat.rawValue, detail: report.detail) }
                }
                if (IntegrityGuard.scan()?.threat.hardBlock ?? false) || gate.blocksWrite {
                    throw CodingAccessError.integrityBlocked
                }
            }
            self.adapter.note("TEST YAZMA MODU: \(mode.logName)")
            _ = try? await self.adapter.command("10 01", seconds: 3)
            try? await Task.sleep(nanoseconds: 80_000_000)
            _ = try? await self.adapter.command("10 03", seconds: 3)

            switch mode {
            case .nativeReadFirst, .manualReadFirst:
                self.adapter.note("Test sırası: DID oku → güvenlik → yaz")
                _ = try? await self.adapter.command(UDS.read(did: did), seconds: 6)
            case .manualDirect:
                self.adapter.note("Test sırası: güvenlik → doğrudan yaz (arada DID okuma yok)")
            case .vagFingerprintSecure:
                self.adapter.note("Test sırası: güvenlik → F199 tarih → F198 tester kimliği → yaz")
            case .vagFingerprintNoLogin:
                self.adapter.note("Test sırası: F199 tarih → F198 tester kimliği → yaz (27 güvenlik yok)")
            }

            if mode == .vagFingerprintNoLogin {
                self.adapter.note("TEST güvenlik: 27 servisi atlandı")
            } else if let login {
                _ = try await self.securityLogin(code: login)
            }

            switch mode {
            case .vagFingerprintSecure:
                // ODIS engineering traces: unlock, then date and tester ID before the protected write.
                try await self.sendVagCodingFingerprint()
            case .vagFingerprintNoLogin:
                // OBDeleven traffic on MQB modules: date, then tester ID, then the target coding/adaptation DID.
                try await self.sendVagCodingFingerprint()
            default:
                break
            }

            let reply: String
            switch mode {
            case .nativeReadFirst:
                self.adapter.note("TEST taşıma: yalnız Native ELM firmware")
                reply = try await self.adapter.command(command, seconds: 10)
            case .manualReadFirst, .manualDirect, .vagFingerprintSecure, .vagFingerprintNoLogin:
                let bytes = command.split(separator: " ").compactMap { UInt8($0, radix: 16) }
                self.adapter.note("TEST taşıma: yalnız Manuel ISO-TP")
                reply = try await self.sendManualMultiFrame(bytes)
            }

            let up = reply.uppercased()
            if reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || up.contains("ERR") ||
                up.contains("BUFFER") || up.contains("?") {
                throw CodingAccessError.slowAdapter
            }
            // The ECU may answer 2E with 7F 2E 78 (response pending) and only then the positive 6E, sometimes buffered
            // together. Like codingWrite, wait it out and confirm by read-back instead of mis-reading it as no data.
            let want = Array(command.split(separator: " ").compactMap { UInt8($0, radix: 16) }.dropFirst(3))
            let settled = try await self.resolvePendingWrite(reply, did: did, want: want)
            _ = try UDS.payload(settled, service: 0x6E, did: did)
            let back = try await self.adapter.command(UDS.read(did: did), seconds: 6)
            return try UDS.payload(back, service: 0x62, did: did)
        }
    }

    /// RCR-RP (0x78): the ECU accepted the request and is still applying it; the positive 6E arrives within P2*. A
    /// single read may hold only the 0x78, which would otherwise surface as "ECU veri döndürmedi". Wait it out and
    /// confirm the write by reading the block back. Real NRCs (0x24/0x33/…) are not 0x78 and are left for the caller.
    private func resolvePendingWrite(_ reply: String, did: String, want: [UInt8]) async -> String {
        guard UDS.pending(reply, service: 0x2E), (try? UDS.payload(reply, service: 0x6E, did: did)) == nil else { return reply }
        adapter.note("0x78 (yanıt bekleniyor) alındı — ECU işliyor, bekleniyor (P2*=\(p2StarMillis) ms)")
        let deadline = Date().addingTimeInterval(Double(p2StarMillis) / 1000)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 350_000_000)
            if await writeLanded(did: did, want: want) {
                adapter.note("değer başarıyla yazıldı (read-back doğrulandı)")
                return "6E " + String(did.prefix(2)) + " " + String(did.suffix(2))
            }
        }
        return reply
    }

    /// VAG workshop fingerprint the cluster requires before a coding 2E: NO SecurityAccess, F199 (programming date)
    /// first as a single frame, then F198 (tester ID) as exactly the ASCII bytes "OBDEEP" — 6 bytes, no zero
    /// padding — over ISO-TP. The module answers 6E F199 and 6E F198 and then accepts the coding 2E. A zero-padded
    /// or wrong-width F198 draws 7F 2E 13, and that is what then made the module refuse
    /// the coding 2E with 7F 2E 24 — the whole bug. F199 is the one step allowed to fail the prep; F198 is best-effort.
    private func sendVagCodingFingerprint() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        func bcd(_ value: Int) -> UInt8 { UInt8(((value / 10) << 4) | (value % 10)) }
        let date = [bcd((parts.year ?? 2000) % 100), bcd(parts.month ?? 1), bcd(parts.day ?? 1)]

        self.adapter.note("VAG parmak izi: F199 → F198 · tarih=\(UDS.hex(date))")

        // 1) F199 first — programming date, single frame. Accepted with no login (6E F199).
        let f199 = try await self.adapter.command(UDS.request([0x2E, 0xF1, 0x99] + date), seconds: 8)
        _ = try UDS.payload(f199, service: 0x6E, did: "F199")
        self.adapter.note("VAG parmak izi F199: kabul edildi")

        // 2) F198 — tester ID "OBDEEP", EXACTLY 6 ASCII bytes, no padding, over ISO-TP. Non-fatal.
        let bytes: [UInt8] = [0x2E, 0xF1, 0x98] + Array("OBDEEP".utf8)
        let resp = try await self.sendManualMultiFrame(bytes)
        if (try? UDS.payload(resp, service: 0x6E, did: "F198")) != nil {
            self.adapter.note("VAG parmak izi F198: kabul edildi (OBDEEP, 6 bayt)")
        } else {
            self.adapter.note("VAG parmak izi F198: reddedildi — F199 yazıldı, yazmaya devam ediliyor")
        }
    }

    /// Sends a UDS write. A short write (≤7 payload bytes) goes in one command. For a long write there are three
    /// paths, best first: (1) on an STN adapter, hand the whole payload to the firmware's ISO-TP segmentation
    /// (`STPX`) — the reliable path on STN hardware; (2) else the plain ELM firmware
    /// (auto-formatting + auto flow control, set in `codingSession`); (3) if the adapter can't (ERR75/?/BUFFER
    /// FULL/no reply), frame it by hand. Any adapter-side failure falls through to the next path. Reply normalised
    /// to a plain 6E/7F line.
    func sendCodingWrite(_ command: String, did: String) async throws -> String {
        let bytes = command.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        guard bytes.count > 7 else { return try await adapter.command(command, seconds: 8) }
        let want = Array(bytes.dropFirst(3)) // data after 2E + 2-byte DID, for read-back verification
        let ok = "6E " + String(format: "%02X %02X", bytes[1], bytes[2]) // synthetic positive when read-back confirms
        adapter.note("adaptör: STI=\(stiReply.isEmpty ? "yanıt yok" : stiReply) · STN=\(isSTN)")
        // 1) STPX — tried on any adapter until its firmware rejects it ("?"). STI naming varies between clones, so the
        // STPX reply itself is the real capability check, not the STI string.
        if !stpxUnsupported {
            adapter.note("yazma yolu: STPX (STN donanım segmentasyonu)")
            let hex = bytes.map { String(format: "%02X", $0) }.joined()
            // STPX runs under the session's standard config (it segments in firmware); we do not force ATCAF0/ATFCSM0.
            let seg = ((try? await adapter.command("STCSEGT1", seconds: 3)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            adapter.note("STCSEGT1 → \(seg.isEmpty ? "yanıt yok" : seg)")
            let r = ((try? await adapter.command("STPX d:\(hex), t:500", seconds: 12)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            adapter.note("STPX yanıt: \(r.isEmpty ? "yanıt yok" : r)")
            if r.uppercased().contains("?") {                 // firmware rejects STPX — confirm once, then stop using it
                stpxUnsupported = true
                adapter.note("STPX bu adaptörde desteklenmiyor; Native ELM'e geçiliyor")
            } else if Self.ecuAnswered(r) {
                return r
            } else if await writeLanded(did: did, want: want) {
                adapter.note("STPX yanıtı belirsiz ama read-back eşleşti → yazıldı, tekrar gönderilmiyor")
                return ok
            } else {
                adapter.note("STPX yanıtı belirsiz, değer yazılmamış → Native ELM deneniyor")
            }
        }
        // 2) Native ELM firmware segmentation. Once this connection returns a clear firmware failure for a long
        // request, do not poison every retry with the same partial transfer. The first manual attempt may still
        // receive 7F 2E 24 from that abandoned transfer; codingWrite then starts a genuinely fresh session and,
        // because this flag is now set, retries directly through manual ISO-TP.
        if !nativeLongWriteUnsupported {
            adapter.note("yazma yolu: Native ELM firmware")
            let native = ((try? await adapter.command(command, seconds: 10)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            adapter.note("Native yanıt: \(native.isEmpty ? "yanıt yok" : native)")
            if Self.ecuAnswered(native) { return native }
            let up = native.uppercased()
            let nativeFailed = native.isEmpty || up.contains("ERR") || up.contains("BUFFER") || native.contains("?")
            if nativeFailed {
                nativeLongWriteUnsupported = true
                adapter.note("Native uzun yazma bu bağlantıda devre dışı; sonraki deneme doğrudan Manuel ISO-TP")
            } else if await writeLanded(did: did, want: want) {
                adapter.note("Native belirsiz ama read-back eşleşti → yazıldı")
                return ok
            }
        } else {
            adapter.note("yazma yolu: Native ELM atlandı (bu bağlantıda daha önce başarısız)")
        }
        // 3) By-hand ISO-TP.
        adapter.note("yazma yolu: Manuel ISO-TP")
        return try await sendManualMultiFrame(bytes)
    }

    /// Reads the block back and returns true when it already holds the intended write payload — so an ambiguous or
    /// sequence-errored write is confirmed by the car rather than blindly resent. False when the block can't be read.
    private func writeLanded(did: String, want: [UInt8]) async -> Bool {
        guard let back = try? await adapter.command(UDS.read(did: did), seconds: 6),
              let got = try? UDS.payload(back, service: 0x62, did: did) else { return false }
        return got == want
    }

    /// True when a reply is a real ECU answer to a 0x2E write (a positive 6E or a 7F 2E negative) rather than an
    /// adapter-side error, so the by-hand fallback is only taken when the adapter genuinely couldn't send the write.
    static func ecuAnswered(_ reply: String) -> Bool {
        let up = reply.uppercased()
        if up.contains("ERR") || up.contains("BUFFER") || up.contains("?") || up.contains("NO DATA") || up.contains("STOPPED") { return false }
        if UDS.negative(reply, service: 0x2E) != nil { return true }
        return UDS.messages(reply).contains { $0.first == 0x6E }
    }

    /// By-hand ISO-TP transmit with CAN auto-formatting off, for adapters that can't frame a long write themselves.
    /// The consecutive frames go out back to back with responses suppressed (ATR0) so they stay inside the module's
    /// inter-frame window; responses come back on for the final frame and at each block-size boundary.
    func sendManualMultiFrame(_ bytes: [UInt8]) async throws -> String {
        guard let frames = UDS.isotpFrames(bytes) else { return try await adapter.command(UDS.request(bytes), seconds: 8) }
        _ = try? await adapter.command("ATCAF0", seconds: 3)
        _ = try? await adapter.command("ATFCSM0", seconds: 3) // by-hand TX manages flow control itself
        func restore() async {
            _ = try? await adapter.command("ATR1", seconds: 3)
            _ = try? await adapter.command("ATFCSM 1", seconds: 3)
            _ = try? await adapter.command("ATCAF1", seconds: 3)
        }
        do {
            // First frame → the module replies with a flow-control frame. We require clear-to-send (0x30) before any
            // consecutive frame: 0x31 = wait (we have no read-only primitive to poll, so surface it as retryable
            // busy), 0x32 = overflow (abort), anything else/none = no valid CTS so we do not blast frames.
            let firstReply = try await adapter.command(frames[0], seconds: 5)
            let receivedFCs = UDS.flowControls(firstReply)
            var fc = receivedFCs.last
            let history = receivedFCs.map { "\($0.flag)/\($0.blockSize)/\($0.stMin)" }.joined(separator: " → ")
            adapter.note("Manuel FC: \(history.isEmpty ? "yok" : history) · seçilen flag=\(fc.map { String($0.flag) } ?? "yok") BS=\(fc?.blockSize ?? 0) STmin=\(fc?.stMin ?? 0)")
            switch fc?.flag {
            case 0x0: break
            case 0x2: await restore(); throw OBDError.rejected(UDS.reason(0x22))
            default:  await restore(); throw OBDError.rejected(UDS.reason(0x21))
            }
            var blockSize = fc?.blockSize ?? 0
            var separation = UDS.stMinNanos(fc?.stMin ?? 0)
            let consecutive = Array(frames.dropFirst())
            let start = Date()
            var reply = ""
            var responsesOn = true
            var sinceFC = 0
            for (index, frame) in consecutive.enumerated() {
                let last = index == consecutive.count - 1
                // STmin is the gap before EVERY consecutive frame: after the first FC, between frames and after each
                // fresh FC of a new block (whose STmin may differ). ELM AT-command latency is usually longer anyway,
                // but sleeping explicitly keeps fast STN/USB transports correct.
                if separation > 0 { try? await Task.sleep(nanoseconds: separation) }
                // A boundary frame completes a block, so its reply carries the module's next flow-control frame;
                // the last frame's reply carries the ECU's write answer. Both need responses on; the rest don't.
                let boundary = !last && blockSize > 0 && sinceFC + 1 == blockSize
                let wantResponses = last || boundary
                if wantResponses != responsesOn {
                    _ = try? await adapter.command(wantResponses ? "ATR1" : "ATR0", seconds: 2)
                    responsesOn = wantResponses
                }
                reply = try await adapter.command(frame, seconds: last ? 8 : 2)
                sinceFC += 1
                if boundary {   // block full: require a fresh clear-to-send before continuing
                    let controls = UDS.flowControls(reply)
                    fc = controls.last
                    switch fc?.flag {
                    case 0x0: break
                    case 0x2: await restore(); throw OBDError.rejected(UDS.reason(0x22))
                    default:  await restore(); throw OBDError.rejected(UDS.reason(0x21))
                    }
                    blockSize = fc?.blockSize ?? blockSize
                    separation = UDS.stMinNanos(fc?.stMin ?? 0) // applied before the next frame, at the loop top
                    sinceFC = 0
                }
            }
            await restore()
            adapter.note("Manuel ISO-TP: \(consecutive.count) ardışık kare, \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            // The write reply arrives as a raw single frame; strip its ISO-TP PCI to a plain 6E/7F line.
            return UDS.singleFrame(reply).map(UDS.hex) ?? reply
        } catch {
            await restore()
            throw error
        }
    }

    /// VAG login: UDS SecurityAccess level 3, key = seed + code. Returns false when the module offers no login
    /// (as on SFD-protected units), so a later refusal can be explained; throws for a wrong code or a lock-out.
    func securityLogin(code: UInt32, level: UInt8 = 0x03) async throws -> Bool {
        guard level & 1 == 1, level < 0x7F else { throw OBDError.invalid }
        let raw = try await adapter.command(UDS.request([0x27, level]), seconds: 4)
        if let nrc = UDS.negative(raw, service: 0x27) {
            switch nrc {
            case 0x36: throw CodingAccessError.lockedOut
            case 0x37: throw CodingAccessError.wait
            case 0x11, 0x12, 0x7E, 0x7F: return false
            default: throw OBDError.rejected(UDS.reason(nrc))
            }
        }
        guard let seed = UDS.security(raw, level: level) else { throw OBDError.noData }
        if seed.allSatisfy({ $0 == 0 }) { return true } // already unlocked in this session
        let keyLevel = level + 1
        let reply = try await adapter.command(UDS.request([0x27, keyLevel] + UDS.loginKey(seed: seed, code: code)), seconds: 4)
        if let nrc = UDS.negative(reply, service: 0x27) {
            switch nrc {
            case 0x35: throw CodingAccessError.wrongCode
            case 0x36: throw CodingAccessError.lockedOut
            case 0x37: throw CodingAccessError.wait
            default: throw OBDError.rejected(UDS.reason(nrc))
            }
        }
        guard UDS.security(reply, level: keyLevel) != nil else { throw OBDError.noData }
        return true
    }

    /// Back to the default session and functional addressing for live data (as otosinyal: 10 01, then reset).
    func endCodingSession() async {
        for command in ["10 01", "ATFCSM 0", "ATCRA", "ATSH 7DF"] {
            _ = try? await adapter.command(command, seconds: 3)
        }
    }

    /// Sets the module request/response header for the duration of `work`, then restores functional addressing.
    func codingSession<T>(module: CodingModule, _ work: () async throws -> T) async throws -> T {
        guard connected else { throw OBDError.disconnected }
        let address = (module.address ?? "").filter(\.isHexDigit)
        // Normal ISO-TP addressing: 11-bit (`7E0`) and 29-bit (`18DAF110`) physical CAN identifiers. Extended and
        // mixed addressing additionally consume a payload byte and therefore remain profile-gated until supplied by
        // the server; silently treating those as normal would corrupt every multi-frame request.
        guard address.count == 3 || address.count == 8 else { throw OBDError.unsupported }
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
        // Cancelling the polling Task does not instantly cancel an Adapter.command that is already waiting for
        // the ELM prompt. Starting ATSH/ATCRA before that command has drained produces the intermittent
        // "adaptör şu an başka bir işlem yapıyor" error. Claim the poller, cancel it, and wait until its pending
        // command has returned (normally a few milliseconds; at worst its command timeout) before touching ELM.
        let previousPoller = poller
        poller = nil
        previousPoller?.cancel()
        await previousPoller?.value
        try Task.checkCancellation()
        guard connected else { throw OBDError.disconnected }
        adapter.recording = true
        adapter.note("— Modül \(module.name) · adres \(address)→\(module.response ?? "?")")
        defer {
            adapter.recording = false
            if foreground, connected { startPolling(epoch) }
        }
        _ = try await adapter.command("ATSH " + address, seconds: 3)
        if let response = module.response?.filter(\.isHexDigit), response.count == address.count {
            _ = try await adapter.command("ATCRA " + response, seconds: 3)
        }
        // As otosinyal: long messages and CAN auto-formatting on, and ISO-TP flow control sent to the module's own
        // request ID (VAG pairs like 70E/778 are not the ELM's default "response − 8"), so long-coding reads and
        // writes travel in full.
        for setting in ["ATAL", "ATCAF1", "ATCFC1", "ATFCSH " + address, "ATFCSD 30 00 00", "ATFCSM 1"] {
            _ = try? await adapter.command(setting, seconds: 3)
        }
        // Many ECUs accept WriteDataByIdentifier only after an extended diagnostic session (UDS 0x10 0x03).
        // Best-effort: a module that is happy in the default session may reject this, which is fine. The reply also
        // carries P2*_server_max — how long the module may take to answer a write after a 0x78 "response pending".
        let session103 = (try? await adapter.command("10 03", seconds: 3)) ?? ""
        p2StarMillis = UDS.p2Star(session103)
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
