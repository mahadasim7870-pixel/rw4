// Experimental sign-in to Xiaomi to read the watch key from the user's own Mi Fitness account.
// These are unofficial endpoints. Protocol behaviour follows open-source clients
// (Xiaomi-cloud-tokens-extractor, ha_miband, huami-token, miband-hack).
// The password is typed on Xiaomi's web page and never reaches this code. Nothing is logged,
// and the session is discarded once the key has been read.
import CryptoKit
import Foundation

struct XiaomiSignIn {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Start {
        let page: URL
        let poll: URL
        let seconds: Double
    }

    private static let path = "/app/v1/source/get_source_list"
    private let web = URLSession(configuration: .ephemeral)

    /// Asks Xiaomi for a sign-in page and the address that reports when it has been used.
    func start() async throws -> Start {
        var url = URLComponents(string: "https://account.xiaomi.com/longPolling/loginUrl")!
        url.queryItems = [
            ("_qrsize", "480"), ("qs", "%3Fsid%3Dmiothealth%26_json%3Dtrue"),
            ("callback", "https://sts-hlth.io.mi.com/healthapp/sts"), ("_hasLogo", "false"),
            ("sid", "miothealth"), ("serviceParam", ""), ("_locale", "en_GB"),
            ("_dc", String(Int(Date().timeIntervalSince1970 * 1000)))
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        let reply = Self.json(try await web.data(from: url.url!).0)
        guard let page = (reply?["loginUrl"] as? String).flatMap(URL.init(string:)), page.scheme == "https",
              let poll = (reply?["lp"] as? String).flatMap(URL.init(string:)), Self.isXiaomi(poll)
        else { throw Failure("Xiaomi did not give a sign-in page.") }
        return Start(page: page, poll: poll, seconds: (reply?["timeout"] as? NSNumber)?.doubleValue ?? 300)
    }

    /// Waits for the sign-in, then returns the devices linked to the account.
    func devices(after start: Start) async throws -> [AccountWatch] {
        let deadline = Date().addingTimeInterval(start.seconds)
        while Date() < deadline {
            try Task.checkCancellation()
            var request = URLRequest(url: start.poll)
            request.timeoutInterval = 60
            do {
                let (body, response) = try await web.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 200, let reply = Self.json(body),
                   let security = reply["ssecurity"] as? String,
                   let location = (reply["location"] as? String).flatMap(URL.init(string:)), Self.isXiaomi(location) {
                    let token = try await serviceToken(location, security: security, nonce: Self.nonceText(body))
                    let user = (reply["userId"] as? NSNumber)?.stringValue ?? reply["userId"] as? String ?? ""
                    let session = Session(user: user, clientUser: reply["cUserId"] as? String ?? "",
                                          security: security, token: token)
                    return try await list(session)
                }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch let error as URLError where error.code == .timedOut {
                continue
            }
        }
        throw Failure("Sign-in timed out. Try again.")
    }

    private struct Session {
        let user, clientUser, security, token: String
    }

    private func serviceToken(_ location: URL, security: String, nonce: String?) async throws -> String {
        var attempts = [location]
        if let nonce, var parts = URLComponents(url: location, resolvingAgainstBaseURL: false) {
            let sign = Data(Insecure.SHA1.hash(data: Data("nonce=\(nonce)&\(security)".utf8))).base64EncodedString()
            let extra = "clientSign=" + Self.escape(sign)
            parts.percentEncodedQuery = parts.percentEncodedQuery.map { $0 + "&" + extra } ?? extra
            if let url = parts.url { attempts.append(url) }
        }
        for url in attempts {
            _ = try await web.data(from: url)
            if let cookie = web.configuration.httpCookieStorage?.cookies?.first(where: { $0.name == "serviceToken" }) {
                return cookie.value
            }
        }
        throw Failure("Signed in, but Xiaomi gave no service token.")
    }

    /// Regional servers can hold different (and outdated) records, so ask all of them.
    private func list(_ session: Session) async throws -> [AccountWatch] {
        var answered = false
        var lastCode = "none"
        var all: [AccountWatch] = []
        for region in ["", "sg.", "de.", "us.", "i2.", "ru.", "in."] {
            for streamStyle in [false, true] {
                try Task.checkCancellation()
                guard let reply = try? await call(region + "hlth.io.mi.com", session: session, streamStyle: streamStyle)
                else { continue }
                let code = (reply["code"] as? NSNumber)?.intValue
                lastCode = code.map(String.init) ?? "none"
                guard code == 0 else { continue }
                answered = true
                let place = region.isEmpty ? "cn" : String(region.dropLast())
                all = AccountWatch.merge(all, AccountWatch.list(in: reply, region: place))
                break
            }
        }
        if answered { return all }
        throw Failure("Signed in, but Xiaomi refused the watch list (code \(lastCode)).")
    }

    private func call(_ host: String, session: Session, streamStyle: Bool) async throws -> [String: Any]? {
        var random = SystemRandomNumberGenerator()
        var nonceData = Data((0..<8).map { _ in UInt8.random(in: .min ... .max, using: &random) })
        var minutes = UInt32(Date().timeIntervalSince1970 / 60).bigEndian
        nonceData += withUnsafeBytes(of: &minutes) { Data($0) }
        let nonce = nonceData.base64EncodedString()
        let form = Self.parameters(path: Self.path, data: #"{"page_size":50,"status":1}"#,
                                   security: session.security, nonce: nonce, streamStyle: streamStyle)
        let query = form.map { "\($0.0)=\(Self.escape($0.1))" }.joined(separator: "&")

        var request = URLRequest(url: URL(string: "https://\(host)\(Self.path)" + (streamStyle ? "" : "?" + query))!)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var cookies = ["cUserId=\(session.clientUser)", "serviceToken=\(session.token)", "locale=en_GB"]
        if streamStyle {
            request.httpBody = Data(query.utf8)
            request.setValue("ru", forHTTPHeaderField: "region_tag")
            request.setValue("Android-12-9.8.348i-google-Pixel 4", forHTTPHeaderField: "User-Agent")
        } else {
            cookies += ["userId=\(session.user)", "yetAnotherServiceToken=\(session.token)", "channel=MI_APP_STORE"]
            request.setValue("ENCRYPT-RC4", forHTTPHeaderField: "MIOT-ENCRYPT-ALGORITHM")
        }
        request.setValue(cookies.joined(separator: "; "), forHTTPHeaderField: "Cookie")

        let (body, response) = try await web.data(for: request)
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\" \r\n"))
        guard (response as? HTTPURLResponse)?.statusCode == 200, let cipher = Data(base64Encoded: text) else { return nil }
        let key = Self.sessionKey(security: session.security, nonce: nonce)
        return try? JSONSerialization.jsonObject(with: Self.rc4(key, cipher)) as? [String: Any]
    }

    // MARK: - Pure helpers

    static func sessionKey(security: String, nonce: String) -> Data {
        Data(SHA256.hash(data: (Data(base64Encoded: security) ?? Data()) + (Data(base64Encoded: nonce) ?? Data())))
    }

    /// Request fields, encrypted and signed the way Xiaomi's apps do it.
    static func parameters(path: String, data: String, security: String, nonce: String,
                           streamStyle: Bool) -> [(String, String)] {
        let key = sessionKey(security: security, nonce: nonce)
        func signature(_ fields: [(String, String)]) -> String {
            let text = (["POST", path] + fields.map { "\($0.0)=\($0.1)" } + [key.base64EncodedString()])
                .joined(separator: "&")
            return Data(Insecure.SHA1.hash(data: Data(text.utf8))).base64EncodedString()
        }
        let plain = [("data", data), ("rc4_hash__", signature([("data", data)]))]
        var fields: [(String, String)]
        if streamStyle { // one keystream across all values
            let stream = rc4(key, Data(plain.map(\.1).joined().utf8))
            var offset = 0
            fields = plain.map { name, value in
                let start = offset
                offset += value.utf8.count
                return (name, stream.subdata(in: start..<offset).base64EncodedString())
            }
        } else {
            fields = plain.map { ($0.0, rc4(key, Data($0.1.utf8)).base64EncodedString()) }
        }
        fields.append(("signature", signature(fields)))
        if !streamStyle { fields.append(("ssecurity", security)) }
        fields.append(("_nonce", nonce))
        return fields
    }

    /// RC4 with the first 1024 keystream bytes dropped.
    static func rc4(_ key: Data, _ data: Data) -> Data {
        let key = [UInt8](key)
        guard !key.isEmpty else { return Data() }
        var s = [UInt8](0...255)
        var j = 0
        for i in 0..<256 {
            j = (j + Int(s[i]) + Int(key[i % key.count])) & 255
            s.swapAt(i, j)
        }
        var i = 0
        j = 0
        func next() -> UInt8 {
            i = (i + 1) & 255
            j = (j + Int(s[i])) & 255
            s.swapAt(i, j)
            return s[(Int(s[i]) + Int(s[j])) & 255]
        }
        for _ in 0..<1024 { _ = next() }
        return Data(data.map { $0 ^ next() })
    }

    private static func isXiaomi(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host else { return false }
        return ["xiaomi.com", "mi.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }

    private static func json(_ body: Data) -> [String: Any]? {
        let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "&&&START&&&", with: "")
        return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    /// Read as text because the number can be larger than a Double holds exactly.
    private static func nonceText(_ body: Data) -> String? {
        let text = String(decoding: body, as: UTF8.self)
        guard let match = text.range(of: #""nonce"\s*:\s*"?-?\d+"#, options: .regularExpression) else { return nil }
        return String(text[match].drop { $0 != ":" }.filter { $0.isNumber || $0 == "-" })
    }
}
