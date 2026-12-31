import Foundation

// The newer Bluetooth LE channel (service FE95, 005E from the watch, 005F to it): numbered,
// checksummed frames with acknowledgements.

enum FrameV2 {
    static let nack: UInt8 = 0
    static let ack: UInt8 = 1
    static let sessionConfig: UInt8 = 2
    static let data: UInt8 = 3

    static let channelCommand: UInt8 = 1
    static let channelData: UInt8 = 2
    static let channelActivity: UInt8 = 5
    static let opcodePlain: UInt8 = 1
    static let opcodeEncrypted: UInt8 = 2

    struct Packet: Equatable {
        let kind: UInt8
        let seq: UInt8
        let payload: Data
    }

    /// a5 a5 | type | seq | length (u16 LE) | crc16 of payload (u16 LE) | payload
    static func encode(kind: UInt8, seq: UInt8, payload: Data) -> Data {
        let length = UInt16(payload.count)
        let crc = MiCrypto.crc16(payload)
        var out = Data([0xA5, 0xA5, kind & 0x0F, seq,
                        UInt8(length & 0xFF), UInt8(length >> 8), UInt8(crc & 0xFF), UInt8(crc >> 8)])
        out.append(payload)
        return out
    }

    /// Takes every complete frame off the front of `buffer`. Junk and damaged frames are dropped.
    static func drain(_ buffer: inout [UInt8]) -> [Packet] {
        var packets: [Packet] = []
        while buffer.count >= 2 {
            guard buffer[0] == 0xA5, buffer[1] == 0xA5 else {
                if let next = buffer.dropFirst().firstIndex(of: 0xA5) {
                    buffer.removeFirst(next)
                } else {
                    buffer.removeAll()
                }
                continue
            }
            guard buffer.count >= 3 else { break }
            guard buffer[2] & 0x0F <= data else {
                buffer.removeFirst()
                continue
            }
            guard buffer.count >= 8 else { break }
            let length = Int(buffer[4]) | Int(buffer[5]) << 8
            guard buffer.count >= 8 + length else { break }
            let crc = UInt16(buffer[6]) | UInt16(buffer[7]) << 8
            let payload = Data(buffer[8..<8 + length])
            let packet = Packet(kind: buffer[2] & 0x0F, seq: buffer[3], payload: payload)
            buffer.removeFirst(8 + length)
            if MiCrypto.crc16(payload) == crc { packets.append(packet) }
        }
        return packets
    }

    /// The session settings Mi Fitness on iPhone sends: version 1.0.0, iOS version, maximum frame,
    /// device type 1 (iOS), name, window 16, timeout 15 s. Watches bound from an iPhone expect it.
    static func iosSessionConfig(name: String, osVersion: (Int, Int, Int)) -> Data {
        let nameBytes = Array(name.utf8.prefix(64))
        var bytes: [UInt8] = [
            0x01,
            0x01, 0x03, 0x00, 0x01, 0x00, 0x00,
            0x07, 0x03, 0x00, UInt8(osVersion.0 & 0xFF), UInt8(osVersion.1 & 0xFF), UInt8(osVersion.2 & 0xFF),
            0x02, 0x02, 0x00, 0xFF, 0xFF,
            0x05, 0x01, 0x00, 0x01,
            0x06, UInt8(nameBytes.count), 0x00,
        ]
        bytes += nameBytes
        bytes += [0x03, 0x02, 0x00, 0x10, 0x00,
                  0x04, 0x02, 0x00, 0x98, 0x3A]
        return Data(bytes)
    }
}
