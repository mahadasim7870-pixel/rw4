import CoreBluetooth
import Foundation

/// The real watch, through CoreBluetooth. Everything runs on the main queue.
@MainActor
final class BluetoothTransport: NSObject, WatchGATT {
    static let service = CBUUID(string: "FE95")

    private(set) var channels: Set<UInt16> = []
    var onNotify: ((UInt16, Data) -> Void)?
    var onDisconnect: ((String) -> Void)?
    var maxWriteLength: Int { peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20 }
    var identifier: UUID? { peripheral?.identifier }

    private let log: (String) -> Void
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristics: [UInt16: CBCharacteristic] = [:]
    private var powered: OneShot<Void>?
    private var found: OneShot<CBPeripheral>?
    private var connected: OneShot<Void>?
    private var discovered: OneShot<Void>?
    private var notifying: [UInt16: OneShot<Void>] = [:]
    private var pending: [(UInt16, Data)] = []
    private var retry: Task<Void, Never>?
    private var wantedName = ""
    private var wantedSuffix = ""

    init(log: @escaping (String) -> Void) {
        self.log = log
        super.init()
    }

    /// Finds and connects to the watch: already connected, then remembered, then by name.
    func connect(name: String, mac: String?, known: UUID?) async throws {
        try await powerOn()
        guard let central else { throw WatchError.bluetoothUnavailable }
        wantedName = name.lowercased()
        wantedSuffix = String((mac ?? "").uppercased().filter(\.isHexDigit).suffix(4))

        let already = central.retrieveConnectedPeripherals(withServices: [Self.service])
        let remembered = known.map { central.retrievePeripherals(withIdentifiers: [$0]) } ?? []
        var candidate = already.first { score($0.name) > 0 } ?? remembered.first
        if candidate == nil { candidate = try await scan() }
        guard let target = candidate else { throw WatchError.notFound }

        do {
            try await open(target)
        } catch {
            central.cancelPeripheralConnection(target)
            // A remembered watch can be stale: look for it again once.
            guard remembered.contains(target), !already.contains(target) else { throw error }
            try await open(try await scan())
        }
    }

    private func powerOn() async throws {
        let ready = OneShot<Void>()
        powered = ready
        if let central {
            report(central.state)
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        // Long enough to answer the system's Bluetooth permission prompt.
        try await ready.value(timeout: 30, or: WatchError.bluetoothUnavailable)
    }

    private func report(_ state: CBManagerState) {
        switch state {
        case .poweredOn: powered?.finish(.success(()))
        case .poweredOff: powered?.finish(.failure(WatchError.bluetoothOff))
        case .unauthorized: powered?.finish(.failure(WatchError.bluetoothDenied))
        case .unsupported: powered?.finish(.failure(WatchError.bluetoothUnavailable))
        default: break
        }
    }

    /// 0: not our watch. Higher is a better match.
    private func score(_ name: String?) -> Int {
        guard let name = name?.lowercased(), !name.isEmpty else { return 0 }
        if !wantedSuffix.isEmpty, name.hasSuffix(wantedSuffix.lowercased()) { return 3 }
        if !wantedName.isEmpty, name.hasPrefix(wantedName) { return 2 }
        if name.contains("redmi watch") || name.contains("xiaomi watch") { return 1 }
        return 0
    }

    private func scan() async throws -> CBPeripheral {
        guard let central else { throw WatchError.bluetoothUnavailable }
        log("→ scanning for the watch")
        let result = OneShot<CBPeripheral>()
        found = result
        central.scanForPeripherals(withServices: nil)
        defer {
            central.stopScan()
            found = nil
        }
        return try await result.value(timeout: 20, or: WatchError.notFound)
    }

    private func open(_ target: CBPeripheral) async throws {
        guard let central else { throw WatchError.bluetoothUnavailable }
        peripheral = target
        target.delegate = self
        characteristics = [:]
        channels = []
        log("→ connecting to \(target.name ?? "the watch")")
        let link = OneShot<Void>()
        connected = link
        central.connect(target)
        try await link.value(timeout: 15, or: WatchError.connectionFailed("It took too long."))
        let services = OneShot<Void>()
        discovered = services
        target.discoverServices([Self.service])
        try await services.value(timeout: 15, or: WatchError.connectionFailed("The watch did not list its services."))
        log("← channels: " + channels.sorted().map { String(format: "%04X", $0) }.joined(separator: " "))
        guard !channels.isEmpty else { throw WatchError.noChannels }
    }

    func enableNotifications(_ channel: UInt16) async throws {
        guard let peripheral, let characteristic = characteristics[channel] else { throw WatchError.noChannels }
        if characteristic.isNotifying { return }
        let done = OneShot<Void>()
        notifying[channel] = done
        peripheral.setNotifyValue(true, for: characteristic)
        try await done.value(timeout: 20, or: WatchError.connectionFailed("Notifications did not start."))
    }

    func write(_ data: Data, to channel: UInt16) {
        pending.append((channel, data))
        flush()
    }

    private func flush() {
        guard let peripheral, peripheral.state == .connected else { return }
        while let (channel, data) = pending.first {
            guard let characteristic = characteristics[channel] else {
                pending.removeFirst()
                continue
            }
            if characteristic.properties.contains(.writeWithoutResponse) {
                if !peripheral.canSendWriteWithoutResponse {
                    scheduleRetry()
                    return
                }
                peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
            } else {
                peripheral.writeValue(data, for: characteristic, type: .withResponse)
            }
            pending.removeFirst()
        }
    }

    /// The "ready" callback does not always arrive, so also look again shortly.
    private func scheduleRetry() {
        retry?.cancel()
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000)
            if !Task.isCancelled { self?.flush() }
        }
    }

    func disconnect() {
        retry?.cancel()
        pending = []
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
    }

    private func lost(_ reason: String) {
        let error = WatchError.disconnected(reason)
        pending = []
        connected?.finish(.failure(error))
        discovered?.finish(.failure(error))
        notifying.values.forEach { $0.finish(.failure(error)) }
        onDisconnect?(reason)
    }

    private static func shortID(_ uuid: CBUUID) -> UInt16? {
        let text = uuid.uuidString
        let short = text.count == 4 ? Substring(text) : text.dropFirst(4).prefix(4)
        return UInt16(short, radix: 16)
    }
}

extension BluetoothTransport: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            report(central.state)
            if central.state == .poweredOff, peripheral != nil { lost("Bluetooth was turned off.") }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        MainActor.assumeIsolated {
            // Accept the exact watch at once; accept a same-named one too.
            if score(advertised ?? peripheral.name) > 0 { found?.finish(.success(peripheral)) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated { connected?.finish(.success(())) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription ?? ""
        MainActor.assumeIsolated { connected?.finish(.failure(WatchError.connectionFailed(reason))) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        let reason = error?.localizedDescription ?? ""
        MainActor.assumeIsolated {
            if peripheral === self.peripheral { lost(reason) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
                discovered?.finish(.failure(WatchError.noChannels))
                return
            }
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                if let id = Self.shortID(characteristic.uuid) { characteristics[id] = characteristic }
            }
            channels = Set(characteristics.keys)
            discovered?.finish(.success(()))
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                error: Error?) {
        let reason = error?.localizedDescription
        MainActor.assumeIsolated {
            guard let id = Self.shortID(characteristic.uuid) else { return }
            if let reason {
                notifying[id]?.finish(.failure(WatchError.connectionFailed(reason)))
            } else {
                notifying[id]?.finish(.success(()))
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let id = Self.shortID(characteristic.uuid), let value = characteristic.value else { return }
            onNotify?(id, value)
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated { flush() }
    }
}
