import Foundation

/// The older channel: commands written to 0052, replies on 0051, files on 0055.
@MainActor
final class LinkV1: WatchLink {
    static let commandRead: UInt16 = 0x0051
    static let commandWrite: UInt16 = 0x0052
    static let activity: UInt16 = 0x0053
    static let upload: UInt16 = 0x0055

    let name = "BLE V1"
    let uploadPartOverhead = 0
    var onCommand: ((Data) -> Void)?

    private let gatt: WatchGATT
    private let log: (String) -> Void
    private var channels: [UInt16: ChannelV1] = [:]
    private var waiting: [UInt16: [OneShot<Void>]] = [:]
    private var sliceTimers: [UInt16: Task<Void, Never>] = [:]
    private var deliveryTimeout: TimeInterval
    private var stopped: Error?

    init(gatt: WatchGATT, deliveryTimeout: TimeInterval = 12, log: @escaping (String) -> Void) {
        self.gatt = gatt
        self.deliveryTimeout = deliveryTimeout
        self.log = log
        for id in [Self.commandRead, Self.commandWrite, Self.activity, Self.upload] where gatt.channels.contains(id) {
            channels[id] = ChannelV1(maxWrite: gatt.maxWriteLength, usesCounter: id != Self.upload)
        }
    }

    func start() async throws {
        for id in [Self.commandWrite, Self.commandRead, Self.activity, Self.upload] where channels[id] != nil {
            try await gatt.enableNotifications(id)
        }
    }

    func sendAuth(_ message: Data) async throws {
        try await deliver(message, on: Self.commandWrite, timeout: deliveryTimeout)
    }

    func send(_ message: Data) async throws {
        try await deliver(message, on: Self.commandWrite, timeout: deliveryTimeout)
    }

    func sendData(_ part: Data) async throws {
        guard channels[Self.upload] != nil else { throw WatchError.upload("The watch has no upload channel (0055).") }
        try await deliver(part, on: Self.upload, timeout: deliveryTimeout * 3)
    }

    func use(_ keys: SessionKeys) {
        for id in Array(channels.keys) { channels[id]?.keys = keys }
    }

    func authenticated() {
        for id in Array(channels.keys) { channels[id]?.authenticated() }
        // Anything still waiting was sent before the watch confirmed the login, so it arrived.
        let pending = waiting.values.flatMap { $0 }
        waiting = [:]
        pending.forEach { $0.finish(.success(())) }
    }

    func receive(_ channel: UInt16, _ value: Data) {
        step(channel) { $0.receive(value) }
        armSliceTimer(channel)
    }

    func stop(_ error: Error) {
        stopped = error
        sliceTimers.values.forEach { $0.cancel() }
        sliceTimers = [:]
        let pending = waiting.values.flatMap { $0 }
        waiting = [:]
        pending.forEach { $0.finish(.failure(error)) }
    }

    private func deliver(_ message: Data, on id: UInt16, timeout: TimeInterval) async throws {
        if let stopped { throw stopped }
        guard channels[id] != nil else { throw WatchError.noChannels }
        let delivery = OneShot<Void>()
        waiting[id, default: []].append(delivery)
        step(id) { $0.send(message) }
        do {
            try await delivery.value(timeout: timeout, or: WatchError.notDelivered)
        } catch {
            if waiting[id]?.first === delivery {
                waiting[id]?.removeFirst()
                step(id) { $0.abandon() }
            }
            throw error
        }
    }

    private func step(_ id: UInt16, _ operation: (inout ChannelV1) -> ChannelV1.Output) {
        guard var channel = channels[id] else { return }
        // iOS may negotiate a larger packet size after connecting.
        channel.maxWrite = gatt.maxWriteLength
        let output = operation(&channel)
        channels[id] = channel
        for write in output.writes { gatt.write(write, to: id) }
        for event in output.events { handle(event, from: id) }
    }

    private func handle(_ event: ChannelV1.Event, from id: UInt16) {
        switch event {
        case .message(let message):
            if id == Self.commandRead || id == Self.commandWrite { onCommand?(message) }
        case .delivered(let accepted):
            guard let first = waiting[id]?.first else { return }
            waiting[id]?.removeFirst()
            first.finish(accepted ? .success(()) : .failure(WatchError.notDelivered))
        case .undecryptable(let count):
            log("← \(String(format: "%04X", id)): a message of \(count) bytes could not be decrypted (ignored)")
        case .unexpected(let what):
            log("← \(String(format: "%04X", id)): \(what)")
        }
    }

    /// Asks again for slices that stop arriving.
    private func armSliceTimer(_ id: UInt16) {
        sliceTimers[id]?.cancel()
        guard channels[id]?.isReceiving == true else { return }
        sliceTimers[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.step(id) { $0.requestMissing() }
            self.armSliceTimer(id)
        }
    }
}
