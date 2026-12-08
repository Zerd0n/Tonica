import Foundation

struct RockboxBackend: DeviceBackend {
    var store = BackupService.defaultRoot
    static let coverNames: Set<String> = ["cover.jpg", "cover.jpeg", "cover.bmp", "cover.png", "folder.jpg"]

    static func validateMediaPath(_ path: String) throws {
        let segments = try DeviceFiles.segments(path)
        let blocked = ["ipod_control", "itunes_control", "photos"]
        guard !segments.contains(where: { $0.hasPrefix(".") }),
              !blocked.contains(segments.first?.lowercased() ?? "") else { throw AppleIPodBackend.unsupported }
    }

    static func mediaFiles(_ root: URL) throws -> [String] {
        let rootItems = try DeviceFiles.manager.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        let paths = try rootItems.flatMap { item -> [String] in
            guard (try? validateMediaPath(item.lastPathComponent)) != nil else { return [] }
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { return [] }
            if values.isDirectory == true { return try DeviceFiles.files(item, under: root, strict: false) }
            return values.isRegularFile == true ? [item.lastPathComponent] : []
        }
        return paths.filter { path in
            (try? validateMediaPath(path)) != nil && (supportedAudioExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
            || MediaTransferService.playlistExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
            || coverNames.contains(URL(fileURLWithPath: path).lastPathComponent.lowercased()))
        }
    }

    func read(_ device: MountedDevice) async throws -> DeviceLibrary {
        try DeviceTransaction.requireMount(device)
        let paths = try Self.mediaFiles(device.root)
        let tracks: [DeviceTrack] = paths.compactMap { path in
            let url = device.root.appendingPathComponent(path)
            let ext = url.pathExtension.lowercased()
            guard supportedAudioExtensions.contains(ext) else { return nil }
            let parts = path.split(separator: "/")
            let album = parts.count >= 2 ? String(parts[parts.count - 2]) : ""
            let artist = parts.count >= 3 ? String(parts[parts.count - 3]) : ""
            let text = url.deletingPathExtension().lastPathComponent
            let number = Int(text.prefix(while: \.isNumber)) ?? 0
            let title = number == 0 ? text : text.replacingOccurrences(of: "^\\d+\\s*[-.]\\s*", with: "", options: .regularExpression)
            let artwork = Self.coverNames.contains { DeviceFiles.isFile(url.deletingLastPathComponent().appendingPathComponent($0)) }
            return .init(id: path, persistentID: path, path: path, title: title, artist: artist, album: album,
                         albumArtist: artist, genre: "", composer: "", format: ext.uppercased(), category: .music,
                         duration: 0, size: (try? DeviceFiles.size(url)) ?? 0, bitrate: 0, number: number, disc: 0,
                         year: 0, rating: 0, playCount: 0, dateAdded: 0, bookmark: 0, season: 0, episode: 0, hasArtwork: artwork)
        }
        let byPath = Dictionary(uniqueKeysWithValues: tracks.map { (device.root.appendingPathComponent($0.path).standardizedFileURL, $0.id) })
        let playlists: [DevicePlaylist] = paths.compactMap { path in
            let url = device.root.appendingPathComponent(path)
            guard MediaTransferService.playlistExtensions.contains(url.pathExtension.lowercased()),
                  let members = try? M3U.read(url) else { return nil }
            let ids = members.compactMap { member in
                byPath[member] ?? byPath[device.root.appendingPathComponent(member.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).standardizedFileURL]
            }
            return .init(id: path, name: url.deletingPathExtension().lastPathComponent, tracks: ids, editable: false)
        }
        let info = try? DeviceFiles.resolve(".rockbox/rockbox-info.txt", under: device.root, mustExist: true)
        let version: String? = info.flatMap {
            guard ((try? DeviceFiles.size($0)) ?? Int64.max) < 32_768 else { return nil }
            return (try? String(contentsOf: $0, encoding: .utf8))?.split(whereSeparator: \.isNewline)
                .first { $0.hasPrefix("Version:") }.map { $0.dropFirst(8).trimmingCharacters(in: .whitespaces) }
        }
        return .init(name: device.name, version: 0,
            identity: .init(model: "Rockbox", generation: nil, preset: nil, serial: device.usbSerial,
                            firmware: version, artwork: true, video: false, photos: false, podcasts: false),
            tracks: tracks, playlists: playlists)
    }

    func transfer(_ inputs: [TransferInput], options: TransferOptions, to device: MountedDevice,
                  control: ProcessControl, progress: (TransferProgress) -> Void) async throws -> TransferReport {
        guard device.rockbox else { throw AppleIPodBackend.unsupported }
        let sources = try MediaTransferService.expand(inputs, extensions: supportedAudioExtensions)
        let stage = try StageDirectory()
        let existing = try await read(device)
        var report = TransferReport()
        var items: [(String, URL?)] = []
        var byInput: [URL: URL] = [:]
        var reserved = Set<String>()
        for (index, item) in sources.tracks.enumerated() {
            try control.check()
            progress(.init(phase: tr("Анализ Rockbox", "Planning Rockbox transfer"), file: item.url.lastPathComponent,
                           done: index, total: sources.tracks.count))
            let track = Track(url: item.url)
            try await FFmpeg.probe(track, control: control)
            defer { if let url = track.embeddedCoverURL { try? DeviceFiles.manager.removeItem(at: url) } }
            guard track.audioProbe?.audioOnly == true, let codec = track.audioProbe?.codec,
                  ["flac", "mp3", "aac", "alac", "vorbis", "opus", "wavpack", "ape"].contains(codec) || codec.hasPrefix("pcm_") else {
                throw IPodError(tr("Кодек не входит в набор прямого импорта Rockbox.", "This codec is outside the Rockbox direct-copy set."))
            }
            let tags = item.tags ?? track.tags
            let fields = MediaCompatibilityService.databaseTags(tags)
            let artist = DeviceFiles.safeName(tags.artist, fallback: "Unknown Artist")
            let album = DeviceFiles.safeName(tags.album, fallback: "Unknown Album")
            let title = DeviceFiles.safeName(tags.title, fallback: "Track")
            let number = Int(fields["number"] ?? "") ?? 0
            let ext = item.url.pathExtension.lowercased()
            let folder = "Music/\(artist)/\(album)"
            let name = number > 0 ? "\(String(format: "%02d", number)) - \(title)" : title
            var path = "\(folder)/\(name).\(ext)"
            let exact = try DeviceFiles.resolve(path, under: device.root)
            let sameName = existing.tracks.first { $0.path.caseInsensitiveCompare(path) == .orderedSame }
            if options.skipDuplicates, let sameName, (try? DeviceFiles.digest(exact, control: control))
                    == (try? DeviceFiles.digest(item.url, control: control)) {
                report.skipped += 1
                byInput[item.url.standardizedFileURL] = device.root.appendingPathComponent(sameName.path)
                continue
            }
            var serial = 2
            while try reserved.contains(path.lowercased()) || DeviceFiles.manager.fileExists(atPath: DeviceFiles.resolve(path, under: device.root).path) {
                path = "\(folder)/\(name) (\(serial)).\(ext)"
                serial += 1
            }
            try Self.validateMediaPath(path)
            reserved.insert(path.lowercased())
            items.append((path, item.url))
            byInput[item.url.standardizedFileURL] = device.root.appendingPathComponent(path)
            report.copied += 1
            report.estimatedBytes += try DeviceFiles.size(item.url)
            report.lines.append("\(item.url.lastPathComponent) → \(path)")
            if options.artwork && !item.removeCover, let cover = item.cover ?? track.embeddedCoverURL,
               let ff = FFmpeg.ffmpegPath, !options.dryRun {
                let artwork = "\(folder)/cover.jpg"
                if !reserved.contains(artwork.lowercased()), !DeviceFiles.manager.fileExists(atPath: try DeviceFiles.resolve(artwork, under: device.root).path) {
                    let output = stage.work.appendingPathComponent(UUID().uuidString).appendingPathExtension("jpg")
                    let result = try await FFmpeg.run(ff, ["-v", "error", "-nostdin", "-y", "-protocol_whitelist", "file,pipe",
                        "-i", cover.path, "-vf", "scale=320:320:force_original_aspect_ratio=decrease", "-frames:v", "1",
                        "-threads", "1", output.path], timeout: 45, control: control)
                    guard result.status == 0 else { throw FFmpegError(message: FFmpeg.lastErrorLine(result.stderr)) }
                    reserved.insert(artwork.lowercased())
                    items.append((artwork, output))
                }
            }
        }
        for (name, urls) in sources.playlists {
            let playlistFolder = try DeviceFiles.resolve("Music", under: device.root)
            let base = DeviceFiles.safeName(name, fallback: "Playlist")
            var candidate = MediaTransferService.unique(base, ext: "m3u8", in: playlistFolder)
            while !reserved.insert(candidate.path.lowercased()).inserted {
                candidate = MediaTransferService.unique(base + " " + UUID().uuidString.prefix(8), ext: "m3u8", in: playlistFolder)
            }
            let relative = "Music/" + candidate.lastPathComponent
            let members = urls.compactMap { byInput[$0.standardizedFileURL] }
            if members.isEmpty { continue }
            report.lines.append(name + " → " + relative)
            if !options.dryRun {
                let output = stage.work.appendingPathComponent(UUID().uuidString)
                try M3U.data(members, relativeTo: playlistFolder).write(to: output)
                items.append((relative, output))
            }
        }
        if options.dryRun || items.isEmpty { return report }
        guard DeviceCapabilities.resolve(device, firmware: .rockbox, identity: nil, writableDatabase: false).writes,
              let key = DeviceKey(device, .rockbox, nil) else { throw AppleIPodBackend.unsupported }
        let lease = try DeviceLease(key, root: store)
        defer { withExtendedLifetime(lease) {} }
        let tx = DeviceTransaction(device: device, key: key, store: store)
        var bytes = 0
        _ = try tx.apply(replacements: items, baseline: [:], control: control) { file, count in
            bytes += count
            progress(.init(phase: tr("Запись Rockbox", "Writing to Rockbox"), file: file,
                           total: items.count, bytes: bytes, expectedBytes: Int(report.estimatedBytes)))
        }
        return report
    }
}
