import AppKit
import Foundation

struct ProcessResult {
    let status: Int32
    let stdout: Data
    let stderr: String
}

struct FFmpegError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct FFmpegExecutionError: LocalizedError {
    let stderr: String
    var errorDescription: String? { FFmpeg.lastErrorLine(stderr) }

    var isEncoderInitializationFailure: Bool {
        stderr.contains("AudioToolbox init error") || stderr.localizedCaseInsensitiveContains("error while opening encoder")
    }
}

final class ProcessRegistry: @unchecked Sendable {
    static let shared = ProcessRegistry()
    private var processes: [ObjectIdentifier: Process] = [:]
    private let lock = NSLock()

    func add(_ p: Process) { lock.lock(); processes[ObjectIdentifier(p)] = p; lock.unlock() }
    func remove(_ p: Process) { lock.lock(); processes[ObjectIdentifier(p)] = nil; lock.unlock() }
    func terminateAll() {
        lock.lock(); let all = Array(processes.values); lock.unlock()
        all.forEach { if $0.isRunning { $0.terminate() } }
    }
}

enum FFmpeg {
    static var ffmpegPath: String? = locate("ffmpeg")
    static var ffprobePath: String? = locate("ffprobe")
    static var isAvailable: Bool { ffmpegPath != nil && ffprobePath != nil }

    private static let encoderCache = EncoderCache()

    static func relocate() {
        ffmpegPath = locate("ffmpeg")
        ffprobePath = locate("ffprobe")
        Task { await encoderCache.reset() }
    }

    static func locate(_ name: String) -> String? {
        var dirs: [String] = []
        // сначала ищем ffmpeg внутри .app
        if let res = Bundle.main.resourcePath { dirs.append(res + "/ffmpeg/bin") }
        if let configured = ProcessInfo.processInfo.environment["TONICA_FFMPEG_BIN_DIR"], configured.hasPrefix("/") {
            dirs.append(configured)
        }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        dirs += ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        for dir in dirs {
            let path = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    static func hasEncoder(_ name: String) async -> Bool {
        guard let ffmpegPath else { return false }
        return await encoderCache.contains(name, executable: ffmpegPath)
    }

    // MARK: Запуск процесса

    static func run(_ exe: String, _ args: [String], timeout: TimeInterval? = nil,
                    control: ProcessControl? = nil, onStdoutLine: ((String) -> Void)? = nil) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let outPipe = Pipe(), errPipe = Pipe()
                p.standardOutput = outPipe
                p.standardError = errPipe
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(throwing: error); return }
                ProcessRegistry.shared.add(p)
                control?.register(p)
                let deadline = DispatchWorkItem {
                    if p.isRunning { p.terminate() }
                }
                if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline) }

                let errData = ProcessOutput()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData.data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                var outData = Data()
                let handle = outPipe.fileHandleForReading
                if let onLine = onStdoutLine {
                    var buffer = Data()
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        buffer.append(chunk)
                        while let nl = buffer.firstIndex(of: 0x0A) {
                            let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                            buffer.removeSubrange(buffer.startIndex...nl)
                            onLine(line)
                        }
                    }
                } else {
                    outData = handle.readDataToEndOfFile()
                }
                group.wait()
                p.waitUntilExit()
                deadline.cancel()
                control?.unregister(p)
                ProcessRegistry.shared.remove(p)
                cont.resume(returning: ProcessResult(status: p.terminationStatus, stdout: outData,
                                                     stderr: String(decoding: errData.data, as: UTF8.self)))
            }
        }
    }

    static func lastErrorLine(_ stderr: String) -> String {
        let lines = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.last(where: { $0 != "Conversion failed!" }) ?? tr("неизвестная ошибка ffmpeg", "unknown ffmpeg error")
    }

    // MARK: Анализ файла

    static func probe(_ track: Track, control: ProcessControl? = nil) async throws {
        guard let probe = ffprobePath else { throw FFmpegError(message: tr("ffprobe не найден", "ffprobe was not found")) }
        let r = try await run(probe, ["-v", "error", "-protocol_whitelist", "file,pipe", "-print_format", "json", "-show_format", "-show_streams", track.url.path], timeout: 45, control: control)
        guard r.status == 0,
              let json = try JSONSerialization.jsonObject(with: r.stdout) as? [String: Any] else {
            throw FFmpegError(message: tr("Не удалось прочитать файл: \(lastErrorLine(r.stderr))", "Could not read file: \(lastErrorLine(r.stderr))"))
        }
        let format = json["format"] as? [String: Any] ?? [:]
        let streams = json["streams"] as? [[String: Any]] ?? []

        guard let audio = streams.first(where: { $0["codec_type"] as? String == "audio" }) else {
            throw FFmpegError(message: tr("В файле нет аудиодорожки", "The file has no audio stream"))
        }

        var tagDict: [String: String] = [:]
        for source in [audio["tags"], format["tags"]] {
            for (k, v) in source as? [String: Any] ?? [:] {
                if let s = v as? String { tagDict[k.lowercased()] = s }
            }
        }

        let codec = audio["codec_name"] as? String ?? "?"
        let losslessCodecs: Set<String> = ["flac", "alac", "ape", "tta", "mlp", "truehd"]
        let rawBits = Int(audio["bits_per_raw_sample"] as? String ?? "") ?? 0
        let bits = rawBits > 0 ? rawBits : audio["bits_per_sample"] as? Int ?? 0
        let sampleFmt = audio["sample_fmt"] as? String ?? ""
        var cover: (index: Int, codec: String)?
        for s in streams where s["codec_type"] as? String == "video" {
            let disp = s["disposition"] as? [String: Any] ?? [:]
            if (disp["attached_pic"] as? Int) == 1, let idx = s["index"] as? Int {
                cover = (idx, s["codec_name"] as? String ?? "")
                break
            }
        }

        var extracted: URL?
        if let cover { extracted = try? await extractCover(from: track.url, streamIndex: cover.index, codec: cover.codec, control: control) }
        try control?.check()
        let coverURL = extracted
        let tags = tagDict
        let isLinearPCM = codec.hasPrefix("pcm_") && !["pcm_alaw", "pcm_mulaw"].contains(codec)
        let isLossless = losslessCodecs.contains(codec) || isLinearPCM
        let duration = Double(format["duration"] as? String ?? "") ?? Double(audio["duration"] as? String ?? "") ?? 0
        let inferredBits: Int
        switch sampleFmt {
        case "u8", "u8p": inferredBits = 8
        case "s16", "s16p": inferredBits = 16
        case "s32", "s32p", "flt", "fltp": inferredBits = 32
        case "s64", "s64p", "dbl", "dblp": inferredBits = 64
        default: inferredBits = 0
        }
        let audioBitrate = Int(audio["bit_rate"] as? String ?? "")
        let audioOnly = streams.count == (cover == nil ? 1 : 2)
        let bitrate = audioBitrate ?? (audioOnly && cover == nil ? Int(format["bit_rate"] as? String ?? "") : nil) ?? 0
        let size = (try? track.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let probeInfo = AudioProbe(codec: codec, profile: audio["profile"] as? String ?? "",
                                   containers: Set((format["format_name"] as? String ?? "").split(separator: ",").map(String.init)),
                                   sampleRate: Int(audio["sample_rate"] as? String ?? "") ?? 0,
                                   bitDepth: isLossless ? (bits > 0 ? bits : inferredBits) : 0,
                                   channels: audio["channels"] as? Int ?? 0, bitrate: bitrate,
                                   duration: duration.isFinite && duration > 0 && duration < Double(Int.max) ? duration : 0,
                                   fileSize: Int64(size), isLossless: isLossless,
                                   hasMetadata: tags.keys.contains { !ignoredTagKeys.contains($0) },
                                   hasArtwork: cover != nil, audioOnly: audioOnly,
                                   fileExtension: track.url.pathExtension.lowercased())

        await MainActor.run {
            track.audioProbe = probeInfo
            track.codec = codec
            track.duration = probeInfo.duration
            track.sampleRate = probeInfo.sampleRate
            track.channels = probeInfo.channels
            track.bitrate = audioBitrate ?? Int(format["bit_rate"] as? String ?? "") ?? 0
            // The ordinary converter has historically used the reported WavPack
            // precision. Smart mode treats unclassified hybrid streams conservatively.
            track.isLosslessSource = isLossless || codec == "wavpack"
            track.bitsPerSample = track.isLosslessSource ? (bits > 0 ? bits : inferredBits) : 0
            if let t = tags["title"], !t.isEmpty { track.title = t }
            track.artist = tags["artist"] ?? tags["album_artist"] ?? ""
            track.album = tags["album"] ?? ""
            track.extraTags = tags.filter { !["title", "artist", "album"].contains($0.key) && !ignoredTagKeys.contains($0.key) }
            track.originalTags = track.tags
            track.embeddedCoverURL = coverURL
            track.refreshCoverImage()
            track.status = .ready
        }
    }

    static func extractCover(from url: URL, streamIndex: Int, codec: String, control: ProcessControl? = nil) async throws -> URL {
        guard let ff = ffmpegPath else { throw FFmpegError(message: tr("ffmpeg не найден", "ffmpeg was not found")) }
        let ext = codec == "png" ? "png" : "jpg"
        let out = TempFiles.newURL(ext: ext)
        var args = ["-v", "error", "-y", "-protocol_whitelist", "file,pipe", "-i", url.path, "-map", "0:\(streamIndex)", "-frames:v", "1"]
        if codec == "mjpeg" || codec == "png" { args += ["-c:v", "copy"] } else { args += ["-q:v", "2"] }
        args += ["-update", "1", out.path]
        let r = try await run(ff, args, timeout: 45, control: control)
        guard r.status == 0, FileManager.default.fileExists(atPath: out.path) else {
            throw FFmpegError(message: lastErrorLine(r.stderr))
        }
        return out
    }

    // MARK: Конвертация

    static func convert(_ track: Track, settings s: ConversionSettings, to output: URL,
                        control: ProcessControl? = nil, progress: @escaping (Double) -> Void) async throws {
        let fmt = s.format

        let snapshot = await MainActor.run {
            (cover: track.removeCover ? nil : (track.newCoverURL ?? (s.keepCover ? track.embeddedCoverURL : nil)),
             tags: track.tags, bits: track.bitsPerSample, lossless: track.isLosslessSource, duration: track.duration)
        }
        let depth = s.bitDepth != 0 ? s.bitDepth : ((snapshot.lossless && snapshot.bits >= 24) ? 24 : 16)
        let hasAudioToolboxAAC = fmt == .aac ? await hasEncoder("aac_at") : false
        let libVorbis = fmt == .ogg ? await hasEncoder("libvorbis") : false
        let config = DeviceAudioSettings(format: fmt, sampleRate: s.sampleRate, bitDepth: depth, bitrate: s.bitrate)
        let cover = fmt.supportsCover ? snapshot.cover : nil
        let encoding = audioArguments(config, aacEncoder: hasAudioToolboxAAC ? "aac_at" : "aac",
                                      libVorbis: libVorbis, flacLevel: s.flacLevel)
        do {
            try await transcode(input: track.url, output: output, format: fmt, tags: snapshot.tags, cover: cover,
                                encoding: encoding, duration: snapshot.duration, device: false, control: control, progress: progress)
        } catch let error as FFmpegExecutionError where hasAudioToolboxAAC && error.isEncoderInitializationFailure {
            // FFmpeg can advertise AudioToolbox even when the host cannot initialize it.
            try control?.check()
            try await transcode(input: track.url, output: output, format: fmt, tags: snapshot.tags, cover: cover,
                                encoding: audioArguments(config), duration: snapshot.duration, device: false,
                                control: control, progress: progress)
        }
    }

    static func audioArguments(_ s: DeviceAudioSettings, aacEncoder: String = "aac",
                               libVorbis: Bool = true, flacLevel: Int = 8,
                               device: Bool = false, dither: Bool = false) -> [String] {
        let fmt = s.format
        let depth = s.bitDepth
        var a: [String] = []
        switch fmt {
        case .mp3:
            a += ["-c:a", "libmp3lame", "-b:a", "\(s.bitrate)k", "-id3v2_version", "3", "-write_id3v1", "1"]
        case .aac:
            a += ["-c:a", aacEncoder, "-b:a", "\(s.bitrate)k"]
            if device { a += ["-profile:a", "aac_low"] }
        case .alac:
            a += ["-c:a", "alac", "-sample_fmt", depth == 24 ? "s32p" : "s16p"]
        case .flac:
            a += ["-c:a", "flac", "-compression_level", "\(flacLevel)", "-sample_fmt", depth == 24 ? "s32" : "s16"]
        case .wav:
            a += ["-c:a", depth == 24 ? "pcm_s24le" : "pcm_s16le"]
        case .aiff:
            a += ["-c:a", depth == 24 ? "pcm_s24be" : "pcm_s16be", "-write_id3v2", "1"]
        case .opus:
            a += ["-c:a", "libopus", "-b:a", "\(s.bitrate)k", "-vbr", "on"]
        case .ogg:
            if libVorbis {
                a += ["-c:a", "libvorbis", "-b:a", "\(s.bitrate)k"]
            } else {
                // нет libvorbis, используем встроенный vorbis (-q:a 0-10)
                let q = min(10, max(3, (s.bitrate - 64) / 32 + 2))
                a += ["-c:a", "vorbis", "-strict", "-2", "-q:a", "\(q)", "-ac", "2"]
            }
        }
        if fmt.isLossless, depth == 24, fmt == .flac || fmt == .alac {
            a += ["-bits_per_raw_sample", "24"]
        }
        if device {
            // Downmix before quantization, so no additional channel conversion can
            // discard the dither. Use FFmpeg's layout-aware mixing matrix.
            let layout = s.channels == 1 ? "mono" : "stereo"
            var filters = ["aformat=sample_fmts=dbl:channel_layouts=\(layout)"]
            if dither {
                let sampleFormat = depth == 24 ? "s32" : "s16"
                filters.append("aresample=\(s.sampleRate):osf=\(sampleFormat):output_sample_bits=\(depth):dither_method=triangular")
            }
            a += ["-af", filters.joined(separator: ","), "-ac", "\(s.channels)"]
        }
        if s.sampleRate > 0 { a += ["-ar", "\(s.sampleRate)"] }
        return a
    }

    static func transcode(input: URL, output: URL, format: OutputFormat, tags: TrackTags, cover: URL?,
                          encoding: [String], duration: Double, device: Bool, control: ProcessControl?,
                          progress: @escaping (Double) -> Void) async throws {
        guard let ff = ffmpegPath else { throw FFmpegError(message: tr("ffmpeg не найден", "ffmpeg was not found")) }
        var a = ["-hide_banner", "-loglevel", "error", "-nostdin", "-xerror", "-y", "-protocol_whitelist", "file,pipe", "-i", input.path]
        if let cover { a += ["-protocol_whitelist", "file,pipe", "-i", cover.path] }
        a += ["-map", "0:a:0"]
        if let cover {
            a += ["-map", "1:v:0", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
            if cover.pathExtension == "png" || format != .flac { a += ["-metadata:s:v", "comment=Cover (front)"] }
        }
        a += ["-map_metadata", device ? "-1" : "0"] + tags.arguments + encoding
        if device && (format == .aac || format == .alac) { a += ["-movflags", "+faststart"] }
        a += ["-progress", "pipe:1", "-nostats", output.path]

        let r = try await run(ff, a, control: control) { line in
            guard duration > 0, line.hasPrefix("out_time_us="),
                  let us = Double(line.dropFirst("out_time_us=".count)) else { return }
            progress(max(0, min(1, us / 1_000_000 / duration)))
        }
        if r.status != 0 {
            try? FileManager.default.removeItem(at: output)
            try control?.check()
            throw FFmpegExecutionError(stderr: r.stderr)
        }
    }

    static func writeInPlace(_ track: Track, control: ProcessControl? = nil) async throws {
        guard let ff = ffmpegPath else { throw FFmpegError(message: tr("ffmpeg не найден", "ffmpeg was not found")) }
        let ext = track.url.pathExtension.lowercased()
        let snapshot = await MainActor.run {
            (cover: track.effectiveCoverURL, tags: track.extraTags, title: track.title, artist: track.artist, album: track.album)
        }
        let canCover = coverCapableExtensions.contains(ext)
        if snapshot.cover != nil, !canCover {
            throw FFmpegError(message: tr("Формат .\(ext) не поддерживает обложки — сконвертируйте в MP3, M4A или FLAC", "The .\(ext) format does not support cover art — convert to MP3, M4A or FLAC"))
        }

        let target = track.url.resolvingSymlinksInPath()
        let tmp = OutputWriter.temporaryURL(for: target)
        defer {
            if FileManager.default.fileExists(atPath: tmp.path) {
                try? FileManager.default.removeItem(at: tmp)
            }
        }
        var a = ["-hide_banner", "-nostdin", "-y", "-protocol_whitelist", "file,pipe", "-i", track.url.path]
        if let cover = snapshot.cover { a += ["-protocol_whitelist", "file,pipe", "-i", cover.path] }
        a += ["-map", "0:a"]
        if snapshot.cover != nil { a += ["-map", "1:v:0", "-disposition:v:0", "attached_pic"] }
        a += ["-c", "copy", "-map_metadata", "0"]
        for (k, v) in snapshot.tags { a += ["-metadata", "\(k)=\(v)"] }
        a += ["-metadata", "title=\(snapshot.title)", "-metadata", "artist=\(snapshot.artist)", "-metadata", "album=\(snapshot.album)"]
        if ext == "mp3" { a += ["-id3v2_version", "3"] }
        if ext == "aif" || ext == "aiff" { a += ["-write_id3v2", "1"] }
        a.append(tmp.path)

        let r = try await run(ff, a, control: control)
        try control?.check()
        guard r.status == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw FFmpegError(message: lastErrorLine(r.stderr))
        }
        try OutputWriter.preserveFileMetadata(from: target, to: tmp)
        try OutputWriter.publish(tmp, to: target, overwrite: true)
    }
}

enum TempFiles {
    static let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("Tonica-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func newURL(ext: String) -> URL {
        dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    // jpeg/png сохраняем как есть, остальное перегоняем в jpeg
    static func storeImage(data: Data) throws -> URL {
        let bytes = [UInt8](data.prefix(8))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            let url = newURL(ext: "jpg"); try data.write(to: url); return url
        }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            let url = newURL(ext: "png"); try data.write(to: url); return url
        }
        guard let image = NSImage(data: data) else { throw FFmpegError(message: tr("Не удалось открыть изображение", "Could not open the image")) }
        return try storeImage(image)
    }

    static func storeImage(_ image: NSImage) throws -> URL {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else {
            throw FFmpegError(message: tr("Не удалось преобразовать изображение", "Could not convert the image"))
        }
        let url = newURL(ext: "jpg")
        try jpeg.write(to: url)
        return url
    }

    static func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private final class ProcessOutput: @unchecked Sendable {
    // The writer is joined via DispatchGroup before the result is read.
    var data = Data()
}

private actor EncoderCache {
    private var active: (executable: String, list: Task<String, Never>)?

    func reset() { active = nil }

    func contains(_ name: String, executable: String) async -> Bool {
        if active?.executable != executable {
            active = (executable, Task {
                let result = try? await FFmpeg.run(executable, ["-hide_banner", "-encoders"], timeout: 15)
                return result.map { String(decoding: $0.stdout, as: UTF8.self) } ?? ""
            })
        }
        return await active?.list.value.contains(" \(name) ") ?? false
    }
}

final class ProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }

    func register(_ process: Process) {
        lock.withLock {
            if cancelled {
                if process.isRunning { process.terminate() }
            } else {
                processes[ObjectIdentifier(process)] = process
            }
        }
    }

    func unregister(_ process: Process) {
        lock.withLock { processes[ObjectIdentifier(process)] = nil }
    }

    func cancel() {
        let active = lock.withLock {
            cancelled = true
            return Array(processes.values)
        }
        for process in active where process.isRunning { process.terminate() }
    }
}
