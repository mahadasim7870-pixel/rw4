import Foundation
import Compression

struct RPKManifest: Equatable {
    let package: String
    let name: String?
    let versionName: String?
    var versionCode: Int = 1
    var icon: String?
}

/// Minimal ZIP reader, enough to pull manifest.json out of an RPK.
/// It does not verify the RPK signature.
enum RPKArchive {
    enum Failure: LocalizedError {
        case notZip, noManifest, unsupported
        var errorDescription: String? {
            switch self {
            case .notZip: return "Not a valid RPK (ZIP) file."
            case .noManifest: return "No manifest.json inside."
            case .unsupported: return "Unsupported compression or manifest too large."
            }
        }
    }

    static func manifest(from data: Data) throws -> RPKManifest {
        let json = try entry(named: "manifest.json", in: [UInt8](data))
        guard let values = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let package = values["package"] as? String, !package.isEmpty else { throw Failure.noManifest }
        // Some build tools write the version code as text.
        let code = (values["versionCode"] as? NSNumber)?.intValue
            ?? (values["versionCode"] as? String).flatMap { Int($0) }
        return RPKManifest(package: package, name: values["name"] as? String,
                           versionName: values["versionName"] as? String, versionCode: code ?? 1,
                           icon: values["icon"] as? String)
    }

    /// The app's icon image, if the manifest names one.
    static func icon(from data: Data) -> Data? {
        guard let path = try? manifest(from: data).icon else { return nil }
        let name = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return try? entry(named: name, in: [UInt8](data))
    }

    private static func entry(named name: String, in bytes: [UInt8]) throws -> Data {
        func u16(_ offset: Int) throws -> Int {
            guard offset >= 0, offset + 2 <= bytes.count else { throw Failure.notZip }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        func u32(_ offset: Int) throws -> Int {
            try u16(offset) | u16(offset + 2) << 16
        }

        // The end-of-central-directory record sits in the last 64 KB + 22 bytes.
        guard bytes.count >= 22 else { throw Failure.notZip }
        var end = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        while try u32(end) != 0x06054b50 {
            end -= 1
            guard end >= lowest else { throw Failure.notZip }
        }

        let count = try u16(end + 10)
        var offset = try u32(end + 16)
        for _ in 0..<count {
            guard try u32(offset) == 0x02014b50 else { throw Failure.notZip }
            let method = try u16(offset + 10)
            let packed = try u32(offset + 20)
            let size = try u32(offset + 24)
            let nameLength = try u16(offset + 28)
            let skip = try nameLength + u16(offset + 30) + u16(offset + 32)
            let local = try u32(offset + 42)
            guard offset + 46 + nameLength <= bytes.count else { throw Failure.notZip }
            if String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self) == name {
                let start = try local + 30 + u16(local + 26) + u16(local + 28)
                guard start + packed <= bytes.count else { throw Failure.notZip }
                guard size > 0, size <= 1_000_000 else { throw Failure.unsupported }
                let body = Array(bytes[start..<(start + packed)])
                if method == 0 { return Data(body) }
                guard method == 8 else { throw Failure.unsupported }
                var output = [UInt8](repeating: 0, count: size)
                let written = compression_decode_buffer(&output, size, body, body.count, nil, COMPRESSION_ZLIB)
                guard written == size else { throw Failure.notZip }
                return Data(output)
            }
            offset += 46 + skip
        }
        throw Failure.noManifest
    }
}
