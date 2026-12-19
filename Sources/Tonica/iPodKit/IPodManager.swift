import AppKit
import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class IPodManager {
    struct JobResult: Identifiable {
        let id = UUID()
        let title: String
        let date = Date()
        let summary: String
        let failed: Bool
    }

    var devices: [MountedDevice] = []
    var current: MountedDevice?
    var firmware: DeviceFirmware = .apple
    var library: DeviceLibrary?
    var photos: IPodPhotoLibrary?
    var backups: [DeviceBackup] = []
    var pending = false
    var loading = false
    var capabilities: DeviceCapabilities?
    var importsMusicToApple75 = false
    var error: String?
    var jobTitle: String?
    var progress: TransferProgress?
    var history: [JobResult] = []
    var report: TransferReport?
    var audit: LibraryAudit?
    var previewCover: NSImage?
    var playing: String?
    var started: Date?
    var retry: (() -> Void)?

    @ObservationIgnored private var control: ProcessControl?
    @ObservationIgnored private var discovery: DeviceDiscoveryService?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var manual: [URL] = []
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var playbackObserver: NSObjectProtocol?
    @ObservationIgnored private let backend = AppleIPodBackend()
    @ObservationIgnored private let rockbox = RockboxBackend()

    var busy: Bool { jobTitle != nil }
    var canRestore: Bool { (capabilities?.writes == true || importsMusicToApple75) && !busy && !pending && !loading }
    var canWrite: Bool { capabilities?.writes == true && canRestore && (firmware == .rockbox || (library?.version ?? 0) > 0) }
    var canAppendApple75: Bool { importsMusicToApple75 && !busy && !pending && !loading }
    var key: DeviceKey? { current.flatMap { DeviceKey($0, firmware, library?.identity) } }

    func startDiscovery() {
        guard discovery == nil else { return }
        discovery = DeviceDiscoveryService { [weak self] in Task { @MainActor in self?.scan() } }
        scan()
    }

    func scan() {
        scanTask?.cancel()
        let manual = manual
        scanTask = Task {
            let found = await Task.detached(priority: .utility) { DeviceDiscoveryService.scan(manual: manual) }.value
            guard !Task.isCancelled else { return }
            devices = found
            if let device = current {
                if let attached = found.first(where: { $0.id == device.id }) {
                    current = attached
                } else {
                    if busy { control?.cancel() }
                    stopPlayback()
                    select(nil)
                }
            }
        }
    }

    func addMount() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.prompt = tr("Открыть iPod", "Open iPod")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let device = await Task.detached(priority: .userInitiated) { DeviceIdentificationService.mounted(at: url) }.value
            guard let device else {
                error = tr("В выбранной папке нет iPod_Control или .rockbox.", "The selected folder has neither iPod_Control nor .rockbox.")
                return
            }
            if !manual.contains(device.root) { manual.append(device.root) }
            if !devices.contains(where: { $0.id == device.id }) { devices.append(device) }
            select(device)
        }
    }

    func select(_ device: MountedDevice?, mode: DeviceFirmware? = nil) {
        loadTask?.cancel()
        stopPlayback()
        current = device
        library = nil
        photos = nil
        backups = []
        pending = false
        audit = nil
        previewCover = nil
        capabilities = nil
        importsMusicToApple75 = false
        loading = false
        guard let device else { return }
        let mode = mode ?? device.defaultFirmware
        firmware = mode
        loading = true
        loadTask = Task {
            let engine = backend
            let rockbox = rockbox
            let task = Task.detached(priority: .userInitiated) {
                try DeviceTransaction.requireMount(device)
                let library = try await mode == .apple ? engine.read(device) : rockbox.read(device)
                let eligible = mode == .apple && IPodDatabaseService.writeEligible(device.root, identity: library.identity)
                let caps = DeviceCapabilities.resolve(device, firmware: mode, identity: library.identity, writableDatabase: eligible)
                let apple75 = mode == .apple && !eligible &&
                    AppleMusicDatabase75.canAppend(at: device.root, identity: library.identity) &&
                    DeviceCapabilities.resolve(device, firmware: mode, identity: library.identity, writableDatabase: true).writes
                let key = DeviceKey(device, mode, library.identity)
                let available = key.map { BackupService.list($0, under: engine.store) } ?? []
                let pending = key.map { FileManager.default.fileExists(atPath:
                    DeviceTransaction(device: device, key: $0, store: engine.store).pending.path) } == true
                let photos = caps.photos ? try? await IPodPhotoService.library(device.root) : nil
                return (library, caps, available, pending, photos, apple75)
            }
            do {
                let (data, caps, available, hasPending, photos, apple75) = try await task.value
                guard !Task.isCancelled, self.current?.id == device.id else { return }
                self.library = data
                self.capabilities = caps
                self.backups = available
                self.pending = hasPending
                self.photos = photos
                self.importsMusicToApple75 = apple75
            } catch {
                // A failed library read must still expose recovery for the same
                // device, including a transaction interrupted between renames.
                let recovery = await Task.detached {
                    let identity = mode == .apple ? try? await IPodDatabaseService.identify(device.root) : nil
                    let key = DeviceKey(device, mode, identity)
                    let backups = key.map { BackupService.list($0, under: engine.store) } ?? []
                    let pending = key.map { FileManager.default.fileExists(atPath:
                        DeviceTransaction(device: device, key: $0, store: engine.store).pending.path) } == true
                    let canRestore = identity.map { IPodDatabaseService.writeEligible(device.root, identity: $0) } == true
                    return (identity, backups, pending, canRestore)
                }.value
                guard !Task.isCancelled, self.current?.id == device.id else { return }
                self.library = recovery.0.map { DeviceLibrary(name: device.name, version: 0, identity: $0, tracks: [], playlists: []) }
                self.backups = recovery.1
                self.pending = recovery.2
                self.capabilities = DeviceCapabilities.resolve(device, firmware: mode, identity: recovery.0, writableDatabase: recovery.3)
                self.error = error.localizedDescription
            }
            if !Task.isCancelled { self.loading = false }
        }
    }

    func transfer(_ files: [TransferInput], options: TransferOptions, completion: (() -> Void)? = nil) {
        guard let device = current else { return }
        let mode = firmware
        let title = options.dryRun ? tr("Предпросмотр импорта", "Import Preview") : tr("Импорт на iPod", "Transfer to iPod")
        let engine = backend
        let rockbox = rockbox
        run(title, reload: !options.dryRun, operation: { control, progress in
            let result = try await mode == .apple
                ? engine.transfer(files, options: options, to: device, control: control, progress: progress)
                : rockbox.transfer(files, options: options, to: device, control: control, progress: progress)
            return (tr("Копирование: \(result.copied) · Конвертация: \(result.converted) · Пропущено: \(result.skipped)",
                       "Copy: \(result.copied) · Convert: \(result.converted) · Skipped: \(result.skipped)"), result)
        }, completion: completion)
    }

    func edit(_ manifest: [String: Any], removing selected: [DeviceTrack] = []) {
        guard canWrite, firmware == .apple, let device = current, let library else { return }
        let backend = backend
        run(tr("Изменения медиатеки", "Library Changes"), reload: true) { control, progress in
            try await backend.edit(device, manifest: manifest, removing: selected, expected: library, control: control, progress: progress)
            return (tr("База обновлена.", "Library updated."), nil)
        }
    }

    func addEmbeddedArtwork(to tracks: [DeviceTrack]) {
        guard canAppendApple75, let device = current else { return }
        let ids = Set(tracks.map(\.id))
        let engine = backend
        run(tr("Добавление обложек", "Add Artwork"), reload: true) { control, progress in
            let count = try await engine.addEmbeddedArtwork(to: ids, on: device, control: control, progress: progress)
            return (tr("Добавлено обложек: \(count)", "Added artwork: \(count)"), nil)
        }
    }

    func importPhotos(_ urls: [URL], album: String, originals: Bool, dryRun: Bool, completion: (() -> Void)? = nil) {
        guard let device = current, firmware == .apple, dryRun || canWrite else { return }
        let backend = backend
        run(dryRun ? tr("Предпросмотр фотографий", "Photo Preview") : tr("Импорт фотографий", "Import Photos"),
            reload: !dryRun, operation: { control, progress in
                let count = try await backend.photos(urls.map { .init(url: $0) }, to: device, album: album,
                    originals: originals, dryRun: dryRun, control: control, progress: progress)
                let lines = [tr("Фото: \(count) · Альбом «\(album)»", "Photos: \(count) · Album “\(album)”")]
                return (lines[0], dryRun ? TransferReport(lines: lines, copied: count) : nil)
            }, completion: completion)
    }

    func export(_ tracks: [DeviceTrack], playlists: [DevicePlaylist]) {
        guard let device = current, !busy, let destination = chooseFolder(tr("Экспортировать", "Export")) else { return }
        let mode = firmware
        run(tr("Экспорт с iPod", "Export from iPod"), reload: false) { control, progress in
            let count = try MediaTransferService.export(tracks: tracks, playlists: playlists, from: device,
                mode: mode, to: destination, control: control, progress: progress)
            return (tr("Экспортировано файлов: \(count)", "Exported \(count) files"), nil)
        }
    }

    func createBackup(full: Bool) {
        guard let device = current, let key else { return }
        let store = backend.store, mode = firmware
        run(tr("Резервное копирование", "Backup"), reload: true) { control, _ in
            let lease = try DeviceLease(key, root: store)
            defer { withExtendedLifetime(lease) {} }
            let paths = try BackupService.paths(device, firmware: mode, full: full)
            let backup = try BackupService.backup(device, key: key, kind: full ? .full : .quick, root: store,
                                                  paths: paths, control: control)
            return (tr("Сохранено файлов: \(backup.files.count)", "Saved \(backup.files.count) files"), nil)
        }
    }

    func exportBackup(_ backup: DeviceBackup) {
        guard let device = current, let location = chooseFolder(tr("Экспортировать", "Export")) else { return }
        let store = backend.store
        run(tr("Экспорт резервной копии", "Export Backup"), reload: false) { control, _ in
            let target = location.resolvingSymlinksInPath()
            guard !target.path.hasPrefix(device.root.path + "/"), target.path != device.root.path,
                  MountIdentity(target)?.number != device.mount.number || !device.isMountRoot else {
                throw IPodError(tr("Выберите папку вне iPod.", "Choose a destination outside the iPod."))
            }
            try BackupService.export(backup, root: store, to: target, control: control)
            return (tr("Копия экспортирована.", "Backup exported."), nil)
        }
    }

    func recover() {
        guard let device = current, let key, pending, !device.isReadOnly, device.isPhysicalExternal else { return }
        let store = backend.store
        run(tr("Восстановление операции", "Recover Operation"), reload: true) { _, _ in
            let lease = try DeviceLease(key, root: store)
            defer { withExtendedLifetime(lease) {} }
            try RecoveryService.recover(.init(device: device, key: key, store: store))
            return (tr("Операция восстановлена.", "Recovery complete."), nil)
        }
    }

    func restore(_ backup: DeviceBackup) {
        guard let device = current, firmware == .apple, canRestore else { return }
        let backend = backend
        run(tr("Восстановление копии", "Restore Backup"), reload: true) { control, progress in
            try await backend.restore(backup.id, to: device, control: control, progress: progress)
            return (tr("Копия восстановлена.", "Backup restored."), nil)
        }
    }

    func eject() {
        guard let device = current, !busy else { return }
        stopPlayback()
        Task {
            do {
                try await DeviceEjectService.eject(device)
                scan()
            } catch { self.error = error.localizedDescription }
        }
    }

    func cover(_ track: DeviceTrack?) {
        previewCover = nil
        guard let track, let device = current, !busy else { return }
        let mode = firmware
        Task {
            let data = await Task.detached {
                if mode == .apple { return try? await IPodArtworkService.thumbnail(for: track, device: device) }
                guard let url = try? track.mediaURL(in: device, firmware: mode) else { return nil as Data? }
                let folder = url.deletingLastPathComponent()
                for name in RockboxBackend.coverNames.sorted() {
                    let path = folder.appendingPathComponent(name)
                    if let image = try? DeviceFiles.resolve(name, under: folder, mustExist: true),
                       ((try? DeviceFiles.size(path)) ?? .max) < 10 * 1024 * 1024 {
                        return try? Data(contentsOf: image)
                    }
                }
                return nil
            }.value
            if current?.id == device.id, self.previewCoverRequest == track.id { previewCover = data.flatMap(NSImage.init(data:)) }
        }
        previewCoverRequest = track.id
    }

    @ObservationIgnored private var previewCoverRequest: String?

    func play(_ track: DeviceTrack) {
        guard let device = current, !busy else { return }
        if playing == track.id { stopPlayback(); return }
        stopPlayback()
        do {
            let url = try track.mediaURL(in: device, firmware: firmware)
            let player = AVPlayer(url: url)
            self.player = player
            playing = track.id
            if let item = player.currentItem {
                playbackObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                    object: item, queue: .main) { [weak self] _ in Task { @MainActor in self?.stopPlayback() } }
            }
            player.play()
        } catch { self.error = error.localizedDescription }
    }

    func stopPlayback() {
        player?.pause()
        player = nil
        playing = nil
        if let playbackObserver { NotificationCenter.default.removeObserver(playbackObserver) }
        playbackObserver = nil
    }

    func auditLibrary() {
        guard let device = current, let library, !busy else { return }
        let mode = firmware
        Task {
            let result = await Task.detached(priority: .utility) { LibraryAudit.check(library, on: device, mode: mode) }.value
            if self.current?.id == device.id { audit = result }
        }
    }

    func cancel() { control?.cancel() }

    func chooseFolder(_ title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = title
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func run(_ title: String, reload: Bool,
                     operation: @escaping (ProcessControl, (TransferProgress) -> Void) async throws -> (String, TransferReport?),
                     completion: (() -> Void)? = nil) {
        guard !busy else { return }
        stopPlayback()
        let control = ProcessControl()
        let id = current?.id
        let mode = firmware
        self.control = control
        jobTitle = title
        started = .now
        progress = .init(phase: title)
        report = nil
        retry = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    let value = try await operation(control) { [weak self] update in
                        Task { @MainActor in
                            guard let self, self.control === control else { return }
                            if update.bytes > 0 && self.progress?.bytes == 0 { self.started = .now }
                            self.progress = update
                        }
                    }
                    return Result<(String, TransferReport?), Error>.success(value)
                } catch {
                    return .failure(error)
                }
            }.value
            self.control = nil
            let wasCancelled = control.isCancelled
            jobTitle = nil
            progress = nil
            started = nil
            switch result {
            case .success(let value):
                report = value.1
                history.insert(.init(title: title, summary: value.0, failed: false), at: 0)
                completion?()
            case .failure(let issue):
                let cancelled = issue is CancellationError
                let text = cancelled ? tr("Операция отменена.", "Operation cancelled.") : issue.localizedDescription
                if !cancelled { error = text }
                history.insert(.init(title: title, summary: text, failed: !cancelled), at: 0)
                if !wasCancelled {
                    retry = { [weak self] in
                        guard self?.current?.id == id, self?.firmware == mode else { return }
                        self?.run(title, reload: reload, operation: operation, completion: completion)
                    }
                }
            }
            if reload, let device = current, device.id == id { select(device, mode: mode) }
            scan()
        }
    }
}

struct LibraryAudit {
    let duplicates: Set<String>
    let missing: Set<String>
    let unregistered: [String]

    static func check(_ library: DeviceLibrary, on device: MountedDevice, mode: DeviceFirmware) -> Self {
        let matches = Dictionary(grouping: library.tracks, by: \.fingerprint).values
            .filter { $0.count > 1 }.flatMap { $0.map(\.id) }
        let missing = library.tracks.filter { (try? $0.mediaURL(in: device, firmware: mode)) == nil }.map(\.id)
        let registered = Set(library.tracks.compactMap { try? DeviceFiles.trackPath($0.path).lowercased() })
        let source = DeviceFiles.directory(device.root, "iPod_Control/Music")
        let extra: [String] = mode == .apple ? (source.flatMap { try? DeviceFiles.files($0, under: device.root, strict: false) } ?? [])
            .filter { !registered.contains($0.lowercased()) && !$0.split(separator: "/").contains(where: { $0.hasPrefix(".") }) } : []
        return .init(duplicates: Set(matches), missing: Set(missing), unregistered: extra)
    }
}
