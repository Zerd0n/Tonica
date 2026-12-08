import Foundation
import XCTest
@testable import Tonica

final class DeviceTests: XCTestCase {
    let video = DeviceCatalog.byID["ipod-5"]!

    func testEveryCatalogEntryAndQualityHasValidSettings() throws {
        XCTAssertEqual(DeviceCatalog.applePresets.count, 30)
        XCTAssertEqual(DeviceCatalog.rockboxPresets.count, 14)
        XCTAssertEqual(Set(DeviceCatalog.all.map(\.id)).count, DeviceCatalog.all.count)
        XCTAssertEqual(DeviceFamily.allCases.map { family in DeviceCatalog.applePresets.filter { $0.family == family }.count },
                       [10, 2, 7, 4, 7])
        for preset in DeviceCatalog.all {
            XCTAssertTrue(preset.capacitiesGB.allSatisfy { $0 > 0 })
            XCTAssertTrue(preset.sources.allSatisfy { $0.url.scheme == "https" })
            XCTAssertFalse(preset.sources.isEmpty)
            for firmware in [false, true] {
                let formats = preset.formats(updated: firmware)
                XCTAssertEqual(formats.count, Set(formats.map(\.format)).count, preset.id)
                let limits = preset.limits(updated: firmware)
                for quality in preset.qualities(updated: firmware) {
                    let recommended = preset.recommendation(quality, updated: firmware)
                    XCTAssertTrue(limits.permits(recommended), "\(preset.id) / \(quality)")
                    if let published = formats.first(where: { $0.format == recommended.format })?.bitrate {
                        XCTAssertTrue(published.contains(recommended.bitrate))
                    }
                }
            }
        }
        XCTAssertEqual(video.recommendation(.lossless, updated: false),
                       .init(format: .alac, sampleRate: 44100, bitDepth: 16, bitrate: 0))
    }

    func testFirmwareAndRockboxUseSeparateFormats() throws {
        func formats(_ id: String, _ updated: Bool = false) throws -> Set<OutputFormat> {
            Set(try XCTUnwrap(DeviceCatalog.byID[id]).formats(updated: updated).map(\.format))
        }
        XCTAssertFalse(try formats("ipod-1").contains(.aac))
        XCTAssertTrue(try formats("ipod-2", true).contains(.aac))
        XCTAssertFalse(try formats("ipod-3").contains(.alac))
        XCTAssertTrue(try formats("ipod-3", true).contains(.alac))
        XCTAssertFalse(try formats("mini-1").contains(.alac))
        XCTAssertTrue(try formats("mini-1", true).contains(.alac))
        XCTAssertEqual(try formats("shuffle-1"), [.mp3, .aac, .wav])
        XCTAssertEqual(try formats("shuffle-2"), [.mp3, .aac, .wav, .aiff])
        XCTAssertTrue(try formats("shuffle-3").contains(.alac))
        XCTAssertTrue(try formats("shuffle-4").contains(.alac))
        XCTAssertFalse(try formats("touch-6").contains(.flac))
        XCTAssertTrue(try formats("touch-7").contains(.flac))
        XCTAssertFalse(try formats("ipod-5").contains(.flac))
        XCTAssertTrue(try formats("rockbox-ipod-5").contains(.flac))
        XCTAssertNil(DeviceCatalog.byID["rockbox-nano-3"])
        XCTAssertNil(DeviceCatalog.byID["rockbox-shuffle-4"])
    }

    func testSmartKeepsMP3EvenWhenLosslessSelected() throws {
        let source = probe(codec: "mp3", container: "mp3")
        let copied = try plan(source, quality: .lossless)
        XCTAssertEqual(copied.operation, .copy)
        XCTAssertEqual(copied.settings.format, .mp3)
        XCTAssertEqual(copied.notices, [.smartAvoidedLossless])

        let explicit = try plan(source, quality: .lossless, smart: false)
        XCTAssertEqual(explicit.operation, .encode)
        XCTAssertEqual(explicit.settings.format, .alac)
        XCTAssertTrue(explicit.notices.contains(.lossySource))
    }

    func testSmartRemuxesMetadataOrContainerAndRejectsUnsupportedAACProfile() throws {
        let edited = try plan(probe(codec: "mp3", container: "mp3"), fileChanges: true)
        XCTAssertEqual(edited.operation, .remux)
        let rawAAC = try plan(probe(codec: "aac", container: "aac", profile: "LC"))
        XCTAssertEqual(rawAAC.operation, .remux)
        XCTAssertEqual(rawAAC.settings.format, .aac)
        let he = try plan(probe(codec: "aac", container: "m4a", profile: "HE-AAC"))
        XCTAssertEqual(he.operation, .encode)
        XCTAssertEqual(he.settings.format, .aac)
        let nano = try XCTUnwrap(DeviceCatalog.byID["nano-7"])
        let supportedHE = try DevicePlanner.plan(source: probe(codec: "aac", container: "m4a", profile: "HE-AAC"),
                                                 preset: nano, updated: false, quality: .balanced,
                                                 custom: nil, smart: true, fileChanges: false)
        XCTAssertEqual(supportedHE.operation, .copy)
    }

    func testSmartPreservesResolutionDownmixesAndDithers() throws {
        let highRes = probe(codec: "flac", container: "flac", rate: 96000, depth: 24, channels: 6, lossless: true)
        let reduced = try plan(highRes, quality: .lossless)
        XCTAssertEqual(reduced.settings, .init(format: .alac, sampleRate: 44100, bitDepth: 16, bitrate: 0))
        XCTAssertTrue(reduced.dither)
        XCTAssertTrue(reduced.notices.contains(.reducedResolution))
        let mono = try plan(probe(codec: "flac", container: "flac", rate: 32000, depth: 16, channels: 1, lossless: true), quality: .lossless)
        XCTAssertEqual(mono.settings.sampleRate, 32000)
        XCTAssertEqual(mono.settings.channels, 1)
        XCTAssertFalse(mono.dither)
        XCTAssertThrowsError(try plan(probe(codec: "mp3", container: "mp3", rate: 8000)))
        XCTAssertThrowsError(try plan(highRes, quality: .custom,
                                      custom: .init(format: .flac, sampleRate: 44100, bitDepth: 16, bitrate: 0)))
    }

    func testArgumentsAndStorageUseActualPlan() throws {
        let recipe = DeviceAudioSettings(format: .alac, sampleRate: 44100, bitDepth: 16, bitrate: 0)
        let arguments = FFmpeg.audioArguments(recipe, device: true, dither: true)
        XCTAssertTrue(arguments.contains("alac"))
        XCTAssertTrue(arguments.contains("s16p"))
        XCTAssertTrue(arguments.contains("44100"))
        XCTAssertTrue(arguments.contains { $0.contains("dither_method=triangular") })
        XCTAssertFalse(arguments.contains("-b:a"))
        let aac = DeviceAudioSettings(format: .aac, sampleRate: 44100, bitDepth: 0, bitrate: 192)
        XCTAssertTrue(FFmpeg.audioArguments(aac, device: true).contains("aac_low"))

        let lossy = probe(codec: "mp3", container: "mp3")
        let lossless = probe(codec: "flac", container: "flac", depth: 24, lossless: true)
        let estimate = StorageEstimate(items: [(lossy, try plan(lossy), 0),
                                               (lossless, try plan(lossless, quality: .lossless), 0),
                                               (nil, nil, 0)], capacityGB: 0.001)
        XCTAssertEqual(estimate.count, 3)
        XCTAssertEqual(estimate.unknownCount, 1)
        XCTAssertEqual(estimate.sourceBytes, 480_000)
        XCTAssertEqual(estimate.outputBytes, 240_000 + 44100 * 16 * 2 * 10 / 8 * 0.62, accuracy: 1)
        XCTAssertTrue(estimate.includesCompressedLossless)
        XCTAssertEqual(estimate.freeBytes, 0)
        XCTAssertGreaterThan(try XCTUnwrap(estimate.percentUsed), 100)
    }

    func testRockboxNamesKeepUnicodeAndNeutralizeTraversal() {
        let tags = TrackTags(title: "花 / Ночь", artist: "CON", album: "../旧譜", extra: ["track": "3/12", "disc": "2/2"])
        let folder = RockboxExport.albumFolder(in: URL(fileURLWithPath: "/media"), tags: tags)
        XCTAssertEqual(folder.path, "/media/_CON/_旧譜")
        XCTAssertEqual(RockboxExport.trackName(tags), "2-03 花 _ Ночь")
        XCTAssertEqual(RockboxExport.safeComponent("...", fallback: "Untitled"), "Untitled")
        XCTAssertLessThanOrEqual(RockboxExport.safeComponent(String(repeating: "曲", count: 100), fallback: "Untitled").utf8.count, 160)
    }

    @MainActor
    func testLastDeviceAndFavoritesPersist() throws {
        let suite = "TonicaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DeviceSession(defaults: defaults)
        first.select(video)
        first.isEnabled = true
        first.toggleFavorite(video.id)
        let restored = DeviceSession(defaults: defaults)
        XCTAssertEqual(restored.activePreset?.id, video.id)
        XCTAssertEqual(restored.favorites, [video.id])
        XCTAssertEqual(restored.capacityGB, 30)
    }

    private func plan(_ source: AudioProbe, quality: DeviceQuality = .balanced, custom: DeviceAudioSettings? = nil,
                      smart: Bool = true, fileChanges: Bool = false) throws -> DeviceConversionPlan {
        try DevicePlanner.plan(source: source, preset: video, updated: false, quality: quality,
                               custom: custom, smart: smart, fileChanges: fileChanges)
    }

    private func probe(codec: String, container: String, profile: String = "", rate: Int = 44100,
                       depth: Int = 0, channels: Int = 2, lossless: Bool = false) -> AudioProbe {
        AudioProbe(codec: codec, profile: profile, containers: [container], sampleRate: rate, bitDepth: depth,
                   channels: channels, bitrate: 192000, duration: 10, fileSize: 240_000, isLossless: lossless,
                   hasMetadata: true, hasArtwork: false, audioOnly: true, fileExtension: container)
    }
}
