import Foundation

struct RPKFile: Identifiable {
    let url: URL
    let size: Int
    let manifest: RPKManifest?
    var icon: Data?
    var id: URL { url }
}

/// Keeps imported RPK files in one folder.
struct RPKLibrary {
    let folder: URL

    init(folder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RPK", isDirectory: true)) {
        self.folder = folder
    }

    struct ImportError: LocalizedError {
        let errorDescription: String?
    }

    func files() throws -> [RPKFile] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension.lowercased() == "rpk" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let data = try? Data(contentsOf: url)
                let manifest = data.flatMap { try? RPKArchive.manifest(from: $0) }
                return RPKFile(url: url, size: size, manifest: manifest, icon: data.flatMap(RPKArchive.icon))
            }
    }

    /// Copies the file in and returns its new location. An existing file is never overwritten.
    @discardableResult
    func add(_ source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard source.pathExtension.lowercased() == "rpk" else {
            throw ImportError(errorDescription: "Choose a file ending in .rpk.")
        }
        let data = try Data(contentsOf: source)
        guard !data.isEmpty else { throw ImportError(errorDescription: "That file is empty.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = source.deletingPathExtension().lastPathComponent
        var target = folder.appendingPathComponent(source.lastPathComponent)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(base) \(number).rpk")
            number += 1
        }
        try data.write(to: target, options: .atomic)
        return target
    }

    /// Moves .rpk files that were placed loose in `inbox` (with the Files app) into the library.
    func adopt(from inbox: URL) throws {
        for url in try FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
        where url.pathExtension.lowercased() == "rpk" {
            try add(url)
            try FileManager.default.removeItem(at: url)
        }
    }

    func remove(_ file: RPKFile) throws {
        try FileManager.default.removeItem(at: file.url)
    }
}
