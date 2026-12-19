import Foundation
import XCTest
@testable import Tonica

final class IPodKitTests: XCTestCase {
    func testApple75ImportOnLibraryCopy() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let snapshot = env["TONICA_APPLE75_SNAPSHOT"], let audioPath = env["TONICA_APPLE75_AUDIO"] else {
            throw XCTSkip("Set TONICA_APPLE75_SNAPSHOT and TONICA_APPLE75_AUDIO to check an Apple 0x75 library copy.")
        }
        let originalFolder = URL(fileURLWithPath: snapshot, isDirectory: true)
        let audio = URL(fileURLWithPath: audioPath, isDirectory: true)
        let stage = try StageDirectory()
        let store = try StageDirectory()
        let fs = FileManager.default
        try fs.copyItem(at: originalFolder.appendingPathComponent("iPod_Control"),
                        to: stage.root.appendingPathComponent("iPod_Control"))
        let device = try volume(stage)
        let backend = AppleIPodBackend(store: store.root)
        let before = try await backend.read(device)
        let originalMedia = try before.tracks.map { try $0.mediaURL(in: device, firmware: .apple) }
        let originalHashes = try originalMedia.map { try DeviceFiles.digest($0) }
        let paths = try BackupService.paths(device, firmware: .apple, full: false)
        let hashes = try paths.map { try DeviceFiles.digest(stage.root.appendingPathComponent($0)) }
        let inputs = [TransferInput(url: audio)]
        let sourceFiles = try MediaTransferService.expand(inputs, extensions: ["m4a"]).tracks
        let sourceHashes = try sourceFiles.map { try DeviceFiles.digest($0.url) }.sorted()
        XCTAssertFalse(sourceHashes.isEmpty)
        XCTAssertTrue(AppleMusicDatabase75.canAppend(at: stage.root, identity: before.identity))
        let preview = try await backend.transfer(inputs, options: .init(dryRun: true), to: device, control: ProcessControl()) { _ in }
        XCTAssertEqual(preview.copied, sourceHashes.count)
        let report = try await backend.transfer(inputs, options: .init(dryRun: false, artwork: false), to: device, control: ProcessControl()) { _ in }
        XCTAssertEqual(report.copied, sourceHashes.count)
        XCTAssertEqual(report.converted, 0)
        XCTAssertEqual(report.skipped, 0)
        let after = try await backend.read(device)
        XCTAssertEqual(after.version, 0x75)
        XCTAssertEqual(after.tracks.prefix(before.tracks.count), before.tracks[...])
        XCTAssertEqual(after.playlists, before.playlists)
        let added = after.tracks.dropFirst(before.tracks.count)
        XCTAssertEqual(try added.map { try DeviceFiles.digest($0.mediaURL(in: device, firmware: .apple)) }.sorted(), sourceHashes)
        for (path, hash) in zip(paths, hashes) where path != AppleMusicDatabase75.path {
            XCTAssertEqual(try DeviceFiles.digest(stage.root.appendingPathComponent(path)), hash, path)
        }
        XCTAssertEqual(try originalMedia.map { try DeviceFiles.digest($0) }, originalHashes)
        let retry = try await backend.transfer(inputs, options: .init(dryRun: true), to: device, control: ProcessControl()) { _ in }
        XCTAssertEqual(retry.skipped, sourceHashes.count)
        let key = try XCTUnwrap(DeviceKey(device, .apple, before.identity))
        let backup = try XCTUnwrap(BackupService.list(key, under: store.root).first)
        var coversExpected = 0
        for item in added {
            let track = Track(url: try item.mediaURL(in: device, firmware: .apple))
            try await FFmpeg.probe(track)
            if let cover = track.embeddedCoverURL {
                coversExpected += 1
                try FileManager.default.removeItem(at: cover)
            }
        }
        let repaired = try await backend.addEmbeddedArtwork(to: Set(added.map(\.id)), on: device, control: ProcessControl()) { _ in }
        XCTAssertEqual(repaired, coversExpected)
        let withArtwork = try await backend.read(device)
        XCTAssertEqual(withArtwork.tracks.prefix(before.tracks.count), before.tracks[...])
        XCTAssertEqual(withArtwork.tracks.filter(\.hasArtwork).count, before.tracks.filter(\.hasArtwork).count + coversExpected)
        XCTAssertEqual(try added.map { try DeviceFiles.digest($0.mediaURL(in: device, firmware: .apple)) }.sorted(), sourceHashes)
        try await backend.restore(backup.id, to: device, control: ProcessControl()) { _ in }
        let restored = try await backend.read(device)
        XCTAssertEqual(restored.tracks, before.tracks)
        XCTAssertEqual(restored.playlists, before.playlists)
        let withImport = try await backend.transfer(inputs, options: .init(dryRun: false), to: device, control: ProcessControl()) { _ in }
        XCTAssertEqual(withImport.copied, sourceHashes.count)
        let final = try await backend.read(device)
        XCTAssertEqual(final.tracks.prefix(before.tracks.count), before.tracks[...])
        XCTAssertEqual(final.tracks.filter(\.hasArtwork).count, before.tracks.filter(\.hasArtwork).count + coversExpected)
    }

    @MainActor
    func testConverterTransferUsesPublishedOutputsAndRespectsSelection() throws {
        let stage = try StageDirectory()
        let model = AppModel()
        let converted = Track(url: stage.work.appendingPathComponent("original.flac"))
        let output = stage.work.appendingPathComponent("converted.m4a")
        try Data([1]).write(to: converted.url)
        try Data([2]).write(to: output)
        converted.outputURL = output
        converted.isConvertedOutput = true

        let edited = Track(url: stage.work.appendingPathComponent("edited.m4a"))
        try Data([3]).write(to: edited.url)
        edited.outputURL = edited.url
        let missing = Track(url: stage.work.appendingPathComponent("other.flac"))
        missing.outputURL = stage.work.appendingPathComponent("missing.m4a")
        missing.isConvertedOutput = true
        model.tracks = [converted, edited, missing]

        XCTAssertEqual(model.iPodTransferOutputs, [output])
        model.selection = [converted.id, edited.id]
        XCTAssertEqual(model.iPodTransferOutputs, [output])
        model.selection = [edited.id, missing.id]
        XCTAssertTrue(model.iPodTransferOutputs.isEmpty)
    }

    private func volume(_ stage: StageDirectory, apple: Bool = true, rockbox: Bool = false, mounted: Bool = true) throws -> MountedDevice {
        let mount = try XCTUnwrap(MountIdentity(stage.root))
        return .init(root: stage.root, name: "Synthetic iPod", filesystem: "msdos", capacity: 64_000_000,
                     available: 52_000_000, volumeID: stage.root.lastPathComponent, usbSerial: nil,
                     isReadOnly: false, isPhysicalExternal: true, isMountRoot: mounted, bsdName: nil, mount: mount,
                     apple: apple, rockbox: rockbox)
    }

    private func fixture(_ model: String = "MA002", parent: URL? = nil) async throws -> StageDirectory {
        try XCTSkipIf(IPodTool.locate("tonica-ipoddb") == nil, "Run scripts/build_ipod.sh and set TONICA_IPOD_BIN_DIR.")
        let stage = try StageDirectory(parent: parent ?? FileManager.default.temporaryDirectory)
        let result = try await IPodTool.run("tonica-ipoddb", ["fixture", stage.root.path, model])
        XCTAssertEqual(result.status, 0, result.stderr)
        return stage
    }

    private func tool(_ tool: String, _ arguments: [String]) async throws {
        let result = try await FFmpeg.run(tool, arguments, timeout: 45)
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    func testDiscoveryAndValidatedPaths() throws {
        let stage = try StageDirectory()
        let control = stage.root.appendingPathComponent("iPod_Control")
        try FileManager.default.createDirectory(at: control, withIntermediateDirectories: false)
        XCTAssertTrue(DeviceDiscoveryService.scan(manual: [stage.root]).contains { $0.root.path == stage.root.path })
        let selected = try XCTUnwrap(DeviceIdentificationService.mounted(at: stage.root))
        XCTAssertFalse(selected.isPhysicalExternal)
        XCTAssertFalse(selected.isMountRoot)
        for path in ["../secret", "iPod_Control/../../secret", "iPod_Control/Music//file.mp3", "/iPod_Control/Music/F00/.."] {
            XCTAssertThrowsError(try DeviceFiles.trackPath(path))
        }
        let external = stage.work.appendingPathComponent("target")
        try Data([1]).write(to: external)
        try FileManager.default.createSymbolicLink(at: control.appendingPathComponent("Music"), withDestinationURL: external)
        XCTAssertThrowsError(try DeviceFiles.resolve("iPod_Control/Music", under: stage.root))
    }

    func testJournalRestoresOnErrorAndAfterDisconnect() throws {
        let stage = try StageDirectory()
        let volume = try volume(stage)
        let store = try StageDirectory()
        let key = try XCTUnwrap(DeviceKey(volume, .apple, nil))
        let tx = DeviceTransaction(device: volume, key: key, store: store.root)
        let path = "iPod_Control/iTunes/iTunesDB"
        let target = try DeviceFiles.resolve(path, under: stage.root)
        let original = Data("before".utf8)
        let replacement = stage.work.appendingPathComponent("replacement")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: target)
        try Data("after".utf8).write(to: replacement)
        let digest = try DeviceFiles.digest(target)
        XCTAssertGreaterThan(try DeviceTransaction.availableBytes(at: stage.root), 0)
        XCTAssertThrowsError(try tx.apply(replacements: [(path, replacement)], baseline: [path.lowercased(): digest],
                                            control: ProcessControl(), progress: { _, _ in }) { _ in
            throw POSIXError(.EIO)
        })
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx.pending.path))

        let disconnected = stage.root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { if FileManager.default.fileExists(atPath: disconnected.path) { try? FileManager.default.moveItem(at: disconnected, to: stage.root) } }
        XCTAssertThrowsError(try tx.apply(replacements: [(path, replacement)], baseline: [path.lowercased(): digest],
                                            control: ProcessControl(), progress: { _, _ in }) { _ in
            let moved = rename(stage.root.path, disconnected.path)
            XCTAssertEqual(moved, 0)
            XCTAssertNil(MountIdentity(stage.root))
            throw POSIXError(.EIO)
        })
        XCTAssertTrue(FileManager.default.fileExists(atPath: tx.pending.path))
        try FileManager.default.moveItem(at: disconnected, to: stage.root)
        try RecoveryService.recover(tx)
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx.pending.path))
        XCTAssertFalse(BackupService.list(key, under: store.root).isEmpty)
    }

    func testCancellationNeverPublishesPartialFile() throws {
        let stage = try StageDirectory()
        let volume = try volume(stage, apple: false, rockbox: true)
        let store = try StageDirectory()
        let key = try XCTUnwrap(DeviceKey(volume, .rockbox, nil))
        let tx = DeviceTransaction(device: volume, key: key, store: store.root)
        let candidate = stage.work.appendingPathComponent("audio")
        try Data(repeating: 19, count: 2 * 1024 * 1024).write(to: candidate)
        let control = ProcessControl()
        let name = "Music/One/Track.flac"
        XCTAssertThrowsError(try tx.apply(replacements: [(name, candidate)], baseline: [:], control: control,
                                           progress: { _, _ in control.cancel() }))
        let proposed = stage.root.appendingPathComponent(name)
        XCTAssertFalse(FileManager.default.fileExists(atPath: proposed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx.pending.path))
        XCTAssertFalse(try DeviceFiles.files(stage.root, under: stage.root).contains { $0.contains("/.tonica-") })
    }

    func testRecoveryRemovesInterruptedFATReservation() throws {
        let stage = try StageDirectory()
        let device = try volume(stage, apple: false, rockbox: true)
        let store = try StageDirectory()
        let key = try XCTUnwrap(DeviceKey(device, .rockbox, nil))
        let tx = DeviceTransaction(device: device, key: key, store: store.root)
        let backup = try BackupService.backup(device, key: key, kind: .transaction, root: store.root, paths: [], control: nil)
        let path = "Music/Track.flac"
        let target = try DeviceFiles.resolve(path, under: stage.root)
        let original = stage.work.appendingPathComponent("media")
        try Data("complete media".utf8).write(to: original)
        let journal = DeviceJournal(id: UUID(), device: key, backup: backup.id,
            items: [.init(path: path, before: nil, after: try DeviceFiles.digest(original), size: 14)], committed: false)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Tonica transfer reservation \(journal.id.uuidString)".utf8).write(to: target)
        try DeviceFiles.write(journal, to: tx.pending)
        try RecoveryService.recover(tx)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tx.pending.path))
    }

    func testTonicaImportExportEditArtworkPhotosAndRestore() async throws {
        let parent = ProcessInfo.processInfo.environment["TONICA_FAT_FIXTURE_ROOT"].map { URL(fileURLWithPath: $0) }
        if let parent {
            XCTAssertTrue(FileManager.default.fileExists(atPath: parent.appendingPathComponent(".tonica-test-volume").path))
            XCTAssertNotEqual(MountIdentity(parent)?.number, MountIdentity(FileManager.default.temporaryDirectory)?.number)
            guard FileManager.default.fileExists(atPath: parent.appendingPathComponent(".tonica-test-volume").path),
                  MountIdentity(parent)?.number != MountIdentity(FileManager.default.temporaryDirectory)?.number
            else { return XCTFail("Expected a dedicated test volume") }
        }
        let stage = try await fixture(parent: parent)
        let device = try volume(stage)
        let source = try StageDirectory()
        let store = try StageDirectory()
        let export = try StageDirectory()
        let engine = AppleIPodBackend(store: store.root)
        let control = ProcessControl()
        let ffmpeg = try XCTUnwrap(FFmpeg.ffmpegPath)
        let audio = source.work.appendingPathComponent("Глубокая река.flac")
        let cover = source.work.appendingPathComponent("cover.png")
        let playlist = source.work.appendingPathComponent("Избранное.m3u8")
        try await tool(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
                               "-metadata", "title=Глубокая река", "-metadata", "artist=Исполнитель",
                               "-metadata", "album=Альбом", "-metadata", "track=1/10", "-c:a", "flac", audio.path])
        try await tool(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "color=c=red:s=64x64",
                               "-frames:v", "1", "-threads", "1", cover.path])
        try "#EXTM3U\nГлубокая река.flac\n".write(to: playlist, atomically: true, encoding: .utf8)

        let identity = try await IPodDatabaseService.identify(stage.root)
        XCTAssertEqual(identity.videoPreset?.id, "ipod-5")
        XCTAssertTrue(IPodDatabaseService.writeEligible(stage.root, identity: identity))
        let database = try DeviceFiles.resolve("iPod_Control/iTunes/iTunesDB", under: stage.root, mustExist: true)
        let oldBytes = try Data(contentsOf: database)
        let preview = try await engine.transfer([.init(url: playlist)], options: .init(dryRun: true), to: device,
                                               control: control) { _ in }
        XCTAssertEqual(preview.converted, 1)
        XCTAssertEqual(try Data(contentsOf: database), oldBytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.root.path), [".tonica-work"])

        let imported = try await engine.transfer([.init(url: playlist)], options: .init(dryRun: false), to: device,
                                               control: control) { _ in }
        XCTAssertEqual(imported.converted, 1)
        let populated = try await engine.read(device)
        let track = try XCTUnwrap(populated.tracks.first)
        XCTAssertEqual(populated.tracks.count, 1)
        XCTAssertEqual(track.title, "Глубокая река")
        XCTAssertEqual(track.number, 1)
        XCTAssertTrue(track.hasArtwork)
        XCTAssertEqual(populated.playlists.map(\.name), ["Избранное"])
        let thumb = try await IPodArtworkService.thumbnail(for: track, device: device)
        XCTAssertNotNil(thumb)
        let copied = try track.mediaURL(in: device, firmware: .apple)
        let probe = Track(url: copied)
        try await FFmpeg.probe(probe)
        XCTAssertEqual(probe.codec, "alac")

        let again = try await engine.transfer([.init(url: playlist)], options: .init(dryRun: false), to: device,
                                            control: control) { _ in }
        XCTAssertEqual(again.skipped, 1)

        let result = try MediaTransferService.export(tracks: populated.tracks, playlists: populated.playlists, from: volume(stage, mounted: false),
            mode: .apple, to: export.root, control: control) { _ in }
        XCTAssertEqual(result, 1)
        let exported = export.root.appendingPathComponent("Исполнитель/Альбом/01 - Глубокая река.m4a")
        XCTAssertEqual(try DeviceFiles.digest(exported), try DeviceFiles.digest(copied))
        XCTAssertTrue(FileManager.default.fileExists(atPath: export.root.appendingPathComponent("Избранное.m3u8").path))

        try await engine.edit(device, manifest: ["edits": [["id": track.id, "tags": ["title": "После"]]]],
                              expected: populated, control: control) { _ in }
        let edited = try await engine.read(device)
        XCTAssertEqual(edited.tracks.first?.title, "После")
        XCTAssertEqual(edited.tracks.first?.dateAdded, track.dateAdded)
        XCTAssertEqual(edited.tracks.first?.persistentID, track.persistentID)
        let photoCount = try await engine.photos([.init(url: cover)], to: device, album: "Море", originals: true,
                                                 dryRun: false, control: control) { _ in }
        XCTAssertEqual(photoCount, 1)
        let photos = try await IPodPhotoService.library(device.root)
        XCTAssertEqual(photos.count, 1)
        XCTAssertTrue(photos.albums.contains { $0.name == "Море" && $0.count == 1 })

        try await engine.edit(device, manifest: [:], removing: edited.tracks, expected: edited, control: control) { _ in }
        let empty = try await engine.read(device)
        XCTAssertTrue(empty.tracks.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copied.path))
        let key = try XCTUnwrap(DeviceKey(device, .apple, identity))
        let saved = try XCTUnwrap(BackupService.list(key, under: store.root).first { $0.files.contains { $0.path.hasSuffix(".m4a") } })
        try await engine.restore(saved.id, to: device, control: control) { _ in }
        let restored = try await engine.read(device)
        XCTAssertEqual(restored.tracks.first?.title, "После")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
    }

    func testPhysicalEligibilityAndDamagedDatabase() async throws {
        let fixture = try await fixture("MA448")
        let root = fixture.root
        let identity = try await IPodDatabaseService.identify(root)
        XCTAssertEqual(identity.videoPreset?.id, "ipod-5.5")
        let device = try volume(fixture)
        XCTAssertTrue(DeviceCapabilities.resolve(device, firmware: .apple, identity: identity, writableDatabase: true).writes)
        let database = try DeviceFiles.resolve("iPod_Control/iTunes/iTunesDB", under: root, mustExist: true)
        let data = try Data(contentsOf: database)
        try data.prefix(50).write(to: database)
        XCTAssertFalse(IPodDatabaseService.writeEligible(root, identity: identity))
        do { _ = try await IPodDatabaseService.read(root); XCTFail("Truncated database accepted") }
        catch { }
    }

    func testVideoSizeAndSubtitles() async throws {
        let stage = try StageDirectory()
        let ffmpeg = try XCTUnwrap(FFmpeg.ffmpegPath)
        let probe = try XCTUnwrap(FFmpeg.ffprobePath)
        let hasVideo = await FFmpeg.hasEncoder("mpeg4")
        try XCTSkipUnless(hasVideo, "Install Tonica's bundled FFmpeg.")
        let film = stage.work.appendingPathComponent("film.mkv")
        let subtitles = stage.work.appendingPathComponent("subtitles.srt")
        try "1\n00:00:00,100 --> 00:00:00,800\nСубтитры\n".write(to: subtitles, atomically: true, encoding: .utf8)
        try await tool(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "color=c=navy:s=192x108:r=25:d=1",
                               "-f", "lavfi", "-i", "sine=d=1", "-c:v", "mpeg4", "-c:a", "aac", "-shortest", film.path])
        for preset in ["ipod-5", "ipod-5.5"] {
            let profile = try XCTUnwrap(IPodVideoProfile.forPreset(preset))
            let control = ProcessControl()
            let output = try await IPodVideoService.prepare(.init(url: film), profile: profile,
                options: .init(category: .movie, dryRun: false, subtitle: subtitles), work: stage.work, control: control)
            let json = try await IPodVideoService.inspect(probe, output.0.source, control)
            let video = try XCTUnwrap((json["streams"] as? [[String: Any]])?.first)
            XCTAssertEqual(video["width"] as? Int, profile.width)
            XCTAssertEqual(video["height"] as? Int, profile.height)
            XCTAssertEqual(video["r_frame_rate"] as? String, "30/1")
            XCTAssertNotNil(output.0.cover)
        }
    }

    func testRockboxPreservesAppleFiles() async throws {
        let stage = try StageDirectory()
        let source = try StageDirectory()
        let store = try StageDirectory()
        let device = try volume(stage, apple: true, rockbox: true)
        let ffmpeg = try XCTUnwrap(FFmpeg.ffmpegPath)
        for path in [".rockbox", "iPod_Control/iTunes"] {
            try FileManager.default.createDirectory(at: stage.root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let apple = stage.root.appendingPathComponent("iPod_Control/iTunes/iTunesDB")
        try Data("Apple".utf8).write(to: apple)
        let audio = source.work.appendingPathComponent("Track.flac")
        try await tool(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=d=0.1",
                               "-c:a", "flac", "-metadata", "artist=Rock", "-metadata", "album=Box", audio.path])
        let engine = RockboxBackend(store: store.root)
        let report = try await engine.transfer([.init(url: audio)], options: .init(dryRun: false), to: device, control: ProcessControl()) { _ in }
        XCTAssertEqual(report.copied, 1)
        let library = try await engine.read(device)
        let track = try XCTUnwrap(library.tracks.first)
        XCTAssertEqual(track.path, "Music/Rock/Box/Track.flac")
        XCTAssertEqual(try DeviceFiles.digest(track.mediaURL(in: device, firmware: .rockbox)), try DeviceFiles.digest(audio))
        XCTAssertEqual(try Data(contentsOf: apple), Data("Apple".utf8))
    }
}
