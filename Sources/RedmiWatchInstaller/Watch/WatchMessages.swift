import Foundation

// The watch speaks protobuf "Command" messages: type (1), subtype (2), then one payload field.
// Field numbers follow Gadgetbridge's xiaomi.proto and AstroBox-NG's wear protos.

enum CommandType {
    static let auth: UInt64 = 1
    static let system: UInt64 = 2
    static let apps: UInt64 = 20
    static let upload: UInt64 = 22
}

enum SystemSubtype {
    static let battery: UInt64 = 1
    static let deviceInfo: UInt64 = 2
    static let setClock: UInt64 = 3
    static let storage: UInt64 = 62
}

enum AppSubtype {
    static let list: UInt64 = 0
    static let prepareInstall: UInt64 = 1
    static let installResult: UInt64 = 2
    static let delete: UInt64 = 3
}

/// What the phone tells the watch about itself at the end of the login.
struct CompanionInfo {
    var deviceType: UInt64 = 1 // 1 = iOS
    var systemVersion: Float?
    var name: String
    var capability: UInt64? = 0xFFFF_FFFF
    var region: String?

    func encoded() -> Data {
        var info = PBWriter()
        info.uint(1, deviceType)
        if let systemVersion { info.float(2, systemVersion) }
        info.string(3, name)
        if let capability { info.uint(4, capability) }
        if let region { info.string(5, region) }
        return info.data
    }
}

enum WatchMessage {
    static func command(_ type: UInt64, _ subtype: UInt64, payload: (field: Int, build: (inout PBWriter) -> Void)? = nil) -> Data {
        var command = PBWriter()
        command.uint(1, type)
        command.uint(2, subtype)
        if let payload { command.message(payload.field, payload.build) }
        return command.data
    }

    // MARK: Login

    static func authNonce(phoneNonce: Data, deviceID: String? = nil, dynamicCode: Bool = false) -> Data {
        command(CommandType.auth, 26, payload: (3, { account in
            account.message(30) { verify in
                verify.bytes(1, phoneNonce)
                if let deviceID { verify.string(2, deviceID) }
                if dynamicCode { verify.bool(3, true) }
            }
        }))
    }

    static func authConfirm(keys: SessionKeys, phoneNonce: Data, watchNonce: Data, companion: CompanionInfo) -> Data {
        let proof = MiCrypto.hmacSHA256(key: keys.encryptionKey, phoneNonce + watchNonce)
        let info = MiCrypto.ccmEncrypt(key: keys.encryptionKey,
                                       nonce: SessionKeys.ccmNonce(keys.encryptionNonce, counter: 0),
                                       plaintext: companion.encoded())
        return command(CommandType.auth, 27, payload: (3, { account in
            account.message(32) { confirm in
                confirm.bytes(1, proof)
                confirm.bytes(2, info)
            }
        }))
    }

    // MARK: System

    static func system(_ subtype: UInt64) -> Data {
        command(CommandType.system, subtype)
    }

    /// Sends the phone's local date, time and time zone.
    static func setClock(now: Date, timeZone: TimeZone, uses24Hour: Bool) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: now)
        let daylight = Int64(timeZone.daylightSavingTimeOffset(for: now))
        let standard = Int64(timeZone.secondsFromGMT(for: now)) - daylight
        return command(CommandType.system, SystemSubtype.setClock, payload: (4, { system in
            system.message(4) { clock in
                clock.message(1) { date in
                    date.uint(1, UInt64(c.year ?? 2000))
                    date.uint(2, UInt64(c.month ?? 1))
                    date.uint(3, UInt64(c.day ?? 1))
                }
                clock.message(2) { time in
                    time.uint(1, UInt64(c.hour ?? 0))
                    time.uint(2, UInt64(c.minute ?? 0))
                    time.uint(3, UInt64(c.second ?? 0))
                    time.uint(4, UInt64((c.nanosecond ?? 0) / 1_000_000))
                }
                clock.message(3) { zone in
                    zone.sint(1, standard / 900) // 15-minute blocks
                    zone.sint(2, daylight / 900)
                    zone.string(3, timeZone.identifier)
                }
                clock.bool(4, !uses24Hour)
            }
        }))
    }

    // MARK: Apps

    static func appList() -> Data {
        command(CommandType.apps, AppSubtype.list)
    }

    static func prepareInstall(package: String, versionCode: UInt64, size: Int) -> Data {
        command(CommandType.apps, AppSubtype.prepareInstall, payload: (22, { apps in
            apps.message(2) { request in
                request.string(1, package)
                request.uint(2, versionCode)
                request.uint(3, UInt64(size))
            }
        }))
    }

    static func deleteApp(_ app: WatchApp) -> Data {
        command(CommandType.apps, AppSubtype.delete, payload: (22, { apps in
            apps.message(5) { info in
                info.string(1, app.package)
                info.bytes(2, app.fingerprint)
            }
        }))
    }

    // MARK: File upload

    static let uploadTypeApp: UInt64 = 64

    static func uploadRequest(type: UInt64, md5: Data, size: Int) -> Data {
        command(CommandType.upload, 0, payload: (24, { upload in
            upload.message(1) { request in
                request.uint(1, type)
                request.bytes(2, md5)
                request.uint(3, UInt64(size))
            }
        }))
    }
}

/// The file as it travels: 00, type, MD5, size, the bytes, CRC-32 of everything before it.
enum UploadPayload {
    static func build(type: UInt8, file: Data, resume: Int = 0) -> Data {
        var payload = Data([0, type])
        payload.append(MiCrypto.md5(file))
        withUnsafeBytes(of: UInt32(file.count).littleEndian) { payload.append(contentsOf: $0) }
        payload.append(file.dropFirst(resume))
        let crc = MiCrypto.crc32(payload)
        withUnsafeBytes(of: crc.littleEndian) { payload.append(contentsOf: $0) }
        return payload
    }

    /// Each part is: total parts (u16), part number from 1 (u16), then up to `partSize` bytes.
    static func parts(_ payload: Data, partSize: Int) -> [Data] {
        let total = (payload.count + partSize - 1) / partSize
        return (0..<total).map { index in
            var part = Data()
            withUnsafeBytes(of: UInt16(total).littleEndian) { part.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(index + 1).littleEndian) { part.append(contentsOf: $0) }
            let start = payload.startIndex + index * partSize
            part.append(payload[start..<min(start + partSize, payload.endIndex)])
            return part
        }
    }
}

// MARK: - Replies

struct WatchDeviceInfo: Equatable {
    var serial: String
    var firmware: String
    var model: String

    /// system(4).deviceInfo(3)
    init?(_ command: PBMessage) {
        guard let info = command.message(4)?.message(3) else { return nil }
        serial = info.string(1) ?? ""
        firmware = info.string(2) ?? ""
        model = info.string(4) ?? ""
    }
}

struct WatchStorage: Equatable {
    var used: UInt64
    var total: UInt64
    var free: UInt64 { total > used ? total - used : 0 }

    init(used: UInt64, total: UInt64) {
        self.used = used
        self.total = total
    }

    /// system(4).storageInfo(44)
    init?(_ command: PBMessage) {
        guard let info = command.message(4)?.message(44), let total = info.uint(2), total > 0 else { return nil }
        self.init(used: info.uint(1) ?? 0, total: total)
    }
}

enum WatchBattery {
    /// system(4).power(2).battery(1).level(1)
    static func level(_ command: PBMessage) -> Int? {
        guard let level = command.message(4)?.message(2)?.message(1)?.int(1), (0...100).contains(level) else { return nil }
        return level
    }
}

struct WatchApp: Equatable, Identifiable {
    var package: String
    var name: String
    var fingerprint: Data
    var versionCode: Int
    var canRemove: Bool
    var id: String { package }

    /// apps(22).list(1), repeated AppItem (1)
    static func list(_ command: PBMessage) -> [WatchApp] {
        (command.message(22)?.message(1)?.messages(1) ?? []).compactMap { item in
            guard let package = item.string(1), !package.isEmpty else { return nil }
            let name = item.string(5) ?? ""
            return WatchApp(package: package, name: name.isEmpty ? package : name,
                            fingerprint: item.bytes(2) ?? Data(), versionCode: item.int(3) ?? 0,
                            canRemove: (item.uint(4) ?? 1) != 0)
        }
    }
}

/// The watch's answer to "may I send you this app?"
enum PrepareStatus: Equatable {
    case ready, busy, duplicated, lowStorage, lowBattery, downgrade, unsupported, tooManyApps, networkError
    case other(Int)

    init(_ code: Int) {
        let known: [PrepareStatus] = [.ready, .busy, .duplicated, .lowStorage, .lowBattery, .downgrade,
                                      .unsupported, .tooManyApps, .networkError]
        self = known.indices.contains(code) ? known[code] : .other(code)
    }

    var message: String {
        switch self {
        case .ready: return "Ready."
        case .busy: return "The watch is busy. Try again in a moment."
        case .duplicated: return "This version is already on your watch."
        case .lowStorage: return "Not enough free space on the watch. Remove an app and try again."
        case .lowBattery: return "The watch battery is too low. Charge it and try again."
        case .downgrade: return "A newer version is on the watch. Remove it first, then install this one."
        case .unsupported: return "The watch says it cannot install this app."
        case .tooManyApps: return "The watch has its maximum number of apps. Remove one first."
        case .networkError: return "The watch reported a network error."
        case .other(let code): return "The watch refused the app (code \(code))."
        }
    }
}
