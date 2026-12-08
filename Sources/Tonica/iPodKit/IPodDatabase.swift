import Foundation

enum MediaCategory: String, Codable, CaseIterable, Identifiable {
    case music, movie, musicVideo, tvShow, videoPodcast, podcast, audiobook
    var id: Self { self }

    var video: Bool { [.movie, .musicVideo, .tvShow, .videoPodcast].contains(self) }
    var title: String {
        switch self {
        case .music: tr("Музыка", "Music")
        case .movie: tr("Фильмы", "Movies")
        case .musicVideo: tr("Музыкальные клипы", "Music Videos")
        case .tvShow: tr("Телешоу", "TV Shows")
        case .videoPodcast: tr("Видеоподкасты", "Video Podcasts")
        case .podcast: tr("Подкасты", "Podcasts")
        case .audiobook: tr("Аудиокниги", "Audiobooks")
        }
    }
}

struct DeviceTrack: Codable, Identifiable, Equatable {
    let id: String
    let persistentID: String
    let path: String
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let genre: String
    let composer: String
    let format: String
    let category: MediaCategory
    let duration: Double
    let size: Int64
    let bitrate: Int
    let number: Int
    let disc: Int
    let year: Int
    let rating: Int
    let playCount: Int
    let dateAdded: Int64
    let bookmark: Int
    let season: Int
    let episode: Int
    let hasArtwork: Bool

    var fingerprint: String {
        [artist, album, title].map { $0.precomposedStringWithCanonicalMapping.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\u{1f}")
            + "|\(category.rawValue)"
    }

    var durationText: String {
        guard duration.isFinite, duration >= 0, duration < Double(Int32.max) else { return "—" }
        let seconds = Int(duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func mediaURL(in device: MountedDevice, firmware: DeviceFirmware) throws -> URL {
        guard MountIdentity(device.root) == device.mount else { throw DeviceTransaction.disconnected }
        let relative = firmware == .apple ? try DeviceFiles.trackPath(path) : path
        if firmware == .rockbox { try RockboxBackend.validateMediaPath(relative) }
        let url = try DeviceFiles.resolve(relative, under: device.root, mustExist: true)
        guard DeviceFiles.isFile(url) else { throw POSIXError(.ENOENT) }
        return url
    }
}

struct DevicePlaylist: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let tracks: [String]
    let editable: Bool
}

struct DeviceLibrary: Codable {
    let name: String
    let version: Int
    let identity: DatabaseIdentity
    let tracks: [DeviceTrack]
    let playlists: [DevicePlaylist]
}

struct IPodPhotoLibrary: Decodable {
    struct Album: Decodable, Hashable { let name: String; let count: Int }
    let count: Int
    let albums: [Album]
}

enum IPodTool {
    static func locate(_ name: String) -> String? {
        var roots: [URL] = []
        if let bundled = Bundle.main.resourceURL { roots.append(bundled.appendingPathComponent("ipod/bin")) }
        if let path = ProcessInfo.processInfo.environment["TONICA_IPOD_BIN_DIR"], path.hasPrefix("/") {
            roots.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        return roots.map { $0.appendingPathComponent(name).path }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(_ name: String, _ arguments: [String], timeout: TimeInterval = 45,
                    control: ProcessControl? = nil) async throws -> ProcessResult {
        guard let executable = locate(name) else {
            throw IPodError(tr("Помощник iPod отсутствует. Запустите сборку Tonica из DMG.",
                               "The iPod helper is missing. Launch Tonica from the DMG build."))
        }
        try control?.check()
        let result = try await FFmpeg.run(executable, arguments, timeout: timeout, control: control)
        try control?.check()
        return result
    }
}

enum IPodDatabaseService {
    static func identify(_ root: URL) async throws -> DatabaseIdentity {
        try await invoke("identify", root)
    }

    static func read(_ root: URL, control: ProcessControl? = nil) async throws -> DeviceLibrary {
        try checkReadPaths(root)
        let result: DeviceLibrary = try await invoke("read", root, control: control)
        let ids = Set(result.tracks.map(\.id))
        guard ids.count == result.tracks.count, Set(result.playlists.map(\.id)).count == result.playlists.count,
              result.playlists.allSatisfy({ $0.tracks.allSatisfy(ids.contains) }) else {
            throw invalid
        }
        return result
    }

    static func apply(_ manifest: URL, at stage: URL, control: ProcessControl) async throws -> DeviceLibrary {
        try await invoke("apply", stage, argument: manifest.path, control: control)
    }

    static func invoke<T: Decodable>(_ command: String, _ root: URL, argument: String? = nil,
                                      control: ProcessControl? = nil) async throws -> T {
        let arguments = [command, root.path] + (argument.map { [$0] } ?? [])
        let result = try await IPodTool.run("tonica-ipoddb", arguments, timeout: 180, control: control)
        if result.stderr.contains("Error parsing recent playcounts") {
            throw IPodError(tr("Не удалось прочитать статистику прослушивания iPod.",
                               "The iPod playback statistics could not be read."))
        }
        guard result.status == 0 else {
            throw IPodError(tr("libgpod не смог обработать базу или эскизы (\(result.status)).",
                               "libgpod could not process the database or thumbnails (\(result.status))."))
        }
        do { return try JSONDecoder().decode(T.self, from: result.stdout) }
        catch { throw invalid }
    }

    // libgpod owns parsing. This gate checks the envelopes and known uncompressed
    // Click Wheel write formats before running its serializer.
    static func writeEligible(_ root: URL, identity: DatabaseIdentity) -> Bool {
        guard identity.videoPreset != nil, let header = try? plainHeader(root) else { return false }
        let known = [0x0e, 0x0f, 0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x19, 0x28, 0x2a, 0x2e, 0x30]
        guard known.contains(header.version) else { return false }
        for path in ["iPod_Control/iTunes/iTunesCDB", "iPod_Control/iTunes/iTunesSD",
                     "iPod_Control/iTunes/iTunes Library.itlp", "iPod_Control/Device/HashInfo"] {
            guard let url = try? DeviceFiles.resolve(path, under: root), !FileManager.default.fileExists(atPath: url.path)
            else { return false }
        }
        if let file = try? DeviceFiles.resolve("iPod_Control/Device/SysInfoExtended", under: root, mustExist: true) {
            guard let data = try? Data(contentsOf: file), data.count <= 4 * 1024 * 1024,
                  let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            else { return false }
            if let version = dict["DBVersion"], ![0, 1, 2].contains((version as? NSNumber)?.intValue ?? -1) { return false }
            if (dict["SQLiteDB"] as? NSNumber)?.boolValue == true { return false }
        }
        return true
    }

    static func plainHeader(_ root: URL) throws -> (version: Int, sections: Int) {
        let database = try DeviceFiles.resolve("iPod_Control/iTunes/iTunesDB", under: root, mustExist: true)
        let length = try DeviceFiles.size(database)
        guard length >= 52, length <= 512 * 1024 * 1024 else { throw invalid }
        let handle = try FileHandle(forReadingFrom: database)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 52), header.count == 52 else { throw invalid }
        func uint(_ data: Data, _ i: Int) -> Int {
            Int(data[i]) | (Int(data[i + 1]) << 8) | (Int(data[i + 2]) << 16) | (Int(data[i + 3]) << 24)
        }
        let headerSize = uint(header, 4)
        let sections = uint(header, 20)
        guard header.prefix(4) == Data("mhbd".utf8), (52...Int(length)).contains(headerSize),
              uint(header, 8) == Int(length), uint(header, 12) == 1, header[48] == 0, header[49] == 0,
              (2...40).contains(sections) else { throw invalid }
        var offset = headerSize
        var types = Set<Int>()
        for _ in 0..<sections {
            try handle.seek(toOffset: UInt64(offset))
            guard let section = try handle.read(upToCount: 16), section.count == 16,
                  section.prefix(4) == Data("mhsd".utf8) else { throw invalid }
            let size = uint(section, 8)
            let type = uint(section, 12)
            guard (16...Int(length)).contains(size), uint(section, 4) >= 16, uint(section, 4) <= size,
                  offset + size <= Int(length), [1, 2, 3, 4, 5, 6, 8, 9, 10].contains(type)
            else { throw invalid }
            types.insert(type)
            offset += size
        }
        guard offset == length, types.contains(1), types.contains(2) || types.contains(3) else { throw invalid }
        return (uint(header, 16), sections)
    }

    static func checkReadPaths(_ root: URL) throws {
        for name in ["iPod_Control/Device", "iPod_Control/iTunes", "iPod_Control/Artwork", "Photos/Thumbs"] {
            let folder = try DeviceFiles.resolve(name, under: root)
            if let info = try? folder.resourceValues(forKeys: [.isDirectoryKey]), info.isDirectory == true {
                _ = try DeviceFiles.files(folder, under: root)
            }
        }
    }

    static var invalid: IPodError {
        IPodError(tr("База iPod повреждена или её формат не поддерживается.", "The iPod database is damaged or its format is unsupported."))
    }
}

enum IPodArtworkService {
    private struct Result: Decodable { let image: String }
    static func thumbnail(for track: DeviceTrack, device: MountedDevice) async throws -> Data? {
        guard track.hasArtwork, MountIdentity(device.root) == device.mount else { return nil }
        let result: Result = try await IPodDatabaseService.invoke("cover", device.root, argument: track.id)
        return Data(base64Encoded: result.image).flatMap { $0.isEmpty ? nil : $0 }
    }
}

enum IPodPhotoService {
    struct Result: Decodable { let ok: Bool }
    static func library(_ root: URL) async throws -> IPodPhotoLibrary {
        try IPodDatabaseService.checkReadPaths(root)
        return try await IPodDatabaseService.invoke("photos", root)
    }
}
