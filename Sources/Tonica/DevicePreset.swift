import Foundation

enum DeviceFamily: String, CaseIterable, Identifiable {
    case classic, mini, nano, shuffle, touch
    var id: Self { self }

    var name: String {
        switch self {
        case .classic: "iPod / Classic"
        case .mini: "iPod mini"
        case .nano: "iPod nano"
        case .shuffle: "iPod shuffle"
        case .touch: "iPod touch"
        }
    }
}

enum DeviceFirmware: String, CaseIterable, Identifiable {
    case apple, rockbox
    var id: Self { self }
    var name: String { self == .apple ? tr("Прошивка Apple", "Apple firmware") : "Rockbox" }
}

enum DeviceQuality: String, CaseIterable, Identifiable {
    case maximum, lossless, balanced, storageSaver, custom
    var id: Self { self }

    var name: String {
        switch self {
        case .maximum: tr("Максимальное качество", "Maximum Quality")
        case .lossless: tr("Без потерь", "Lossless")
        case .balanced: tr("Баланс", "Balanced")
        case .storageSaver: tr("Экономия памяти", "Storage Saver")
        case .custom: tr("Вручную", "Custom")
        }
    }
}

enum ArtworkSupport {
    case none, monochrome, color
    var displayName: String {
        switch self {
        case .none: tr("Без обложек на экране", "No on-device artwork")
        case .monochrome: tr("Монохромный экран", "Monochrome display")
        case .color: tr("Цветные обложки", "Color artwork")
        }
    }
}

struct DeviceSource {
    let title: String
    let url: URL

    init(_ title: String, _ link: String) {
        self.title = title
        self.url = URL(string: link)!
    }
}

struct DeviceAudioSettings: Equatable {
    var format: OutputFormat
    var sampleRate: Int
    var bitDepth: Int
    var bitrate: Int
    var channels = 2
}

enum AACProfile: String {
    case lc = "LC"
    case he = "HE-AAC"
    case heV2 = "HE-AACv2"

    var title: String {
        switch self {
        case .lc: "AAC-LC"
        case .he: "HE-AAC"
        case .heV2: "HE-AAC v2"
        }
    }
}

/// Published audio-format evidence. A missing bitrate range means Apple or Rockbox did
/// not publish a range used by this catalog.
struct DocumentedAudio {
    let format: OutputFormat
    var bitrate: ClosedRange<Int>? = nil
    var container: String { format.fileExtension.uppercased() }
}

/// Tonica's output policy. These are conservative encoding settings, not measured decoder limits.
struct DeviceEncodingLimits {
    let formats: [OutputFormat]
    var cdOnly = false
    var allow24Bit = false

    func sampleRates(for format: OutputFormat) -> [Int] {
        switch format {
        case .mp3, .aac: [32000, 44100] + (cdOnly ? [] : [48000])
        case .alac, .wav, .aiff, .flac, .ogg, .opus:
            [32000, 44100] + (cdOnly ? [] : [48000])
        }
    }

    func depths(for format: OutputFormat) -> [Int] {
        format.isLossless ? (allow24Bit ? [16, 24] : [16]) : [0]
    }

    func bitrates(for format: OutputFormat) -> [Int] {
        switch format {
        case .mp3, .aac: [64, 96, 128, 160, 192, 224, 256, 320]
        case .ogg: [96, 128, 160, 192]
        default: [0]
        }
    }

    func permits(_ settings: DeviceAudioSettings) -> Bool {
        formats.contains(settings.format)
            && sampleRates(for: settings.format).contains(settings.sampleRate)
            && depths(for: settings.format).contains(settings.bitDepth)
            && bitrates(for: settings.format).contains(settings.bitrate)
            && (1...2).contains(settings.channels)
    }
}

struct FirmwareOption: Identifiable {
    let id: String
    let name: String
    let adds: DocumentedAudio
}

struct DevicePreset: Identifiable {
    let id: String
    let name: String
    let family: DeviceFamily
    let year: Int
    let firmware: DeviceFirmware
    let capacitiesGB: [Double]
    let audio: [DocumentedAudio]
    let artwork: ArtworkSupport
    let artworkPixels: Int?
    let sources: [DeviceSource]
    var firmwareOption: FirmwareOption?
    var cdOnly = false
    var allow24Bit = false
    var compact = false
    var extraAACProfiles: [AACProfile] = []

    var compatibilityNote: String? {
        if firmware == .rockbox {
            return tr("Экспортируйте музыку в обычную папку, доступную Rockbox. Отображение обложек зависит от темы.",
                      "Export music to a regular folder accessible to Rockbox. Artwork display depends on the theme.")
        }
        if ["ipod-1", "ipod-2"].contains(id) {
            return tr("Для синхронизации этой модели нужен Mac с поддержкой FireWire.",
                      "Syncing this model requires a Mac with FireWire support.")
        }
        if id == "touch-7" {
            return tr("Apple указывает воспроизведение FLAC. Для импорта через Tonica в «Музыку» выберите ALAC.",
                      "Apple lists FLAC playback. Choose ALAC for Tonica’s Music import.")
        }
        if artwork == .monochrome {
            return tr("Оригинальная прошивка этой модели не показывает обложки.",
                      "This model’s Apple firmware does not display album artwork.")
        }
        return nil
    }

    func accepts(_ profile: AACProfile) -> Bool { profile == .lc || extraAACProfiles.contains(profile) }

    func formats(updated: Bool) -> [DocumentedAudio] {
        audio + (updated ? firmwareOption.map { [$0.adds] } ?? [] : [])
    }

    func limits(updated: Bool) -> DeviceEncodingLimits {
        DeviceEncodingLimits(formats: formats(updated: updated).map(\.format),
                             cdOnly: cdOnly, allow24Bit: allow24Bit)
    }

    func qualities(updated: Bool) -> [DeviceQuality] {
        DeviceQuality.allCases.filter { $0 != .lossless || formats(updated: updated).contains { $0.format.isLossless } }
    }

    func recommendation(_ quality: DeviceQuality, updated: Bool) -> DeviceAudioSettings {
        let formats = formats(updated: updated).map(\.format)
        let lossy = formats.contains(.aac) ? OutputFormat.aac : .mp3
        let lossless = [OutputFormat.flac, .alac, .wav, .aiff].first { formats.contains($0) }
        let format = (quality == .lossless || quality == .maximum) ? lossless ?? lossy : lossy
        let bitrate: Int
        switch quality {
        case .maximum, .lossless: bitrate = 320
        case .balanced, .custom: bitrate = compact ? 128 : 192
        case .storageSaver: bitrate = lossy == .aac ? 96 : 128
        }
        let rate = quality == .maximum && !cdOnly ? 48000 : 44100
        return DeviceAudioSettings(format: format, sampleRate: rate,
                                   bitDepth: format.isLossless ? (allow24Bit && quality == .maximum ? 24 : 16) : 0,
                                   bitrate: format.isLossless ? 0 : bitrate)
    }
}
