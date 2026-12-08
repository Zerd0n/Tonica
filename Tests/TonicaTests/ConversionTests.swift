import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Tonica

final class ConversionTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Tonica Tests 🎧 \(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    func testVideoLosslessOnRealSurroundFileWithUnicodeTagsAndJPEG() async throws {
        let input = directory.appendingPathComponent("Музыка 番号 [#1].flac")
        try await makeAudio(input, rate: 96000, channels: 6, encoding: ["-c:a", "flac", "-sample_fmt", "s32", "-bits_per_raw_sample", "24"])
        let source = try await probe(input)
        let output = directory.appendingPathComponent("Новый 日本語 #1.m4a")
        let art = try makePNG()
        let preset = try XCTUnwrap(DeviceCatalog.byID["ipod-5"])
        let plan = try DevicePlanner.plan(source: XCTUnwrap(source.audioProbe), preset: preset, updated: false,
                                          quality: .lossless, custom: nil, smart: true, fileChanges: true)
        try await DeviceOutput.convert(input: input, output: output, plan: plan, tags: source.tags,
                                       duration: source.duration, artwork: art, optimizeTo: 320, control: ProcessControl()) { _ in }
        let result = try await probe(output)
        XCTAssertEqual(result.codec, "alac")
        XCTAssertEqual(result.sampleRate, 44100)
        XCTAssertEqual(result.channels, 2)
        XCTAssertEqual(result.bitsPerSample, 16)
        XCTAssertEqual(result.title, "Лунная ночь・月")
        XCTAssertEqual(result.artist, "宇多田 & Тест")
        XCTAssertEqual(result.extraTags["track"], "3")
        XCTAssertEqual(result.album, "Альбом 日本語")
        XCTAssertEqual(result.audioProbe?.hasArtwork, true)
        let jpeg = try XCTUnwrap(result.embeddedCoverURL)
        XCTAssertEqual(jpeg.pathExtension, "jpg")
        try checkJPEG(try Data(contentsOf: jpeg), size: 320)
        XCTAssertEqual((try? Data(contentsOf: input).prefix(4)), Data("fLaC".utf8))
        try await ff(["-v", "error", "-xerror", "-i", output.path, "-map", "0:a", "-f", "null", "-"])
    }

    func testSmartCopyPreservesBytesAndRemuxPreservesAudio() async throws {
        let input = directory.appendingPathComponent("песня «青» & #.mp3")
        try await makeAudio(input, encoding: ["-c:a", "libmp3lame", "-b:a", "128k"])
        let source = try await probe(input)
        let preset = try XCTUnwrap(DeviceCatalog.byID["nano-1"])
        for edit in [false, true] {
            let plan = try DevicePlanner.plan(source: XCTUnwrap(source.audioProbe), preset: preset, updated: false,
                                              quality: .balanced, custom: nil, smart: true, fileChanges: edit)
            let output = directory.appendingPathComponent("выход \(edit).mp3")
            let tags = edit ? TrackTags(title: "Изменено 未来", artist: source.artist, album: source.album, extra: source.extraTags)
                : source.tags
            try await DeviceOutput.convert(input: input, output: output, plan: plan, tags: tags,
                                           duration: source.duration, artwork: nil, optimizeTo: nil, control: ProcessControl()) { _ in }
            if edit {
                XCTAssertEqual(plan.operation, .remux)
                let remuxed = try await probe(output)
                XCTAssertEqual(remuxed.title, tags.title)
                let before = try await audioHash(input)
                let after = try await audioHash(output)
                XCTAssertEqual(before, after)
            } else {
                XCTAssertEqual(plan.operation, .copy)
                XCTAssertEqual(try Data(contentsOf: input), try Data(contentsOf: output))
            }
        }
    }

    func testAACADTSRemuxAndAACLCEncoding() async throws {
        let input = directory.appendingPathComponent("Raw.aac")
        try await makeAudio(input, encoding: ["-c:a", "aac", "-b:a", "128k", "-f", "adts"])
        let source = try await probe(input)
        let preset = try XCTUnwrap(DeviceCatalog.byID["ipod-5"])
        let copy = try DevicePlanner.plan(source: XCTUnwrap(source.audioProbe), preset: preset, updated: false,
                                          quality: .balanced, custom: nil, smart: true, fileChanges: false)
        XCTAssertEqual(copy.operation, .remux)
        let remux = directory.appendingPathComponent("Remux.m4a")
        try await DeviceOutput.convert(input: input, output: remux, plan: copy, tags: source.tags, duration: source.duration,
                                       artwork: nil, optimizeTo: nil, control: ProcessControl()) { _ in }
        let remuxed = try await probe(remux)
        XCTAssertTrue(try XCTUnwrap(remuxed.audioProbe).matchesContainer(for: .aac))

        let wav = directory.appendingPathComponent("Source.wav")
        try await makeAudio(wav, encoding: ["-c:a", "pcm_s16le"])
        let lossless = try await probe(wav)
        let encode = try DevicePlanner.plan(source: XCTUnwrap(lossless.audioProbe), preset: preset, updated: false,
                                            quality: .storageSaver, custom: nil, smart: true, fileChanges: false)
        let encoded = directory.appendingPathComponent("AAC LC.m4a")
        try await DeviceOutput.convert(input: wav, output: encoded, plan: encode, tags: lossless.tags, duration: lossless.duration,
                                       artwork: nil, optimizeTo: nil, control: ProcessControl()) { _ in }
        let aac = try await probe(encoded)
        XCTAssertEqual(aac.audioProbe?.profile, "LC")
        XCTAssertEqual(aac.channels, 2)
    }

    func testOrdinaryModeStillEncodesAllFormatsAndEditsInPlace() async throws {
        let input = directory.appendingPathComponent("源.wav")
        try await makeAudio(input, encoding: ["-c:a", "pcm_s16le"])
        let source = try await probe(input)
        for format in OutputFormat.allCases {
            var settings = ConversionSettings()
            settings.format = format
            settings.bitrate = format.defaultBitrate
            let output = directory.appendingPathComponent(format.rawValue).appendingPathExtension(format.fileExtension)
            try await FFmpeg.convert(source, settings: settings, to: output) { _ in }
            let converted = try await probe(output)
            XCTAssertGreaterThan(converted.duration, 0)
            XCTAssertEqual(converted.channels, 2)
        }
        let mp3 = directory.appendingPathComponent("mp3.mp3")
        let changed = try await probe(mp3)
        changed.title = "Разметка・日本"
        changed.newCoverURL = try makePNG()
        try await FFmpeg.writeInPlace(changed)
        let edited = try await probe(mp3)
        XCTAssertEqual(edited.title, changed.title)
        XCTAssertEqual(edited.audioProbe?.hasArtwork, true)
    }

    func testInvalidAudioAndCancelledConversionLeaveNoOutput() async throws {
        let broken = directory.appendingPathComponent("повреждён.mp3")
        try Data("not an audio stream".utf8).write(to: broken)
        let source = Track(url: broken)
        do {
            try await FFmpeg.probe(source)
            XCTFail("Invalid input unexpectedly probed")
        } catch { XCTAssertNil(source.audioProbe) }
        let outcome = directory.appendingPathComponent("out.m4a")
        let plan = DeviceConversionPlan(operation: .encode,
                                        settings: .init(format: .aac, sampleRate: 44100, bitDepth: 0, bitrate: 96),
                                        dither: false, notices: [])
        do {
            try await DeviceOutput.convert(input: broken, output: outcome, plan: plan, tags: source.tags,
                                           duration: 0, artwork: nil, optimizeTo: nil, control: ProcessControl()) { _ in }
            XCTFail("Invalid input unexpectedly converted")
        } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: outcome.path)) }
        let control = ProcessControl()
        control.cancel()
        do {
            try await DeviceOutput.convert(input: broken, output: outcome, plan: plan, tags: source.tags,
                                           duration: 0, artwork: nil, optimizeTo: nil, control: control) { _ in }
            XCTFail("A cancelled conversion ran")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testArtworkAndRockboxExportAreBoundedAndNeverOverwrite() throws {
        let cover = try makePNG()
        let data = try ArtworkOptimizer.jpeg(from: cover, maxPixels: 300)
        try checkJPEG(data, size: 300)
        let root = directory.appendingPathComponent("Rockbox")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let tags = TrackTags(title: "青", artist: "Музыкант", album: "アルバム", extra: [:])
        let target = RockboxExport.albumFolder(in: root, tags: tags)
        try RockboxExport.prepareAlbum(target, under: root)
        try RockboxExport.writeArtwork(cover, in: target, size: 300)
        try RockboxExport.writeArtwork(cover, in: target, size: 200)
        let result = try Data(contentsOf: target.appendingPathComponent("cover.jpg"))
        try checkJPEG(result, size: 300)
        let external = root.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: external, withDestinationURL: directory)
        XCTAssertThrowsError(try RockboxExport.prepareAlbum(external.appendingPathComponent("Album"), under: root))
    }

    func testRockboxFLACExportWithSeparateCoverAndCollisionProtection() async throws {
        let input = directory.appendingPathComponent("Оригинал 日本語.wav")
        try await makeAudio(input, encoding: ["-c:a", "pcm_s16le"])
        let track = try await probe(input)
        let preset = try XCTUnwrap(DeviceCatalog.byID["rockbox-ipod-5"])
        let plan = try DevicePlanner.plan(source: XCTUnwrap(track.audioProbe), preset: preset, updated: false,
                                          quality: .lossless, custom: nil, smart: true, fileChanges: false)
        XCTAssertEqual(plan.settings.format, .flac)
        let base = ProcessInfo.processInfo.environment["TONICA_TEST_VOLUME"].map { URL(fileURLWithPath: $0) } ?? directory!
        let root = base.appendingPathComponent("Tonica export \(UUID())")
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let album = RockboxExport.albumFolder(in: root, tags: track.tags)
        try RockboxExport.prepareAlbum(album, under: root)
        try RockboxExport.prepareAlbum(album, under: root)
        let output = album.appendingPathComponent(RockboxExport.trackName(track.tags)).appendingPathExtension("flac")
        let staging = OutputWriter.temporaryURL(for: output)
        let cover = try makePNG()
        try await DeviceOutput.convert(input: input, output: staging, plan: plan, tags: track.tags, duration: track.duration,
                                       artwork: nil, optimizeTo: nil, control: ProcessControl()) { _ in }
        try OutputWriter.publish(staging, to: output, overwrite: false)
        try RockboxExport.writeArtwork(cover, in: album, size: 300)
        let exported = try await probe(output)
        XCTAssertEqual(exported.codec, "flac")
        XCTAssertEqual(exported.title, track.title)
        let sourceHash = try await audioHash(input)
        let convertedHash = try await audioHash(output)
        XCTAssertEqual(sourceHash, convertedHash)
        XCTAssertTrue(fm.fileExists(atPath: album.appendingPathComponent("cover.jpg").path))
        try Data("duplicate".utf8).write(to: staging)
        XCTAssertThrowsError(try OutputWriter.publish(staging, to: output, overwrite: false))
        let verifiedHash = try await audioHash(output)
        XCTAssertEqual(verifiedHash, convertedHash)
    }

    func testPublishProtectsOtherInputsAndAnExistingDestination() throws {
        let original = directory.appendingPathComponent("original.mp3")
        try Data("unchanged".utf8).write(to: original)
        let staging = directory.appendingPathComponent("staged.mp3")
        try Data("new".utf8).write(to: staging)
        var reserved = Set<String>()
        let next = OutputWriter.destination(in: directory, base: "original", ext: "mp3", overwrite: true,
                                            protectedPaths: [OutputWriter.pathKey(original)], reserved: &reserved)
        XCTAssertEqual(next.lastPathComponent, "original 2.mp3")
        XCTAssertThrowsError(try OutputWriter.publish(staging, to: original, overwrite: false))
        XCTAssertEqual(try Data(contentsOf: original), Data("unchanged".utf8))
        try OutputWriter.publish(staging, to: next, overwrite: false)
        XCTAssertEqual(try Data(contentsOf: next), Data("new".utf8))
    }

    func testMusicImportFingerprintAndAppleScriptCompilation() async throws {
        let first = directory.appendingPathComponent("Дубликат.mp3")
        let second = directory.appendingPathComponent("複製.mp3")
        try Data("same".utf8).write(to: first)
        try Data("same".utf8).write(to: second)
        XCTAssertEqual(try MusicImporter.fingerprint(first), try MusicImporter.fingerprint(second))
        try Data("other".utf8).write(to: second)
        XCTAssertNotEqual(try MusicImporter.fingerprint(first), try MusicImporter.fingerprint(second))

        let script = directory.appendingPathComponent("import.applescript")
        try MusicImporter.script.write(to: script, atomically: true, encoding: .utf8)
        let result = try await FFmpeg.run("/usr/bin/osacompile", ["-o", directory.appendingPathComponent("import.scpt").path, script.path], timeout: 20)
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    private func probe(_ url: URL) async throws -> Track {
        let track = Track(url: url)
        try await FFmpeg.probe(track)
        XCTAssertNotNil(track.audioProbe)
        return track
    }

    private func makeAudio(_ url: URL, rate: Int = 44100, channels: Int = 2, encoding: [String]) async throws {
        try await ff(["-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=\(rate):duration=0.65",
                      "-ac", String(channels), "-metadata", "title=Лунная ночь・月", "-metadata", "artist=宇多田 & Тест",
                      "-metadata", "album=Альбом 日本語", "-metadata", "track=3"] + encoding + [url.path])
    }

    private func audioHash(_ url: URL) async throws -> Data {
        try await ff(["-v", "error", "-i", url.path, "-map", "0:a", "-f", "hash", "-"])
    }

    @discardableResult
    private func ff(_ args: [String]) async throws -> Data {
        let path = try XCTUnwrap(FFmpeg.ffmpegPath, "Install FFmpeg and FFprobe before running the conversion suite")
        let result = try await FFmpeg.run(path, args, timeout: 15)
        guard result.status == 0 else { throw FFmpegError(message: result.stderr) }
        return result.stdout
    }

    private func makePNG() throws -> URL {
        let file = directory.appendingPathComponent("拡張子・обложка.png")
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 320, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
        let png = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(png, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(png))
        return file
    }

    private func checkJPEG(_ data: Data, size: Int) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, size)
        XCTAssertEqual(image.height, size / 2)
        XCTAssertTrue([CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo))
    }
}
