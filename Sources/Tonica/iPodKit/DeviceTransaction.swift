import CryptoKit
import Darwin
import Foundation

struct DeviceKey: Codable, Equatable {
    let value: String
    let lockValue: String
    let model: String
    let firmware: String

    init?(_ device: MountedDevice, _ mode: DeviceFirmware, _ identity: DatabaseIdentity?) {
        guard let id = [device.usbSerial, identity?.serial, device.volumeID].compactMap({ $0 }).first(where: { !$0.isEmpty })
        else { return nil }
        model = mode == .apple ? identity?.model ?? "unknown" : "Rockbox"
        firmware = mode.rawValue
        value = Self.hash("\(model)\0\(id)\0\(firmware)")
        lockValue = Self.hash(device.volumeID ?? device.usbSerial ?? id)
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct DeviceBackup: Codable, Identifiable {
    struct File: Codable {
        let path: String
        let sha256: String
        let size: Int64
    }

    enum Kind: String, Codable { case quick, full, transaction }
    let id: UUID
    let device: DeviceKey
    let date: Date
    let kind: Kind
    let files: [File]
}

enum BackupService {
    static var defaultRoot: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Tonica/Devices", isDirectory: true)
    }

    static func folder(_ key: DeviceKey, under root: URL) -> URL {
        root.appendingPathComponent(key.value, isDirectory: true)
    }

    static func backupFolder(_ id: UUID, key: DeviceKey, under root: URL) -> URL {
        folder(key, under: root).appendingPathComponent("Backups/\(id.uuidString)", isDirectory: true)
    }

    static func backup(_ device: MountedDevice, key: DeviceKey, kind: DeviceBackup.Kind,
                       root: URL, paths: [String], control: ProcessControl?) throws -> DeviceBackup {
        try DeviceTransaction.requireMount(device)
        let id = UUID()
        let dir = backupFolder(id, key: key, under: root)
        try DeviceFiles.manager.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var success = false
        defer { if !success { try? DeviceFiles.manager.removeItem(at: dir) } }
        var entries: [DeviceBackup.File] = []
        for relative in paths {
            try control?.check()
            try DeviceTransaction.requireMount(device)
            let source = try DeviceFiles.resolve(relative, under: device.root, mustExist: true)
            let sha = try DeviceFiles.digest(source, control: control)
            let target = try DeviceFiles.resolve("Files/" + relative, under: dir)
            try DeviceFiles.copy(source, target, control: control)
            guard try DeviceFiles.digest(target, control: control) == sha else { throw DeviceTransaction.changed }
            entries.append(.init(path: relative, sha256: sha, size: try DeviceFiles.size(target)))
        }
        let manifest = DeviceBackup(id: id, device: key, date: .now, kind: kind, files: entries)
        try DeviceFiles.write(manifest, to: dir.appendingPathComponent("Manifest.json"))
        success = true
        return manifest
    }

    static func list(_ key: DeviceKey, under root: URL) -> [DeviceBackup] {
        let dir = folder(key, under: root).appendingPathComponent("Backups")
        let children = (try? DeviceFiles.manager.contentsOfDirectory(atPath: dir.path)) ?? []
        return children.compactMap(UUID.init(uuidString:)).compactMap { try? load($0, key: key, root: root) }
            .sorted { $0.date > $1.date }
    }

    static func load(_ id: UUID, key: DeviceKey, root: URL) throws -> DeviceBackup {
        let directory = backupFolder(id, key: key, under: root)
        let backup = try JSONDecoder().decode(DeviceBackup.self, from: Data(contentsOf: directory.appendingPathComponent("Manifest.json")))
        guard backup.device == key, backup.id == id, Set(backup.files.map(\.path)).count == backup.files.count else {
            throw IPodError(tr("Копия принадлежит другому устройству.", "This backup belongs to a different device."))
        }
        return backup
    }

    static func file(_ path: String, from backup: DeviceBackup, root: URL) throws -> URL {
        try DeviceFiles.resolve("Files/" + path, under: backupFolder(backup.id, key: backup.device, under: root), mustExist: true)
    }

    static func paths(_ device: MountedDevice, firmware: DeviceFirmware, full: Bool) throws -> [String] {
        if firmware == .rockbox {
            return full ? try RockboxBackend.mediaFiles(device.root) : []
        }
        var folders = ["iPod_Control/iTunes", "iPod_Control/Artwork", "iPod_Control/Device", "Photos"]
        if full { folders.append("iPod_Control/Music") }
        var result: [String] = []
        for name in folders {
            let item = try DeviceFiles.resolve(name, under: device.root)
            guard DeviceFiles.manager.fileExists(atPath: item.path) else { continue }
            let paths = try DeviceFiles.files(item, under: device.root)
            result += full ? paths : paths.filter { !$0.lowercased().hasPrefix("photos/full resolution/") }
        }
        return result.sorted()
    }

    static func export(_ backup: DeviceBackup, root: URL, to destination: URL, control: ProcessControl) throws {
        let source = backupFolder(backup.id, key: backup.device, under: root)
        let final = destination.appendingPathComponent("Tonica-\(backup.id.uuidString)")
        let temporary = destination.appendingPathComponent(".tonica-\(UUID().uuidString)")
        try DeviceFiles.manager.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? DeviceFiles.manager.removeItem(at: temporary) }
        for path in try DeviceFiles.files(source, under: source) {
            try DeviceFiles.copy(try DeviceFiles.resolve(path, under: source, mustExist: true),
                                 try DeviceFiles.resolve(path, under: temporary), control: control)
        }
        try DeviceFiles.manager.moveItem(at: temporary, to: final)
    }
}

final class DeviceLease {
    private let fd: Int32
    init(_ key: DeviceKey, root: URL) throws {
        let folder = root.appendingPathComponent("Locks", isDirectory: true)
        try DeviceFiles.manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(folder.appendingPathComponent(key.lockValue + ".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            close(descriptor)
            throw IPodError(tr("Другая операция уже работает с этим iPod.", "Another operation is using this iPod."))
        }
        fd = descriptor
    }
    deinit { close(fd) }
}

struct DeviceJournal: Codable {
    struct Item: Codable {
        let path: String
        let before: String?
        let after: String?
        let size: Int64
    }
    let id: UUID
    let device: DeviceKey
    let backup: UUID
    let items: [Item]
    var committed: Bool
}

struct DeviceTransaction {
    let device: MountedDevice
    let key: DeviceKey
    let store: URL

    var pending: URL { BackupService.folder(key, under: store).appendingPathComponent("Pending.json") }

    static var disconnected: IPodError {
        IPodError(tr("Устройство отключено или точка монтирования изменилась.", "The device disconnected or the mount changed."))
    }
    static var changed: IPodError {
        IPodError(tr("Файлы на iPod изменились во время операции. Обновите медиатеку.", "Files on the iPod changed during the operation. Refresh the library."))
    }

    static func requireMount(_ device: MountedDevice) throws {
        guard MountIdentity(device.root) == device.mount else { throw disconnected }
    }

    func requireNoJournal() throws {
        guard !DeviceFiles.manager.fileExists(atPath: pending.path) else {
            throw IPodError(tr("Сначала восстановите прерванную операцию в разделе резервных копий.",
                               "Recover the interrupted operation from Backups first."))
        }
    }

    static func availableBytes(at url: URL) throws -> Int64 {
        let attributes = try DeviceFiles.manager.attributesOfFileSystem(forPath: url.path)
        guard let size = (attributes[.systemFreeSize] as? NSNumber)?.int64Value else { throw POSIXError(.EIO) }
        return size
    }

    func apply(replacements: [(String, URL?)], baseline: [String: String], control: ProcessControl,
               progress: (String, Int) -> Void, afterItem: (Int) throws -> Void = { _ in }) throws -> Int {
        try requireNoJournal()
        try Self.requireMount(device)
        try control.check()
        var items: [DeviceJournal.Item] = []
        var sources: [String: URL] = [:]
        var usedPaths = Set<String>()
        for (requested, source) in replacements {
            let target = try DeviceFiles.resolve(requested, under: device.root)
            let relative = try DeviceFiles.relativePath(target, under: device.root)
            guard usedPaths.insert(relative.lowercased()).inserted else { throw Self.changed }
            let before = try digestIfPresent(target, control: control)
            guard before == baseline[relative.lowercased()] else { throw Self.changed }
            let after = try source.map { try DeviceFiles.digest($0, control: control) }
            if before == after { continue }
            items.append(.init(path: relative, before: before, after: after, size: try source.map(DeviceFiles.size) ?? 0))
            sources[relative] = source
        }
        guard !items.isEmpty else { return 0 }
        let required = items.reduce(Int64(0)) { $0 + $1.size }
        guard try Self.availableBytes(at: device.root) >= required + 2 * 1024 * 1024 else { throw insufficientSpace }
        let serviceFiles = try BackupService.paths(device, firmware: DeviceFirmware(rawValue: key.firmware) ?? .apple, full: false)
        var seen = Set<String>()
        let toBackUp = (serviceFiles + items.compactMap { $0.before == nil ? nil : $0.path })
            .filter { seen.insert($0.lowercased()).inserted }.sorted()
        let backup = try BackupService.backup(device, key: key, kind: .transaction, root: store, paths: toBackUp, control: control)
        let backedUp = Dictionary(uniqueKeysWithValues: backup.files.map { ($0.path.lowercased(), $0.sha256) })
        guard items.allSatisfy({ backedUp[$0.path.lowercased()] == $0.before }),
              baseline.allSatisfy({ backedUp[$0.key] == $0.value || !usedPaths.contains($0.key) }) else {
            throw Self.changed
        }
        try verifyBaseline(baseline, backup: backup, usedPaths: usedPaths)
        var journal = DeviceJournal(id: UUID(), device: key, backup: backup.id, items: items, committed: false)
        try DeviceFiles.write(journal, to: pending)
        do {
            for (index, item) in items.enumerated() {
                try control.check()
                try install(item, source: sources[item.path], journal: journal, rollback: false,
                            control: control, progress: { progress(item.path, $0) })
                try afterItem(index)
            }
            try Self.requireMount(device)
            for item in items {
                guard try digestIfPresent(DeviceFiles.resolve(item.path, under: device.root), control: control) == item.after
                else { throw Self.changed }
            }
            try control.check()
            journal.committed = true
            try DeviceFiles.write(journal, to: pending)
            try finish()
        } catch {
            if !journal.committed {
                do { try RecoveryService.recover(self) }
                catch {
                    throw IPodError(tr("Операция прервана. Подключите тот же iPod и откройте «Резервные копии» → «Восстановить операцию».",
                                       "Transfer interrupted. Reconnect the same iPod and use Backups → Recover Operation."))
                }
            }
            throw error
        }
        return items.count
    }

    private func verifyBaseline(_ baseline: [String: String], backup: DeviceBackup, usedPaths: Set<String>) throws {
        // Device-side play counts and OTG playlists affect parsing. A new service
        // file is also a conflict even when it was absent in the initial snapshot.
        let backedUp = Dictionary(uniqueKeysWithValues: backup.files.map { ($0.path.lowercased(), $0.sha256) })
        let services = backedUp.filter { path, _ in
            !usedPaths.contains(path) && !path.hasPrefix("ipod_control/music/") && !path.hasPrefix("photos/full resolution/")
        }
        if key.firmware == DeviceFirmware.apple.rawValue {
            guard services.allSatisfy({ baseline[$0.key] == $0.value }),
                  baseline.filter({ !$0.key.hasPrefix("ipod_control/music/") && !$0.key.hasPrefix("photos/full resolution/") })
                    .allSatisfy({ backedUp[$0.key] == $0.value }) else { throw Self.changed }
        }
    }

    func install(_ item: DeviceJournal.Item, source: URL?, journal: DeviceJournal, rollback: Bool,
                 control: ProcessControl?, progress: (Int) -> Void = { _ in }) throws {
        try Self.requireMount(device)
        let target = try DeviceFiles.resolve(item.path, under: device.root)
        let parent = target.deletingLastPathComponent()
        let temp = temporaryURL(for: item, target: target, journal: journal)
        let destinationHash = rollback ? item.before : item.after
        let expected = rollback ? item.after : item.before
        var current = try digestIfPresent(target, control: control)
        if rollback {
            let reservation = try hasReservation(current, item: item, target: target, journal: journal)
            if DeviceFiles.manager.fileExists(atPath: temp.path) { try DeviceFiles.manager.removeItem(at: temp) }
            if current == destinationHash { return }
            if reservation {
                try DeviceFiles.manager.removeItem(at: target)
                DeviceFiles.syncDirectory(parent)
                if destinationHash == nil { return }
                current = nil
            }
        }
        guard current == expected else { throw Self.changed }
        if let source {
            try DeviceFiles.copy(source, temp, control: control, progress: progress)
            try Self.requireMount(device)
            guard try DeviceFiles.digest(temp, control: control) == destinationHash,
                  try digestIfPresent(target, control: control) == expected
            else { throw Self.changed }
            try control?.check()
            if expected == nil {
                if renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                    guard errno == ENOTSUP else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                    // macOS FAT cannot honor RENAME_EXCL. Claim the target with
                    // O_EXCL before replacing the claim using plain rename.
                    try reserve(target, marker: marker(for: journal))
                    try Self.requireMount(device)
                    guard try digestIfPresent(target, control: control) == Self.digest(marker(for: journal)) else { throw Self.changed }
                    try renameOver(temp, target)
                }
            } else {
                try renameOver(temp, target)
            }
        } else {
            try DeviceFiles.manager.removeItem(at: target)
        }
        DeviceFiles.syncDirectory(parent)
    }

    private func reserve(_ target: URL, marker: Data) throws {
        let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: marker)
        try handle.synchronize()
        DeviceFiles.syncDirectory(target.deletingLastPathComponent())
    }

    private func renameOver(_ source: URL, _ target: URL) throws {
        guard rename(source.path, target.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    private func marker(for journal: DeviceJournal) -> Data {
        Data(("Tonica transfer reservation " + journal.id.uuidString).utf8)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func temporaryURL(for item: DeviceJournal.Item, target: URL, journal: DeviceJournal) -> URL {
        let suffix = Self.digest(Data(item.path.utf8)).prefix(16)
        return target.deletingLastPathComponent().appendingPathComponent(".tonica-\(journal.id.uuidString)-\(suffix)")
    }

    func hasReservation(_ value: String?, item: DeviceJournal.Item, target: URL, journal: DeviceJournal) throws -> Bool {
        guard item.before == nil || item.after == nil,
              let value, let candidate = item.before ?? item.after else { return false }
        let marker = marker(for: journal)
        if Self.digest(marker) == value { return true }
        // A crash between O_EXCL and writing the complete marker can
        // leave a short prefix. Require the exact staged replacement too.
        let size = try DeviceFiles.size(target)
        guard size < marker.count,
              try digestIfPresent(temporaryURL(for: item, target: target, journal: journal)) == candidate else { return false }
        let prefix = try Data(contentsOf: target)
        return marker.starts(with: prefix)
    }

    func finish() throws {
        try DeviceFiles.manager.removeItem(at: pending)
        DeviceFiles.syncDirectory(pending.deletingLastPathComponent())
    }

    func digestIfPresent(_ url: URL, control: ProcessControl? = nil) throws -> String? {
        var file = stat()
        guard lstat(url.path, &file) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        guard file.st_mode & S_IFMT == S_IFREG else { throw Self.changed }
        return try DeviceFiles.digest(url, control: control)
    }

    var insufficientSpace: IPodError {
        IPodError(tr("На iPod недостаточно свободного места для записи и восстановления.",
                     "The iPod has insufficient free space for the transfer and recovery."))
    }
}

enum RecoveryService {
    static func recover(_ transaction: DeviceTransaction) throws {
        try DeviceTransaction.requireMount(transaction.device)
        let journal = try JSONDecoder().decode(DeviceJournal.self, from: Data(contentsOf: transaction.pending))
        guard journal.device == transaction.key else { throw DeviceTransaction.changed }
        if !journal.committed {
            let backup = try BackupService.load(journal.backup, key: transaction.key, root: transaction.store)
            // Validate every backup checksum and the current device state before restoring any file.
            for item in journal.items {
                let target = try DeviceFiles.resolve(item.path, under: transaction.device.root)
                let current = try transaction.digestIfPresent(target)
                let reserved = try transaction.hasReservation(current, item: item, target: target, journal: journal)
                guard current == item.before || current == item.after || reserved else { throw DeviceTransaction.changed }
                if let before = item.before {
                    let source = try BackupService.file(item.path, from: backup, root: transaction.store)
                    guard try DeviceFiles.digest(source) == before else { throw DeviceTransaction.changed }
                }
            }
            for item in journal.items.reversed() {
                let source = try item.before.map { _ in try BackupService.file(item.path, from: backup, root: transaction.store) }
                try transaction.install(item, source: source, journal: journal, rollback: true, control: nil)
            }
        }
        try transaction.finish()
    }
}
