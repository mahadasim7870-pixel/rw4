import Foundation

/// The newer channel: frames written to 005F, frames from the watch on 005E.
@MainActor
final class LinkV2: WatchLink {
    static let fromWatch: UInt16 = 0x005E
    static let toWatch: UInt16 = 0x005F

    let name = "BLE V2"
    let uploadPartOverhead = 2 // channel and opcode bytes
    var onCommand: ((Data) -> Void)?

    private let gatt: WatchGATT
    private let log: (String) -> Void
    private let sessionConfig: Data
    private let resendAfter: TimeInterval
    private var buffer: [UInt8] = []
    private var keys: SessionKeys?
    private var encrypts = false
    private var nextSeq: UInt8 = 0
    private var unacknowledged: [UInt8: (frame: Data, delivery: OneShot<Void>)] = [:]
    private var lastReceived: UInt8?
    private var ready: OneShot<Void>?
    private var stopped: Error?

    init(gatt: WatchGATT, sessionConfig: Data, resendAfter: TimeInterval = 4, log: @escaping (String) -> Void) {
        self.gatt = gatt
        self.sessionConfig = sessionConfig
        self.resendAfter = resendAfter
        self.log = log
    }

    func start() async throws {
        try await gatt.enableNotifications(Self.fromWatch)
        for attempt in 1...2 {
            let answer = OneShot<Void>()
            ready = answer
            log("→ opening a session (try \(attempt))")
            write(FrameV2.encode(kind: FrameV2.sessionConfig, seq: 0, payload: sessionConfig))
            do {
                try await answer.value(timeout: resendAfter * 1.5, or: WatchError.noReply("opening a session"))
                return
            } catch {
                if attempt == 2 || stopped != nil { throw error }
            }
        }
    }

    func sendAuth(_ message: Data) async throws {
        try await sendFrame(channel: FrameV2.channelCommand, opcode: FrameV2.opcodePlain, body: message)
    }

    func send(_ message: Data) async throws {
        if encrypts, let keys {
            let body = MiCrypto.ctr(key: keys.encryptionKey, iv: keys.encryptionKey, message)
            try await sendFrame(channel: FrameV2.channelCommand, opcode: FrameV2.opcodeEncrypted, body: body)
        } else {
            try await sendAuth(message)
        }
    }

    func sendData(_ part: Data) async throws {
        try await sendFrame(channel: FrameV2.channelData, opcode: FrameV2.opcodePlain, body: part)
    }

    func use(_ keys: SessionKeys) {
        self.keys = keys
    }

    func authenticated() {
        encrypts = true
    }

    func receive(_ channel: UInt16, _ value: Data) {
        guard channel == Self.fromWatch else { return }
        buffer.append(contentsOf: value)
        for packet in FrameV2.drain(&buffer) { handle(packet) }
    }

    func stop(_ error: Error) {
        stopped = error
        ready?.finish(.failure(error))
        let pending = unacknowledged.values.map { $0.delivery }
        unacknowledged = [:]
        pending.forEach { $0.finish(.failure(error)) }
    }

    private func sendFrame(channel: UInt8, opcode: UInt8, body: Data) async throws {
        if let stopped { throw stopped }
        let seq = nextSeq
        nextSeq &+= 1
        let frame = FrameV2.encode(kind: FrameV2.data, seq: seq, payload: Data([channel, opcode]) + body)
        let delivery = OneShot<Void>()
        unacknowledged[seq] = (frame, delivery)
        defer { unacknowledged[seq] = nil }
        write(frame)
        let resender = Task { @MainActor [weak self] in
            for attempt in 1...3 {
                guard let wait = self?.resendAfter else { return }
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if Task.isCancelled || delivery.isFinished { return }
                if attempt == 3 {
                    delivery.finish(.failure(WatchError.notDelivered))
                } else {
                    self?.log("⚠ no acknowledgement for frame \(seq), sending again")
                    self?.write(frame)
                }
            }
        }
        defer { resender.cancel() }
        try await delivery.value()
    }

    private func write(_ frame: Data) {
        let size = max(20, gatt.maxWriteLength)
        var start = frame.startIndex
        while start < frame.endIndex {
            let end = min(start + size, frame.endIndex)
            gatt.write(Data(frame[start..<end]), to: Self.toWatch)
            start = end
        }
    }

    private func handle(_ packet: FrameV2.Packet) {
        switch packet.kind {
        case FrameV2.sessionConfig:
            ready?.finish(.success(()))
        case FrameV2.ack:
            unacknowledged.removeValue(forKey: packet.seq)?.delivery.finish(.success(()))
        case FrameV2.nack:
            if let pending = unacknowledged[packet.seq] { write(pending.frame) }
        case FrameV2.data:
            write(FrameV2.encode(kind: FrameV2.ack, seq: packet.seq, payload: Data()))
            if packet.seq == lastReceived { return }
            lastReceived = packet.seq
            decode(packet.payload)
        default:
            break
        }
    }

    private func decode(_ payload: Data) {
        guard payload.count >= 2 else { return }
        let bytes = [UInt8](payload.prefix(2))
        var body = Data(payload.dropFirst(2))
        if bytes[1] == FrameV2.opcodeEncrypted {
            guard let keys else {
                log("← an encrypted message before login (ignored)")
                return
            }
            body = MiCrypto.ctr(key: keys.decryptionKey, iv: keys.decryptionKey, body)
        }
        if bytes[0] & 0x0F == FrameV2.channelCommand { onCommand?(body) }
    }
}
