import Foundation

/// Timeouts, shortened by the tests.
struct SessionTiming {
    var firstLogin: TimeInterval = 20 // the watch may be showing a pairing prompt
    var login: TimeInterval = 8
    var reply: TimeInterval = 15
    var installResult: TimeInterval = 90
    var afterDelete: TimeInterval = 1
    var resend: TimeInterval = 4
    var delivery: TimeInterval = 12
}

/// A logged-in conversation with one watch.
@MainActor
final class WatchSession {
    var onDisconnect: ((String) -> Void)?

    private let gatt: WatchGATT
    private let log: (String) -> Void
    private let timing: SessionTiming
    private var link: WatchLink?
    private var waiters: [(id: UUID, match: (PBMessage) -> Bool, reply: OneShot<PBMessage>)] = []
    private var closed: Error?

    init(gatt: WatchGATT, timing: SessionTiming = SessionTiming(), log: @escaping (String) -> Void) {
        self.gatt = gatt
        self.timing = timing
        self.log = log
        gatt.onNotify = { [weak self] channel, value in self?.link?.receive(channel, value) }
        gatt.onDisconnect = { [weak self] reason in
            self?.fail(WatchError.disconnected(reason))
            self?.onDisconnect?(reason)
        }
    }

    var linkName: String { link?.name ?? "not connected" }

    // MARK: Login

    func login(keys: [Data], deviceID: String?, companion: CompanionInfo) async throws {
        try await open(companion: companion)
        var attempts: [(id: String?, code: Bool)] = [(nil, false)]
        if let deviceID, !deviceID.isEmpty { attempts.append((deviceID, false)) }
        attempts.append((deviceID, true))

        var lastError: Error = WatchError.noReply("login")
        for (index, attempt) in attempts.enumerated() {
            let phoneNonce = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            log("→ login step 1 (try \(index + 1) of \(attempts.count))")
            let reply: PBMessage
            do {
                reply = try await request(
                    WatchMessage.authNonce(phoneNonce: phoneNonce, deviceID: attempt.id, dynamicCode: attempt.code),
                    auth: true, what: "login", timeout: index == 0 ? timing.firstLogin : timing.login,
                    match: { $0.uint(1) == CommandType.auth && $0.uint(2) == 26 })
            } catch let error as WatchError where error == .noReply("login") {
                log("⚠ no answer")
                lastError = error
                continue
            }
            let account = reply.message(3)
            guard let answer = account?.message(31), let watchNonce = answer.bytes(1), let proof = answer.bytes(2) else {
                let code = account?.uint(3)
                log("← login refused\(code.map { " (code \($0))" } ?? "")")
                lastError = WatchError.loginRefused(code)
                continue
            }
            try await confirm(keys: keys, phoneNonce: phoneNonce, watchNonce: watchNonce, proof: proof, companion: companion)
            return
        }
        throw lastError
    }

    private func confirm(keys: [Data], phoneNonce: Data, watchNonce: Data, proof: Data, companion: CompanionInfo) async throws {
        let match = keys.lazy
            .map { MiCrypto.sessionKeys(authKey: $0, phoneNonce: phoneNonce, watchNonce: watchNonce) }
            .first { MiCrypto.hmacSHA256(key: $0.decryptionKey, watchNonce + phoneNonce) == proof }
        guard let session = match else { throw WatchError.wrongKey(keys.count) }
        log("← the watch's proof matches the key")
        link?.use(session)
        let reply = try await request(
            WatchMessage.authConfirm(keys: session, phoneNonce: phoneNonce, watchNonce: watchNonce, companion: companion),
            auth: true, what: "login confirmation", timeout: timing.firstLogin,
            match: { $0.uint(1) == CommandType.auth && $0.uint(2) == 27 })
        let account = reply.message(3)
        if let code = account?.uint(3), code != 0 { throw WatchError.loginRefused(code) }
        if account?.message(33)?.uint(1) == 0 { throw WatchError.loginRefused(nil) }
        link?.authenticated()
        log("✓ logged in over \(linkName)")
    }

    /// Picks the channel the watch offers, preferring the newer one.
    private func open(companion: CompanionInfo) async throws {
        let channels = gatt.channels
        let hasOld = channels.contains(LinkV1.commandWrite) && channels.contains(LinkV1.commandRead)
        if channels.contains(LinkV2.toWatch) && channels.contains(LinkV2.fromWatch) {
            let version = ProcessInfo.processInfo.operatingSystemVersion
            let config = FrameV2.iosSessionConfig(
                name: companion.name, osVersion: (version.majorVersion, version.minorVersion, version.patchVersion))
            let newer = LinkV2(gatt: gatt, sessionConfig: config, resendAfter: timing.resend, log: log)
            use(newer)
            do {
                try await newer.start()
                return
            } catch {
                newer.stop(error)
                if closed != nil || !hasOld { throw error }
                log("⚠ the newer channel did not answer, trying the older one")
            }
        }
        guard hasOld else { throw WatchError.noChannels }
        let older = LinkV1(gatt: gatt, deliveryTimeout: timing.delivery, log: log)
        use(older)
        try await older.start()
    }

    private func use(_ new: WatchLink) {
        link = new
        new.onCommand = { [weak self] data in self?.handle(data) }
    }

    // MARK: Watch information

    func syncClock(now: Date = Date(), timeZone: TimeZone = .current, uses24Hour: Bool) async throws {
        try await send(WatchMessage.setClock(now: now, timeZone: timeZone, uses24Hour: uses24Hour))
    }

    func deviceInfo() async throws -> WatchDeviceInfo {
        let reply = try await system(SystemSubtype.deviceInfo, what: "device information")
        guard let info = WatchDeviceInfo(reply) else { throw WatchError.noReply("device information") }
        return info
    }

    func battery() async throws -> Int {
        let reply = try await system(SystemSubtype.battery, what: "battery")
        guard let level = WatchBattery.level(reply) else { throw WatchError.noReply("battery") }
        return level
    }

    func storage() async throws -> WatchStorage {
        let reply = try await system(SystemSubtype.storage, what: "storage")
        guard let storage = WatchStorage(reply) else { throw WatchError.noReply("storage") }
        return storage
    }

    private func system(_ subtype: UInt64, what: String) async throws -> PBMessage {
        try await request(WatchMessage.system(subtype), what: what, timeout: timing.reply,
                          match: { $0.uint(1) == CommandType.system && $0.uint(2) == subtype })
    }

    // MARK: Apps

    func apps() async throws -> [WatchApp] {
        let reply = try await request(WatchMessage.appList(), what: "app list", timeout: timing.reply,
                                      match: { $0.uint(1) == CommandType.apps && $0.uint(2) == AppSubtype.list })
        return WatchApp.list(reply)
    }

    func delete(_ app: WatchApp) async throws {
        log("→ removing \(app.package)")
        try await send(WatchMessage.deleteApp(app))
        try await Task.sleep(nanoseconds: UInt64(timing.afterDelete * 1_000_000_000))
    }

    /// Sends an RPK and waits for the watch to install it. `progress` runs from 0 to 1.
    func install(_ file: Data, package: String, versionCode: Int, progress: (Double) -> Void) async throws {
        if let free = try? await storage().free, UInt64(file.count) > free {
            throw WatchError.install(PrepareStatus.lowStorage.message)
        }
        log("→ asking to install \(package) (\(file.count) bytes)")
        let prepared = try await request(
            WatchMessage.prepareInstall(package: package, versionCode: UInt64(max(0, versionCode)), size: file.count),
            what: "install request", timeout: timing.reply,
            match: { $0.uint(1) == CommandType.apps && $0.uint(2) == AppSubtype.prepareInstall })
        let status = PrepareStatus(prepared.message(22)?.message(3)?.int(1) ?? 0)
        guard status == .ready else { throw WatchError.install(status.message) }

        let result = expect { $0.uint(1) == CommandType.apps && $0.uint(2) == AppSubtype.installResult }
        defer { forget(result.id) }
        try await upload(file, progress: progress)

        do {
            let reply = try await result.reply.value(timeout: timing.installResult,
                                                     or: WatchError.noReply("install result"))
            let code = reply.message(22)?.message(4)?.int(1) ?? 0
            if code == 2 { throw WatchError.install("The watch could not verify this app. Its signature was not accepted.") }
            if code != 0 { throw WatchError.install("The watch could not install the app (code \(code)).") }
        } catch let error as WatchError where error == .noReply("install result") {
            log("⚠ no install result, checking the app list")
            guard try await apps().contains(where: { $0.package == package }) else {
                throw WatchError.install("The file was sent, but the watch did not confirm the install.")
            }
        }
        log("✓ installed \(package)")
    }

    private func upload(_ file: Data, progress: (Double) -> Void) async throws {
        let request = try await self.request(
            WatchMessage.uploadRequest(type: WatchMessage.uploadTypeApp, md5: MiCrypto.md5(file), size: file.count),
            what: "upload request", timeout: timing.reply,
            match: { $0.uint(1) == CommandType.upload && $0.uint(2) == 0 })
        guard let answer = request.message(24)?.message(2) else { throw WatchError.upload("The watch refused it.") }
        if let code = answer.uint(2), code != 0 { throw WatchError.upload("The watch refused it (code \(code)).") }
        let resume = answer.int(4) ?? 0
        let chunk = answer.int(5) ?? 2048
        guard let link else { throw WatchError.disconnected("") }
        let size = chunk - 4 - link.uploadPartOverhead
        guard size > 0, resume >= 0, resume <= file.count else { throw WatchError.upload("The watch asked for an impossible size.") }
        let parts = UploadPayload.parts(
            UploadPayload.build(type: UInt8(WatchMessage.uploadTypeApp), file: file, resume: resume), partSize: size)
        guard parts.count <= Int(UInt16.max) else { throw WatchError.upload("The file is too large.") }
        log("→ sending \(parts.count) parts")
        progress(0)
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            try await link.sendData(part)
            progress(Double(index + 1) / Double(parts.count))
        }
    }

    // MARK: Plumbing

    func close() {
        fail(WatchError.disconnected("Closed by the app."))
        gatt.onDisconnect = nil
        gatt.onNotify = nil
        gatt.disconnect()
    }

    private func fail(_ error: Error) {
        closed = error
        link?.stop(error)
        let pending = waiters
        waiters = []
        pending.forEach { $0.reply.finish(.failure(error)) }
    }

    private func send(_ message: Data) async throws {
        if let closed { throw closed }
        guard let link else { throw WatchError.disconnected("") }
        try await link.send(message)
    }

    private func expect(_ match: @escaping (PBMessage) -> Bool) -> (id: UUID, reply: OneShot<PBMessage>) {
        let id = UUID()
        let reply = OneShot<PBMessage>()
        if let closed { reply.finish(.failure(closed)) }
        waiters.append((id, match, reply))
        return (id, reply)
    }

    private func forget(_ id: UUID) {
        waiters.removeAll { $0.id == id }
    }

    /// Registers for the reply before sending, so a fast answer is not missed.
    private func request(_ message: Data, auth: Bool = false, what: String, timeout: TimeInterval,
                         match: @escaping (PBMessage) -> Bool) async throws -> PBMessage {
        let waiter = expect(match)
        defer { forget(waiter.id) }
        if auth {
            if let closed { throw closed }
            guard let link else { throw WatchError.disconnected("") }
            try await link.sendAuth(message)
        } else {
            try await send(message)
        }
        return try await waiter.reply.value(timeout: timeout, or: WatchError.noReply(what))
    }

    private func handle(_ data: Data) {
        guard let command = PBMessage(data) else {
            log("← a message that could not be read")
            return
        }
        let matching = waiters.filter { $0.match(command) }
        if matching.isEmpty {
            log("← message \(command.uint(1) ?? 0)/\(command.uint(2) ?? 0) (not needed)")
        }
        for waiter in matching {
            forget(waiter.id)
            waiter.reply.finish(.success(command))
        }
    }
}
