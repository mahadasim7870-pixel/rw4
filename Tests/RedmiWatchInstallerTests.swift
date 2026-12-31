import XCTest
import SQLite3
@testable import RedmiWatchInstaller

final class RedmiWatchInstallerTests: XCTestCase {
    private let stored = Data(base64Encoded: "UEsDBBQAAAAAAOR1nF2PXQ5eZAAAAGQAAAAGAAAAYXBwLmpzeHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eFBLAwQUAAAAAADkdZxdaSh5v1IAAABSAAAADQAAAG1hbmlmZXN0Lmpzb257InBhY2thZ2UiOiJjb20uZXhhbXBsZS5kZW1vIiwibmFtZSI6IkRlbW8iLCJ2ZXJzaW9uTmFtZSI6IjEuMC4wIiwidmVyc2lvbkNvZGUiOjF9UEsBAhQDFAAAAAAA5HWcXY9dDl5kAAAAZAAAAAYAAAAAAAAAAAAAAIABAAAAAGFwcC5qc1BLAQIUAxQAAAAAAOR1nF1pKHm/UgAAAFIAAAANAAAAAAAAAAAAAACAAYgAAABtYW5pZmVzdC5qc29uUEsFBgAAAAACAAIAbwAAAAUBAAAAAA==")!
    private let deflated = Data(base64Encoded: "UEsDBBQAAAAIAOR1nF2PXQ5eBgAAAGQAAAAGAAAAYXBwLmpzq6igPQAAUEsDBBQAAAAIAOR1nF1pKHm/QQAAAFIAAAANAAAAbWFuaWZlc3QuanNvbqtWKkhMzk5MT1WyUkrOz9VLrUjMLchJ1UtJzc1X0lHKS8wFybhAeGWpRcWZ+Xl+EEFDPQM9A4Soc35KqpKVYS0AUEsBAhQDFAAAAAgA5HWcXY9dDl4GAAAAZAAAAAYAAAAAAAAAAAAAAIABAAAAAGFwcC5qc1BLAQIUAxQAAAAIAOR1nF1pKHm/QQAAAFIAAAANAAAAAAAAAAAAAACAASoAAABtYW5pZmVzdC5qc29uUEsFBgAAAAACAAIAbwAAAJYAAAAAAA==")!
    private let expected = RPKManifest(package: "com.example.demo", name: "Demo", versionName: "1.0.0", versionCode: 1)

    func testPairingKeyValidation() {
        let key = "0123456789abcdef0123456789abcdef"
        XCTAssertEqual(PairingKey.normalize(" 0x" + key.uppercased() + "\n"), key)
        XCTAssertNil(PairingKey.normalize(String(key.dropLast())))
        XCTAssertNil(PairingKey.normalize(String(key.dropLast()) + "g"))
    }

    func testManifestFromStoredAndDeflatedArchives() throws {
        XCTAssertEqual(try RPKArchive.manifest(from: stored), expected)
        XCTAssertEqual(try RPKArchive.manifest(from: deflated), expected)
    }

    func testDamagedArchivesThrow() {
        XCTAssertThrowsError(try RPKArchive.manifest(from: Data()))
        XCTAssertThrowsError(try RPKArchive.manifest(from: Data(repeating: 0, count: 200)))
        XCTAssertThrowsError(try RPKArchive.manifest(from: Data(deflated.suffix(40))))
    }

    func testLibraryImportKeepsBothCopiesAndDeletes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("demo.rpk")
        try deflated.write(to: source)
        let library = RPKLibrary(folder: root.appendingPathComponent("library"))
        try library.add(source)
        try library.add(source)
        var files = try library.files()
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files.first?.manifest, expected)
        try library.remove(files[0])
        files = try library.files()
        XCTAssertEqual(files.count, 1)
    }

    func testKeychainRoundTrip() throws {
        let store = KeychainStore(service: "tests." + UUID().uuidString)
        do {
            try store.save("first")
        } catch let error as KeychainError where error.status == errSecMissingEntitlement {
            throw XCTSkip("Keychain is unavailable in this unsigned test run.")
        }
        try store.save("second")
        XCTAssertEqual(try store.load(), "second")
        try store.delete()
        XCTAssertNil(try store.load())
    }

    func testImportsKeysFromMiFitnessStyleDatabase() throws {
        let archived = "00112233445566778899aabbccddeeff"
        let json = "ffeeddccbbaa99887766554433221100"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let archive = try NSKeyedArchiver.archivedData(
            withRootObject: [["encryptKey": archived, "name": "Demo Watch"]] as NSArray,
            requiringSecureCoding: false)
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("manifest.sqlite").path, &database), SQLITE_OK)
        // Leave the connection open so the rows are still in the write-ahead log.
        defer { sqlite3_close(database) }
        let hex = archive.map { String(format: "%02x", $0) }.joined()
        let sql = "PRAGMA journal_mode=WAL; CREATE TABLE manifest(key TEXT, inline_data BLOB);"
            + "INSERT INTO manifest VALUES('registerList_de', X'\(hex)');"
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        try Data("{\"encryptKey\":\"\(json)\"}".utf8).write(to: folder.appendingPathComponent("large-value"))

        let found = try MiFitnessImport.keys(inFolder: folder)
        XCTAssertEqual(Set(found.map(\.key)), [archived, json])
        XCTAssertEqual(found.first { $0.key == archived }?.label, "Demo Watch")
    }
}

final class XiaomiSignInTests: XCTestCase {
    // Expected values come from a separate Python implementation of the same scheme.
    private let security = Data((0..<16).map { UInt8($0) }).base64EncodedString()
    private let nonce = Data((100..<112).map { UInt8($0) }).base64EncodedString()

    private func fields(streamStyle: Bool) -> [String: String] {
        Dictionary(uniqueKeysWithValues: XiaomiSignIn.parameters(
            path: "/app/v1/source/get_source_list", data: #"{"page_size":50,"status":1}"#,
            security: security, nonce: nonce, streamStyle: streamStyle))
    }

    func testRequestEncryption() {
        let normal = fields(streamStyle: false)
        XCTAssertEqual(normal["data"], "cBCdtoHCqjZeWzZ0C+BKEf794ugGQCHpa0Ob")
        XCTAssertEqual(normal["rc4_hash__"], "eXm3p7TdghZCYiR5Q501DYTo5eU9ZRT9P0Oneg==")
        XCTAssertEqual(normal["signature"], "fJI9XV1ShELX8D6j8WliLnxGnas=")
        let stream = fields(streamStyle: true)
        XCTAssertEqual(stream["data"], "cBCdtoHCqjZeWzZ0C+BKEf794ugGQCHpa0Ob")
        XCTAssertEqual(stream["rc4_hash__"], "NeDzOhMWwgGeIRKK0yZH+j1ztr3iIy+5vMOgSA==")
        XCTAssertEqual(stream["signature"], "m4lAs+ZwLh/fD24ZGFpLmNdt8tw=")
    }

    func testImportReadsNestedDetail() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = String(repeating: "c3", count: 16)
        let record: [String: Any] = ["name": "Redmi Watch 4", "detail": "{\"encrypt_key\":\"\(key)\"}"]
        try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
            .write(to: folder.appendingPathComponent("record"))
        let found = try MiFitnessImport.keys(inFolder: folder)
        XCTAssertEqual(found, [FoundKey(key: key, label: "Redmi Watch 4")])
    }
}

final class AppFolderTests: XCTestCase {
    func testAppFolderIsVisibleInFiles() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool, true)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "LSSupportsOpeningDocumentsInPlace") as? Bool, true)
    }

    func testAdoptsLooseFiles() throws {
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: inbox) }
        let loose = inbox.appendingPathComponent("game.rpk")
        try Data([1, 2, 3]).write(to: loose)
        let library = RPKLibrary(folder: inbox.appendingPathComponent("RPK"))
        try library.adopt(from: inbox)
        XCTAssertFalse(FileManager.default.fileExists(atPath: loose.path))
        XCTAssertEqual(try library.files().map(\.url.lastPathComponent), ["game.rpk"])
    }
}

