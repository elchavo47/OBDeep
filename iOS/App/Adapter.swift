import Combine
@preconcurrency import CoreBluetooth
import Foundation
import Network

struct AdapterChoice: Identifiable {
    let id: UUID
    let name: String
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

    /// Standard GATT services that never carry the serial link.
    private static let standard = Set(["1800", "1801", "180A", "180F", "1805", "180D"].map { CBUUID(string: $0) })

    func scan() {
        discoveryRequested = true
        if central.state == .poweredOn {
            // Duplicates on, so RSSI keeps updating while the list is open; updates are throttled below.
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            bluetooth = "BLE adaptörü seç."
        }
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
        let named = (advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name)?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some clones advertise no name at all; keep them when they advertise a known serial service.
        guard let name = (named?.isEmpty == false ? named : nil)
                ?? (advertised.contains(where: { uuid in Self.known.contains { $0.service == uuid } }) ? "OBD-II BLE" : nil) else { return }
        let strength = RSSI.intValue == 127 ? nil : RSSI.intValue
        if let index = choices.firstIndex(where: { $0.id == peripheral.identifier }) {
            let old = choices[index]
            let changed = (old.rssi ?? 0) - (strength ?? 0)
            guard Date().timeIntervalSince(old.seen) > 0.8 || abs(changed) >= 4 else { return }
            choices[index].rssi = strength ?? old.rssi
            choices[index].seen = Date()
            return
        }
        found[peripheral.identifier] = peripheral
        choices.append(.init(id: peripheral.identifier, name: name, rssi: strength))
        // Likely OBD adapters first, then by signal.
        choices.sort { lhs, rhs in
            let a = Self.looksOBD(lhs.name), b = Self.looksOBD(rhs.name)
            if a != b { return a }
            return (lhs.rssi ?? -127) > (rhs.rssi ?? -127)
        }
    }

    private static func looksOBD(_ name: String) -> Bool {
        let n = name.uppercased()
        return ["OBD", "ELM", "VLINK", "V-LINK", "VGATE", "ICAR", "KONNWEI", "KW9", "VEEPEAK", "CARISTA", "IOS-VLINK", "ANDROID-VLINK", "STN", "LINK"].contains { n.contains($0) }
    }

    func openBLE(_ id: UUID) async throws {
        guard central.state == .poweredOn else { throw OBDError.unsupported }
        // A device iOS already knows can be reconnected even if this scan hasn't seen it.
        guard let device = found[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else { throw OBDError.unsupported }
        close()
        stopScan()
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            peripheral = device
            device.delegate = self
            central.connect(device)
            armTimeout(seconds: 20)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        // Discover everything: clones use many different service UUIDs and some hide the serial service
        // behind a second one, so a filtered discovery misses them.
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { close(error ?? OBDError.disconnected) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { close(error ?? OBDError.disconnected) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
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
        servicesLeft -= 1
        guard servicesLeft <= 0 else { return }
        guard let (write, notify) = Self.pick(peripheral.services ?? []) else {
            close(OBDError.unsupported)
            return
        }
        tx = write
        rx = notify
        // Acknowledged writes when the adapter supports them (as SwiftOBD2 and most OBD apps do): delivery is
        // confirmed and chunks never overrun the clone's buffer. didWriteValueFor falls back if they're rejected.
        writeType = write.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.setNotifyValue(true, for: notify)
        // Some clones never confirm the subscription even though notifications work; don't wait forever.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.peripheral === peripheral, !self.bleReady, self.rx != nil else { return }
            self.bleReady = true
            self.ready()
        }
    }

    /// Chooses the serial pair: a known layout first, otherwise any non-standard service with a writable
    /// and a notifying characteristic (the same characteristic is fine).
    private static func pick(_ services: [CBService]) -> (CBCharacteristic, CBCharacteristic)? {
        let canWrite: (CBCharacteristic) -> Bool = { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
        let canNotify: (CBCharacteristic) -> Bool = { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
        for layout in known {
            guard let service = services.first(where: { $0.uuid == layout.service }), let items = service.characteristics,
                  let write = items.first(where: { $0.uuid == layout.write && canWrite($0) }),
                  let notify = items.first(where: { $0.uuid == layout.notify && canNotify($0) }) else { continue }
            return (write, notify)
        }
        for service in services where !standard.contains(service.uuid) {
            let items = service.characteristics ?? []
            // One characteristic doing both (HM-10 style) is the most common unknown layout.
            if let both = items.first(where: { canWrite($0) && canNotify($0) }) { return (both, both) }
            if let write = items.first(where: canWrite), let notify = items.first(where: canNotify) { return (write, notify) }
        }
        return nil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === rx, !bleReady else { return }
        // Errors here are common on clones that notify anyway; the ATZ handshake decides if the link works.
        bleReady = true
        ready()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === rx else { return }
        if error == nil, let bytes = characteristic.value { accept(bytes) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral else { return }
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
            armTimeout(seconds: seconds)
            let data = Data((request + "\r").utf8)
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
        continuation.resume(returning: String(decoding: response[..<prompt], as: UTF8.self))
    }

    private func ready() {
        guard let continuation = opening else { return }
        opening = nil
        timeout?.cancel()
        continuation.resume()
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
