import Combine
@preconcurrency import CoreBluetooth
import Foundation
import Network

struct AdapterChoice: Identifiable {
    let id: UUID
    var name: String
    /// True when the name is the device's own GAP name rather than an advertised alias or a placeholder.
    var advertisedName = false
    /// Advertises a known ELM serial service (18F0, FFF0, FFE0, …): almost certainly the OBD adapter.
    var obd = false
    /// Last advertised signal strength in dBm; nil when CoreBluetooth reports it as unavailable (127).
    var rssi: Int?
    var seen = Date()

    /// 1–4 bars. Thresholds follow common BLE practice: ≥ −60 excellent, ≥ −70 good, ≥ −80 fair, else weak.
    var bars: Int {
        guard let rssi else { return 0 }
        switch rssi {
        case (-60)...: return 4
        case (-70)...: return 3
        case (-80)...: return 2
        default: return 1
        }
    }
}

@MainActor
final class Adapter: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var choices: [AdapterChoice] = []
    @Published private(set) var bluetooth = "Bluetooth taraması başlatılmadı."
    /// Connection log (scan, GATT, channel probe, every ELM command and reply) shown on the adapter screen,
    /// so a failing adapter can be diagnosed from the phone.
    @Published private(set) var log: [String] = []
    private lazy var central = CBCentralManager(delegate: self, queue: .main)
    private var discoveryRequested = false
    private var found: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var tcp: NWConnection?
    private var accessory: AccessoryLink?
    private var opening: CheckedContinuation<Void, Error>?
    private var pending: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    private var response = Data()
    /// Notifications that arrive before the first command are dropped; this marks BLE as usable.
    private var bleReady = false
    private var servicesLeft = 0
    private var writeType: CBCharacteristicWriteType = .withoutResponse
    private var queue: [Data] = []
    /// The chunk written with response whose acknowledgement hasn't arrived yet.
    private var inflight: Data?
    /// Channel probing: replies to "ATI" are collected here until an ELM marker shows which characteristic answers.
    private var probeBuffer: [CBUUID: Data] = [:]
    private var probeHit: CBCharacteristic?
    private var probeWaiter: CheckedContinuation<Bool, Never>?

    /// Known ELM327 BLE layouts: service, write characteristic, notify characteristic (same UUID when one
    /// characteristic does both). Ordered by how common they are on clone adapters.
    private struct Layout {
        let service: CBUUID, write: CBUUID, notify: CBUUID
        init(_ service: String, _ write: String, _ notify: String) {
            self.service = CBUUID(string: service)
            self.write = CBUUID(string: write)
            self.notify = CBUUID(string: notify)
        }
    }

    private static let known: [Layout] = [
        Layout("FFF0", "FFF2", "FFF1"),                                   // Vgate/Veepeak/most v1.5 clones
        Layout("FFE0", "FFE1", "FFE1"),                                   // HM-10 / CC2541 clones, Konnwei, "OBDII"
        Layout("FFE0", "FFE2", "FFE1"),
        Layout("18F0", "2AF1", "2AF0"),                                   // Vgate iCar Pro, ELM327 BLE 4.0 v2.x
        Layout("E7810A71-73AE-499D-8C15-FAA9AEF0C3F2", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"), // Vgate/OBDLink
        Layout("6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "6E400002-B5A3-F393-E0A9-E50E24DCCA9E", "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"), // Nordic UART
        Layout("49535343-FE7D-4AE5-8FA9-9FAFD205E455", "49535343-8841-43F4-A8D4-ECBE34729BB3", "49535343-1E4D-4BD9-BA61-23C647249616"), // Microchip ISSC
        Layout("FFE5", "FFE9", "FFE4"),
        Layout("AE30", "AE01", "AE02"),
        Layout("FF00", "FF02", "FF01"),
    ]

    func note(_ line: String) {
        let stamp = Self.clock.string(from: Date())
        log.append(stamp + "  " + line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    func clearLog() { log.removeAll() }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func visible(_ data: Data) -> String {
        data.map { byte -> String in
            switch byte {
            case 13: return "\\r"
            case 10: return "\\n"
            case 32...126: return String(UnicodeScalar(byte))
            default: return String(format: "<%02X>", byte)
            }
        }.joined()
    }

    private static func props(_ c: CBCharacteristic) -> String {
        var list: [String] = []
        if c.properties.contains(.read) { list.append("R") }
        if c.properties.contains(.write) { list.append("W") }
        if c.properties.contains(.writeWithoutResponse) { list.append("WnR") }
        if c.properties.contains(.notify) { list.append("N") }
        if c.properties.contains(.indicate) { list.append("I") }
        return list.joined(separator: ",")
    }

    /// Standard GATT services that never carry the serial link.
    private static let standard = Set(["1800", "1801", "180A", "180F", "1805", "180D"].map { CBUUID(string: $0) })

    func scan() {
        discoveryRequested = true
        if central.state == .poweredOn {
            // Duplicates on, so RSSI keeps updating while the list is open; updates are throttled below.
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            bluetooth = "BLE adaptörü seç."
            addConnected()
        }
    }

    /// An adapter already connected to iOS (another OBD app such as otosinyal, or a previous session) stops
    /// advertising, so a scan never sees it. List those too: iOS hands them over by their serial service.
    private func addConnected() {
        let services = Array(Set(Self.known.map(\.service)))
        for device in central.retrieveConnectedPeripherals(withServices: services) where !choices.contains(where: { $0.id == device.identifier }) {
            found[device.identifier] = device
            let name = device.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            choices.append(.init(id: device.identifier, name: (name?.isEmpty == false ? name : nil) ?? "OBD-II BLE", advertisedName: true, obd: true, rssi: nil))
            note("iOS'a zaten bağlı: \(device.name ?? "-") | \(device.identifier.uuidString.prefix(8))")
        }
        sortChoices()
    }

    func stopScan() {
        guard discoveryRequested else { return }
        discoveryRequested = false
        central.stopScan()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: if discoveryRequested { scan() }
        case .poweredOff: bluetooth = "Bluetooth kapalı."
        case .unauthorized: bluetooth = "Bluetooth izni verilmemiş."
        case .unsupported: bluetooth = "Bluetooth LE desteklenmiyor."
        default: bluetooth = "Bluetooth hazırlanıyor."
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let local = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownService = advertised.contains { uuid in Self.known.contains { $0.service == uuid } }
        // Same order as otosinyal (flutter_blue_plus platformName first): the device's own GAP name ("IOS-Vlink")
        // is what users know the adapter by; some adapters advertise another name ("Pocket Link …") alongside.
        let name = [device, local].compactMap { $0 }.first { !$0.isEmpty } ?? (knownService ? "OBD-II BLE" : nil)
        let strength = RSSI.intValue == 127 ? nil : RSSI.intValue

        if let index = choices.firstIndex(where: { $0.id == peripheral.identifier }) {
            // The GAP name can arrive after the first packet: switch to it once it is known.
            if let device, !device.isEmpty, device != choices[index].name {
                choices[index].name = device
                choices[index].advertisedName = true
                sortChoices()
                return
            }
            let old = choices[index]
            let changed = (old.rssi ?? 0) - (strength ?? 0)
            guard Date().timeIntervalSince(old.seen) > 0.8 || abs(changed) >= 4 else { return }
            choices[index].rssi = strength ?? old.rssi
            choices[index].seen = Date()
            return
        }
        // Nameless devices are skipped (as in otosinyal) unless they advertise a known ELM serial service.
        guard let name else { return }
        note("Bulundu: \(name) | GAP=\(device ?? "-") ADV=\(local ?? "-") | servis=\(advertised.map(\.uuidString).joined(separator: ",")) | \(RSSI) dBm | \(peripheral.identifier.uuidString.prefix(8))")
        found[peripheral.identifier] = peripheral
        choices.append(.init(id: peripheral.identifier, name: name, advertisedName: device?.isEmpty == false, obd: knownService, rssi: strength))
        sortChoices()
    }

    /// Adapters that advertise an ELM service first, then OBD-looking names, then by signal.
    private func sortChoices() {
        choices.sort { lhs, rhs in
            if lhs.obd != rhs.obd { return lhs.obd }
            let a = Self.looksOBD(lhs.name), b = Self.looksOBD(rhs.name)
            if a != b { return a }
            return (lhs.rssi ?? -127) > (rhs.rssi ?? -127)
        }
    }

    private static func looksOBD(_ name: String) -> Bool {
        let n = name.uppercased()
        return ["OBD", "ELM", "VLINK", "V-LINK", "VGATE", "ICAR", "KONNWEI", "KW9", "VEEPEAK", "CARISTA", "IOS-VLINK", "ANDROID-VLINK",
                "STN", "KIWI", "BAFX", "THINKCAR", "ANCEL", "TOPDON", "AUTEL", "OBDLINK", "VLINKER"].contains { n.contains($0) }
    }

    func openBLE(_ id: UUID) async throws {
        guard central.state == .poweredOn else { throw OBDError.unsupported }
        // A device iOS already knows can be reconnected even if this scan hasn't seen it.
        guard let device = found[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { throw OBDError.unsupported }
        stopScan()
        // Like otosinyal: clones often drop the first GATT attempt, so try up to three times, 2 s apart.
        var lastError: Error = OBDError.disconnected
        for attempt in 1...3 {
            close()
            if attempt > 1 { try await Task.sleep(nanoseconds: 2_000_000_000) }
            note("Bağlanılıyor (\(attempt)/3): \(device.name ?? "-") | \(device.identifier.uuidString.prefix(8))")
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    opening = continuation
                    peripheral = device
                    device.delegate = self
                    central.connect(device)
                    armTimeout(seconds: 35) // connect + discovery + probing up to a few candidate channels
                }
                return
            } catch {
                lastError = error
                note("Bağlantı denemesi başarısız: \(error.localizedDescription)")
                // A cancelled connect (user tapped "Kes", or a new target) must not be retried.
                if error is CancellationError || Task.isCancelled { throw error }
            }
        }
        close()
        throw lastError
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        note("GATT bağlandı, servisler aranıyor")
        // Discover everything: clones use many different service UUIDs and some hide the serial service
        // behind a second one, so a filtered discovery misses them.
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { note("GATT bağlanamadı: \(error?.localizedDescription ?? "-")"); close(error ?? OBDError.disconnected) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { note("GATT koptu: \(error?.localizedDescription ?? "-")"); close(error ?? OBDError.disconnected) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        note("Servisler: " + (peripheral.services ?? []).map(\.uuid.uuidString).joined(separator: ", ") + (error.map { " hata: \($0.localizedDescription)" } ?? ""))
        let services = (peripheral.services ?? []).filter { !Self.standard.contains($0.uuid) }
        guard error == nil, !services.isEmpty else {
            close(error ?? OBDError.unsupported)
            return
        }
        servicesLeft = services.count
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral, tx == nil else { return }
        note("  \(service.uuid.uuidString): " + (service.characteristics ?? []).map { "\($0.uuid.uuidString)[\(Self.props($0))]" }.joined(separator: " "))
        servicesLeft -= 1
        guard servicesLeft <= 0 else { return }
        let candidates = Self.candidates(peripheral.services ?? [])
        note("Aday kanal: " + candidates.map { "\($0.write.uuid.uuidString)→\($0.notify.uuid.uuidString)" }.joined(separator: "  "))
        guard !candidates.isEmpty else {
            close(OBDError.unsupported)
            return
        }
        Task { [weak self] in await self?.selectChannel(peripheral, candidates) }
    }

    /// Candidate serial pairs, most likely first: known layouts, then one characteristic that both writes and
    /// notifies (HM-10 style bridges), then every write × notify pair inside the same service. Never pairs
    /// characteristics of different services.
    private static func candidates(_ services: [CBService]) -> [(write: CBCharacteristic, notify: CBCharacteristic)] {
        let canWrite: (CBCharacteristic) -> Bool = { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
        let canNotify: (CBCharacteristic) -> Bool = { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
        var list: [(write: CBCharacteristic, notify: CBCharacteristic)] = []
        func add(_ write: CBCharacteristic, _ notify: CBCharacteristic) {
            if !list.contains(where: { $0.write === write && $0.notify === notify }) { list.append((write, notify)) }
        }
        let serial = services.filter { !standard.contains($0.uuid) }
        for layout in known {
            guard let service = serial.first(where: { $0.uuid == layout.service }), let items = service.characteristics,
                  let write = items.first(where: { $0.uuid == layout.write && canWrite($0) }),
                  let notify = items.first(where: { $0.uuid == layout.notify && canNotify($0) }) else { continue }
            add(write, notify)
        }
        for service in serial {
            for item in service.characteristics ?? [] where canWrite(item) && canNotify(item) { add(item, item) }
        }
        for service in serial {
            let items = service.characteristics ?? []
            for write in items where canWrite(write) {
                for notify in items where canNotify(notify) { add(write, notify) }
            }
        }
        return Array(list.prefix(8))
    }

    /// Finds the channel the ELM really answers on: subscribes to every notifying characteristic, sends "ATI" on
    /// each candidate (acknowledged write first when offered, then without response) and keeps the pair whose
    /// reply carries an ELM marker. If nothing answers (some clones stay silent until ATZ), the first candidate is
    /// used and the handshake decides, as before.
    private func selectChannel(_ device: CBPeripheral, _ candidates: [(write: CBCharacteristic, notify: CBCharacteristic)]) async {
        var subscribed = Set<ObjectIdentifier>()
        for item in candidates where subscribed.insert(ObjectIdentifier(item.notify)).inserted && !item.notify.isNotifying {
            device.setNotifyValue(true, for: item.notify)
        }
        try? await Task.sleep(nanoseconds: 250_000_000) // let the subscriptions settle (clones confirm late or never)
        // Every notifier listens during a probe, so each write characteristic needs one try per write type only.
        var tried = Set<String>()
        for candidate in candidates {
            var types: [CBCharacteristicWriteType] = []
            if candidate.write.properties.contains(.write) { types.append(.withResponse) }
            if candidate.write.properties.contains(.writeWithoutResponse) { types.append(.withoutResponse) }
            for type in types where tried.insert("\(ObjectIdentifier(candidate.write).hashValue)-\(type.rawValue)").inserted {
                guard self.peripheral === device, opening != nil else { return }
                note("ATI deneniyor: \(candidate.write.uuid.uuidString) \(type == .withResponse ? "W" : "WnR")")
                if let answered = await probe(device, write: candidate.write, type: type) {
                    note("Kanal bulundu: yaz \(candidate.write.uuid.uuidString), dinle \(answered.uuid.uuidString)")
                    use(device, write: candidate.write, notify: answered, type: type)
                    return
                }
            }
        }
        guard self.peripheral === device, opening != nil, let first = candidates.first else { return }
        note("ATI'ye cevap yok; ilk aday kullanılıyor: \(first.write.uuid.uuidString)→\(first.notify.uuid.uuidString)")
        use(device, write: first.write, notify: first.notify, type: first.write.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    /// Sends "ATI" and waits up to 1.8 s; returns the characteristic whose notification carried an ELM marker.
    private func probe(_ device: CBPeripheral, write: CBCharacteristic, type: CBCharacteristicWriteType) async -> CBCharacteristic? {
        probeBuffer.removeAll()
        probeHit = nil
        let answered: Bool = await withCheckedContinuation { continuation in
            probeWaiter = continuation
            device.writeValue(Data("ATI\r".utf8), for: write, type: type)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                self?.finishProbe(false)
            }
        }
        // Let the rest of the reply drain so it can't be taken for the next command's answer.
        if answered { try? await Task.sleep(nanoseconds: 300_000_000) }
        probeBuffer.removeAll()
        return answered ? probeHit : nil
    }

    private func finishProbe(_ answered: Bool) {
        guard let waiter = probeWaiter else { return }
        probeWaiter = nil
        waiter.resume(returning: answered)
    }

    private func use(_ device: CBPeripheral, write: CBCharacteristic, notify: CBCharacteristic, type: CBCharacteristicWriteType) {
        tx = write
        rx = notify
        writeType = type
        if !notify.isNotifying { device.setNotifyValue(true, for: notify) }
        response.removeAll()
        bleReady = true
        ready()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, error == nil, let bytes = characteristic.value else { return }
        if probeWaiter != nil {
            note("  ← \(characteristic.uuid.uuidString): \(Self.visible(bytes))")
            var buffer = probeBuffer[characteristic.uuid] ?? Data()
            buffer.append(bytes)
            probeBuffer[characteristic.uuid] = buffer
            let text = String(decoding: buffer.filter { (32...126).contains($0) || $0 == 13 }, as: UTF8.self).uppercased()
            if ["ELM", "OBD", "OK", ">", "STN", "V1.", "V2."].contains(where: { text.contains($0) }) {
                probeHit = characteristic
                finishProbe(true)
            }
            return
        }
        guard characteristic === rx else {
            note("  (başka karakteristikten veri) \(characteristic.uuid.uuidString): \(Self.visible(bytes))")
            return
        }
        accept(bytes)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, tx != nil else { return } // probe writes are not part of the queue
        let sent = inflight
        inflight = nil
        if error != nil, writeType == .withResponse, characteristic.properties.contains(.writeWithoutResponse) {
            // The adapter rejects acknowledged writes: switch for the rest of the session and resend the chunk.
            writeType = .withoutResponse
            if let sent { queue.insert(sent, at: 0) }
        }
        flush()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if self.peripheral === peripheral { flush() }
    }

    /// Sends queued chunks. BLE 4.0 adapters accept 20 bytes per write (23-byte ATT MTU).
    private func flush() {
        guard let peripheral, let tx, inflight == nil else { return }
        while let chunk = queue.first {
            if writeType == .withoutResponse, !peripheral.canSendWriteWithoutResponse { return }
            queue.removeFirst()
            peripheral.writeValue(chunk, for: tx, type: writeType)
            if writeType == .withResponse {
                inflight = chunk // next chunk after didWriteValueFor
                return
            }
        }
    }

    private func sendBLE(_ data: Data) {
        guard let peripheral else { return }
        let limit = max(20, min(peripheral.maximumWriteValueLength(for: writeType), 180))
        var start = data.startIndex
        while start < data.endIndex {
            let end = data.index(start, offsetBy: limit, limitedBy: data.endIndex) ?? data.endIndex
            queue.append(data.subdata(in: start..<end))
            start = end
        }
        flush()
    }

    func openAccessory(_ choice: AccessoryChoice) throws {
        close()
        accessory = try AccessoryLink(choice: choice, receive: { [weak self] bytes in self?.accept(bytes) },
                                      finish: { [weak self] error in self?.close(error) })
        accessory?.open()
    }

    func openTCP(host: String, port: UInt16) async throws {
        guard !host.trimmingCharacters(in: .whitespaces).isEmpty, let endpoint = NWEndpoint.Port(rawValue: port) else { throw OBDError.invalid }
        close()
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpoint, using: .tcp)
        tcp = connection
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                Task { @MainActor in
                    guard let self, let connection, self.tcp === connection else { return }
                    switch state {
                    case .ready: self.ready()
                    case .failed(let error): self.close(error)
                    case .cancelled: self.close()
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
            readTCP(connection)
            armTimeout(seconds: 10)
        }
    }

    private func readTCP(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] data, _, complete, error in
            Task { @MainActor in
                guard let self, let connection, self.tcp === connection else { return }
                if let data { self.accept(data) }
                if complete || error != nil { self.close(error ?? OBDError.disconnected) }
                else { self.readTCP(connection) }
            }
        }
    }

    func command(_ request: String, seconds: UInt64 = 5) async throws -> String {
        try Task.checkCancellation()
        guard opening == nil, pending == nil else { throw OBDError.busy }
        guard tcp != nil || accessory != nil || (peripheral != nil && tx != nil && bleReady) else { throw OBDError.disconnected }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            response.removeAll(keepingCapacity: true)
            armCommandTimeout(seconds: seconds)
            let data = Data((request + "\r").utf8)
            note("→ \(request)")
            if let tcp {
                tcp.send(content: data, completion: .contentProcessed { [weak self, weak tcp] error in
                    guard let error else { return }
                    Task { @MainActor in
                        guard let self, let tcp, self.tcp === tcp else { return }
                        self.close(error)
                    }
                })
            } else if let accessory {
                accessory.write(data)
            } else if peripheral != nil {
                sendBLE(data)
            }
        }
    }

    private func accept(_ bytes: Data) {
        guard let continuation = pending else { return }
        // Clones pad notifications with NUL bytes and sometimes send stray high bytes; keep printable ASCII.
        response.append(contentsOf: bytes.filter { $0 == 13 || $0 == 10 || (32...126).contains($0) })
        guard response.count <= 32768 else { close(OBDError.invalid); return }
        guard let prompt = response.firstIndex(of: 62) else { return }
        pending = nil
        timeout?.cancel()
        note("← \(Self.visible(response))")
        continuation.resume(returning: String(decoding: response[..<prompt], as: UTF8.self))
    }

    private func ready() {
        guard let continuation = opening else { return }
        opening = nil
        timeout?.cancel()
        continuation.resume()
    }

    /// A command that gets no prompt in time does not tear the link down (as in otosinyal): it returns what
    /// arrived so far, or throws `.timeout` when nothing came. Only opening a link closes on timeout.
    private func armCommandTimeout(seconds: UInt64) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            self?.expireCommand()
        }
    }

    private func expireCommand() {
        guard let continuation = pending else { return }
        pending = nil
        let partial = String(decoding: response, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        note("⏱ zaman aşımı, gelen: \(partial.isEmpty ? "(hiç)" : Self.visible(response))")
        response.removeAll(keepingCapacity: true)
        if partial.isEmpty { continuation.resume(throwing: OBDError.timeout) }
        else { continuation.resume(returning: partial) }
    }

    private func armTimeout(seconds: UInt64) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            self?.close(OBDError.timeout)
        }
    }

    func close(_ error: Error = OBDError.disconnected) {
        if peripheral != nil || tcp != nil || accessory != nil { note("Bağlantı kapandı: \(error.localizedDescription)") }
        timeout?.cancel()
        let device = peripheral
        let connection = tcp
        peripheral = nil
        tcp = nil
        accessory?.close()
        accessory = nil
        tx = nil
        rx = nil
        bleReady = false
        probeBuffer.removeAll()
        probeHit = nil
        finishProbe(false)
        servicesLeft = 0
        queue.removeAll()
        inflight = nil
        connection?.cancel()
        if let device { central.cancelPeripheralConnection(device) }
        let open = opening
        let work = pending
        opening = nil
        pending = nil
        open?.resume(throwing: error)
        work?.resume(throwing: error)
    }
}
