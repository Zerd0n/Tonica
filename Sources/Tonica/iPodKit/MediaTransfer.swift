import Foundation

struct TransferInput {
    let url: URL
    var tags: TrackTags?
    var cover: URL?
    var removeCover = false
}

struct TransferOptions {
    var category: MediaCategory = .music
    var dryRun = true
    var skipDuplicates = true
    var artwork = true
    var frameTime = 0.0
    var subtitle: URL?
}

struct TransferProgress {
    let phase: String
    var file = ""
    var done = 0
    var total = 0
    var bytes = 0
    var expectedBytes = 0
}

struct TransferReport {
    var lines: [String] = []
    var copied = 0
    var converted = 0
    var skipped = 0
    var estimatedBytes: Int64 = 0
}

struct PreparedTrack {
    let source: URL
    let cover: URL?
    let input: URL
    let tags: [String: String]
    let format: String
    let category: MediaCategory
    let milliseconds: Int
    let bitrate: Int
    let sampleRate: Int
    let chapters: [[String: String]]

    func manifest(destination: URL) -> [String: Any] {
        var result: [String: Any] = ["destination": destination.path, "tags": tags, "format": format,
            "category": category.rawValue, "milliseconds": milliseconds, "bitrate": bitrate,
            "sampleRate": sampleRate, "chapters": chapters.map { ["start": Int($0["start"] ?? "") ?? 1, "title": $0["title"] ?? ""] }]
        if let cover { result["cover"] = cover.path }
        return result
    }
}

enum MediaTransferService {
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mkv", "avi", "mpg", "mpeg", "wmv", "webm", "ts", "mts", "vob", "flv", "3gp"]
    static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif"]
    static let playlistExtensions: Set<String> = ["m3u8", "m3u"]

    struct Sources {
        var tracks: [TransferInput] = []
        var playlists: [(String, [URL])] = []
    }

    static func expand(_ inputs: [TransferInput], extensions: Set<String>) throws -> Sources {
        var result = Sources()
        var existing = Set<URL>()
        func add(_ input: TransferInput) {
            let url = input.url.standardizedFileURL
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard extensions.contains(url.pathExtension.lowercased()), values?.isRegularFile == true,
                  values?.isSymbolicLink == false, existing.insert(url).inserted else { return }
            var item = input
            if !item.removeCover && item.cover == nil {
                let folder = url.deletingLastPathComponent()
                item.cover = ["cover.jpg", "folder.jpg", "cover.png"].compactMap {
                    try? DeviceFiles.resolve($0, under: folder, mustExist: true)
                }.first(where: DeviceFiles.isFile)
            }
            result.tracks.append(item)
        }
        func playlist(_ url: URL) throws {
            let lines = try M3U.read(url)
            for path in lines { add(.init(url: path)) }
            result.playlists.append((url.deletingPathExtension().lastPathComponent, lines))
        }
        for item in inputs where item.url.isFileURL {
            let url = item.url
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if info.isSymbolicLink == true { continue }
            if info.isDirectory == true {
                for file in try DeviceFiles.files(url, under: url, strict: false) {
                    let child = url.appendingPathComponent(file)
                    if file.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
                    if playlistExtensions.contains(child.pathExtension.lowercased()) && !extensions.isDisjoint(with: supportedAudioExtensions) {
                        try playlist(child)
                    } else { add(.init(url: child)) }
                }
            } else if playlistExtensions.contains(url.pathExtension.lowercased()) && !extensions.isDisjoint(with: supportedAudioExtensions) {
                try playlist(url)
            } else { add(item) }
        }
        if result.tracks.isEmpty {
            throw IPodError(tr("Не найдено подходящих локальных файлов.", "No supported local files were found."))
        }
        return result
    }

    static func export(tracks: [DeviceTrack], playlists: [DevicePlaylist], from device: MountedDevice,
                       mode: DeviceFirmware, to folder: URL, control: ProcessControl,
                       progress: (TransferProgress) -> Void) throws -> Int {
        var exported: [String: URL] = [:]
        let folder = folder.resolvingSymlinksInPath().standardizedFileURL
        guard folder.path != device.root.path, !folder.path.hasPrefix(device.root.path + "/"),
              MountIdentity(folder)?.number != device.mount.number || !device.isMountRoot else {
            throw IPodError(tr("Выберите папку вне iPod.", "Choose a destination outside the iPod."))
        }
        let plan = try tracks.map { track in (track, try track.mediaURL(in: device, firmware: mode)) }
        let needed = try plan.reduce(Int64(0)) { try $0 + DeviceFiles.size($1.1) }
        guard try DeviceTransaction.availableBytes(at: folder) >= needed else {
            throw IPodError(tr("В папке экспорта недостаточно места.", "The export destination is out of space."))
        }
        for (index, pair) in plan.enumerated() {
            try control.check()
            let (track, source) = pair
            progress(.init(phase: tr("Экспорт", "Export"), file: track.title, done: index, total: plan.count))
            let artist = DeviceFiles.safeName(track.artist, fallback: tr("Неизвестный исполнитель", "Unknown Artist"))
            let album = DeviceFiles.safeName(track.album, fallback: tr("Неизвестный альбом", "Unknown Album"))
            let title = DeviceFiles.safeName(track.title, fallback: "Track")
            let name = track.number > 0 ? "\(String(format: "%02d", track.number)) - \(title)" : title
            let ext = DeviceFiles.safeName(source.pathExtension.lowercased(), fallback: "audio")
            let parent = try DeviceFiles.resolve("\(artist)/\(album)", under: folder)
            let output = unique(name, ext: ext, in: parent)
            try DeviceTransaction.requireMount(device)
            try publishExport(source, to: output, control: control)
            exported[track.id] = output
        }
        for playlist in playlists {
            let urls = playlist.tracks.compactMap { exported[$0] }
            if !urls.isEmpty {
                let target = unique(DeviceFiles.safeName(playlist.name, fallback: "Playlist"), ext: "m3u8", in: folder)
                try M3U.data(urls, relativeTo: folder).write(to: target, options: .withoutOverwriting)
            }
        }
        return exported.count
    }

    static func unique(_ name: String, ext: String, in folder: URL) -> URL {
        var candidate = folder.appendingPathComponent(name).appendingPathExtension(ext)
        var suffix = 2
        while DeviceFiles.manager.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(name) (\(suffix))").appendingPathExtension(ext)
            suffix += 1
        }
        return candidate
    }

    private static func publishExport(_ source: URL, to output: URL, control: ProcessControl) throws {
        let temp = output.deletingLastPathComponent().appendingPathComponent(".tonica-\(UUID().uuidString)")
        defer { try? DeviceFiles.manager.removeItem(at: temp) }
        try DeviceFiles.copy(source, temp, control: control)
        try control.check()
        try DeviceFiles.manager.moveItem(at: temp, to: output)
    }
}

enum M3U {
    static func read(_ url: URL) throws -> [URL] {
        guard url.isFileURL, try DeviceFiles.size(url) <= 8 * 1024 * 1024 else { throw IPodDatabaseService.invalid }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw IPodError(tr("Плейлист должен быть в UTF-8.", "The playlist must be UTF-8."))
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")).split(whereSeparator: \.isNewline).compactMap {
            let line = $0.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            if let parsed = URL(string: line), parsed.scheme != nil { return parsed.isFileURL ? parsed.standardizedFileURL : nil }
            if line.hasPrefix("/") { return URL(fileURLWithPath: line).standardizedFileURL }
            return url.deletingLastPathComponent().appendingPathComponent(line).standardizedFileURL
        }
    }

    static func data(_ urls: [URL], relativeTo folder: URL) -> Data {
        let prefix = folder.path + "/"
        let lines = urls.map { url in
            let path = url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
            return path.hasPrefix("#") ? "./" + path : path
        }
        return Data((["#EXTM3U"] + lines + [""]).joined(separator: "\n").utf8)
    }
}

enum MediaCompatibilityService {
    static func audio(_ input: TransferInput, preset: DevicePreset, options: TransferOptions,
                      work: URL, control: ProcessControl, existing: [DeviceTrack],
                      progress: (String) -> Void) async throws -> (PreparedTrack?, AudioOperation, Int64) {
        let track = Track(url: input.url)
        try await FFmpeg.probe(track, control: control)
        guard let source = track.audioProbe, source.audioOnly, source.duration.isFinite,
              source.duration > 0, source.duration < Double(Int32.max) / 1000 else {
            throw IPodError(tr("Выберите аудиофайл без видеодорожки.", "Choose an audio file without a video stream."))
        }
        defer {
            if let extracted = track.embeddedCoverURL { try? DeviceFiles.manager.removeItem(at: extracted) }
        }
        let tags = input.tags ?? track.tags
        let chapterInfo = options.category == .audiobook ? try await chapters(input.url, control) : []
        let fileChanges = tags != track.originalTags || input.cover != nil || input.removeCover
        let plan = try DevicePlanner.plan(source: source, preset: preset, updated: false, quality: .lossless,
                                          custom: nil, smart: true, fileChanges: fileChanges)
        let normalized = [tags.artist, tags.album, tags.title].map { $0.precomposedStringWithCanonicalMapping.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\u{1f}") + "|" + options.category.rawValue
        if options.skipDuplicates, existing.contains(where: {
            $0.fingerprint == normalized && abs($0.duration - source.duration) < 1.5
        }) { return (nil, .copy, 0) }
        let target = plan.settings.format
        let extensionName = options.category == .audiobook && (target == .aac || target == .alac) ? "m4b" : target.fileExtension
        let compatibleBook = options.category == .audiobook && source.codec == target.rawValue
            && source.fileExtension == "m4b" && plan.operation != .encode && !fileChanges
        let operation: AudioOperation = compatibleBook ? .copy : plan.operation == .copy && source.fileExtension != extensionName ? .remux : plan.operation
        let estimate: Int64
        switch operation {
        case .copy, .remux: estimate = source.fileSize
        case .encode:
            estimate = Int64(source.duration * Double(target.isLossless
                ? plan.settings.sampleRate * plan.settings.bitDepth * plan.settings.channels / 8
                : plan.settings.bitrate * 125))
        }
        let destination = work.appendingPathComponent(UUID().uuidString).appendingPathExtension(extensionName)
        var cover: URL?
        var bitrate = source.bitrate / 1000
        if !options.dryRun {
            if let artwork = options.artwork && !input.removeCover ? input.cover ?? track.embeddedCoverURL : nil {
                let url = work.appendingPathComponent(UUID().uuidString).appendingPathExtension(artwork.pathExtension)
                try DeviceFiles.copy(artwork, url, control: control)
                cover = url
            }
            if operation == .copy {
                try DeviceFiles.copy(input.url, destination, control: control)
            } else {
                let encoding = operation == .remux ? ["-c:a", "copy"] :
                    FFmpeg.audioArguments(plan.settings, device: true, dither: plan.dither)
                try await FFmpeg.transcode(input: input.url, output: destination, format: target, tags: tags,
                                           cover: target.supportsCover ? cover : nil, encoding: encoding,
                                           duration: source.duration, device: true, control: control) { _ in }
            }
            try control.check()
            bitrate = Int(Double(try DeviceFiles.size(destination)) * 8 / 1000 / source.duration)
        }
        progress(plan.notices.sorted { $0.text < $1.text }.map(\.text).joined(separator: " "))
        return (.init(source: destination, cover: cover, input: input.url, tags: databaseTags(tags), format: target.title,
                      category: options.category, milliseconds: Int(source.duration * 1000), bitrate: bitrate,
                      sampleRate: plan.settings.sampleRate, chapters: chapterInfo), operation, estimate)
    }

    static func databaseTags(_ tags: TrackTags) -> [String: String] {
        let x = tags.extra
        var tags = ["title": tags.title, "artist": tags.artist, "album": tags.album, "albumArtist": x["album_artist"] ?? "",
                    "composer": x["composer"] ?? "", "genre": x["genre"] ?? "", "comment": x["comment"] ?? "",
                    "show": x["show"] ?? "", "description": x["description"] ?? ""]
        func number(_ string: String?, _ key: String, _ total: String? = nil) {
            let parts = (string ?? "").split(separator: "/", maxSplits: 1)
            if let first = parts.first, let n = Int(first.prefix(while: \.isNumber)), (0...Int(Int32.max)).contains(n) {
                tags[key] = String(n)
            }
            if let total, parts.count > 1, let n = Int(parts[1]), (0...Int(Int32.max)).contains(n) {
                tags[total] = String(n)
            }
        }
        number(x["track"], "number", "trackTotal")
        number(x["disc"], "disc", "discTotal")
        number(x["date"] ?? x["year"], "year")
        number(x["season_number"], "season")
        number(x["episode_sort"], "episode")
        return tags
    }

    private static func chapters(_ url: URL, _ control: ProcessControl) async throws -> [[String: String]] {
        guard let probe = FFmpeg.ffprobePath else { return [] }
        let result = try await FFmpeg.run(probe, ["-v", "error", "-protocol_whitelist", "file,pipe",
                    "-of", "json", "-show_chapters", url.path], timeout: 45, control: control)
        let object = try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any]
        return (object?["chapters"] as? [[String: Any]] ?? []).enumerated().compactMap { index, chapter in
            guard let start = Double(chapter["start_time"] as? String ?? ""), start.isFinite,
                  start >= 0, start < Double(UInt32.max) / 1000 else { return nil }
            let title = (chapter["tags"] as? [String: String])?["title"] ?? "\(index + 1)"
            return ["start": String(max(1, Int(start * 1000))), "title": title]
        }
    }
}
