#if DEBUG
import Foundation

/// A pretend watch that speaks the real protocol, for the tests and the `-demo` launch argument.
/// It is not part of release builds.
@MainActor
final class DemoWatch: WatchGATT {
    static let key = Data((0..<16).map { UInt8($0) })

    var channels: Set<UInt16>
    var maxWriteLength = 182
    var onNotify: ((UInt16, Data) -> Void)?
    var onDisconnect: ((String) -> Void)?

    /// Seconds before each reply.
    var delay: TimeInterval = 0.001
    var watchKey = DemoWatch.key
    var refusesLogin = false
    var apps = [
        WatchApp(package: "com.example.timer", name: "Timer", fingerprint: Data([1]), versionCode: 1, canRemove: true),
        WatchApp(package: "com.example.notes", name: "Notes", fingerprint: Data([2]), versionCode: 1, canRemove: true),
    ]
    private(set) var clockWasSet = false
    private(set) var receivedFile: Data?

    private let newer: Bool
    private var keys: SessionKeys?
    private var phoneNonce = Data()
    private let watchNonce = Data((100..<116).map { UInt8($0) })
    private var loggedIn = false
    private var channelsV1: [UInt16: ChannelV1] = [:]
    private var buffer: [UInt8] = []
    private var sequence: UInt8 = 0
    private var parts: [Data] = []
    private var pendingPackage = ""
    private var pendingMD5 = Data()

    init(newer: Bool = false) {
        self.newer = newer
        channels = newer ? [0x005E, 0x005F] : [0x0051, 0x0052, 0x0053, 0x0055]
        if !newer {
            for id in channels {
                var channel = ChannelV1(maxWrite: 182, usesCounter: id != 0x0055)
                channel.incomingCounter = id != 0x0055
                channelsV1[id] = channel
            }
        }
    }

    func enableNotifications(_ channel: UInt16) async throws {}
    func disconnect() {}

    func write(_ data: Data, to channel: UInt16) {
        Task { @MainActor in
            if newer { receiveV2(data) } else { receiveV1(data, on: channel) }
        }
    }

    // MARK: Older channel

    private func receiveV1(_ data: Data, on id: UInt16) {
        guard var channel = channelsV1[id] else { return }
        let output = channel.receive(data)
        channelsV1[id] = channel
        output.writes.forEach { emit(id, $0) }
        for case .message(let message) in output.events {
            if id == 0x0055 { receivePart(message) } else { handle(message) }
        }
    }

    private func reply(_ message: Data) {
        if newer {
            let encrypted = loggedIn
            let body = encrypted ? MiCrypto.ctr(key: keys!.encryptionKey, iv: keys!.encryptionKey, message) : message
            let opcode = encrypted ? FrameV2.opcodeEncrypted : FrameV2.opcodePlain
            emit(0x005E, FrameV2.encode(kind: FrameV2.data, seq: sequence,
                                        payload: Data([FrameV2.channelCommand, opcode]) + body))
            sequence &+= 1
        } else {
            guard var channel = channelsV1[0x0051] else { return }
            // The watch always encrypts with counter 0.
            var body = message
            var header = Data([0, 0, 2, 2])
            if loggedIn, let keys {
                body = MiCrypto.ccmEncrypt(key: keys.encryptionKey,
                                           nonce: SessionKeys.ccmNonce(keys.encryptionNonce, counter: 0),
                                           plaintext: message)
                header = Data([0, 0, 2, 1])
            }
            channel.maxWrite = maxWriteLength
            channelsV1[0x0051] = channel
            emit(0x0051, header + body)
        }
    }

    private func emit(_ channel: UInt16, _ value: Data) {
        let wait = UInt64(delay * 1_000_000_000)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: wait)
            onNotify?(channel, value)
        }
    }

    // MARK: Newer channel

    private func receiveV2(_ data: Data) {
        buffer.append(contentsOf: data)
        for packet in FrameV2.drain(&buffer) {
            if packet.kind == FrameV2.sessionConfig {
                emit(0x005E, FrameV2.encode(kind: FrameV2.sessionConfig, seq: 0, payload: Data([2])))
                continue
            }
            guard packet.kind == FrameV2.data, packet.payload.count >= 2 else { continue }
            emit(0x005E, FrameV2.encode(kind: FrameV2.ack, seq: packet.seq, payload: Data()))
            let head = [UInt8](packet.payload.prefix(2))
            var body = Data(packet.payload.dropFirst(2))
            if head[1] == FrameV2.opcodeEncrypted, let keys {
                body = MiCrypto.ctr(key: keys.decryptionKey, iv: keys.decryptionKey, body)
            }
            if head[0] == FrameV2.channelData { receivePart(body) } else { handle(body) }
        }
    }

    // MARK: Commands

    private func handle(_ data: Data) {
        guard let command = PBMessage(data), let type = command.uint(1), let subtype = command.uint(2) else { return }
        switch (type, subtype) {
        case (1, 26): nonce(command)
        case (1, 27):
            reply(answer(1, 27, field: 3) { $0.message(33) { $0.uint(1, 1) } })
            loggedIn = true
        case (2, 1): reply(answer(2, 1, field: 4) { $0.message(2) { $0.message(1) { $0.uint(1, 82) } } })
        case (2, 2):
            reply(answer(2, 2, field: 4) { $0.message(3) {
                $0.string(1, "DEMO123")
                $0.string(2, "2.1.0")
                $0.string(4, "M2315W1")
            } })
        case (2, 3): clockWasSet = true
        case (2, 62): reply(answer(2, 62, field: 4) { $0.message(44) { $0.uint(1, 40_000_000); $0.uint(2, 128_000_000) } })
        case (20, 0):
            let list = apps
            reply(answer(20, 0, field: 22) { $0.message(1) { writer in
                for app in list {
                    writer.message(1) {
                        $0.string(1, app.package)
                        $0.bytes(2, app.fingerprint)
                        $0.uint(3, UInt64(app.versionCode))
                        $0.bool(4, app.canRemove)
                        $0.string(5, app.name)
                    }
                }
            } })
        case (20, 1):
            pendingPackage = command.message(22)?.message(2)?.string(1) ?? ""
            reply(answer(20, 1, field: 22) { $0.message(3) { $0.uint(1, 0) } })
        case (20, 3):
            let package = command.message(22)?.message(5)?.string(1)
            apps.removeAll { $0.package == package }
        case (22, 0):
            pendingMD5 = command.message(24)?.message(1)?.bytes(2) ?? Data()
            parts = []
            reply(answer(22, 0, field: 24) { $0.message(2) { $0.uint(2, 0); $0.uint(4, 0); $0.uint(5, 512) } })
        default: break
        }
    }

    private func nonce(_ command: PBMessage) {
        guard let nonce = command.message(3)?.message(30)?.bytes(1) else { return }
        if refusesLogin {
            reply(answer(1, 26, field: 3) { $0.uint(3, 4) })
            return
        }
        phoneNonce = nonce
        let derived = MiCrypto.sessionKeys(authKey: watchKey, phoneNonce: nonce, watchNonce: watchNonce)
        // Seen from the watch, the two directions swap.
        keys = SessionKeys(decryptionKey: derived.encryptionKey, encryptionKey: derived.decryptionKey,
                           decryptionNonce: derived.encryptionNonce, encryptionNonce: derived.decryptionNonce)
        for id in Array(channelsV1.keys) { channelsV1[id]?.keys = keys }
        let proof = MiCrypto.hmacSHA256(key: derived.decryptionKey, watchNonce + nonce)
        let mine = watchNonce
        reply(answer(1, 26, field: 3) { $0.message(31) { $0.bytes(1, mine); $0.bytes(2, proof) } })
    }

    private func answer(_ type: UInt64, _ subtype: UInt64, field: Int, _ build: @escaping (inout PBWriter) -> Void) -> Data {
        WatchMessage.command(type, subtype, payload: (field, build))
    }

    private func receivePart(_ part: Data) {
        let bytes = [UInt8](part)
        guard bytes.count >= 4 else { return }
        let total = Int(bytes[0]) | Int(bytes[1]) << 8
        parts.append(Data(bytes[4...]))
        guard parts.count == total else { return }
        let payload = [UInt8](parts.reduce(Data(), +))
        // 00, type, MD5 (16), size (4), file, CRC-32 (4)
        guard payload.count >= 26 else { return }
        let file = Data(payload[22..<payload.count - 4])
        let crc = payload.suffix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let good = crc == MiCrypto.crc32(Data(payload.dropLast(4))) && MiCrypto.md5(file) == pendingMD5
        if good {
            receivedFile = file
            apps.removeAll { $0.package == pendingPackage }
            apps.append(WatchApp(package: pendingPackage, name: (try? RPKArchive.manifest(from: file))?.name ?? pendingPackage,
                                 fingerprint: Data([9]), versionCode: 1, canRemove: true))
        }
        reply(answer(20, 2, field: 22) { $0.message(4) { $0.uint(1, good ? 0 : 1) } })
    }
}
#endif
