import XCTest
@testable import RedmiWatchInstaller

private func hex(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

final class AccountWatchTests: XCTestCase {
    func testReadsWatchesAndMergesRegions() {
        let a = String(repeating: "a1", count: 16), b = String(repeating: "b2", count: 16)
        let first: [String: Any] = ["result": ["list": [
            ["name": "Redmi Watch 4", "model": "M2315W1", "did": "1",
             "detail": ["encrypt_key": a, "mac": "AA:BB:CC:DD:EE:FF"]],
            ["name": "Text detail", "did": "2", "detail": "{\"auth_key\":\"\(b)\",\"phone_id\":\"phone\"}"],
        ]]]
        let second: [String: Any] = ["result": ["list": [["name": "Redmi Watch 4", "did": "1", "detail": ["auth_key": b]]]]]
        let all = AccountWatch.merge(AccountWatch.list(in: first, region: "cn"), AccountWatch.list(in: second, region: "de"))
        XCTAssertEqual(all.map(\.name), ["Redmi Watch 4", "Text detail"])
        XCTAssertEqual(all[0].keys, [a, b])
        XCTAssertEqual(all[0].mac, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(all[1].deviceID, "phone")
        XCTAssertEqual(all[0].keyData.first, hex(a))
    }
}

/// Published test values, so the encryption is checked against something other than itself.
final class CryptoTests: XCTestCase {
    func testChecksums() {
        XCTAssertEqual(MiCrypto.crc16(Data("123456789".utf8)), 0xBB3D)
        XCTAssertEqual(MiCrypto.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    /// NIST SP 800-38A, F.5.1.
    func testCounterMode() {
        let out = MiCrypto.ctr(key: hex("2b7e151628aed2a6abf7158809cf4f3c"), iv: hex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"),
                               hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"))
        XCTAssertEqual(out, hex("874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff"))
    }

    func testCCMRoundTripAndTamper() {
        let key = Data(repeating: 3, count: 16), nonce = Data(repeating: 4, count: 12)
        let text = Data((0..<40).map { UInt8($0) })
        var sealed = MiCrypto.ccmEncrypt(key: key, nonce: nonce, plaintext: text)
        XCTAssertEqual(sealed.count, 44)
        XCTAssertEqual(MiCrypto.ccmDecrypt(key: key, nonce: nonce, ciphertext: sealed), text)
        sealed[0] ^= 1
        XCTAssertNil(MiCrypto.ccmDecrypt(key: key, nonce: nonce, ciphertext: sealed))
    }
}

/// The whole conversation against the demo watch, over both kinds of channel.
@MainActor
final class SessionTests: XCTestCase {
    private var timing: SessionTiming {
        SessionTiming(firstLogin: 2, login: 1, reply: 3, installResult: 5, afterDelete: 0.1, resend: 1, delivery: 3)
    }
    private let companion = CompanionInfo(name: "iPhone")

    private func run(newer: Bool) async throws {
        let watch = DemoWatch(newer: newer)
        let session = WatchSession(gatt: watch, timing: timing) { print($0) }
        try await session.login(keys: [Data(repeating: 9, count: 16), DemoWatch.key], deviceID: nil, companion: companion)
        try await session.syncClock(uses24Hour: true)
        let info = try await session.deviceInfo()
        XCTAssertEqual(info.firmware, "2.1.0")
        let battery = try await session.battery()
        XCTAssertEqual(battery, 82)
        let storage = try await session.storage()
        XCTAssertEqual(storage.free, 88_000_000)
        var apps = try await session.apps()
        XCTAssertEqual(apps.map(\.name), ["Timer", "Notes"])
        XCTAssertTrue(watch.clockWasSet)

        let file = Data((0..<6000).map { UInt8($0 % 251) })
        var progress: [Double] = []
        try await session.install(file, package: "com.example.new", versionCode: 3) { progress.append($0) }
        XCTAssertEqual(watch.receivedFile, file)
        XCTAssertEqual(progress.last, 1)

        apps = try await session.apps()
        try await session.delete(apps[0])
        apps = try await session.apps()
        XCTAssertEqual(apps.map(\.package), ["com.example.notes", "com.example.new"])
        session.close()
    }

    func testOlderChannel() async throws { try await run(newer: false) }
    func testNewerChannel() async throws { try await run(newer: true) }

    func testWrongKeyIsReported() async {
        let session = WatchSession(gatt: DemoWatch(), timing: timing) { _ in }
        do {
            try await session.login(keys: [Data(repeating: 9, count: 16)], deviceID: nil, companion: companion)
            XCTFail("logged in with the wrong key")
        } catch {
            XCTAssertEqual(error as? WatchError, .wrongKey(1))
        }
    }

    func testRefusedLoginIsReported() async {
        let watch = DemoWatch()
        watch.refusesLogin = true
        let session = WatchSession(gatt: watch, timing: timing) { _ in }
        do {
            try await session.login(keys: [DemoWatch.key], deviceID: "phone", companion: companion)
            XCTFail("logged in to a watch that refuses")
        } catch {
            XCTAssertEqual(error as? WatchError, .loginRefused(4))
        }
    }
}
