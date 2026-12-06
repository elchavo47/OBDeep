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
            case .vagFingerprintSecure: return "VAG hazırlık · login → F198 → F199 → 2E"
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
                reply = try await self.sendCodingWrite(command, did: did)
                // An adapter-side error (ERR/BUFFER FULL/?) means the adapter couldn't send the long write; an ECU
                // reply (6E or 7F 2E xx) is handled below and never blamed on the adapter.
                let up = reply.uppercased()
                if up.contains("ERR") || up.contains("BUFFER") || up.contains("?") { throw CodingAccessError.slowAdapter }
                if UDS.negative(reply, service: 0x2E) == 0x24, attempt == 0 {
                    // Don't blindly rewrite on a sequence error: if the block already holds the value, stop here.
                    if await self.writeLanded(did: did, want: want) { reply = "6E " + String(did.prefix(2)) + " " + String(did.suffix(2)); break }
                    continue
                }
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
                self.adapter.note("Test sırası: güvenlik → F198 tester kimliği → F199 tarih → yaz")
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
                // ODIS engineering traces: unlock, then tester ID and date before the protected write.
                try await self.sendVagCodingFingerprint(dateFirst: false)
            case .vagFingerprintNoLogin:
                // OBDeleven traffic on MQB modules: date, then tester ID, then the target coding/adaptation DID.
                try await self.sendVagCodingFingerprint(dateFirst: true)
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

    /// VAG workshop fingerprint written before coding/adaptation by factory-style testers. F198 is the six-byte
    /// tester identity and F199 is the UTC programming date (BCD YY MM DD). Both observed orders exist in field
    /// traces, so the diagnostic buttons exercise them separately instead of guessing inside the automatic route.
    private func sendVagCodingFingerprint(dateFirst: Bool) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        func bcd(_ value: Int) -> UInt8 { UInt8(((value / 10) << 4) | (value % 10)) }
        let date = [bcd((parts.year ?? 2000) % 100), bcd(parts.month ?? 1), bcd(parts.day ?? 1)]
        let tester = Array("OBDEEP".utf8) // exactly six bytes, stable and identifiable in ECU history
        let writes: [(did: String, bytes: [UInt8])] = dateFirst
            ? [("F199", [0x2E, 0xF1, 0x99] + date), ("F198", [0x2E, 0xF1, 0x98] + tester)]
            : [("F198", [0x2E, 0xF1, 0x98] + tester), ("F199", [0x2E, 0xF1, 0x99] + date)]

        let order = writes.map(\.did).joined(separator: " → ")
        self.adapter.note("VAG parmak izi: \(order) · tester=OBDEEP · tarih=\(UDS.hex(date))")
        for write in writes {
            let response: String
            if write.bytes.count > 7 {
                response = try await self.sendManualMultiFrame(write.bytes)
            } else {
                response = try await self.adapter.command(UDS.request(write.bytes), seconds: 8)
            }
            _ = try UDS.payload(response, service: 0x6E, did: write.did)
            self.adapter.note("VAG parmak izi \(write.did): kabul edildi")
        }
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
        _ = try? await adapter.command("ATFCSM0", seconds: 3) // by-hand TX manages flow control itself (as CarCoding does)
        func restore() async {
            _ = try? await adapter.command("ATR1", seconds: 3)
            _ = try? await adapter.command("ATFCSM 1", seconds: 3)
            _ = try? await adapter.command("ATCAF1", seconds: 3)
        }
        do {
            // First frame → the module replies with a flow-control frame. We require clear-to-send (0x30) before any
            // consecutive frame: 0x31 = wait (we have no read-only primitive to poll, so surface it as retryable
            // busy), 0x32 = overflow (abort), anything else/none = no valid CTS so we do not blast frames.
            var fc = UDS.flowControl(try await adapter.command(frames[0], seconds: 5))
            adapter.note("Manuel FC: flag=\(fc.map { String($0.flag) } ?? "yok") BS=\(fc?.blockSize ?? 0) STmin=\(fc?.stMin ?? 0)")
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
                    fc = UDS.flowControl(reply)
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
    func securityLogin(code: UInt32) async throws -> Bool {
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
    func endCodingSession() async {
        for command in ["10 01", "ATFCSM 0", "ATCRA", "ATSH 7DF"] {
            _ = try? await adapter.command(command, seconds: 3)
        }
    }

    /// Sets the module request/response header for the duration of `work`, then restores functional addressing.
    func codingSession<T>(module: CodingModule, _ work: () async throws -> T) async throws -> T {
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
