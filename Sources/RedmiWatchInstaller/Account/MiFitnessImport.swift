import Foundation
import SQLite3

struct FoundKey: Identifiable, Hashable {
    let key: String
    let label: String
    var field = "" // which record field held it
    var id: String { key }
    static func == (a: FoundKey, b: FoundKey) -> Bool { a.key == b.key && a.label == b.label }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// Reads pairing keys from a copy of Mi Fitness's VirtualDevice_registerList folder.
/// Everything happens on the device; nothing is logged or uploaded.
enum MiFitnessImport {
    /// Field names that have been seen holding the key, most trusted first.
    static let keyFields = ["encrypt_key", "encryptKey", "auth_key", "authKey", "token"]

    static func keys(inFolder folder: URL) throws -> [FoundKey] {
        try scan(folder: folder).keys
    }

    /// Also returns a summary (counts only, never contents) to explain an empty result.
    static func scan(folder: URL) throws -> (keys: [FoundKey], summary: String) {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        // Work on a private copy so the original database is never modified.
        let manager = FileManager.default
        let copy = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.copyItem(at: folder, to: copy)
        defer { try? manager.removeItem(at: copy) }

        var blobs: [Data] = []
        var fileCount = 0
        var mentioned = false
        let markers = keyFields.dropLast().map { Data($0.utf8) }
        let all = manager.enumerator(at: copy, includingPropertiesForKeys: nil)
        while let url = all?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            fileCount += 1
            // Check the raw bytes before SQLite opens (and possibly rewrites) the database files.
            let data = try? Data(contentsOf: url)
            if let data, markers.contains(where: { data.range(of: $0) != nil }) { mentioned = true }
            let name = url.lastPathComponent
            if name.hasSuffix(".sqlite") || name.hasSuffix(".db") {
                blobs += databaseValues(url)
            } else if !name.hasSuffix("-wal"), !name.hasSuffix("-shm"), let data {
                blobs.append(data) // large values are stored as separate files
            }
        }

        var found: [String: FoundKey] = [:]
        for blob in blobs { search(blob, depth: 0, into: &found) }
        func rank(_ item: FoundKey) -> Int { keyFields.firstIndex(of: item.field) ?? keyFields.count }
        let keys = found.values.sorted { ($0.label, rank($0), $0.key) < ($1.label, rank($1), $1.key) }
        let summary = "Read \(fileCount) files and \(blobs.count) entries. "
            + "A key field name was \(mentioned ? "seen" : "not seen")."
        return (keys, summary)
    }

    private static func databaseValues(_ url: URL) -> [Data] {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [] }

        func rows(_ sql: String, _ each: (OpaquePointer) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW { each(statement) }
        }

        var tables: [String] = []
        rows("SELECT name FROM sqlite_master WHERE type='table'") { row in
            if let text = sqlite3_column_text(row, 0) { tables.append(String(cString: text)) }
        }
        var values: [Data] = []
        for table in tables {
            rows("SELECT * FROM \"\(table.replacingOccurrences(of: "\"", with: "\"\""))\"") { row in
                for column in 0..<sqlite3_column_count(row) {
                    let type = sqlite3_column_type(row, column)
                    guard type == SQLITE_BLOB || type == SQLITE_TEXT,
                          let bytes = sqlite3_column_blob(row, column) else { continue }
                    values.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, column))))
                }
            }
        }
        return values
    }

    /// Accepts JSON, plain property lists and NSKeyedArchiver output.
    private static func search(_ data: Data, depth: Int, into found: inout [String: FoundKey]) {
        guard depth < 4, data.count > 8 else { return }
        if let json = try? JSONSerialization.jsonObject(with: data) {
            walk(json, objects: [], depth: depth, into: &found)
            return
        }
        guard data.starts(with: Data("bplist".utf8)) || data.starts(with: Data("<?xml".utf8)),
              var plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return }
        // Converting to XML writes archive references as {"CF$UID": n}. The key is renamed because
        // the XML reader would otherwise turn those dictionaries back into opaque references.
        if let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
           let text = String(data: xml, encoding: .utf8),
           let readable = try? PropertyListSerialization.propertyList(
               from: Data(text.replacingOccurrences(of: "<key>CF$UID</key>", with: "<key>UIDRef</key>").utf8),
               format: nil) {
            plist = readable
        }
        let objects = (plist as? [String: Any])?["$objects"] as? [Any] ?? []
        walk(plist, objects: objects, depth: depth, into: &found)
    }

    private static func resolve(_ value: Any?, _ objects: [Any]) -> Any? {
        if let reference = value as? [String: Any], let index = reference["UIDRef"] as? Int {
            return objects.indices.contains(index) ? objects[index] : nil
        }
        return value
    }

    private static func walk(_ value: Any, objects: [Any], depth: Int, into found: inout [String: FoundKey]) {
        if var dictionary = value as? [String: Any] {
            // An archived NSDictionary keeps keys and values in two parallel arrays.
            if let keys = dictionary["NS.keys"] as? [Any], let values = dictionary["NS.objects"] as? [Any] {
                for (key, item) in zip(keys, values) {
                    if let name = resolve(key, objects) as? String { dictionary[name] = item }
                }
            }
            // "detail" is sometimes a JSON string inside the record that carries the watch's name.
            var record = dictionary
            if let detail = resolve(dictionary["detail"], objects) as? String,
               let parsed = try? JSONSerialization.jsonObject(with: Data(detail.utf8)) as? [String: Any] {
                record.merge(parsed) { current, _ in current }
            } else if let detail = resolve(dictionary["detail"], objects) as? [String: Any] {
                record.merge(detail) { current, _ in current }
            }
            for field in keyFields {
                let raw = resolve(record[field], objects)
                let text = (raw as? String) ?? (raw as? Data).map { $0.map { String(format: "%02x", $0) }.joined() }
                if let text, let key = PairingKey.normalize(text) {
                    let label = ["name", "deviceName", "model"]
                        .compactMap { resolve(dictionary[$0], objects) as? String }
                        .filter { !$0.isEmpty && $0 != "$null" }
                        .joined(separator: " · ")
                    if found[key]?.label.isEmpty ?? true { found[key] = FoundKey(key: key, label: label, field: field) }
                }
            }
            for child in dictionary.values { walk(child, objects: objects, depth: depth, into: &found) }
        } else if let array = value as? [Any] {
            for child in array { walk(child, objects: objects, depth: depth, into: &found) }
        } else if let data = value as? Data {
            search(data, depth: depth + 1, into: &found)
        } else if let text = value as? String, keyFields.dropLast().contains(where: { text.contains($0) }) {
            search(Data(text.utf8), depth: depth + 1, into: &found)
        }
    }
}
