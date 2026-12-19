import Foundation

protocol DeviceBackend {
    associatedtype Target
    associatedtype Snapshot
    func read(_ target: Target) async throws -> Snapshot
}

struct AppleIPodBackend: DeviceBackend {
    var store = BackupService.defaultRoot

    func read(_ device: MountedDevice) async throws -> DeviceLibrary {
        try DeviceTransaction.requireMount(device)
        return try await IPodDatabaseService.read(device.root)
    }

    func transfer(_ inputs: [TransferInput], options: TransferOptions, to device: MountedDevice,
                  control: ProcessControl, progress: (TransferProgress) -> Void) async throws -> TransferReport {
        let sources = try MediaTransferService.expand(inputs, extensions: options.category.video
            ? MediaTransferService.videoExtensions : supportedAudioExtensions)
        let identity = try await IPodDatabaseService.identify(device.root)
        guard let preset = identity.videoPreset else { throw Self.unsupported }
        let append75 = options.category == .music && AppleMusicDatabase75.canAppend(at: device.root, identity: identity)
        if append75 && !sources.playlists.isEmpty { throw Self.unsupported }
        let library = try await read(device)
        let sandbox = try StageDirectory()
        let key = DeviceKey(device, .apple, identity)
        let lease = options.dryRun ? nil : try key.map { try DeviceLease($0, root: store) }
        defer { withExtendedLifetime(lease) {} }
        let tx = key.map { DeviceTransaction(device: device, key: $0, store: store) }
        if !options.dryRun {
            guard let tx else { throw Self.unsupported }
            try requireWrite(tx, identity, append75: append75)
        }
        let baseline = options.dryRun ? [:] : try copyServiceFiles(device, to: sandbox.root, control: control)
        let original = options.dryRun ? library : try await IPodDatabaseService.read(sandbox.root, control: control)
        if !options.dryRun && !(append75 ? AppleMusicDatabase75.canAppend(at: sandbox.root, identity: original.identity)
                                  : IPodDatabaseService.writeEligible(sandbox.root, identity: original.identity)) {
            throw Self.unsupported
        }

        var report = TransferReport()
        var prepared: [PreparedTrack] = []
        var indexByInput: [URL: Int] = [:]
        for (index, input) in sources.tracks.enumerated() {
            try control.check()
            try DeviceTransaction.requireMount(device)
            let file = input.url.lastPathComponent
            progress(.init(phase: options.dryRun ? tr("Анализ", "Analyzing") : tr("Подготовка", "Preparing"),
                           file: file, done: index, total: sources.tracks.count))
            if options.category.video {
                guard let profile = IPodVideoProfile.forPreset(preset.id), identity.video == true else { throw Self.unsupported }
                let (track, estimate) = try await IPodVideoService.prepare(input, profile: profile, options: options,
                                                                           work: sandbox.work, control: control)
                indexByInput[input.url.standardizedFileURL] = prepared.count
                prepared.append(track)
                report.converted += 1
                report.estimatedBytes += estimate
                report.lines.append("\(file) → \(profile.description)")
            } else {
                var notice = ""
                var input = input
                if append75 { input.cover = nil }
                let (track, operation, estimate) = try await MediaCompatibilityService.audio(input, preset: preset, options: options,
                    work: sandbox.work, control: control, existing: original.tracks) { notice = $0 }
                if let track {
                    if append75 && (operation != .copy || track.source.pathExtension != "m4a" || track.format != OutputFormat.aac.title) {
                        throw IPodError(tr("Для базы 0x75 выберите готовые файлы AAC (M4A).", "For a 0x75 database, select ready-to-copy AAC (M4A) files."))
                    }
                    if options.skipDuplicates, prepared.contains(where: {
                        sameTags($0, track) && abs($0.milliseconds - track.milliseconds) < 1500
                    }) {
                        report.skipped += 1
                        report.lines.append("\(file) — " + tr("возможный дубликат", "Possible duplicate"))
                        continue
                    }
                    indexByInput[input.url.standardizedFileURL] = prepared.count
                    prepared.append(track)
                    let action: String
                    switch operation {
                    case .copy: report.copied += 1; action = tr("копирование", "Copy")
                    case .remux: report.copied += 1; action = tr("без перекодирования", "Remux")
                    case .encode: report.converted += 1; action = tr("конвертация", "Convert")
                    }
                    report.estimatedBytes += estimate
                    report.lines.append("\(file) → \(track.format) · \(action)" + (notice.isEmpty ? "" : " · \(notice)"))
                } else {
                    report.skipped += 1
                    report.lines.append("\(file) — " + tr("возможный дубликат", "Possible duplicate"))
                }
            }
        }
        let playlists: [[String: Any]] = sources.playlists.compactMap { name, urls in
            let members = urls.compactMap { indexByInput[$0.standardizedFileURL] }
            return members.isEmpty ? nil : ["name": name, "newTracks": members]
        }
        if options.dryRun || prepared.isEmpty { return report }
        guard let tx else { throw Self.unsupported }
        progress(.init(phase: tr("Обновление базы и обложек на Mac", "Staging database and artwork"), total: prepared.count))
        var adds: [[String: Any]] = []
        var media: [(String, URL?)] = []
        for (index, item) in prepared.enumerated() {
            let number = String(format: "F%02d", index % 20)
            // Short ASCII names work on both FAT32 and HFS+.
            let name = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
            let relative = "iPod_Control/Music/\(number)/\(name).\(item.source.pathExtension)"
            let target = try DeviceFiles.resolve(relative, under: sandbox.root)
            let bytes = try DeviceFiles.size(item.source)
            guard bytes > 0, bytes < Int64(UInt32.max) else {
                throw IPodError(tr("Размер файла превышает предел iPod.", "A track exceeds the iPod file-size limit."))
            }
            try DeviceFiles.manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DeviceFiles.manager.moveItem(at: item.source, to: target)
            adds.append(item.manifest(destination: target))
            media.append((relative, target))
        }
        let manifest = ["add": adds, "playlists": playlists]
        let result: DeviceLibrary
        let changes: [(String, URL?)]
        if append75 {
            let database = try DeviceFiles.resolve(AppleMusicDatabase75.path, under: sandbox.root, mustExist: true)
            let appleLayout = try AppleMusicDatabase75(Data(contentsOf: database))
            let artworkPaths = Set(zip(media, prepared).compactMap { $1.cover == nil ? nil : "/" + $0.0 })
            let artwork = artworkPaths.isEmpty ? nil : try AppleMusicArtwork75(stage: sandbox)
            let spec = try sandbox.manifest(manifest)
            _ = try await IPodDatabaseService.apply(spec, at: sandbox.root, control: control)
            let generated = try await IPodDatabaseService.read(sandbox.root, control: control)
            let paths = Set(media.map { "/" + $0.0 })
            let donor = try Data(contentsOf: database)
            let patched = try appleLayout.appending(from: donor, original: original, staged: generated, adding: paths)
            try patched.write(to: database, options: .atomic)
            var artworkChanges: [(String, URL?)] = []
            if let artwork {
                let targets = generated.tracks.filter { artworkPaths.contains($0.path) }
                guard targets.count == artworkPaths.count else { throw IPodDatabaseService.invalid }
                let ids = try AppleMusicDatabase75.artworkIDs(in: donor, for: targets)
                artworkChanges = try artwork.finish(at: sandbox.root, adding: ids, control: control)
            }
            result = try await IPodDatabaseService.read(sandbox.root, control: control)
            guard result.version == original.version, result.playlists == original.playlists,
                  result.tracks.filter({ !paths.contains($0.path) }) == original.tracks else { throw IPodDatabaseService.invalid }
            changes = sortChanges(artworkChanges + [(AppleMusicDatabase75.path, database)])
        } else {
            result = try await apply(manifest, to: sandbox, control: control)
            changes = try changedServices(sandbox.root, baseline: baseline, control: control)
        }
        let observed = Dictionary(grouping: result.tracks, by: { $0.path.lowercased() })
        guard result.tracks.count == original.tracks.count + media.count,
              zip(media, prepared).allSatisfy({ entry, track in
                  guard let added = observed[("/" + entry.0).lowercased()]?.first else { return false }
                  return added.title == track.tags["title"] && added.category == track.category
                      && (track.cover == nil || added.hasArtwork)
              }), preserved(original.tracks, in: result, excluding: []) else { throw IPodDatabaseService.invalid }
        try commit(tx, changes: media + changes, baseline: baseline, control: control, progress: progress)
        return report
    }

    func addEmbeddedArtwork(to trackIDs: Set<String>, on device: MountedDevice, control: ProcessControl,
                            progress: (TransferProgress) -> Void) async throws -> Int {
        let current = try await read(device)
        guard AppleMusicDatabase75.canAppend(at: device.root, identity: current.identity),
              let key = DeviceKey(device, .apple, current.identity) else { throw Self.unsupported }
        let tx = DeviceTransaction(device: device, key: key, store: store)
        let lease = try DeviceLease(key, root: store)
        defer { withExtendedLifetime(lease) {} }
        try requireWrite(tx, current.identity, append75: true)
        let stage = try StageDirectory()
        let candidates = current.tracks.filter { trackIDs.contains($0.id) && $0.category == .music && !$0.hasArtwork }
        var edits: [[String: String]] = []
        for (index, item) in candidates.enumerated() {
            try control.check()
            progress(.init(phase: tr("Чтение обложек", "Reading artwork"), file: item.title, done: index, total: candidates.count))
            let track = Track(url: try item.mediaURL(in: device, firmware: .apple))
            try await FFmpeg.probe(track, control: control)
            guard let cover = track.embeddedCoverURL else { continue }
            defer { try? DeviceFiles.manager.removeItem(at: cover) }
            let copy = stage.work.appendingPathComponent(UUID().uuidString).appendingPathExtension(cover.pathExtension)
            try DeviceFiles.copy(cover, copy, control: control)
            edits.append(["id": item.id, "cover": copy.path])
        }
        guard !edits.isEmpty else { return 0 }
        progress(.init(phase: tr("Подготовка базы обложек", "Staging artwork database"), total: edits.count))
        let baseline = try copyServiceFiles(device, to: stage.root, control: control)
        let original = try await IPodDatabaseService.read(stage.root, control: control)
        guard original.tracks == current.tracks, original.playlists == current.playlists else { throw DeviceTransaction.changed }
        let database = try DeviceFiles.resolve(AppleMusicDatabase75.path, under: stage.root, mustExist: true)
        let appleLayout = try AppleMusicDatabase75(Data(contentsOf: database))
        let artwork = try AppleMusicArtwork75(stage: stage)
        let spec = try stage.manifest(["edits": edits])
        _ = try await IPodDatabaseService.apply(spec, at: stage.root, control: control)
        let updated = Set(edits.compactMap { $0["id"] })
        let patch = try appleLayout.addingArtwork(from: Data(contentsOf: database), to: updated)
        try patch.database.write(to: database, options: .atomic)
        let artChanges = try artwork.finish(at: stage.root, adding: patch.artworkIDs, control: control)
        let checked = try await IPodDatabaseService.read(stage.root, control: control)
        guard checked.version == original.version, checked.playlists == original.playlists,
              checked.tracks.filter({ !updated.contains($0.id) }) == original.tracks.filter({ !updated.contains($0.id) }),
              checked.tracks.filter({ updated.contains($0.id) && $0.hasArtwork }).count == updated.count else {
            throw IPodDatabaseService.invalid
        }
        for id in updated {
            let thumbnail: [String: String] = try await IPodDatabaseService.invoke("cover", stage.root, argument: id, control: control)
            guard let image = thumbnail["image"], !image.isEmpty else { throw IPodDatabaseService.invalid }
        }
        try commit(tx, changes: sortChanges(artChanges + [(AppleMusicDatabase75.path, database)]),
                   baseline: baseline, control: control, progress: progress)
        return updated.count
    }

    func edit(_ device: MountedDevice, manifest input: [String: Any], removing selected: [DeviceTrack] = [],
              expected: DeviceLibrary, control: ProcessControl, progress: (TransferProgress) -> Void) async throws {
        let setup = try await begin(device, control: control)
        defer { withExtendedLifetime(setup.lease) {} }
        let original = setup.library
        guard original.tracks.map(\.persistentID) == expected.tracks.map(\.persistentID),
              original.tracks.map(\.id) == expected.tracks.map(\.id),
              original.playlists == expected.playlists else { throw DeviceTransaction.changed }
        var baseline = setup.baseline
        var remove: [(String, URL?)] = []
        let ids = Set(selected.map(\.id))
        let surviving = Set(original.tracks.filter { !ids.contains($0.id) }.map { $0.path.lowercased() })
        for track in selected where !surviving.contains(track.path.lowercased()) {
            let relative = try DeviceFiles.trackPath(track.path)
            let target = try DeviceFiles.resolve(relative, under: device.root)
            if let hash = try setup.tx.digestIfPresent(target, control: control) {
                let actual = try DeviceFiles.relativePath(target, under: device.root)
                if baseline.updateValue(hash, forKey: actual.lowercased()) == nil { remove.append((actual, nil)) }
            }
        }
        var manifest = input
        manifest["remove"] = Array(ids)
        let result = try await apply(manifest, to: setup.stage, control: control)
        guard original.tracks.count - ids.count == result.tracks.count,
              preserved(original.tracks, in: result, excluding: ids) else { throw IPodDatabaseService.invalid }
        let changes = try changedServices(setup.stage.root, baseline: setup.baseline, control: control)
        try commit(setup.tx, changes: changes + remove, baseline: baseline, control: control, progress: progress)
    }

    func photos(_ inputs: [TransferInput], to device: MountedDevice, album: String, originals: Bool,
                dryRun: Bool, control: ProcessControl, progress: (TransferProgress) -> Void) async throws -> Int {
        let files = try MediaTransferService.expand(inputs, extensions: MediaTransferService.photoExtensions).tracks
        let identity = try await IPodDatabaseService.identify(device.root)
        guard identity.videoPreset != nil, identity.photos == true, !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Self.unsupported }
        if dryRun { return files.count }
        let setup = try await begin(device, control: control)
        defer { withExtendedLifetime(setup.lease) {} }
        let photo = setup.stage.root.appendingPathComponent("Photos/Thumbs", isDirectory: true)
        try DeviceFiles.manager.createDirectory(at: photo, withIntermediateDirectories: true)
        let spec = try setup.stage.manifest(["album": album, "images": files.map { $0.url.path }])
        let updated: IPodPhotoService.Result = try await IPodDatabaseService.invoke("apply-photos", setup.stage.root,
                                                                           argument: spec.path, control: control)
        guard updated.ok else { throw IPodDatabaseService.invalid }
        let changes = try changedServices(setup.stage.root, baseline: setup.baseline, control: control)
        let full: [(String, URL?)] = originals ? files.map {
            ("Photos/Full Resolution/Tonica/\(UUID().uuidString)-\(DeviceFiles.safeName($0.url.lastPathComponent, fallback: "Photo"))", $0.url)
        } : []
        try commit(setup.tx, changes: full + changes, baseline: setup.baseline, control: control, progress: progress)
        return files.count
    }

    func restore(_ id: UUID, to device: MountedDevice, control: ProcessControl, progress: (TransferProgress) -> Void) async throws {
        let identity = try await IPodDatabaseService.identify(device.root)
        guard let key = DeviceKey(device, .apple, identity) else { throw Self.unsupported }
        let tx = DeviceTransaction(device: device, key: key, store: store)
        let lease = try DeviceLease(key, root: store)
        defer { withExtendedLifetime(lease) {} }
        let append75 = AppleMusicDatabase75.canAppend(at: device.root, identity: identity)
        try requireWrite(tx, identity, append75: append75)
        let snapshot = try StageDirectory()
        let current = try copyServiceFiles(device, to: snapshot.root, control: control)
        let backup = try BackupService.load(id, key: key, root: store)
        var baseline = current
        var replacements: [(String, URL?)] = []
        let verify = try StageDirectory()
        for file in backup.files {
            let name = file.path.lowercased()
            guard (name.hasPrefix("ipod_control/") || name.hasPrefix("photos/")) else { throw IPodDatabaseService.invalid }
            let source = try BackupService.file(file.path, from: backup, root: store)
            guard try DeviceFiles.digest(source, control: control) == file.sha256 else { throw IPodDatabaseService.invalid }
            if name.hasPrefix("ipod_control/device/") || !name.hasPrefix("ipod_control/music/") && !name.hasPrefix("photos/full resolution/") {
                try DeviceFiles.copy(source, try DeviceFiles.resolve(file.path, under: verify.root), control: control)
            }
            if name.hasPrefix("ipod_control/device/") { continue }
            if baseline[name] == nil {
                baseline[name] = try tx.digestIfPresent(try DeviceFiles.resolve(file.path, under: device.root), control: control)
            }
            replacements.append((file.path, source))
        }
        let restored = try await IPodDatabaseService.read(verify.root, control: control)
        guard restored.identity.model == identity.model,
              (append75 ? AppleMusicDatabase75.canAppend(at: verify.root, identity: restored.identity)
                        : IPodDatabaseService.writeEligible(verify.root, identity: restored.identity)) else { throw Self.unsupported }
        let known = Set(backup.files.map { $0.path.lowercased() })
        if known.contains("photos/photo database") { _ = try await IPodPhotoService.library(verify.root) }
        guard restored.tracks.allSatisfy({ track in
            guard let path = try? DeviceFiles.trackPath(track.path) else { return false }
            return known.contains(path.lowercased()) || (try? track.mediaURL(in: device, firmware: .apple)) != nil
        }) else {
            throw IPodError(tr("Для этой базы на iPod не хватает медиафайлов. Используйте полную копию.",
                               "The iPod is missing media referenced by this database. Use a full backup."))
        }
        let removables = current.keys.filter { path in
            !known.contains(path) && ["ipod_control/itunes/play counts", "ipod_control/itunes/otgplaylistinfo",
                                      "ipod_control/itunes/itunesstats"].contains(path)
        }.map { ($0, nil as URL?) }
        try commit(tx, changes: sortChanges(replacements) + removables, baseline: baseline, control: control, progress: progress)
    }

    private struct Setup {
        let stage: StageDirectory
        let lease: DeviceLease
        let tx: DeviceTransaction
        let library: DeviceLibrary
        let baseline: [String: String]
    }

    private func begin(_ device: MountedDevice, control: ProcessControl) async throws -> Setup {
        let identity = try await IPodDatabaseService.identify(device.root)
        guard let key = DeviceKey(device, .apple, identity) else { throw Self.unsupported }
        let tx = DeviceTransaction(device: device, key: key, store: store)
        let lease = try DeviceLease(key, root: store)
        try requireWrite(tx, identity)
        let stage = try StageDirectory()
        let baseline = try copyServiceFiles(device, to: stage.root, control: control)
        let library = try await IPodDatabaseService.read(stage.root, control: control)
        return .init(stage: stage, lease: lease, tx: tx, library: library, baseline: baseline)
    }

    private func requireWrite(_ tx: DeviceTransaction, _ identity: DatabaseIdentity, append75: Bool = false) throws {
        try tx.requireNoJournal()
        let eligible = append75 || IPodDatabaseService.writeEligible(tx.device.root, identity: identity)
        guard DeviceCapabilities.resolve(tx.device, firmware: .apple, identity: identity, writableDatabase: eligible).writes
        else { throw Self.unsupported }
    }

    static var unsupported: IPodError {
        IPodError(tr("Запись доступна только для распознанного совместимого устройства с поддерживаемой базой и томом.",
                     "Writing requires an identified device with a supported database and writable volume."))
    }

    private func copyServiceFiles(_ device: MountedDevice, to stage: URL, control: ProcessControl) throws -> [String: String] {
        let files = try BackupService.paths(device, firmware: .apple, full: false)
        var baseline: [String: String] = [:]
        for relative in files {
            try DeviceTransaction.requireMount(device)
            let source = try DeviceFiles.resolve(relative, under: device.root, mustExist: true)
            let target = try DeviceFiles.resolve(relative, under: stage)
            try DeviceFiles.copy(source, target, control: control)
            let sha = try DeviceFiles.digest(target, control: control)
            guard baseline.updateValue(sha, forKey: relative.lowercased()) == nil else { throw DeviceTransaction.changed }
        }
        for directory in ["iPod_Control/Artwork", "iPod_Control/Music"] {
            try DeviceFiles.manager.createDirectory(at: try DeviceFiles.resolve(directory, under: stage), withIntermediateDirectories: true)
        }
        return baseline
    }

    private func apply(_ spec: [String: Any], to stage: StageDirectory, control: ProcessControl) async throws -> DeviceLibrary {
        let manifest = try stage.manifest(spec)
        let result = try await IPodDatabaseService.apply(manifest, at: stage.root, control: control)
        let checked = try await IPodDatabaseService.read(stage.root, control: control)
        // The serialized library must be independently readable. The parser sees
        // new persistent IDs only after itdb_write assigns them.
        guard result.tracks.map(\.path) == checked.tracks.map(\.path),
              result.tracks.map(\.hasArtwork) == checked.tracks.map(\.hasArtwork),
              result.playlists == checked.playlists, IPodDatabaseService.writeEligible(stage.root, identity: checked.identity)
        else { throw IPodDatabaseService.invalid }
        return checked
    }

    private func changedServices(_ root: URL, baseline: [String: String], control: ProcessControl) throws -> [(String, URL?)] {
        let folders = ["iPod_Control/iTunes", "iPod_Control/Artwork", "Photos"]
        var current = Set<String>()
        var result: [(String, URL?)] = []
        for folder in folders {
            let dir = try DeviceFiles.resolve(folder, under: root)
            guard DeviceFiles.manager.fileExists(atPath: dir.path) else { continue }
            for path in try DeviceFiles.files(dir, under: root) {
                let url = try DeviceFiles.resolve(path, under: root, mustExist: true)
                let key = path.lowercased()
                current.insert(key)
                if try DeviceFiles.digest(url, control: control) != baseline[key] { result.append((path, url)) }
            }
        }
        for path in baseline.keys.sorted() where !current.contains(path) && folders.contains(where: { path.hasPrefix($0.lowercased() + "/") }) {
            result.append((path, nil))
        }
        return sortChanges(result)
    }

    private func sortChanges(_ items: [(String, URL?)]) -> [(String, URL?)] {
        func priority(_ item: (String, URL?)) -> Int {
            let name = item.0.lowercased()
            if name.hasPrefix("ipod_control/music/") { return item.1 == nil ? 5 : 0 }
            if item.1 == nil { return 4 }
            if name.hasSuffix("/itunesdb") || name.hasSuffix("/photo database") { return 3 }
            if name.hasSuffix("/artworkdb") { return 2 }
            return 1
        }
        return items.sorted { (priority($0), $0.0) < (priority($1), $1.0) }
    }

    private func commit(_ tx: DeviceTransaction, changes: [(String, URL?)], baseline: [String: String],
                        control: ProcessControl, progress: (TransferProgress) -> Void) throws {
        let expected = try changes.reduce(0) { partial, next in
            try partial + (next.1.map { Int(try DeviceFiles.size($0)) } ?? 0)
        }
        var bytes = 0
        progress(.init(phase: tr("Резервная копия и запись", "Backup and write"), total: changes.count, expectedBytes: expected))
        _ = try tx.apply(replacements: changes, baseline: baseline, control: control) { file, count in
            bytes += count
            progress(.init(phase: tr("Запись", "Writing"), file: URL(fileURLWithPath: file).lastPathComponent,
                           total: changes.count, bytes: bytes, expectedBytes: expected))
        }
    }

    private func preserved(_ tracks: [DeviceTrack], in new: DeviceLibrary, excluding: Set<String>) -> Bool {
        let byPath = Dictionary(grouping: new.tracks, by: \.path)
        return tracks.filter { !excluding.contains($0.id) }.allSatisfy { original in
            byPath[original.path]?.contains {
                $0.persistentID == original.persistentID && $0.rating == original.rating &&
                $0.playCount == original.playCount && $0.dateAdded == original.dateAdded && $0.bookmark == original.bookmark
            } == true
        }
    }

    private func sameTags(_ a: PreparedTrack, _ b: PreparedTrack) -> Bool {
        ["title", "album", "artist"].allSatisfy { a.tags[$0]?.localizedCaseInsensitiveCompare(b.tags[$0] ?? "") == .orderedSame }
    }
}

final class StageDirectory {
    let root: URL
    let work: URL
    init(parent: URL = FileManager.default.temporaryDirectory) throws {
        let id = UUID().uuidString
        let base = parent.resolvingSymlinksInPath().appendingPathComponent("tonica-stage-\(id)", isDirectory: true)
        try DeviceFiles.manager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        root = base
        work = base.appendingPathComponent(".tonica-work", isDirectory: true)
        do {
            try DeviceFiles.manager.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            try? DeviceFiles.manager.removeItem(at: base)
            throw error
        }
    }
    deinit { try? DeviceFiles.manager.removeItem(at: root) }

    func manifest(_ object: [String: Any]) throws -> URL {
        let url = work.appendingPathComponent("Mutation.json")
        try JSONSerialization.data(withJSONObject: object).write(to: url, options: .atomic)
        return url
    }
}
