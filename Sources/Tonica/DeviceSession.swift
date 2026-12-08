import Foundation
import Observation

@MainActor
@Observable
final class DeviceSession {
    private let defaults: UserDefaults
    var presetID: String? {
        didSet { defaults.set(presetID, forKey: "devicePresetID") }
    }
    var favorites: Set<String> {
        didSet { defaults.set(favorites.sorted(), forKey: "deviceFavorites") }
    }
    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: "deviceMode") }
    }

    var quality: DeviceQuality = .balanced
    var updatedFirmware = false
    var smart = true
    var optimizeArtwork = true
    var exportAlbumCover = false
    var custom: DeviceAudioSettings?
    var capacityGB = 0.0

    var preset: DevicePreset? { presetID.flatMap { DeviceCatalog.byID[$0] } }
    var activePreset: DevicePreset? { isEnabled ? preset : nil }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedPreset = defaults.string(forKey: "devicePresetID").flatMap { DeviceCatalog.byID[$0]?.id }
        presetID = savedPreset
        favorites = Set(defaults.stringArray(forKey: "deviceFavorites") ?? [])
        isEnabled = defaults.bool(forKey: "deviceMode") && savedPreset != nil
        capacityGB = preset?.capacitiesGB.first ?? 0
    }

    func select(_ preset: DevicePreset) {
        guard presetID != preset.id else { return }
        presetID = preset.id
        reset()
        capacityGB = preset.capacitiesGB.first ?? 0
    }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
    }

    func reset() {
        quality = .balanced
        updatedFirmware = false
        smart = true
        optimizeArtwork = true
        exportAlbumCover = false
        custom = nil
    }

    func setUpdatedFirmware(_ value: Bool) {
        updatedFirmware = value
        custom = nil
    }

    func setCustomFormat(_ format: OutputFormat) {
        guard let preset else { return }
        let limits = preset.limits(updated: updatedFirmware)
        let current = custom ?? preset.recommendation(.custom, updated: updatedFirmware)
        guard limits.formats.contains(format) else { return }
        let depth = limits.depths(for: format)
        let rates = limits.sampleRates(for: format)
        let bitrates = limits.bitrates(for: format)
        custom = .init(format: format, sampleRate: rates.contains(current.sampleRate) ? current.sampleRate : 44100,
                       bitDepth: depth.contains(current.bitDepth) ? current.bitDepth : depth[0],
                       bitrate: bitrates.contains(current.bitrate) ? current.bitrate : (bitrates.contains(192) ? 192 : bitrates[0]),
                       channels: current.channels)
    }

    var settingsDescription: String {
        guard let preset else { return "" }
        let config = quality == .custom ? custom ?? preset.recommendation(.custom, updated: updatedFirmware)
            : preset.recommendation(quality, updated: updatedFirmware)
        let detail = config.format.isLossless ? "\(config.bitDepth) \(tr("бит", "bit"))"
            : "\(config.bitrate) \(tr("кбит/с", "kbps"))"
        let channels = config.channels == 1 ? tr("моно", "mono") : tr("стерео", "stereo")
        return "\(config.format.title) · \((Double(config.sampleRate) / 1000).formatted()) \(tr("кГц", "kHz")) · \(detail) · \(channels)"
    }

    func plan(_ track: Track, preset: DevicePreset, keepCover: Bool) throws -> PlannedDeviceTrack {
        guard let source = track.audioProbe else {
            throw FFmpegError(message: tr("Сначала завершите анализ файла.", "Wait for the file analysis to finish."))
        }
        let artwork = track.removeCover ? nil : track.newCoverURL ?? (keepCover ? track.embeddedCoverURL : nil)
        let dropCover = optimizeArtwork && preset.artworkPixels == nil
        let embed = dropCover ? nil : artwork
        let optimizeTo = optimizeArtwork ? preset.artworkPixels : nil
        let fileChanges = track.tags != track.originalTags || track.hasPendingCoverChange
            || (source.hasArtwork && (!keepCover || dropCover))
            || (embed != nil && optimizeTo != nil)
        let plan = try DevicePlanner.plan(source: source, preset: preset, updated: updatedFirmware, quality: quality,
                                         custom: custom, smart: smart, fileChanges: fileChanges)
        let hasEmbeddedDestination = plan.settings.format.supportsCover && embed != nil
        let hasSidecar = preset.firmware == .rockbox && exportAlbumCover && artwork != nil && preset.artworkPixels != nil
        let originalArtworkBytes = artwork.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
        let estimatedArtwork = Int64(optimizeTo == nil ? originalArtworkBytes : min(originalArtworkBytes, 75_000))
        return .init(audio: plan, artwork: embed, optimizeTo: optimizeTo,
                     sidecarArtwork: hasSidecar ? artwork : nil,
                     estimatedArtworkBytes: (hasEmbeddedDestination ? estimatedArtwork : 0))
    }
}

struct PlannedDeviceTrack {
    let audio: DeviceConversionPlan
    let artwork: URL?
    let optimizeTo: Int?
    let sidecarArtwork: URL?
    let estimatedArtworkBytes: Int64
}
