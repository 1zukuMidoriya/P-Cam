import Foundation

// App-only: it uses CaptureError and security-scoped URLs, which the Linux builds of
// Tools/run-dng-tests.sh and Tools/run-color-tests.sh (they compile Argent/Film/*.swift) do not have.
#if os(iOS)

/// The user's imported .cube LUTs, kept in Application Support.
enum LUTLibrary {
    private struct Entry: Codable {
        var id: UUID
        var name: String
        var input: ColorEncoding
    }

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LUTs", isDirectory: true)
    }

    private static var indexURL: URL { directory.appendingPathComponent("index.json") }

    private static func cubeURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".cube")
    }

    private static func loadIndex() -> [Entry] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    private static func saveIndex(_ entries: [Entry]) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: indexURL, options: .atomic)
        } catch {
            // Best effort; the LUTs loaded this launch stay usable.
        }
    }

    static func load() -> [UserLUT] {
        loadIndex().compactMap { entry in
            guard let text = try? String(contentsOf: cubeURL(entry.id), encoding: .utf8),
                  let lut = try? LUT3D.parse(cube: text) else { return nil }
            return UserLUT(id: entry.id, name: entry.name, input: entry.input, lut: lut)
        }
    }

    /// Reads a .cube file the user picked and stores a copy. Throws `LUT3D.CubeError` for files it can't use.
    static func importCube(at url: URL, input: ColorEncoding) throws -> UserLUT {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw CaptureError("Can't read LUT", "The file isn't a text .cube LUT.")
        }
        let lut = try LUT3D.parse(cube: text)
        let name = url.deletingPathExtension().lastPathComponent
        let user = UserLUT(name: name, input: input, lut: lut)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try lut.cubeFile(title: name).write(to: cubeURL(user.id), atomically: true, encoding: .utf8)
        var entries = loadIndex()
        entries.append(Entry(id: user.id, name: name, input: input))
        saveIndex(entries)
        return user
    }

    static func update(_ lut: UserLUT) {
        var entries = loadIndex()
        if let index = entries.firstIndex(where: { $0.id == lut.id }) {
            entries[index].name = lut.name
            entries[index].input = lut.input
            saveIndex(entries)
        }
    }

    static func delete(_ lut: UserLUT) {
        try? FileManager.default.removeItem(at: cubeURL(lut.id))
        saveIndex(loadIndex().filter { $0.id != lut.id })
    }
}

#endif
