import Foundation

// The older Bluetooth LE channel (service FE95, characteristics 0051-0055): one characteristic,
// one message in flight, long messages split into numbered slices.
// Adapted from Freeband's MiV1Channel (MIT License, (c) 2026 Mert Cobanov), which follows
// Gadgetbridge's XiaomiCharacteristic. See ACKNOWLEDGEMENTS.md.

/// Byte layouts:
///   n != 0                      slice n of a long message
///   00 00 00 <enc> <count>      a long message of `count` slices follows
///   00 00 01 01 / 00 / 02       ready / all received / refused
///   00 00 01 05 <i>...          send these slices again
///   00 00 02 <enc> [ctr] body   short message (enc 1 encrypted, 2 plain)
///   00 00 03 <result>           short message received (0 = accepted)
struct ChannelV1 {
    enum Event: Equatable {
        case message(Data)
        case delivered(Bool)
        case undecryptable(Int)
        case unexpected(String)
    }

    struct Output {
        var writes: [Data] = []
        var events: [Event] = []

        mutating func append(_ other: Output) {
            writes += other.writes
            events += other.events
        }
    }

    /// Bytes per Bluetooth write, the 2-byte slice number included.
    var maxWrite: Int
    /// Set once the watch has proved it knows the key; incoming messages are decrypted from then on.
    var keys: SessionKeys?
    private(set) var encrypts = false
    private(set) var counter: UInt16 = 1
    /// False for the file-upload characteristic, which always encrypts with counter 0.
    let usesCounter: Bool
    /// Set by the demo watch: the phone puts its message counter in front of encrypted messages.
    var incomingCounter = false

    private enum InFlight {
        case short
        case long(body: [UInt8], sliceSize: Int)
    }

    private var queue: [Data] = []
    private var inFlight: InFlight?
    private var expectedSlices = 0
    private var incomingEncrypted = false
    private var slices: [Int: Data] = [:]

    init(maxWrite: Int, usesCounter: Bool = true) {
        self.maxWrite = maxWrite
        self.usesCounter = usesCounter
    }

    /// Part of a long message has arrived and the rest is still expected.
    var isReceiving: Bool { expectedSlices > 0 }

    private var writeSize: Int { max(maxWrite, 20) }

    /// Login is complete: encrypt from now on, count from 1, forget anything half done.
    mutating func authenticated() {
        encrypts = true
        counter = 1
        queue = []
        inFlight = nil
        expectedSlices = 0
        slices = [:]
    }

    mutating func send(_ message: Data) -> Output {
        queue.append(message)
        return sendNext()
    }

    /// Gives up on the message in flight (after a timeout) so later ones can go.
    mutating func abandon() -> Output {
        inFlight = nil
        return sendNext()
    }

    mutating func receive(_ value: Data) -> Output {
        var out = Output()
        let b = [UInt8](value)
        guard b.count >= 3 else {
            out.events.append(.unexpected("short value of \(b.count) bytes"))
            return out
        }
        let slice = Int(b[0]) | Int(b[1]) << 8
        if slice != 0 {
            receiveSlice(slice, Data(b[2...]), &out)
            return out
        }
        let type = b[2]
        guard type <= 3, b.count >= (type == 0 ? 6 : 4) else {
            out.events.append(.unexpected("control message \(type) of \(b.count) bytes"))
            return out
        }
        switch type {
        case 0:
            incomingEncrypted = b[3] == 1
            expectedSlices = Int(b[4]) | Int(b[5]) << 8
            slices = [:]
            out.writes.append(Data([0, 0, 1, 1]))
        case 1:
            longAcknowledgement(b[3], Array(b[4...]), &out)
        case 2:
            out.writes.append(Data([0, 0, 3, 0]))
            deliver(Data(b[4...]), encrypted: b[3] == 1, &out)
        default:
            guard case .short? = inFlight else {
                out.events.append(.unexpected("acknowledgement with nothing in flight"))
                return out
            }
            inFlight = nil
            out.events.append(.delivered(b[3] == 0))
            out.append(sendNext())
        }
        return out
    }

    /// No slice has arrived for a while: ask for the missing ones.
    mutating func requestMissing() -> Output {
        var out = Output()
        guard expectedSlices > 0 else { return out }
        let missing = (1...expectedSlices).filter { slices[$0] == nil }
        guard !missing.isEmpty else { return out }
        var write = Data([0, 0, 1, 5])
        for index in missing.prefix((writeSize - 4) / 2) { write.append(Self.u16(index)) }
        out.writes.append(write)
        return out
    }

    // MARK: Sending

    private mutating func sendNext() -> Output {
        var out = Output()
        guard inFlight == nil, !queue.isEmpty else { return out }
        let message = queue.removeFirst()
        var body = message
        var ctr: UInt16?
        if encrypts, let keys {
            let value = usesCounter ? counter : 0
            body = MiCrypto.ccmEncrypt(key: keys.encryptionKey,
                                       nonce: SessionKeys.ccmNonce(keys.encryptionNonce, counter: UInt32(value)),
                                       plaintext: message)
            ctr = value
            if usesCounter { counter &+= 1 }
        }
        if body.count + 6 <= writeSize {
            var write = Data([0, 0, 2, ctr == nil ? 2 : 1])
            if let ctr { write.append(Self.u16(Int(ctr))) }
            write.append(body)
            inFlight = .short
            out.writes.append(write)
        } else {
            var whole: [UInt8] = []
            if usesCounter, let ctr { whole = [UInt8](Self.u16(Int(ctr))) }
            whole += [UInt8](body)
            let sliceSize = writeSize - 2
            let count = (whole.count + sliceSize - 1) / sliceSize
            inFlight = .long(body: whole, sliceSize: sliceSize)
            out.writes.append(Data([0, 0, 0, ctr == nil ? 0 : 1]) + Self.u16(count))
        }
        return out
    }

    private mutating func longAcknowledgement(_ subtype: UInt8, _ rest: [UInt8], _ out: inout Output) {
        guard case .long(let body, let sliceSize)? = inFlight else {
            out.events.append(.unexpected("slice acknowledgement \(subtype) with nothing in flight"))
            return
        }
        let count = (body.count + sliceSize - 1) / sliceSize
        func slice(_ index: Int) -> Data {
            let start = (index - 1) * sliceSize
            return Self.u16(index) + Data(body[start..<min(start + sliceSize, body.count)])
        }
        switch subtype {
        case 1:
            for index in stride(from: 1, through: count, by: 1) { out.writes.append(slice(index)) }
        case 0, 2:
            inFlight = nil
            out.events.append(.delivered(subtype == 0))
            out.append(sendNext())
        case 5:
            let wanted = stride(from: 0, to: rest.count - 1, by: 2).map { Int(rest[$0]) | Int(rest[$0 + 1]) << 8 }
            for index in wanted where index >= 1 && index <= count { out.writes.append(slice(index)) }
        default:
            out.events.append(.unexpected("slice acknowledgement \(subtype)"))
        }
    }

    // MARK: Receiving

    private mutating func receiveSlice(_ index: Int, _ bytes: Data, _ out: inout Output) {
        guard index <= expectedSlices else {
            out.events.append(.unexpected("slice \(index) of \(expectedSlices)"))
            return
        }
        slices[index] = bytes
        guard slices.count == expectedSlices else { return }
        out.writes.append(Data([0, 0, 1, 0]))
        var joined = Data()
        for i in 1...expectedSlices { joined.append(slices[i] ?? Data()) }
        expectedSlices = 0
        slices = [:]
        deliver(joined, encrypted: incomingEncrypted, &out)
    }

    private func deliver(_ body: Data, encrypted: Bool, _ out: inout Output) {
        guard encrypted else {
            out.events.append(.message(body))
            return
        }
        // The watch always encrypts with counter 0.
        var body = body
        var counter: UInt32 = 0
        if incomingCounter, body.count > 2 {
            counter = UInt32(body[body.startIndex]) | UInt32(body[body.startIndex + 1]) << 8
            body = Data(body.dropFirst(2))
        }
        guard let keys, let plain = MiCrypto.ccmDecrypt(
            key: keys.decryptionKey, nonce: SessionKeys.ccmNonce(keys.decryptionNonce, counter: counter), ciphertext: body)
        else {
            out.events.append(.undecryptable(body.count))
            return
        }
        out.events.append(.message(plain))
    }

    private static func u16(_ value: Int) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }
}
