import CryptoKit
import Darwin
import Foundation

struct IPodError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum DeviceFiles {
    static let manager = FileManager.default

    static func directory(_ root: URL, _ name: String) -> URL? {
        guard let url = try? resolve(name, under: root, mustExist: true),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return url
    }

    static func segments(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains(":") && !$0.contains("\0")
        }) else { throw IPodError(tr("Недопустимый путь на устройстве.", "Unsafe device path.")) }
        return parts
    }

    // Case-insensitive fallback mirrors libgpod, including when a volume is case-sensitive.
    // Every existing component is checked with lstat before use.
    static func resolve(_ relative: String, under root: URL, mustExist: Bool = false) throws -> URL {
        var current = root
        for part in try segments(relative) {
            var next = current.appendingPathComponent(part)
            var info = stat()
            if lstat(next.path, &info) != 0 {
                guard errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                if let names = try? manager.contentsOfDirectory(atPath: current.path) {
                    let matches = names.filter { $0.caseInsensitiveCompare(part) == .orderedSame }
                    guard matches.count <= 1 else {
                        throw IPodError(tr("На диске есть имена, отличающиеся только регистром.", "The disk contains ambiguous case variants."))
                    }
                    if let name = matches.first { next = current.appendingPathComponent(name) }
                }
            }
            if lstat(next.path, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFDIR else {
                    throw IPodError(tr("Ссылки и специальные файлы на устройстве пропускаются.", "Links and special files on the device are disallowed."))
                }
            } else if mustExist || errno != ENOENT {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
            current = next
        }
        return current
    }

    static func trackPath(_ raw: String) throws -> String {
        let path = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        let parts = try segments(path)
        guard parts.count >= 4, parts[0].lowercased() == "ipod_control", parts[1].lowercased() == "music"
        else { throw IPodError(tr("Трек ссылается на файл вне папки музыки iPod.", "Track points outside the iPod Music directory.")) }
        return path
    }

    static func files(_ directory: URL, under root: URL, strict: Bool = true) throws -> [String] {
        var result: [String] = []
        func visit(_ current: URL, prefix: String) throws {
            for item in try manager.contentsOfDirectory(at: current,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey], options: []) {
                let info = try item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                if info.isSymbolicLink == true || (info.isRegularFile != true && info.isDirectory != true) {
                    if strict { throw IPodError(tr("В каталоге устройства есть ссылка или специальный файл.", "A device directory contains a link or special file.")) }
                    continue
                }
                let relative = prefix.isEmpty ? item.lastPathComponent : prefix + "/" + item.lastPathComponent
                if info.isDirectory == true { try visit(item, prefix: relative) }
                else { result.append(relative) }
            }
        }
        let prefix: String
        if directory.path == root.path { prefix = "" }
        else { prefix = try relativePath(directory, under: root) }
        try visit(directory, prefix: prefix)
        return result.sorted()
    }

    static func relativePath(_ item: URL, under root: URL) throws -> String {
        func normalized(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            return ["/var/", "/tmp/", "/etc/"].contains(where: path.hasPrefix) ? "/private" + path : path
        }
        let prefix = normalized(root) + "/"
        let path = normalized(item)
        guard path.hasPrefix(prefix) else { throw DeviceTransaction.changed }
        return String(path.dropFirst(prefix.count))
    }

    static func isFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    static func size(_ url: URL) throws -> Int64 {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw POSIXError(.EIO)
        }
        return Int64(size)
    }

    static func digest(_ url: URL, control: ProcessControl? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try control?.check()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func copy(_ source: URL, _ target: URL, control: ProcessControl? = nil,
                     progress: (Int) -> Void = { _ in }) throws {
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var finished = false
        defer {
            try? output.close()
            if !finished { try? manager.removeItem(at: target) }
        }
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
            try control?.check()
            try output.write(contentsOf: data)
            progress(data.count)
        }
        try control?.check()
        try output.synchronize()
        finished = true
    }

    static func syncDirectory(_ directory: URL) {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
        if fd >= 0 {
            _ = fsync(fd)
            close(fd)
        }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(value).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
        syncDirectory(url.deletingLastPathComponent())
    }

    static func safeName(_ input: String, fallback: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let clean = input.precomposedStringWithCanonicalMapping.components(separatedBy: banned)
            .joined(separator: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        guard !clean.isEmpty else { return fallback }
        var prefix = ""
        for character in clean {
            if prefix.utf8.count + String(character).utf8.count > 120 { break }
            prefix.append(character)
        }
        return prefix.isEmpty ? fallback : prefix
    }
}
