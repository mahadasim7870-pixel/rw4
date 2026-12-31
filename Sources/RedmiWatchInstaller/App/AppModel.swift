import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    enum Screen: Equatable { case welcome, signIn, sync, main }
    enum Tab: Hashable { case watch, install }
    enum SignInState: Equatable { case idle, opening, waiting }
    enum SyncStep: Int, Comparable {
        case finding, pairing, syncing, done
        static func < (a: SyncStep, b: SyncStep) -> Bool { a.rawValue < b.rawValue }
    }

    struct Transfer: Equatable {
        var file: URL
        var progress: Double
    }

    @Published var screen: Screen = .welcome
    @Published var tab: Tab = .watch
    @Published var signInState: SignInState = .idle
    @Published var signInPage: SignInPage?
    @Published var choices: [AccountWatch] = []
    @Published var choosing = false
    @Published var watch: AccountWatch?
    @Published var step: SyncStep = .finding
    @Published var syncError: String?
    @Published var connected = false
    @Published var battery: Int?
    @Published var storage: WatchStorage?
    @Published var info: WatchDeviceInfo?
    @Published var apps: [WatchApp]?
    @Published var files: [RPKFile] = []
    @Published var transfer: Transfer?
    @Published var removing: String?
    @Published var message: String?
    @Published private(set) var logLines: [String] = []

    let demo: Bool
    private let library: RPKLibrary
    private let store: KeychainStore
    private var session: WatchSession?
    private var signInTask: Task<Void, Never>?
    private var connectTask: Task<Void, Never>?
    var timing = SessionTiming()
    /// Tests swap in the demo watch.
    var makeGATT: ((AccountWatch) async throws -> WatchGATT)?

    init(demo: Bool = false, library: RPKLibrary = RPKLibrary(),
         store: KeychainStore = KeychainStore(service: "com.mahad.RedmiWatchInstaller", account: "saved-watch")) {
        self.demo = demo
        self.library = library
        self.store = store
        if !demo, let text = try? store.load(),
           let saved = try? JSONDecoder().decode(AccountWatch.self, from: Data(text.utf8)) {
            watch = saved
        }
        loadFiles()
    }

    func log(_ line: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        logLines.append("\(time)  \(line)")
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
    }

    var logText: String { logLines.joined(separator: "\n") }

    /// Opens straight on the watch screen when one is already set up.
    func start() {
        guard watch != nil, screen == .welcome else { return }
        screen = .main
        connect()
    }

    // MARK: Sign in

    func signIn() {
        signInTask?.cancel()
        message = nil
        #if DEBUG
        if demo {
            signInState = .waiting
            signInTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                signInState = .idle
                offer(Self.demoWatches)
            }
            return
        }
        #endif
        signInState = .opening
        signInTask = Task {
            do {
                let client = XiaomiSignIn()
                let start = try await client.start()
                try Task.checkCancellation()
                signInState = .waiting
                signInPage = SignInPage(url: start.page)
                let found = try await client.devices(after: start)
                signInPage = nil
                signInState = .idle
                offer(found)
            } catch {
                guard !Task.isCancelled else { return }
                signInPage = nil
                signInState = .idle
                message = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInPage = nil
        signInState = .idle
    }

    private func offer(_ found: [AccountWatch]) {
        choices = found.filter { !$0.keys.isEmpty }
        if choices.isEmpty {
            message = found.isEmpty
                ? "No devices are linked to this account. Pair your watch in Mi Fitness first."
                : "Your account lists \(found.map(\.name).joined(separator: ", ")), but no pairing key came with it."
        } else {
            choosing = true
        }
    }

    /// Adds a watch from a key typed in or imported, without signing in.
    func useKey(_ key: String, name: String) {
        guard let key = PairingKey.normalize(key) else {
            message = "A pairing key is 32 letters and numbers (0-9, a-f)."
            return
        }
        choose(AccountWatch(id: "manual", name: name.isEmpty ? "Redmi Watch 4" : name, model: "",
                            mac: nil, keys: [key], deviceID: nil))
    }

    func choose(_ chosen: AccountWatch) {
        watch = chosen
        choosing = false
        if !demo, let data = try? JSONEncoder().encode(chosen) {
            do { try store.save(String(decoding: data, as: UTF8.self)) } catch { log(error.localizedDescription) }
        }
        screen = .sync
        connect()
    }

    // MARK: Connecting

    func connect() {
        guard let watch else { return }
        connectTask?.cancel()
        session?.close()
        session = nil
        connected = false
        syncError = nil
        step = .finding
        connectTask = Task { await run(watch) }
    }

    private func run(_ watch: AccountWatch) async {
        do {
            let gatt = try await gatt(for: watch)
            try Task.checkCancellation()
            step = .pairing
            let session = WatchSession(gatt: gatt, timing: timing) { [weak self] in self?.log($0) }
            self.session = session
            session.onDisconnect = { [weak self, weak session] reason in
                guard let self, self.session === session else { return }
                self.connected = false
                self.log("Disconnected. \(reason)")
            }
            try await session.login(keys: watch.keyData, deviceID: watch.deviceID, companion: Self.companion)
            try Task.checkCancellation()
            step = .syncing
            connected = true
            await refresh(setClock: true)
            try Task.checkCancellation()
            step = .done
        } catch {
            guard !Task.isCancelled else { return }
            log("✗ \(error.localizedDescription)")
            session?.close()
            session = nil
            connected = false
            syncError = error.localizedDescription
            if screen == .main { message = error.localizedDescription }
        }
    }

    private static var companion: CompanionInfo {
        let version = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        return CompanionInfo(systemVersion: Float(version), name: UIDevice.current.model,
                             region: Locale.current.region?.identifier)
    }

    private func gatt(for watch: AccountWatch) async throws -> WatchGATT {
        if let makeGATT { return try await makeGATT(watch) }
        #if DEBUG
        if demo {
            try await Task.sleep(nanoseconds: 600_000_000)
            let pretend = DemoWatch(newer: false)
            pretend.delay = 0.05
            return pretend
        }
        #endif
        let transport = BluetoothTransport { [weak self] in self?.log($0) }
        let key = "peripheral-" + watch.id
        let known = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:))
        try await transport.connect(name: watch.name, mac: watch.mac, known: known)
        UserDefaults.standard.set(transport.identifier?.uuidString, forKey: key)
        return transport
    }

    /// Reads what the watch will tell us; a question it ignores does not stop the others.
    func refresh(setClock: Bool = false) async {
        guard let session, connected else { return }
        if setClock {
            let format = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? ""
            do { try await session.syncClock(uses24Hour: !format.contains("a")) } catch { log("Clock: \(error.localizedDescription)") }
        }
        do { info = try await session.deviceInfo() } catch { log("Info: \(error.localizedDescription)") }
        do { battery = try await session.battery() } catch { log("Battery: \(error.localizedDescription)") }
        do { storage = try await session.storage() } catch { log("Storage: \(error.localizedDescription)") }
        do { apps = try await session.apps() } catch { log("Apps: \(error.localizedDescription)") }
    }

    func finishSync() {
        screen = .main
        tab = .watch
    }

    func cancelSync() {
        connectTask?.cancel()
        session?.close()
        session = nil
        connected = false
        screen = .signIn
    }

    func forget() {
        connectTask?.cancel()
        session?.close()
        session = nil
        try? store.delete()
        watch = nil
        connected = false
        battery = nil
        storage = nil
        info = nil
        apps = nil
        screen = .welcome
    }

    // MARK: Files and apps

    func loadFiles() {
        let documents = library.folder.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: library.folder, withIntermediateDirectories: true)
        try? library.adopt(from: documents)
        files = (try? library.files()) ?? []
        #if DEBUG
        if demo, files.isEmpty, let sample = Self.sampleRPK {
            let url = library.folder.appendingPathComponent("weather.rpk")
            try? sample.write(to: url)
            files = (try? library.files()) ?? []
        }
        #endif
    }

    func add(_ urls: [URL]) {
        for url in urls {
            do { try library.add(url) } catch { message = error.localizedDescription }
        }
        files = (try? library.files()) ?? []
    }

    func deleteFile(_ file: RPKFile) {
        do { try library.remove(file) } catch { message = error.localizedDescription }
        files = (try? library.files()) ?? []
    }

    func install(_ file: RPKFile) {
        guard transfer == nil else { return }
        guard let session, connected else {
            message = "Connect your watch first."
            return
        }
        guard let manifest = file.manifest else {
            message = "This file is not a readable RPK app."
            return
        }
        transfer = Transfer(file: file.url, progress: 0)
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer {
                transfer = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                let data = try Data(contentsOf: file.url)
                try await session.install(data, package: manifest.package, versionCode: manifest.versionCode) {
                    transfer?.progress = $0
                }
                message = "\(manifest.name ?? manifest.package) is on your watch."
                await refresh()
            } catch {
                log("✗ \(error.localizedDescription)")
                message = error.localizedDescription
            }
        }
    }

    func remove(_ app: WatchApp) {
        guard let session, connected, removing == nil, transfer == nil else { return }
        removing = app.package
        Task {
            defer { removing = nil }
            do {
                try await session.delete(app)
                await refresh()
                if apps?.contains(where: { $0.package == app.package }) == true {
                    message = "The watch did not remove \(app.name)."
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    #if DEBUG
    static let demoWatches = [
        AccountWatch(id: "demo-1", name: "Redmi Watch 4", model: "M2315W1", mac: nil,
                     keys: ["000102030405060708090a0b0c0d0e0f"], deviceID: nil),
        AccountWatch(id: "demo-2", name: "Xiaomi Smart Band 8", model: "M2239B1", mac: nil,
                     keys: ["000102030405060708090a0b0c0d0e0f"], deviceID: nil),
    ]

    static let sampleRPK = Data(base64Encoded: "UEsDBBQAAAAAAOR1nF2PXQ5eZAAAAGQAAAAGAAAAYXBwLmpzeHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eFBLAwQUAAAAAADkdZxdaSh5v1IAAABSAAAADQAAAG1hbmlmZXN0Lmpzb257InBhY2thZ2UiOiJjb20uZXhhbXBsZS5kZW1vIiwibmFtZSI6IkRlbW8iLCJ2ZXJzaW9uTmFtZSI6IjEuMC4wIiwidmVyc2lvbkNvZGUiOjF9UEsBAhQDFAAAAAAA5HWcXY9dDl5kAAAAZAAAAAYAAAAAAAAAAAAAAIABAAAAAGFwcC5qc1BLAQIUAxQAAAAAAOR1nF1pKHm/UgAAAFIAAAANAAAAAAAAAAAAAACAAYgAAABtYW5pZmVzdC5qc29uUEsFBgAAAAACAAIAbwAAAAUBAAAAAA==")
    #endif
}
