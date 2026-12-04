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
    private let profiles: [[CBUUID]] = [
        ["FFF0", "FFF2", "FFF1"].map { CBUUID(string: $0) },
        ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "6E400002-B5A3-F393-E0A9-E50E24DCCA9E", "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"].map { CBUUID(string: $0) }
    ]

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
        guard let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name else { return }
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
    }

    func openBLE(_ id: UUID) async throws {
        guard let device = found[id], central.state == .poweredOn else { throw OBDError.unsupported }
        close()
        stopScan()
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            peripheral = device
            device.delegate = self
            central.connect(device)
            armTimeout(seconds: 15)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        peripheral.discoverServices(profiles.map { $0[0] })
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { close(error ?? OBDError.disconnected) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { close(error ?? OBDError.disconnected) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { item in profiles.contains { $0[0] == item.uuid } }),
              let profile = profiles.first(where: { $0[0] == service.uuid }) else {
            close(error ?? OBDError.unsupported)
            return
        }
        peripheral.discoverCharacteristics(Array(profile.dropFirst()), for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, let profile = profiles.first(where: { $0[0] == service.uuid }),
              let tx = service.characteristics?.first(where: { $0.uuid == profile[1] }),
              let rx = service.characteristics?.first(where: { $0.uuid == profile[2] }),
              tx.properties.contains(.write) || tx.properties.contains(.writeWithoutResponse),
              rx.properties.contains(.notify) || rx.properties.contains(.indicate) else {
            close(error ?? OBDError.unsupported)
            return
        }
        self.tx = tx
        self.rx = rx
        peripheral.setNotifyValue(true, for: rx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === rx else { return }
        if let error { close(error) }
        else if characteristic.isNotifying { ready() }
        else { close(OBDError.disconnected) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === rx else { return }
        if let error { close(error) }
        else if let bytes = characteristic.value { accept(bytes) }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if self.peripheral === peripheral, let error { close(error) }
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
        guard tcp != nil || accessory != nil || (peripheral != nil && tx != nil && rx?.isNotifying == true) else { throw OBDError.disconnected }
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
            } else if let peripheral, let tx {
                peripheral.writeValue(data, for: tx, type: tx.properties.contains(.write) ? .withResponse : .withoutResponse)
            }
        }
    }

    private func accept(_ bytes: Data) {
        guard let continuation = pending else { return }
        response.append(bytes)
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
