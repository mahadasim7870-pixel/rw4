import CommonCrypto
import CryptoKit
import Foundation

/// The cryptography Xiaomi wearables use for their login and channels.
enum MiCrypto {
    static func hmacSHA256(key: Data, _ message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    /// HKDF-SHA256, salt = phone nonce + watch nonce, key = the watch's pairing key, 64 bytes.
    static func sessionKeys(authKey: Data, phoneNonce: Data, watchNonce: Data) -> SessionKeys {
        let okm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: authKey),
                                         salt: phoneNonce + watchNonce,
                                         info: Data("miwear-auth".utf8),
                                         outputByteCount: 64)
        let b = okm.withUnsafeBytes { Array($0) }
        return SessionKeys(decryptionKey: Data(b[0..<16]), encryptionKey: Data(b[16..<32]),
                           decryptionNonce: Data(b[32..<36]), encryptionNonce: Data(b[36..<40]))
    }

    static func md5(_ data: Data) -> Data {
        Data(Insecure.MD5.hash(data: data))
    }

    /// CRC-32 as zlib computes it.
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crc32Table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let crc32Table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    /// CRC-16/ARC, the frame checksum of the newer channel.
    static func crc16(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 { crc = crc & 1 != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
        }
        return crc
    }

    // MARK: - AES-CCM (12-byte nonce, 4-byte tag, no extra data)

    /// Returns ciphertext followed by the tag.
    static func ccmEncrypt(key: Data, nonce: Data, plaintext: Data) -> Data {
        let aes = AESBlock(key: key)
        let p = [UInt8](plaintext)
        let tag = ccmTag(aes, nonce: [UInt8](nonce), plaintext: p)
        return Data(ccmKeystream(aes, nonce: [UInt8](nonce), p) + tag)
    }

    /// Nil when the tag does not match.
    static func ccmDecrypt(key: Data, nonce: Data, ciphertext: Data) -> Data? {
        let c = [UInt8](ciphertext)
        guard c.count >= 4 else { return nil }
        let aes = AESBlock(key: key)
        let plaintext = ccmKeystream(aes, nonce: [UInt8](nonce), Array(c.dropLast(4)))
        let expected = ccmTag(aes, nonce: [UInt8](nonce), plaintext: plaintext)
        var difference: UInt8 = 0
        for i in 0..<4 { difference |= expected[i] ^ c[c.count - 4 + i] }
        return difference == 0 ? Data(plaintext) : nil
    }

    private static func counterBlock(_ flags: UInt8, _ nonce: [UInt8], _ value: Int) -> [UInt8] {
        [flags] + nonce + [UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    private static func ccmTag(_ aes: AESBlock, nonce: [UInt8], plaintext p: [UInt8]) -> [UInt8] {
        // Flags: tag length 4 -> ((4-2)/2) << 3, length field 3 -> 2.
        var mac = aes.encrypt(counterBlock(0x0A, nonce, p.count))
        for start in stride(from: 0, to: p.count, by: 16) {
            for i in start..<min(start + 16, p.count) { mac[i - start] ^= p[i] }
            mac = aes.encrypt(mac)
        }
        let mask = aes.encrypt(counterBlock(2, nonce, 0))
        return (0..<4).map { mac[$0] ^ mask[$0] }
    }

    private static func ccmKeystream(_ aes: AESBlock, nonce: [UInt8], _ input: [UInt8]) -> [UInt8] {
        var out = input
        for (index, start) in stride(from: 0, to: input.count, by: 16).enumerated() {
            let stream = aes.encrypt(counterBlock(2, nonce, index + 1))
            for i in start..<min(start + 16, input.count) { out[i] ^= stream[i - start] }
        }
        return out
    }

    // MARK: - AES-CTR (newer channel)

    /// AES-128-CTR with a 128-bit big-endian counter starting at `iv`.
    static func ctr(key: Data, iv: Data, _ input: Data) -> Data {
        let aes = AESBlock(key: key)
        var counter = [UInt8](iv)
        var out = [UInt8](input)
        for start in stride(from: 0, to: out.count, by: 16) {
            let stream = aes.encrypt(counter)
            for i in start..<min(start + 16, out.count) { out[i] ^= stream[i - start] }
            for i in stride(from: 15, through: 0, by: -1) {
                counter[i] &+= 1
                if counter[i] != 0 { break }
            }
        }
        return Data(out)
    }
}

/// One AES-128 key, encrypting single blocks. Apple has no CCM, so it is built on this.
private final class AESBlock {
    private var cryptor: CCCryptorRef?

    init(key: Data) {
        let status = key.withUnsafeBytes { bytes in
            CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                            bytes.baseAddress, key.count, nil, &cryptor)
        }
        precondition(status == kCCSuccess, "AES setup failed")
    }

    deinit { CCCryptorRelease(cryptor) }

    func encrypt(_ block: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        var moved = 0
        let status = CCCryptorUpdate(cryptor, block, 16, &out, 16, &moved)
        precondition(status == kCCSuccess && moved == 16, "AES block failed")
        return out
    }
}

struct SessionKeys: Equatable {
    let decryptionKey: Data
    let encryptionKey: Data
    let decryptionNonce: Data
    let encryptionNonce: Data

    /// Nonce for the older channel: nonce4 + 4 zero bytes + message counter (little-endian).
    static func ccmNonce(_ base: Data, counter: UInt32) -> Data {
        var nonce = Data(base)
        nonce.append(contentsOf: [0, 0, 0, 0])
        withUnsafeBytes(of: counter.littleEndian) { nonce.append(contentsOf: $0) }
        return nonce
    }
}
