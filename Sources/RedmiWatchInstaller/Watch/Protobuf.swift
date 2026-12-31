import Foundation

/// Just enough of the protobuf wire format for the watch's messages.
struct PBWriter {
    private(set) var data = Data()

    mutating func uint(_ field: Int, _ value: UInt64) {
        key(field, wire: 0)
        varint(value)
    }

    mutating func bool(_ field: Int, _ value: Bool) {
        uint(field, value ? 1 : 0)
    }

    /// sint32 / sint64 (zigzag).
    mutating func sint(_ field: Int, _ value: Int64) {
        uint(field, UInt64(bitPattern: (value << 1) ^ (value >> 63)))
    }

    mutating func float(_ field: Int, _ value: Float) {
        key(field, wire: 5)
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        key(field, wire: 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func string(_ field: Int, _ value: String) {
        bytes(field, Data(value.utf8))
    }

    mutating func message(_ field: Int, _ build: (inout PBWriter) -> Void) {
        var child = PBWriter()
        build(&child)
        bytes(field, child.data)
    }

    private mutating func key(_ field: Int, wire: UInt64) {
        varint(UInt64(field) << 3 | wire)
    }

    private mutating func varint(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            data.append(UInt8(rest & 0x7F) | 0x80)
            rest >>= 7
        }
        data.append(UInt8(rest))
    }
}

/// A parsed message. Every value of every field is kept, in wire order.
struct PBMessage {
    enum Value {
        case varint(UInt64)
        case bytes(Data)
        case fixed32(UInt32)
        case fixed64(UInt64)
    }

    private var fields: [Int: [Value]] = [:]

    /// Nil when the data is not a well-formed message.
    init?(_ data: Data) {
        let b = [UInt8](data)
        var i = 0
        func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]
                i += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let key = readVarint(), key >> 3 > 0, key >> 3 < 1 << 29 else { return nil }
            let field = Int(key >> 3)
            let value: Value
            switch key & 7 {
            case 0:
                guard let v = readVarint() else { return nil }
                value = .varint(v)
            case 1:
                guard b.count - i >= 8 else { return nil }
                value = .fixed64(b[i..<i + 8].reversed().reduce(0) { $0 << 8 | UInt64($1) })
                i += 8
            case 2:
                guard let length = readVarint(), length <= UInt64(b.count - i) else { return nil }
                value = .bytes(Data(b[i..<i + Int(length)]))
                i += Int(length)
            case 5:
                guard b.count - i >= 4 else { return nil }
                value = .fixed32(b[i..<i + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) })
                i += 4
            default:
                return nil
            }
            fields[field, default: []].append(value)
        }
    }

    func has(_ field: Int) -> Bool { fields[field] != nil }

    /// The last value, as protobuf requires for a repeated scalar.
    func uint(_ field: Int) -> UInt64? {
        guard case .varint(let v)? = fields[field]?.last else { return nil }
        return v
    }

    func int(_ field: Int) -> Int? {
        uint(field).flatMap { Int(exactly: $0) }
    }

    func bytes(_ field: Int) -> Data? {
        guard case .bytes(let v)? = fields[field]?.last else { return nil }
        return v
    }

    func string(_ field: Int) -> String? {
        bytes(field).map { String(decoding: $0, as: UTF8.self) }
    }

    func message(_ field: Int) -> PBMessage? {
        bytes(field).flatMap(PBMessage.init)
    }

    /// Every value of a repeated message field.
    func messages(_ field: Int) -> [PBMessage] {
        (fields[field] ?? []).compactMap { value in
            guard case .bytes(let v) = value else { return nil }
            return PBMessage(v)
        }
    }
}
