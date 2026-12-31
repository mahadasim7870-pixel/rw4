import Foundation

/// The raw Bluetooth connection to a watch. Characteristics are named by their short id (0x0051...).
@MainActor
protocol WatchGATT: AnyObject {
    var channels: Set<UInt16> { get }
    /// Largest value one write can carry.
    var maxWriteLength: Int { get }
    var onNotify: ((UInt16, Data) -> Void)? { get set }
    var onDisconnect: ((String) -> Void)? { get set }
    func enableNotifications(_ channel: UInt16) async throws
    func write(_ data: Data, to channel: UInt16)
    func disconnect()
}

/// One of the two ways Xiaomi watches frame messages over Bluetooth LE.
@MainActor
protocol WatchLink: AnyObject {
    var name: String { get }
    /// Bytes this channel adds to each upload part, inside the size the watch asked for.
    var uploadPartOverhead: Int { get }
    var onCommand: ((Data) -> Void)? { get set }
    func start() async throws
    func sendAuth(_ message: Data) async throws
    /// Sends a command, encrypted once logged in. Returns when the watch has received it.
    func send(_ message: Data) async throws
    func sendData(_ part: Data) async throws
    /// The watch proved it knows the key: decrypt what it sends from now on.
    func use(_ keys: SessionKeys)
    /// Login finished: encrypt what we send from now on.
    func authenticated()
    func receive(_ channel: UInt16, _ value: Data)
    func stop(_ error: Error)
}

enum WatchError: LocalizedError, Equatable {
    case bluetoothOff
    case bluetoothDenied
    case bluetoothUnavailable
    case notFound
    case connectionFailed(String)
    case disconnected(String)
    case noChannels
    case noReply(String)
    case notDelivered
    case wrongKey(Int)
    case loginRefused(UInt64?)
    case install(String)
    case upload(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: return "Bluetooth is off. Turn it on and try again."
        case .bluetoothDenied: return "Allow Bluetooth for this app in Settings, then try again."
        case .bluetoothUnavailable: return "Bluetooth LE is not available on this device."
        case .notFound:
            return "Couldn't find your watch. Keep it close, keep it awake and close Mi Fitness, then try again."
        case .connectionFailed(let reason): return "Couldn't connect to the watch. \(reason)"
        case .disconnected(let reason): return "The watch disconnected. \(reason)"
        case .noChannels: return "This device doesn't have the Xiaomi channels the app uses."
        case .noReply(let what): return "The watch didn't answer (\(what))."
        case .notDelivered: return "The watch didn't accept a message."
        case .wrongKey(let count):
            return "The watch answered, but \(count == 1 ? "the key" : "none of the \(count) keys") from your account "
                + "matches it. Open Mi Fitness, check the watch is paired there, then sign in again."
        case .loginRefused(let code):
            if code == 4 { return "The watch refused the login (not bound). Re-pair it in Mi Fitness, then sign in again." }
            return "The watch refused the login" + (code.map { " (code \($0))." } ?? ".")
        case .install(let reason): return reason
        case .upload(let reason): return "Sending the file failed. \(reason)"
        }
    }
}

/// A value that arrives once: from a Bluetooth callback, a timeout or a disconnect.
@MainActor
final class OneShot<Value> {
    private var result: Result<Value, Error>?
    private var continuation: CheckedContinuation<Value, Error>?

    var isFinished: Bool { result != nil }

    func finish(_ outcome: Result<Value, Error>) {
        guard result == nil else { return }
        result = outcome
        continuation?.resume(with: outcome)
        continuation = nil
    }

    func value() async throws -> Value {
        try await withTaskCancellationHandler {
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { continuation = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    func value(timeout: TimeInterval, or error: Error) async throws -> Value {
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { self?.finish(.failure(error)) }
        }
        defer { timer.cancel() }
        return try await value()
    }
}
