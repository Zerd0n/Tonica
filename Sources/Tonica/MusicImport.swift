import CryptoKit
import Foundation

struct MusicImportOptions {
    var automatic = false
    var usePlaylist = false
    var playlistName = "Tonica"
}

struct MusicImportReport {
    var added = 0
    var existing = 0
    var failed = 0
    var errors: [String] = []

    var summary: String {
        let counts = tr("Добавлено: \(added). Уже в медиатеке: \(existing). Ошибок: \(failed).",
                        "Added: \(added). Already in library: \(existing). Errors: \(failed).")
        return ([counts] + errors).joined(separator: "\n")
    }

    mutating func record(_ error: Error, for url: URL, remaining: Int = 0) {
        failed += 1 + remaining
        if errors.count < 6 { errors.append("\(url.lastPathComponent) — \(error.localizedDescription)") }
    }
}

actor MusicImporter {
    static let shared = MusicImporter()
    private static let key = "musicImportFingerprints"
    private var isRunning = false
    static let supportedExtensions: Set<String> = ["mp3", "m4a", "wav", "aiff"]

    func run(_ urls: [URL], options: MusicImportOptions) async -> MusicImportReport {
        guard !isRunning else {
            var report = MusicImportReport()
            if let first = urls.first {
                report.record(FFmpegError(message: tr("Импорт уже выполняется.", "An import is already running.")),
                              for: first, remaining: urls.count - 1)
            }
            return report
        }
        isRunning = true
        defer { isRunning = false }
        let name = options.playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = options.usePlaylist ? (name.isEmpty ? "Tonica" : name) : ""
        let defaults = UserDefaults.standard
        var known = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        var report = MusicImportReport()
        let scriptURL = TempFiles.newURL(ext: "applescript")
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        do {
            try Self.script.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            if let first = urls.first { report.record(error, for: first, remaining: urls.count - 1) }
            return report
        }

        for (index, url) in urls.enumerated() {
            do {
                guard Self.supportedExtensions.contains(url.pathExtension.lowercased()) else {
                    throw FFmpegError(message: tr("Для импорта в «Музыку» выберите MP3, AAC, ALAC, WAV или AIFF.",
                                                 "Choose MP3, AAC, ALAC, WAV, or AIFF for Music import."))
                }
                let digest = try Self.fingerprint(url)
                let result = try await FFmpeg.run("/usr/bin/osascript",
                                                 [scriptURL.path, url.path, known[digest] ?? "", playlist], timeout: 125)
                if result.status != 0 {
                    if result.stderr.contains("(-1743)") || result.stderr.contains("(-10004)") {
                        let error = FFmpegError(message: tr(
                            "Разрешите Tonica управлять приложением «Музыка» в настройках «Конфиденциальность и безопасность → Автоматизация».",
                            "Allow Tonica to control Music in System Settings → Privacy & Security → Automation."
                        ))
                        report.record(error, for: url, remaining: urls.count - index - 1)
                        break
                    }
                    throw FFmpegError(message: result.stderr.isEmpty ? tr("Приложение «Музыка» не ответило.", "Music did not respond.")
                                      : FFmpeg.lastErrorLine(result.stderr))
                }
                let fields = String(decoding: result.stdout, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
                guard (2...3).contains(fields.count), ["added", "existing"].contains(fields[0]) else {
                    throw FFmpegError(message: tr("Не удалось подтвердить импорт.", "Could not confirm the import."))
                }
                known[digest] = String(fields[1])
                defaults.set(known, forKey: Self.key)
                if fields[0] == "added" { report.added += 1 } else { report.existing += 1 }
                if fields.count == 3 {
                    let reason = tr("Не удалось обновить плейлист (ошибка \(fields[2])).",
                                    "Could not update the playlist (error \(fields[2])).")
                    report.record(FFmpegError(message: reason), for: url)
                }
            } catch {
                report.record(error, for: url)
            }
        }
        return report
    }

    static func fingerprint(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return Data(hash.finalize()).base64EncodedString()
    }

    // Paths and the playlist name are osascript arguments, never script source.
    static let script = """
    on run argv
        set targetFile to POSIX file (item 1 of argv) as alias
        set priorID to item 2 of argv
        set playlistName to item 3 of argv
        with timeout of 110 seconds
            tell application "/System/Applications/Music.app"
                set lib to first library playlist
                set importedTrack to missing value
                set outcome to "existing"
                if priorID is not "" then
                    try
                        set importedTrack to first file track of lib whose persistent ID is priorID
                    on error number -1728
                        set importedTrack to missing value
                    end try
                end if
                if importedTrack is missing value then
                    try
                        set importedTrack to first file track of lib whose location is targetFile
                    on error number -1728
                        set importedTrack to missing value
                    end try
                end if
                if importedTrack is missing value then
                    set importedTrack to add {targetFile} to lib
                    if class of importedTrack is list then set importedTrack to item 1 of importedTrack
                    set outcome to "added"
                end if
                set trackID to persistent ID of importedTrack
                if playlistName is not "" then
                    try
                        if exists (first user playlist whose name is playlistName and smart is false and special kind is none) then
                            set destinationPlaylist to first user playlist whose name is playlistName and smart is false and special kind is none
                        else
                            set destinationPlaylist to make new user playlist with properties {name:playlistName}
                        end if
                        if not (exists (first track of destinationPlaylist whose persistent ID is trackID)) then
                            duplicate importedTrack to destinationPlaylist
                        end if
                    on error number errorNumber
                        return outcome & tab & trackID & tab & (errorNumber as text)
                    end try
                end if
                return outcome & tab & trackID
            end tell
        end timeout
    end run
    """
}
