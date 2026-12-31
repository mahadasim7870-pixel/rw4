import Foundation

/// A device linked to the Mi Account, with the pairing keys it can be logged into with.
struct AccountWatch: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var model: String
    var mac: String?
    /// Hex pairing keys, most trusted first. Regions can disagree, so all are tried.
    var keys: [String]
    /// The id the phone that paired the watch registered with it.
    var deviceID: String?

    var keyData: [Data] {
        keys.compactMap { key in
            guard let hex = PairingKey.normalize(key) else { return nil }
            var bytes = Data()
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
                index = next
            }
            return bytes
        }
    }

    static func list(in reply: [String: Any], region: String) -> [AccountWatch] {
        let list = (reply["result"] as? [String: Any])?["list"] as? [[String: Any]] ?? []
        return list.compactMap { source in
            var detail = source["detail"] as? [String: Any]
            if detail == nil, let text = source["detail"] as? String {
                detail = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            }
            func text(_ fields: [String]) -> String? {
                for field in fields {
                    for record in [detail, source] {
                        if let value = record?[field] as? String, !value.isEmpty { return value }
                    }
                }
                return nil
            }
            var keys: [String] = []
            for field in MiFitnessImport.keyFields {
                if let key = (detail?[field] as? String).flatMap(PairingKey.normalize), !keys.contains(key) {
                    keys.append(key)
                }
            }
            let name = text(["name"])
            let model = text(["model"]) ?? ""
            let mac = text(["mac"])
            guard name != nil || !model.isEmpty else { return nil }
            let id = text(["did", "identifier", "sid"]) ?? mac ?? "\(name ?? model)-\(region)"
            return AccountWatch(id: id, name: name ?? model, model: model, mac: mac, keys: keys,
                                deviceID: text(["phone_id"]))
        }
    }

    /// The same watch seen in two regions becomes one entry that keeps every key.
    static func merge(_ old: [AccountWatch], _ new: [AccountWatch]) -> [AccountWatch] {
        var all = old
        for watch in new {
            guard let index = all.firstIndex(where: {
                $0.id == watch.id || ($0.mac != nil && $0.mac == watch.mac)
            }) else {
                all.append(watch)
                continue
            }
            all[index].keys += watch.keys.filter { !all[index].keys.contains($0) }
            all[index].mac = all[index].mac ?? watch.mac
            all[index].deviceID = all[index].deviceID ?? watch.deviceID
        }
        return all
    }
}
