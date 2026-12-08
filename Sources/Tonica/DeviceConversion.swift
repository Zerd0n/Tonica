import Foundation

struct AudioProbe {
    let codec: String
    let profile: String
    let containers: Set<String>
    let sampleRate: Int
    let bitDepth: Int
    let channels: Int
    let bitrate: Int
    let duration: Double
    let fileSize: Int64
    let isLossless: Bool
    let hasMetadata: Bool
    let hasArtwork: Bool
    let audioOnly: Bool
    let fileExtension: String

    var format: OutputFormat? {
        switch codec {
        case "mp3": .mp3
        case "aac" where AACProfile(rawValue: profile) != nil: .aac
        case "alac": .alac
        case "flac": .flac
        case "vorbis": .ogg
        case "pcm_s16le", "pcm_s24le": .wav
        case "pcm_s16be", "pcm_s24be": .aiff
        default: nil
        }
    }

    func matchesContainer(for format: OutputFormat) -> Bool {
        let demuxer: String
        switch format {
        case .aac, .alac: demuxer = "m4a"
        case .ogg, .opus: demuxer = "ogg"
        default: demuxer = format.rawValue
        }
        // FFprobe reports a common MOV/MP4 family string. Require the device's output
        // extension as well so a video or audiobook container will be remuxed.
        return containers.contains(demuxer) && fileExtension == format.fileExtension
    }
}

enum AudioOperation: Equatable {
    case copy, remux, encode
}

enum ConversionNotice: Hashable, CaseIterable {
    case lossySource, smartAvoidedLossless, reducedResolution

    var text: String {
        switch self {
        case .lossySource:
            tr("Перекодирование исходника с потерями не улучшит качество.", "Re-encoding a lossy source cannot improve its quality.")
        case .smartAvoidedLossless:
            tr("Умный режим сохраняет сжатие с потерями для такого исходника.", "Smart Conversion keeps lossy sources in a lossy format.")
        case .reducedResolution:
            tr("Для этого профиля снижается частота, разрядность или число каналов.", "This profile reduces sample rate, bit depth, or channel count.")
        }
    }
}

struct DeviceConversionPlan {
    let operation: AudioOperation
    let settings: DeviceAudioSettings
    let dither: Bool
    let notices: Set<ConversionNotice>
}

enum DevicePlanner {
    static func plan(source: AudioProbe, preset: DevicePreset, updated: Bool, quality: DeviceQuality,
                     custom: DeviceAudioSettings?, smart: Bool, fileChanges: Bool) throws -> DeviceConversionPlan {
        let limits = preset.limits(updated: updated)
        let requested = quality == .custom ? custom ?? preset.recommendation(.custom, updated: updated)
            : preset.recommendation(quality, updated: updated)
        guard limits.permits(requested) else {
            throw FFmpegError(message: tr("Параметры выходного файла несовместимы с профилем.",
                                         "The output settings are incompatible with this preset."))
        }

        var target = requested
        var notices: Set<ConversionNotice> = []
        if smart && !source.isLossless && requested.format.isLossless {
            target = preset.recommendation(.balanced, updated: updated)
            target.sampleRate = requested.sampleRate
            target.channels = requested.channels
            notices.insert(.smartAvoidedLossless)
        }

        if let sourceFormat = source.format, limits.formats.contains(sourceFormat),
           limits.sampleRates(for: sourceFormat).contains(source.sampleRate),
           (1...min(2, target.channels)).contains(source.channels),
           canKeep(source, format: sourceFormat, target: target, preset: preset, updated: updated,
                   quality: quality, smart: smart) {
            let operation: AudioOperation = !fileChanges && source.audioOnly && source.matchesContainer(for: sourceFormat)
                ? .copy : .remux
            return DeviceConversionPlan(operation: operation,
                                        settings: .init(format: sourceFormat, sampleRate: source.sampleRate,
                                                        bitDepth: sourceFormat.isLossless ? source.bitDepth : 0,
                                                        bitrate: source.bitrate / 1000, channels: source.channels),
                                        dither: false, notices: notices)
        }

        guard let rate = limits.sampleRates(for: target.format).last(where: {
            $0 <= min(source.sampleRate, target.sampleRate)
        }), source.channels > 0 else {
            throw FFmpegError(message: tr("Профиль не поддерживает частоту исходника без её повышения.",
                                         "This preset cannot use the source sample rate without upsampling."))
        }
        target.sampleRate = rate
        target.channels = min(target.channels, source.channels)
        if target.format.isLossless, source.isLossless, source.bitDepth > 0 {
            if let depth = limits.depths(for: target.format).last(where: { $0 <= min(source.bitDepth, target.bitDepth) }) {
                target.bitDepth = depth
            } else {
                // PCM encoders require a minimum word size. Low-bit PCM can be
                // preserved when already compatible, but the preset cannot encode it.
                throw FFmpegError(message: tr("Разрядность исходника ниже минимальной для этого формата.",
                                             "The source bit depth is below this format’s minimum encoding depth."))
            }
        }
        let dither = target.format.isLossless && source.isLossless && source.bitDepth > target.bitDepth
        if !source.isLossless {
            notices.insert(.lossySource)
            if !target.format.isLossless, source.bitrate > 0 {
                target.bitrate = limits.bitrates(for: target.format).last { $0 <= min(target.bitrate, source.bitrate / 1000) }
                    ?? limits.bitrates(for: target.format).first ?? target.bitrate
            }
        }
        if rate < source.sampleRate || dither || target.channels < source.channels { notices.insert(.reducedResolution) }
        return DeviceConversionPlan(operation: .encode, settings: target, dither: dither, notices: notices)
    }

    private static func canKeep(_ source: AudioProbe, format: OutputFormat, target: DeviceAudioSettings,
                                preset: DevicePreset, updated: Bool, quality: DeviceQuality, smart: Bool) -> Bool {
        guard source.sampleRate <= target.sampleRate else { return false }
        let exactFormat = !smart || quality == .custom || (quality == .lossless && target.format.isLossless)
        if exactFormat && format != target.format { return false }
        if format == .aac {
            guard let profile = AACProfile(rawValue: source.profile), preset.accepts(profile) else { return false }
            if profile != .lc && (!smart || quality == .custom) { return false }
        }
        if format.isLossless {
            return target.format.isLossless && source.bitDepth <= target.bitDepth
                && preset.limits(updated: updated).depths(for: format).contains(source.bitDepth)
        }
        // Unknown/aggregate rates aren't sufficient evidence for passthrough.
        guard source.bitrate > 0 else { return false }
        if let range = preset.formats(updated: updated).first(where: { $0.format == format })?.bitrate,
           !range.contains((source.bitrate + 500) / 1000) { return false }
        if quality == .storageSaver { return source.bitrate <= target.bitrate * 1000 + 1000 }
        if quality == .custom || !smart { return abs(source.bitrate - target.bitrate * 1000) <= 1000 }
        return true
    }
}

struct StorageEstimate {
    let count: Int
    let sourceBytes: Double
    let outputBytes: Double
    let capacityBytes: Double
    let unknownCount: Int
    let includesCompressedLossless: Bool

    var percentUsed: Double? { capacityBytes > 0 ? 100 * (outputBytes / capacityBytes) : nil }
    var freeBytes: Double { max(0, capacityBytes - outputBytes) }
    var savedBytes: Double { sourceBytes - outputBytes }

    init(items: [(AudioProbe?, DeviceConversionPlan?, Int64)], capacityGB: Double) {
        count = items.count
        sourceBytes = items.reduce(0) { $0 + Double($1.0?.fileSize ?? 0) }
        let capacity = capacityGB * 1_000_000_000
        capacityBytes = capacity.isFinite && capacity > 0 ? capacity : 0
        unknownCount = items.filter { source, plan, _ in
            guard let source, let plan else { return true }
            return plan.operation != .copy && source.duration <= 0
        }.count
        includesCompressedLossless = items.contains { _, plan, _ in
            guard let plan, plan.operation == .encode else { return false }
            return [.alac, .flac].contains(plan.settings.format)
        }
        outputBytes = items.reduce(0) { total, item in
            guard let source = item.0, let plan = item.1 else { return total }
            if plan.operation == .copy { return total + Double(source.fileSize) }
            guard source.duration > 0 else { return total }
            let target = plan.settings
            let bytes: Double
            if plan.operation == .remux {
                bytes = source.bitrate > 0 ? Double(source.bitrate) * source.duration / 8 : Double(source.fileSize)
            } else if target.format.isLossless {
                let compression = [.flac, .alac].contains(target.format) ? 0.62 : 1
                bytes = Double(target.sampleRate * target.bitDepth * target.channels) * source.duration / 8 * compression
            } else {
                bytes = Double(target.bitrate) * source.duration * 125
            }
            return total + bytes + Double(item.2)
        }
    }
}
