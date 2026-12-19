import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppModel {
    var tracks: [Track] = []
    var selection = Set<Track.ID>()
    var settings = ConversionSettings()
    var isConverting = false
    var ffmpegAvailable = FFmpeg.isAvailable
    var alertMessage: String?
    let device = DeviceSession()
    var isImporting = false
    var musicOptions = MusicImportOptions(
        automatic: UserDefaults.standard.bool(forKey: "autoImportMusic"),
        usePlaylist: UserDefaults.standard.bool(forKey: "musicUsePlaylist"),
        playlistName: UserDefaults.standard.string(forKey: "musicPlaylistName") ?? "Tonica"
    ) {
        didSet {
            UserDefaults.standard.set(musicOptions.automatic, forKey: "autoImportMusic")
            UserDefaults.standard.set(musicOptions.usePlaylist, forKey: "musicUsePlaylist")
            UserDefaults.standard.set(musicOptions.playlistName, forKey: "musicPlaylistName")
        }
    }
    private var control: ProcessControl?
    private var probing = Set<Track.ID>()
    private var batch: [Track] = []

    var selectedTracks: [Track] { tracks.filter { selection.contains($0.id) } }

    var iPodTransferOutputs: [URL] {
        let candidates = selection.isEmpty ? tracks : selectedTracks
        return candidates.filter(\.isConvertedOutput).compactMap(\.outputURL).filter(DeviceFiles.isFile)
    }

    var overallProgress: Double {
        guard !batch.isEmpty else { return 0 }
        return batch.reduce(0) { total, track in
            if case .failed = track.status { return total + 1 }
            return total + (track.status == .done ? 1 : track.progress)
        } / Double(batch.count)
    }

    func recheckFFmpeg() {
        FFmpeg.relocate()
        ffmpegAvailable = FFmpeg.isAvailable
        scheduleProbes()
    }

    // MARK: Добавление файлов

    func add(urls: [URL]) {
        Task {
            let expanded = await Task.detached(priority: .userInitiated) { urls.flatMap(Self.expand) }.value
            var existing = Set(tracks.map { $0.url.standardizedFileURL })
            tracks += expanded.compactMap { url in
                existing.insert(url.standardizedFileURL).inserted ? Track(url: url) : nil
            }
            scheduleProbes()
        }
    }

    private nonisolated static func expand(_ url: URL) -> [URL] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        if !isDirectory.boolValue {
            return supportedAudioExtensions.contains(url.pathExtension.lowercased()) ? [url] : []
        }
        let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var files: [URL] = []
        while let file = enumerator?.nextObject() as? URL {
            if supportedAudioExtensions.contains(file.pathExtension.lowercased()),
               (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(file)
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func scheduleProbes() {
        guard ffmpegAvailable, probing.count < 4 else { return }
        let ready = tracks.lazy.filter { $0.status == .loading && !self.probing.contains($0.id) }
        for track in Array(ready.prefix(4 - probing.count)) {
            probing.insert(track.id)
            Task {
                do { try await FFmpeg.probe(track) } catch { track.status = .failed(error.localizedDescription) }
                probing.remove(track.id)
                scheduleProbes()
            }
        }
    }

    func openFilesPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.audio, .folder, .mpeg4Movie]
        panel.message = tr("Выберите аудиофайлы или папки с музыкой", "Choose audio files or folders containing music")
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func removeSelected() {
        guard !isConverting else { return }
        tracks.removeAll { selection.contains($0.id) }
        selection.removeAll()
    }

    func removeAll() {
        guard !isConverting else { return }
        tracks.removeAll()
        selection.removeAll()
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = tr("Выбрать", "Choose")
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputFolder = url
            settings.location = .customFolder
        }
    }

    // MARK: Обложки

    func setCover(_ url: URL, for targets: [Track]) {
        for t in targets {
            t.newCoverURL = url
            t.removeCover = false
            t.refreshCoverImage()
        }
    }

    func setCover(imageData: Data, for targets: [Track]) {
        do { setCover(try TempFiles.storeImage(data: imageData), for: targets) } catch { alertMessage = error.localizedDescription }
    }

    func chooseCoverFile(for targets: [Track]) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = tr("Выберите изображение для обложки", "Choose an image for the cover")
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        setCover(imageData: data, for: targets)
    }

    func pasteCover(for targets: [Track]) {
        let pb = NSPasteboard.general
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            setCover(imageData: data, for: targets)
        } else if let url = (pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.first,
                  let data = try? Data(contentsOf: url) {
            setCover(imageData: data, for: targets)
        } else {
            alertMessage = tr("В буфере обмена нет изображения", "There is no image on the clipboard")
        }
    }

    func removeCover(for targets: [Track]) {
        for t in targets {
            t.newCoverURL = nil
            t.removeCover = true
            t.refreshCoverImage()
        }
    }

    func revertCover(for targets: [Track]) {
        for t in targets {
            t.newCoverURL = nil
            t.removeCover = false
            t.refreshCoverImage()
        }
    }

    func saveCoverImage(of track: Track) {
        guard let src = track.effectiveCoverURL else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(track.artist.isEmpty ? track.title : track.artist + " - " + track.album).\(src.pathExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.copyItem(at: src, to: url)
        }
    }

    func writeInPlace(_ targets: [Track]) {
        guard !isConverting, !isImporting else { return }
        isConverting = true
        let control = ProcessControl()
        self.control = control
        batch = targets.filter { $0.audioProbe != nil }
        Task {
            var errors: [String] = []
            for t in batch where !control.isCancelled {
                t.status = .converting
                t.progress = 0
                do {
                    try await FFmpeg.writeInPlace(t, control: control)
                    if let cover = t.effectiveCoverURL { t.embeddedCoverURL = cover } else { t.embeddedCoverURL = nil }
                    t.newCoverURL = nil
                    t.removeCover = false
                    t.outputURL = t.url
                    t.isConvertedOutput = false
                    try await FFmpeg.probe(t)
                    t.status = .done
                } catch is CancellationError {
                    t.status = .ready
                } catch {
                    t.status = .failed(error.localizedDescription)
                    errors.append("\(t.fileName): \(error.localizedDescription)")
                }
            }
            batch = []
            self.control = nil
            isConverting = false
            if !errors.isEmpty { alertMessage = errors.joined(separator: "\n") }
        }
    }

    // MARK: Конвертация

    var conversionQueue: [Track] {
        (selection.isEmpty ? tracks : selectedTracks).filter { $0.audioProbe != nil && $0.status != .loading }
    }

    func conversionWarnings() -> [String] {
        guard let preset = device.activePreset else { return [] }
        var warnings: Set<ConversionNotice> = []
        var invalid = 0
        for track in conversionQueue {
            do {
                let plan = try device.plan(track, preset: preset, keepCover: settings.keepCover)
                warnings.formUnion(plan.audio.notices)
            } catch {
                invalid += 1
            }
        }
        var messages = ConversionNotice.allCases.filter { warnings.contains($0) }.map(\.text)
        if invalid > 0 {
            messages.append(tr("Треков с несовместимыми параметрами: \(invalid).", "Tracks with incompatible settings: \(invalid)."))
        }
        return messages
    }

    func storageEstimate(for preset: DevicePreset) -> StorageEstimate {
        var albums = Set<URL>()
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let items = tracks.map { track -> (AudioProbe?, DeviceConversionPlan?, Int64) in
            let plan = try? device.plan(track, preset: preset, keepCover: settings.keepCover)
            var coverBytes = plan?.estimatedArtworkBytes ?? 0
            if plan?.sidecarArtwork != nil {
                let album = RockboxExport.albumFolder(in: root, tags: track.tags)
                if albums.insert(album).inserted { coverBytes += 75_000 }
            }
            return (track.audioProbe, plan?.audio, coverBytes)
        }
        return StorageEstimate(items: items, capacityGB: device.capacityGB)
    }

    func convertAll() {
        let queue = conversionQueue
        guard !queue.isEmpty, !isConverting, !isImporting else { return }
        let preset = device.activePreset
        let rockbox = preset?.firmware == .rockbox
        if (rockbox && settings.location != .customFolder) || (settings.location == .customFolder && settings.outputFolder == nil) {
            chooseOutputFolder()
            guard settings.location == .customFolder, settings.outputFolder != nil else { return }
        }
        if rockbox, let root = settings.outputFolder?.resolvingSymlinksInPath(),
           root.pathComponents.contains(where: { ["ipod_control", ".rockbox"].contains($0.lowercased()) }) {
            alertMessage = tr("Выберите отдельную папку для музыки Rockbox.", "Choose a separate folder for Rockbox music.")
            return
        }

        let s = settings
        let control = ProcessControl()
        self.control = control
        let music = musicOptions
        let protected = Set(tracks.map { OutputWriter.pathKey($0.url) })
        var reserved = Set<String>()
        var errors: [String] = []
        batch = queue
        isConverting = true
        let jobs = queue.compactMap { track -> ConversionJob? in
            track.outputURL = nil
            track.isConvertedOutput = false
            track.progress = 0
            do {
                let plan = try preset.map { try device.plan(track, preset: $0, keepCover: s.keepCover) }
                let tags = track.tags
                let directory: URL
                let base: String
                let rockboxRoot = rockbox ? s.outputFolder?.resolvingSymlinksInPath() : nil
                if let root = rockboxRoot {
                    directory = RockboxExport.albumFolder(in: root, tags: tags)
                    base = RockboxExport.trackName(tags)
                } else {
                    directory = (s.location == .customFolder ? s.outputFolder : nil) ?? track.url.deletingLastPathComponent()
                    base = track.url.deletingPathExtension().lastPathComponent
                }
                let url = OutputWriter.destination(in: directory, base: base,
                                                   ext: (plan?.audio.settings.format ?? s.format).fileExtension,
                                                   overwrite: s.overwrite, protectedPaths: protected, reserved: &reserved)
                track.status = .converting
                return ConversionJob(track: track, output: url, tags: tags, duration: track.duration, plan: plan, rockboxRoot: rockboxRoot)
            } catch {
                track.status = .failed(error.localizedDescription)
                errors.append("\(track.fileName) — \(error.localizedDescription)")
                return nil
            }
        }

        Task {
            await withTaskGroup(of: Void.self) { group in
                var iterator = jobs.makeIterator()
                func addNext() -> Bool {
                    guard !control.isCancelled, let job = iterator.next() else { return false }
                    group.addTask { await Self.runJob(job, settings: s, control: control) }
                    return true
                }
                let limit = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
                for _ in 0..<limit { if !addNext() { break } }
                while await group.next() != nil { _ = addNext() }
            }
            for job in jobs {
                if job.track.status == .converting { job.track.status = .ready }
                if case .failed(let message) = job.track.status { errors.append("\(job.track.fileName) — \(message)") }
            }
            if !control.isCancelled, let size = preset?.artworkPixels, rockbox {
                errors += await Self.writeRockboxCovers(jobs.filter { $0.track.status == .done }, size: size, control: control)
            }
            let urls = queue.compactMap(\.outputURL)
            self.control = nil
            batch = []
            if !urls.isEmpty, !control.isCancelled {
                NSSound(named: "Glass")?.play()
                if music.automatic && !rockbox {
                    isImporting = true
                    let report = await MusicImporter.shared.run(urls, options: music)
                    isImporting = false
                    errors.append(report.summary)
                }
            }
            isConverting = false
            if !errors.isEmpty { alertMessage = Self.summarize(errors) }
        }
    }

    private nonisolated static func runJob(_ job: ConversionJob, settings: ConversionSettings, control: ProcessControl) async {
        let fm = FileManager.default
        let folder = job.output.deletingLastPathComponent()
        let staging = OutputWriter.temporaryURL(for: job.output)
        defer { try? fm.removeItem(at: staging) }
        let update: (Double) -> Void = { progress in
            Task { @MainActor in
                if job.track.status == .converting { job.track.progress = progress }
            }
        }
        do {
            try control.check()
            if let root = job.rockboxRoot {
                try RockboxExport.prepareAlbum(folder, under: root)
            } else {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            if let plan = job.plan {
                try await DeviceOutput.convert(input: job.track.url, output: staging, plan: plan.audio,
                                               tags: job.tags, duration: job.duration, artwork: plan.artwork,
                                               optimizeTo: plan.optimizeTo, control: control, progress: update)
            } else {
                try await FFmpeg.convert(job.track, settings: settings, to: staging, control: control, progress: update)
            }
            try control.check()
            try OutputWriter.publish(staging, to: job.output, overwrite: settings.overwrite)
            await MainActor.run {
                job.track.status = .done
                job.track.progress = 1
                job.track.outputURL = job.output
                job.track.isConvertedOutput = true
            }
        } catch {
            await MainActor.run {
                job.track.status = control.isCancelled ? .ready : .failed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func writeRockboxCovers(_ jobs: [ConversionJob], size: Int,
                                                      control: ProcessControl) async -> [String] {
        var seen = Set<String>()
        var errors: [String] = []
        for job in jobs {
            guard !control.isCancelled else { break }
            let directory = job.output.deletingLastPathComponent()
            guard let source = job.plan?.sidecarArtwork, let root = job.rockboxRoot,
                  seen.insert(OutputWriter.pathKey(directory.appendingPathComponent("cover.jpg"))).inserted else { continue }
            do {
                try RockboxExport.prepareAlbum(directory, under: root)
                try RockboxExport.writeArtwork(source, in: directory, size: size)
            } catch {
                errors.append("\(directory.lastPathComponent) — \(error.localizedDescription)")
            }
        }
        return errors
    }

    private static func summarize(_ errors: [String]) -> String {
        let shown = errors.prefix(8)
        let more = errors.count - shown.count
        return (Array(shown) + (more > 0 ? [tr("Ещё сообщений: \(more).", "Additional messages: \(more).")] : []))
            .joined(separator: "\n")
    }

    func stop() { control?.cancel() }

    func importSelectedOutputs(_ targets: [Track]? = nil) {
        let urls = (targets ?? selectedTracks).filter(\.isConvertedOutput).compactMap(\.outputURL)
        guard !urls.isEmpty, !isImporting, !isConverting else { return }
        isImporting = true
        let options = musicOptions
        Task {
            let report = await MusicImporter.shared.run(urls, options: options)
            isImporting = false
            alertMessage = report.summary
        }
    }

    func revealOutputs() {
        let urls = tracks.compactMap(\.outputURL)
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

private struct ConversionJob {
    let track: Track
    let output: URL
    let tags: TrackTags
    let duration: Double
    let plan: PlannedDeviceTrack?
    let rockboxRoot: URL?
}
