import ExternalAccessory
import Foundation

struct AccessoryChoice: Identifiable {
    let id: Int
    let name: String
    let protocolName: String
}

final class AccessoryLink: NSObject, StreamDelegate {
    let session: EASession
    let receive: (Data) -> Void
    let finish: (Error) -> Void
    private let input: InputStream
    private let output: OutputStream
    private var buffer = Data()
    private var closed = false

    static func available() -> [AccessoryChoice] {
        let supported = Set(Bundle.main.object(forInfoDictionaryKey: "UISupportedExternalAccessoryProtocols") as? [String] ?? [])
        return EAAccessoryManager.shared().connectedAccessories.compactMap { accessory in
            guard let name = accessory.protocolStrings.first(where: { supported.contains($0) }) else { return nil }
            return AccessoryChoice(id: accessory.connectionID, name: accessory.name, protocolName: name)
        }
    }

    init(choice: AccessoryChoice, receive: @escaping (Data) -> Void, finish: @escaping (Error) -> Void) throws {
        guard let accessory = EAAccessoryManager.shared().connectedAccessories.first(where: { $0.connectionID == choice.id }),
              let session = EASession(accessory: accessory, forProtocol: choice.protocolName),
              let input = session.inputStream, let output = session.outputStream else { throw OBDError.unsupported }
        self.session = session
        self.input = input
        self.output = output
        self.receive = receive
        self.finish = finish
    }

    func open() {
        for stream in [input as Stream, output as Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
    }

    func write(_ bytes: Data) {
        buffer.append(bytes)
        flush()
    }

    private func flush() {
        while !closed && !buffer.isEmpty && output.hasSpaceAvailable {
            let count = buffer.withUnsafeBytes { bytes -> Int in
                guard let start = bytes.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return output.write(start, maxLength: bytes.count)
            }
            if count < 0 { finish(output.streamError ?? OBDError.disconnected); return }
            if count == 0 { return }
            buffer.removeFirst(count)
        }
    }

    func stream(_ stream: Stream, handle event: Stream.Event) {
        guard !closed else { return }
        if event.contains(.errorOccurred) || event.contains(.endEncountered) {
            finish(stream.streamError ?? OBDError.disconnected)
        } else if event.contains(.hasBytesAvailable) {
            let capacity = 2048
            var bytes = [UInt8](repeating: 0, count: capacity)
            let count = input.read(&bytes, maxLength: capacity)
            if count > 0 { receive(Data(bytes.prefix(count))) }
            else if count < 0 { finish(input.streamError ?? OBDError.disconnected) }
        } else if event.contains(.hasSpaceAvailable) {
            flush()
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        for stream in [input as Stream, output as Stream] {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .main, forMode: .common)
        }
    }
}
