import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ArtworkOptimizer {
    static func jpeg(from source: URL, maxPixels: Int) throws -> Data {
        guard maxPixels > 0,
              let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw FFmpegError(message: tr("Не удалось прочитать обложку.", "Could not read the artwork."))
        }

        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        let data = NSMutableData()
        guard let flattened = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw FFmpegError(message: tr("Не удалось подготовить JPEG.", "Could not prepare the JPEG."))
        }
        CGImageDestinationAddImage(destination, flattened, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw FFmpegError(message: tr("Не удалось сохранить JPEG.", "Could not save the JPEG."))
        }
        return data as Data
    }
}

enum OutputWriter {
    static func pathKey(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        // Resolve directory aliases even when the file itself doesn't exist.
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolved = parent.appendingPathComponent(standardized.lastPathComponent).resolvingSymlinksInPath()
        return resolved.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func destination(in directory: URL, base: String, ext: String, overwrite: Bool,
                            protectedPaths: Set<String>, reserved: inout Set<String>) -> URL {
        var index = 1
        while true {
            let name = index == 1 ? base : "\(base) \(index)"
            let candidate = directory.appendingPathComponent(name).appendingPathExtension(ext)
            let key = pathKey(candidate)
            if !protectedPaths.contains(key), !reserved.contains(key),
               overwrite || !FileManager.default.fileExists(atPath: candidate.path) {
                reserved.insert(key)
                return candidate
            }
            index += 1
        }
    }

    static func temporaryURL(for output: URL) -> URL {
        output.deletingLastPathComponent()
            .appendingPathComponent(".tonica-\(UUID().uuidString)")
            .appendingPathExtension(output.pathExtension)
    }

    static func preserveFileMetadata(from source: URL, to staging: URL) throws {
        let status = source.withUnsafeFileSystemRepresentation { src in
            staging.withUnsafeFileSystemRepresentation { dst in
                copyfile(src, dst, nil, copyfile_flags_t(COPYFILE_METADATA))
            }
        }
        if status != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func publish(_ staging: URL, to output: URL, overwrite: Bool) throws {
        let code = staging.withUnsafeFileSystemRepresentation { src in
            output.withUnsafeFileSystemRepresentation { dst in
                let status = overwrite ? rename(src, dst) : renamex_np(src, dst, UInt32(RENAME_EXCL))
                return status == 0 ? 0 : errno
            }
        }
        if code == ENOTSUP, !overwrite {
            // FAT volumes do not implement RENAME_EXCL. Reserve the name first,
            // then replace our reservation with the completed file.
            try publishWithReservation(staging, to: output)
        } else if code != 0 {
            throw writeError(code, at: output)
        }
    }

    private static func publishWithReservation(_ staging: URL, to output: URL) throws {
        try output.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw writeError(EINVAL, at: output) }
            let reservation = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o666))
            guard reservation >= 0 else { throw writeError(errno, at: output) }
            defer { close(reservation) }
            var expected = stat()
            var current = stat()
            guard fstat(reservation, &expected) == 0, lstat(path, &current) == 0,
                  expected.st_ino == current.st_ino, expected.st_dev == current.st_dev else {
                throw writeError(EEXIST, at: output)
            }
            let status = staging.withUnsafeFileSystemRepresentation { rename($0, path) }
            if status != 0 {
                let code = errno
                if lstat(path, &current) == 0,
                   expected.st_ino == current.st_ino, expected.st_dev == current.st_dev {
                    unlink(path)
                }
                throw writeError(code, at: output)
            }
        }
    }

    private static func writeError(_ code: Int32, at output: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: output.path])
    }
}

enum RockboxExport {
    static func albumFolder(in root: URL, tags: TrackTags) -> URL {
        let artist = safeComponent(tags.extra["album_artist"] ?? tags.artist,
                                   fallback: tr("Неизвестный исполнитель", "Unknown Artist"))
        let album = safeComponent(tags.album, fallback: tr("Неизвестный альбом", "Unknown Album"))
        return root.appendingPathComponent(artist, isDirectory: true).appendingPathComponent(album, isDirectory: true)
    }

    static func trackName(_ tags: TrackTags) -> String {
        let title = safeComponent(tags.title, fallback: tr("Без названия", "Untitled"))
        let track = tags.extra["track"]?.split(separator: "/").first.flatMap { Int($0) }
        let disc = tags.extra["disc"]?.split(separator: "/").first.flatMap { Int($0) }
        guard let track, (1...999).contains(track) else { return title }
        let prefix = disc.flatMap { (2...99).contains($0) ? "\($0)-" : nil } ?? ""
        return prefix + String(format: "%02d", track) + " " + title
    }

    static func safeComponent(_ original: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\\\:*?\"<>|").union(.controlCharacters)
        let replaced = original.components(separatedBy: forbidden).joined(separator: "_")
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        var clean = replaced.precomposedStringWithCanonicalMapping.trimmingCharacters(in: trim)
        while clean.utf8.count > 160 { clean.removeLast() }
        clean = clean.trimmingCharacters(in: trim)
        guard !clean.isEmpty else { return fallback }
        let stem = String(clean.split(separator: ".", maxSplits: 1)[0]).uppercased()
        let reserved = ["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
        return reserved.contains(stem) ? "_" + clean : clean
    }

    static func prepareAlbum(_ album: URL, under root: URL) throws {
        let fm = FileManager.default
        for directory in [album.deletingLastPathComponent(), album] {
            let path = directory.standardizedFileURL
            if (try? fm.destinationOfSymbolicLink(atPath: path.path)) != nil {
                throw FFmpegError(message: tr("Папка Rockbox содержит символическую ссылку.",
                                             "The Rockbox folder contains a symbolic link."))
            }
            do {
                try fm.createDirectory(at: path, withIntermediateDirectories: false)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                let attributes = try fm.attributesOfItem(atPath: path.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw error }
            }
            let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
            let prefix = resolvedRoot.path == "/" ? "/" : resolvedRoot.path + "/"
            guard path.resolvingSymlinksInPath().path.hasPrefix(prefix) else {
                throw FFmpegError(message: tr("Папка Rockbox выходит за пределы выбранной папки.",
                                             "The Rockbox album is outside the chosen folder."))
            }
        }
    }

    static func writeArtwork(_ source: URL, in directory: URL, size: Int) throws {
        let output = directory.appendingPathComponent("cover.jpg")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: output.path) else { return }
        let staging = OutputWriter.temporaryURL(for: output)
        defer { try? fm.removeItem(at: staging) }
        try ArtworkOptimizer.jpeg(from: source, maxPixels: size).write(to: staging, options: .withoutOverwriting)
        do {
            try OutputWriter.publish(staging, to: output, overwrite: false)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            return
        }
    }
}

enum DeviceOutput {
    static func convert(input: URL, output: URL, plan: DeviceConversionPlan, tags: TrackTags,
                        duration: Double, artwork: URL?, optimizeTo: Int?, control: ProcessControl,
                        progress: @escaping (Double) -> Void) async throws {
        try control.check()
        if plan.operation == .copy {
            try FileManager.default.copyItem(at: input.resolvingSymlinksInPath(), to: output)
            return
        }

        let format = plan.settings.format
        var cover = format.supportsCover ? artwork : nil
        var optimized: URL?
        defer {
            if let optimized { try? FileManager.default.removeItem(at: optimized) }
        }
        if let source = cover, let optimizeTo {
            let url = TempFiles.newURL(ext: "jpg")
            optimized = url
            try ArtworkOptimizer.jpeg(from: source, maxPixels: optimizeTo).write(to: url)
            cover = url
        }
        let encoding: [String]
        if plan.operation == .remux {
            var args = ["-c:a", "copy"]
            if format == .mp3 { args += ["-id3v2_version", "3"] }
            if format == .aiff { args += ["-write_id3v2", "1"] }
            encoding = args
        } else {
            encoding = FFmpeg.audioArguments(plan.settings, device: true, dither: plan.dither)
        }
        try await FFmpeg.transcode(input: input, output: output, format: format, tags: tags, cover: cover,
                                   encoding: encoding, duration: duration, device: true, control: control, progress: progress)
    }
}
