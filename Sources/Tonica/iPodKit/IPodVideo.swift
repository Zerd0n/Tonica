import AppKit
import Foundation

struct IPodVideoProfile: Equatable {
    let width: Int
    let height: Int
    let videoKbps: Int
    let framesPerSecond = 30
    let audioKbps = 128
    let audioRate = 44100

    static func forPreset(_ id: String) -> Self? {
        switch id {
        case "ipod-5": .init(width: 320, height: 240, videoKbps: 1100)
        case "ipod-5.5": .init(width: 640, height: 480, videoKbps: 1800)
        default: nil
        }
    }

    var description: String {
        "MPEG-4 SP L5 · \(width)×\(height) · \(framesPerSecond) fps · \(videoKbps) kb/s · AAC-LC \(audioKbps) kb/s"
    }

    var filter: String {
        "scale=w=\(width):h=\(height):force_original_aspect_ratio=decrease:force_divisible_by=2:reset_sar=1"
            + ",pad=\(width):\(height):(ow-iw)/2:(oh-ih)/2,setsar=1,fps=\(framesPerSecond)"
    }
}

enum IPodVideoService {
    static func prepare(_ item: TransferInput, profile: IPodVideoProfile, options: TransferOptions, work: URL,
                        control: ProcessControl) async throws -> (PreparedTrack, Int64) {
        guard let ffmpeg = FFmpeg.ffmpegPath, let ffprobe = FFmpeg.ffprobePath else {
            throw IPodError(tr("Требуются FFmpeg и FFprobe.", "FFmpeg and FFprobe are required."))
        }
        let source = try await inspect(ffprobe, item.url, control)
        let streams = source["streams"] as? [[String: Any]] ?? []
        let format = source["format"] as? [String: Any] ?? [:]
        guard let video = streams.first(where: { stream in
            stream["codec_type"] as? String == "video"
                && (stream["disposition"] as? [String: Int])?["attached_pic"] != 1
        }), let index = video["index"] as? Int, let duration = Double(format["duration"] as? String ?? ""),
              duration.isFinite, duration > 0, duration < Double(Int32.max) / 1000 else {
            throw IPodError(tr("Не удалось определить видеодорожку или длительность.", "Could not identify a video stream or duration."))
        }
        let sourceTags = (format["tags"] as? [String: String] ?? [:]).reduce(into: [String: String]()) {
            $0[$1.key.lowercased()] = $1.value
        }
        let tags = item.tags ?? TrackTags(title: sourceTags["title"] ?? item.url.deletingPathExtension().lastPathComponent,
                                  artist: sourceTags["artist"] ?? "", album: sourceTags["album"] ?? "", extra: sourceTags)
        let estimate = Int64(duration * Double(profile.videoKbps + profile.audioKbps) * 125 * 1.15)
        let destination = work.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4v")
        var cover = options.artwork && !item.removeCover ? item.cover : nil
        if !options.dryRun {
            var args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-xerror", "-y",
                        "-protocol_whitelist", "file,pipe", "-i", item.url.path]
            if let subtitle = options.subtitle {
                let concat = try VideoSubtitles.prepare(subtitle, at: work, profile: profile, control: control)
                args += ["-f", "concat", "-safe", "1", "-i", concat.path, "-filter_complex",
                         "[0:\(index)]\(profile.filter)[picture];[picture][1:v]overlay=eof_action=pass[v]",
                         "-map", "[v]"]
            } else {
                args += ["-map", "0:\(index)", "-vf", profile.filter]
            }
            args += ["-map", "0:a:0?", "-map_metadata", "-1", "-map_chapters", "-1", "-sn", "-dn",
                     "-c:v", "mpeg4", "-profile:v", "0", "-level:v", "5", "-pix_fmt", "yuv420p", "-bf", "0",
                     "-b:v", "\(profile.videoKbps)k", "-maxrate", "\(profile.videoKbps + 240)k", "-bufsize", "2048k",
                     "-c:a", "aac", "-profile:a", "aac_low", "-b:a", "\(profile.audioKbps)k",
                     "-ar", "\(profile.audioRate)", "-ac", "2", "-threads", "4", "-movflags", "+faststart",
                     "-f", "ipod", destination.path]
            let result = try await FFmpeg.run(ffmpeg, args, timeout: 21_600, control: control)
            try control.check()
            guard result.status == 0 else { throw FFmpegError(message: FFmpeg.lastErrorLine(result.stderr)) }
            let check = try await inspect(ffprobe, destination, control)
            guard let video = (check["streams"] as? [[String: Any]])?.first(where: { $0["codec_type"] as? String == "video" }),
                  video["codec_name"] as? String == "mpeg4", video["profile"] as? String == "Simple Profile",
                  video["width"] as? Int == profile.width, video["height"] as? Int == profile.height,
                  video["pix_fmt"] as? String == "yuv420p" else { throw IPodDatabaseService.invalid }
            if options.artwork && !item.removeCover && cover == nil {
                let thumb = work.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
                let second = min(max(0, options.frameTime), max(0, duration - 0.2))
                let result = try await FFmpeg.run(ffmpeg, ["-v", "error", "-nostdin", "-y", "-protocol_whitelist", "file,pipe",
                    "-ss", String(second), "-i", destination.path, "-frames:v", "1", "-threads", "1", thumb.path],
                    timeout: 45, control: control)
                try control.check()
                if result.status == 0 && DeviceFiles.isFile(thumb) { cover = thumb }
            }
        }
        return (.init(source: destination, cover: cover, input: item.url, tags: MediaCompatibilityService.databaseTags(tags),
                      format: "MPEG-4 video", category: options.category, milliseconds: Int(duration * 1000),
                      bitrate: profile.videoKbps + profile.audioKbps, sampleRate: profile.audioRate, chapters: []), estimate)
    }

    static func inspect(_ probe: String, _ url: URL, _ control: ProcessControl) async throws -> [String: Any] {
        let result = try await FFmpeg.run(probe, ["-v", "error", "-protocol_whitelist", "file,pipe",
            "-of", "json", "-show_format", "-show_streams", url.path], timeout: 45, control: control)
        try control.check()
        guard result.status == 0,
              let info = try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw IPodDatabaseService.invalid
        }
        return info
    }
}

enum VideoSubtitles {
    struct Cue {
        let start: Double
        let end: Double
        let text: String
    }

    static func cues(_ text: String) throws -> [Cue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        func timestamp(_ str: String) -> Double? {
            let time = str.trimmingCharacters(in: .whitespaces).split(separator: ":")
            guard time.count == 3, let hours = Int(time[0]), let mins = Int(time[1]),
                  let seconds = Double(time[2].replacingOccurrences(of: ",", with: ".")),
                  (0...23).contains(hours), (0...59).contains(mins), (0..<60).contains(seconds) else { return nil }
            return Double(hours * 3600 + mins * 60) + seconds
        }
        let cues: [Cue] = normalized.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true)
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let times = lines[index].components(separatedBy: "-->")
            guard times.count == 2, let start = timestamp(times[0]), let end = timestamp(times[1]), end > start else { return nil }
            let text = lines.dropFirst(index + 1).joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]{1,120}>", with: "", options: .regularExpression)
            return text.isEmpty ? nil : .init(start: start, end: end, text: String(text.prefix(800)))
        }
        guard !cues.isEmpty, cues.count <= 8_000 else {
            throw IPodError(tr("Выберите корректный файл субтитров SRT в UTF-8.", "Choose a valid UTF-8 SRT subtitle file."))
        }
        return cues
    }

    static func prepare(_ subtitle: URL, at work: URL, profile: IPodVideoProfile, control: ProcessControl) throws -> URL {
        guard subtitle.isFileURL, try DeviceFiles.size(subtitle) <= 4 * 1024 * 1024,
              let text = try? String(contentsOf: subtitle, encoding: .utf8) else { throw IPodDatabaseService.invalid }
        let cues = try cues(text)
        let boundaries = Array(Set([0] + cues.flatMap { [$0.start, $0.end] })).sorted()
        let folder = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try DeviceFiles.manager.createDirectory(at: folder, withIntermediateDirectories: false)
        var lines = ["ffconcat version 1.0"]
        var frames: [String: String] = [:]
        func frame(_ text: String) throws -> String {
            if let name = frames[text] { return name }
            let name = "\(frames.count).png"
            try draw(text, width: profile.width, height: profile.height)
                .write(to: folder.appendingPathComponent(name))
            frames[text] = name
            return name
        }
        let ordered = cues.sorted { $0.start < $1.start }
        var active: [Cue] = []
        var cursor = 0
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            try control.check()
            active.removeAll { $0.end <= start }
            while cursor < ordered.count && ordered[cursor].start <= start {
                if ordered[cursor].end > start { active.append(ordered[cursor]) }
                cursor += 1
            }
            let text = active.map(\.text).joined(separator: "\n")
            lines += ["file \(try frame(text))", "duration \(String(format: "%.3f", end - start))"]
        }
        lines.append("file \(try frame(""))")
        let concat = folder.appendingPathComponent("captions.ffconcat")
        try (lines.joined(separator: "\n") + "\n").write(to: concat, atomically: true, encoding: .utf8)
        return concat
    }

    private static func draw(_ text: String, width: Int, height: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw POSIXError(.ENOMEM)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        graphics.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
        if !text.isEmpty {
            let margin = CGFloat(width) * 0.065
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: CGFloat(height) * 0.071, weight: .semibold),
                .paragraphStyle: style, .foregroundColor: NSColor.white, .strokeColor: NSColor.black, .strokeWidth: -3])
            let available = CGFloat(width) - margin * 2
            let bounds = string.boundingRect(with: NSSize(width: available, height: CGFloat(height) / 2),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading])
            string.draw(with: CGRect(x: margin, y: margin, width: available, height: ceil(bounds.height)),
                        options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw POSIXError(.EIO) }
        return data
    }
}
