import AppKit
import DiskArbitration
import IOKit
import Darwin
import Foundation

enum DeviceSupport: String {
    case verified = "Verified"
    case supported = "Supported"
    case experimental = "Experimental"
    case readOnly = "Read Only"
    case unsupported = "Unsupported"
}

struct DatabaseIdentity: Codable, Equatable {
    let model: String?
    let generation: String?
    let preset: String?
    let serial: String?
    let firmware: String?
    let artwork: Bool?
    let video: Bool?
    let photos: Bool?
    let podcasts: Bool?

    var videoPreset: DevicePreset? {
        guard let preset, ["ipod-5", "ipod-5.5"].contains(preset) else { return nil }
        return DeviceCatalog.byID[preset]
    }
}

struct MountedDevice: Identifiable, Equatable {
    let root: URL
    let name: String
    let filesystem: String
    let capacity: Int64
    let available: Int64
    let volumeID: String?
    let usbSerial: String?
    let isReadOnly: Bool
    let isPhysicalExternal: Bool
    let isMountRoot: Bool
    let bsdName: String?
    let mount: MountIdentity
    let apple: Bool
    let rockbox: Bool

    var id: String { "\(root.path)#\(mount.number)#\(mount.inode)" }
    var defaultFirmware: DeviceFirmware { apple ? .apple : .rockbox }
}

struct MountIdentity: Equatable {
    let number: Int32
    let inode: UInt64

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        number = info.st_dev
        inode = info.st_ino
    }
}

enum DeviceIdentificationService {
    static func mounted(at input: URL) -> MountedDevice? {
        let root = input.resolvingSymlinksInPath().standardizedFileURL
        guard let mount = MountIdentity(root),
              let values = try? root.resourceValues(forKeys: [.volumeURLKey, .volumeNameKey,
                    .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                    .volumeIsReadOnlyKey, .volumeIsInternalKey, .volumeIsLocalKey]) else { return nil }
        let apple = DeviceFiles.directory(root, "iPod_Control") != nil
        let rockbox = DeviceFiles.directory(root, ".rockbox") != nil
        guard apple || rockbox else { return nil }

        let isRoot = values.volume?.resolvingSymlinksInPath().standardizedFileURL.path == root.path
        let disk = isRoot ? DASessionCreate(nil).flatMap {
            DADiskCreateFromVolumePath(nil, $0, root as CFURL)
        } : nil
        let description = disk.flatMap { DADiskCopyDescription($0) } as? [String: Any]
        let bsd = disk.flatMap { DADiskGetBSDName($0) }.map(String.init(cString:))
        let physical = isRoot && values.volumeIsLocal == true && values.volumeIsInternal == false
            && disk.map { hasExternalHardware($0) } == true
        var info = statfs()
        let filesystem: String
        if statfs(root.path, &info) == 0 {
            filesystem = withUnsafeBytes(of: &info.f_fstypename) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
        } else {
            filesystem = ""
        }
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: root.path)
        return .init(root: root, name: description?[kDADiskDescriptionVolumeNameKey as String] as? String
                     ?? values.volumeName ?? root.lastPathComponent,
                     filesystem: filesystem,
                     capacity: (attributes?[.systemSize] as? NSNumber)?.int64Value ?? Int64(values.volumeTotalCapacity ?? 0),
                     available: (attributes?[.systemFreeSize] as? NSNumber)?.int64Value ?? Int64(values.volumeAvailableCapacity ?? 0),
                     volumeID: values.volumeUUIDString, usbSerial: disk.flatMap { usbSerial($0) },
                     isReadOnly: values.volumeIsReadOnly != false || !FileManager.default.isWritableFile(atPath: root.path),
                     isPhysicalExternal: physical, isMountRoot: isRoot, bsdName: bsd, mount: mount,
                     apple: apple, rockbox: rockbox)
    }

    private static func hasExternalHardware(_ disk: DADisk) -> Bool {
        let key = kDADiskDescriptionDeviceProtocolKey as String
        let slice = DADiskCopyDescription(disk) as? [String: Any]
        let whole = DADiskCopyWholeDisk(disk).flatMap { DADiskCopyDescription($0) } as? [String: Any]
        guard let transport = (slice?[key] ?? whole?[key]) as? String else { return false }
        let value = transport.lowercased()
        return value.contains("usb") || value.contains("firewire") || value.contains("ieee 1394")
    }

    private static func usbSerial(_ disk: DADisk) -> String? {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        var node = media
        while node != 0 {
            let vendor = IORegistryEntryCreateCFProperty(node, "idVendor" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber
            let product = IORegistryEntryCreateCFProperty(node, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            if vendor?.intValue == 0x05ac, product?.localizedCaseInsensitiveContains("iPod") == true {
                let serial = IORegistryEntryCreateCFProperty(node, "USB Serial Number" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                IOObjectRelease(node)
                return serial?.isEmpty == false ? serial : nil
            }
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent)
            IOObjectRelease(node)
            node = result == KERN_SUCCESS ? parent : 0
        }
        return nil
    }
}

final class DeviceDiscoveryService {
    private let session: DASession?
    private let context: UnsafeMutableRawPointer
    private let callback: Callback

    private final class Callback {
        let invoke: () -> Void
        init(_ invoke: @escaping () -> Void) { self.invoke = invoke }
    }

    init(changed: @escaping () -> Void) {
        callback = Callback(changed)
        context = Unmanaged.passUnretained(callback).toOpaque()
        session = DASessionCreate(nil)
        if let session {
            DARegisterDiskAppearedCallback(session, nil, { _, p in
                if let p { Unmanaged<Callback>.fromOpaque(p).takeUnretainedValue().invoke() }
            }, context)
            DARegisterDiskDisappearedCallback(session, nil, { _, p in
                if let p { Unmanaged<Callback>.fromOpaque(p).takeUnretainedValue().invoke() }
            }, context)
            DARegisterDiskDescriptionChangedCallback(session, nil,
                [kDADiskDescriptionVolumePathKey] as CFArray, { _, _, p in
                    if let p { Unmanaged<Callback>.fromOpaque(p).takeUnretainedValue().invoke() }
                }, context)
            DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        }
    }

    deinit {
        if let session { DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
    }

    static func scan(manual: [URL]) -> [MountedDevice] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [], options: []) ?? []
        var seen = Set<String>()
        return (volumes + manual).compactMap(DeviceIdentificationService.mounted)
            .filter { seen.insert($0.root.path).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct DeviceCapabilities {
    let support: DeviceSupport
    let writes: Bool
    let artwork: Bool
    let video: Bool
    let photos: Bool
    let podcasts: Bool

    static func resolve(_ device: MountedDevice, firmware: DeviceFirmware, identity: DatabaseIdentity?,
                        writableDatabase: Bool) -> Self {
        let physical = device.isPhysicalExternal && device.isMountRoot && !device.isReadOnly && (device.volumeID != nil || device.usbSerial != nil)
            && ["msdos", "hfs"].contains(device.filesystem)
        if firmware == .rockbox {
            return .init(support: physical ? .supported : .readOnly, writes: physical && device.rockbox,
                         artwork: true, video: false, photos: false, podcasts: false)
        }
        let eligible = identity?.videoPreset != nil
        return .init(support: eligible && writableDatabase ? .supported : .readOnly,
                     writes: eligible && physical && writableDatabase,
                     artwork: identity?.artwork == true, video: eligible && identity?.video == true,
                     photos: eligible && identity?.photos == true, podcasts: eligible && identity?.podcasts == true)
    }
}

enum DeviceEjectService {
    static func eject(_ device: MountedDevice) async throws {
        guard let bsd = device.bsdName, bsd.range(of: "^disk[0-9]+(s[0-9]+)*$", options: .regularExpression) != nil,
              device.isMountRoot, device.isPhysicalExternal, MountIdentity(device.root) == device.mount else {
            throw IPodError(tr("Не удалось определить внешний диск для извлечения.", "Could not identify the external disk to eject."))
        }
        let result = try await FFmpeg.run("/usr/sbin/diskutil", ["eject", "/dev/" + bsd], timeout: 30)
        guard result.status == 0 else {
            throw IPodError(tr("Извлечение не удалось. Закройте файлы на iPod и повторите.", "Eject failed. Close files on the iPod and retry."))
        }
    }
}
