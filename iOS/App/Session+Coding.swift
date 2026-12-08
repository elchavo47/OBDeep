import Foundation
import SwiftUI
import UIKit

extension Session {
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
        // The virtual ECU has no live bus; treat its preconditions as satisfied so the flow can be walked offline.
        if emulated { return .ok(CodingConditions(speed: 0, rpm: 0, millivolts: 12400)) }
        // Fail-closed: a precondition that cannot be read live, fresh and finite blocks the write. A missing reading
        // is NOT treated as zero (that would let a write through when the bus is silent or the car is moving but the
        // PID did not arrive). Values are checked unrounded so a small positive speed/RPM is never rounded down to 0.
        func fresh(_ pid: Int) -> Double? {
            guard let sample = samples[pid], Date().timeIntervalSince(sample.date) < 6, sample.value.isFinite else { return nil }
            return sample.value
        }
        guard let speed = fresh(13) else { return .blocked(String(localized: "Hız verisi okunamıyor. Kodlama için canlı hız gerekli.")) }
        guard speed <= 0 else { return .blocked(String(localized: "Araç hareket halinde. Kodlama için araç durmalı.")) }
        guard let rpm = fresh(12) else { return .blocked(String(localized: "Devir verisi okunamıyor. Kodlama için canlı devir gerekli.")) }
        guard rpm <= 0 else { return .blocked(String(localized: "Motor çalışıyor. Kontağı aç, motoru kapat.")) }
        guard let v = voltage, let at = voltageAt, Date().timeIntervalSince(at) < 6, v.isFinite else {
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
            if let profile {
                return try await self.codingWriteProfiled(command: command, did: did, login: login, profile: profile)
            }
            var loginOffered = true
            var reply = ""
            // "Araca yaz" is the single production path. Most long-coding blocks (DID 0600) accept the 2E right after
            // SecurityAccess with no workshop fingerprint, and a fingerprint we can't complete — e.g. an F198 whose
            // length the module won't reveal (22 F198 -> 7F 22 31) and rejects (7F 2E 13) — can itself leave the ECU
            // in a sequence-error state. So the first attempt writes clean (login -> 2E); only a 7F 2E 24 brings in
            // the fingerprint on the retry, for the modules that genuinely demand it.
            var needsFingerprint = false
            let want = command.split(separator: " ").compactMap { UInt8($0, radix: 16) }.dropFirst(3).map { $0 }
            // The module wants the block read in-session, but the read must come BEFORE unlocking: a read between
            // 27 04 and the 2E can draw 7F 2E 24 (requestSequenceError). So: read, security, write — the 2E is the
            // first service the ECU sees after SecurityAccess. On a sequence error retry once, but only after
            // confirming the value didn't already land.
            for attempt in 0..<2 {
                if attempt > 0 {
                    // Re-sending 10 03 while already in extended session does not necessarily clear an aborted
                    // multi-frame request. Go through default session so the ECU drops the old transport/security
                    // state, then unlock again below. This makes the retry genuinely fresh.
                    _ = try? await self.adapter.command("10 01", seconds: 3)
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    _ = try? await self.adapter.command("10 03", seconds: 3)
                }
                _ = try? await self.adapter.command(UDS.read(did: did), seconds: 6)
                if let login { loginOffered = try await self.securityLogin(code: login) }
                // Safety net for modules (e.g. VAG Continental BCM) that reject the write with 0x24 until the
                // workshop fingerprint is present: send the date (F199) then tester ID (F198) before the 2E.
                if needsFingerprint, login != nil { try? await self.sendVagCodingFingerprint() }
                reply = try await self.sendCodingWrite(command, did: did)
                // An adapter-side error (ERR/BUFFER FULL/?) means the adapter couldn't send the long write; an ECU
                // reply (6E or 7F 2E xx) is handled below and never blamed on the adapter.
                let up = reply.uppercased()
                if up.contains("ERR") || up.contains("BUFFER") || up.contains("?") { throw CodingAccessError.slowAdapter }
                if UDS.negative(reply, service: 0x2E) == 0x24, attempt == 0 {
                    // Don't blindly rewrite on a sequence error: if the block already holds the value, stop here;
                    // otherwise retry with the workshop fingerprint, which this module may be demanding.
                    if await self.writeLanded(did: did, want: want) { reply = "6E " + String(did.prefix(2)) + " " + String(did.suffix(2)); break }
                    needsFingerprint = true
                    continue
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
        guard let target = ELM.hex(command), target.count >= 4, target.count <= 4095,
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
        guard let bytes = ELM.hex(command), !bytes.isEmpty, bytes.count <= 4095,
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
            _ = try UDS.payload(reply, service: 0x6E, did: did)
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

    /// VAG workshop fingerprint written before coding/adaptation by factory-style testers. The module records who and
    /// when it was programmed: F199 is the 3-byte BCD programming date (YY MM DD) and F198 is the tester identity,
    /// whose accepted length is module-specific. The reference app proved the robust recipe: read the module's own
    /// F198 to learn that length, write the date first, then try tester-ID candidates sized to the module until one
    /// is accepted. A fixed-length F198 draws 7F 2E 13 (incorrectLength) on modules that expect another width, and a
    /// module that never receives F199 answers the coding 2E with 7F 2E 24 (requestSequenceError). F199 is the step
    /// that clears 0x24, so it is written first and is the only part allowed to fail the whole prep; F198 is
    /// best-effort — a module that accepted F199 will take the 2E even if it rejects every tester-ID candidate.
    private func sendVagCodingFingerprint() async throws {
        // Read the module's current F198 so tester-ID candidates can match the width it actually accepts. A read here
        // sits before the fingerprint writes (not immediately before the target 2E), so it does not provoke 0x24.
        let currentF198 = (try? UDS.payload(await self.adapter.command(UDS.read(did: "F198"), seconds: 6),
                                            service: 0x62, did: "F198")) ?? []

        // F199 — today's programming date (UTC), 3 bytes BCD. This is the prerequisite most VAG modules check.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        func bcd(_ value: Int) -> UInt8 { UInt8(((value / 10) << 4) | (value % 10)) }
        let date = [bcd((parts.year ?? 2000) % 100), bcd(parts.month ?? 1), bcd(parts.day ?? 1)]

        // F198 candidates, best first: our tester ID sized to the module's own F198 width, the module's existing F198
        // verbatim (always the right width), then the legacy 10-byte ID when F198 could not be read.
        let obdeep = Array("OBDEEP".utf8)
        func sized(_ base: [UInt8], _ width: Int) -> [UInt8] {
            width <= 0 ? base : Array((base + Array(repeating: 0, count: width)).prefix(width))
        }
        var candidates: [[UInt8]] = []
        if !currentF198.isEmpty {
            candidates.append(sized(obdeep, currentF198.count))
            candidates.append(currentF198)
        }
        // If F198 can't be read, its width is unknown: writing a guessed length only draws 7F 2E 13 and can push the
        // module into a sequence-error state that then rejects the real 2E. In that case write F199 alone.
        var seen = Set<[UInt8]>()
        candidates = candidates.filter { seen.insert($0).inserted }

        self.adapter.note("VAG parmak izi: F199 → F198 · tarih=\(UDS.hex(date)) · F198 uzunluk=\(currentF198.isEmpty ? "okunamadı" : "\(currentF198.count) bayt")")

        // 1) F199 first — a single frame (6 bytes). Critical: if the module refuses the date, the prep is pointless;
        //    surface it (the caller wraps this in try? and still attempts the 2E).
        let f199 = try await self.adapter.command(UDS.request([0x2E, 0xF1, 0x99] + date), seconds: 8)
        _ = try UDS.payload(f199, service: 0x6E, did: "F199")
        self.adapter.note("VAG parmak izi F199: kabul edildi")

        // 2) F198 — try each candidate until one is accepted. Never fatal. Skipped entirely when F198 is unreadable.
        if candidates.isEmpty {
            self.adapter.note("VAG parmak izi F198: okunamadı, atlandı — F199 yazıldı, yazmaya devam ediliyor")
            return
        }
        for (index, tester) in candidates.enumerated() {
            let bytes = [0x2E, 0xF1, 0x98] + tester
            let response = bytes.count > 7 ? try await self.sendManualMultiFrame(bytes)
                                           : try await self.adapter.command(UDS.request(bytes), seconds: 8)
            if (try? UDS.payload(response, service: 0x6E, did: "F198")) != nil {
                self.adapter.note("VAG parmak izi F198: kabul edildi (aday \(index + 1)/\(candidates.count), \(tester.count) bayt)")
                return
            }
            self.adapter.note("VAG parmak izi F198 aday \(index + 1)/\(candidates.count) (\(tester.count) bayt) reddedildi")
        }
        self.adapter.note("VAG parmak izi F198: hiçbir aday kabul edilmedi — F199 yazıldı, yazmaya devam ediliyor")
    }

    /// Sends a UDS write. A short write (≤7 payload bytes) goes in one command. For a long write there are three
    /// paths, best first: (1) on an STN adapter, hand the whole payload to the firmware's ISO-TP segmentation
    /// (`STPX`) — reliable, and what the reference app uses on this hardware; (2) else the plain ELM firmware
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
            // STmin applies between the FC and the first CF too. ELM AT-command latency is usually already longer,
            // but sleeping explicitly makes fast STN/USB transports correct as well.
            if separation > 0 { try? await Task.sleep(nanoseconds: separation) }
            for (index, frame) in consecutive.enumerated() {
                let last = index == consecutive.count - 1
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
                    separation = UDS.stMinNanos(fc?.stMin ?? 0)
                    sinceFC = 0
                } else if !last, separation > 0 {
                    try? await Task.sleep(nanoseconds: separation) // honour the module's requested separation time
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
