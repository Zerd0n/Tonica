import Foundation

/// Appends AAC music to the unsigned, five-section Apple database used by iPod Video.
/// libgpod builds new records and sort indexes in a disposable copy. The Apple
/// header, existing records, playlist memberships and extra sections stay intact.
struct AppleMusicDatabase75 {
    static let path = "iPod_Control/iTunes/iTunesDB"

    private let header: Data
    private let sections: [Int: Data]
    private let tracks: [Data]
    private let albums: [Data]
    private let trackIDs: [Int]

    init(_ data: Data) throws {
        let database = try Self.parse(data)
        guard database.header.count == 244, database.header.word(12) == 1,
              database.header.word(16) == 0x75, database.header[48..<68].allSatisfy({ $0 == 0 }),
              database.header[88..<108].allSatisfy({ $0 == 0 }),
              database.header[114..<160].allSatisfy({ $0 == 0 }),
              database.order == [4, 1, 3, 2, 5] else { throw IPodDatabaseService.invalid }
        header = database.header
        sections = database.sections
        tracks = try Self.records(sections[1], list: "mhlt", record: "mhit")
        albums = try Self.records(sections[4], list: "mhla", record: "mhia")
        trackIDs = tracks.map { $0.word(16) }
        guard let first = tracks.first, tracks.count <= 20_000,
              Set(trackIDs).count == tracks.count, !trackIDs.contains(0),
              tracks.allSatisfy({ $0.word(4) == 624 && $0.word(0x18) == first.word(0x18)
                  && $0.word(0x90) == first.word(0x90) && $0[0x124..<0x12c] == first[0x124..<0x12c] }),
              first[24..<28] == Data(" A4M".utf8), first.word(0x90) == 0x3c,
              albums.allSatisfy({ $0.word(4) == 88 }) else { throw IPodDatabaseService.invalid }
        for type in [2, 3] {
            let records = try Self.records(sections[type], list: "mhlp", record: "mhyp")
            _ = try master(records)
        }
        _ = try Self.records(sections[5], list: "mhlp", record: "mhyp")
    }

    static func canAppend(at root: URL, identity: DatabaseIdentity) -> Bool {
        guard ["ipod-5", "ipod-5.5"].contains(identity.videoPreset?.id ?? ""),
              let layout = try? IPodDatabaseService.plainHeader(root), layout.version == 0x75,
              let db = try? DeviceFiles.resolve(path, under: root, mustExist: true),
              (try? DeviceFiles.size(db)).map({ $0 <= 32 * 1024 * 1024 }) == true,
              let bytes = try? Data(contentsOf: db), let original = try? Self(bytes) else { return false }
        for path in ["iPod_Control/iTunes/iTunesCDB", "iPod_Control/iTunes/iTunes Library.itlp",
                     "iPod_Control/Device/HashInfo", "iPod_Control/Device/SysInfoExtended"] {
            guard let url = try? DeviceFiles.resolve(path, under: root),
                  !FileManager.default.fileExists(atPath: url.path) else { return false }
        }
        guard let sd = try? DeviceFiles.resolve("iPod_Control/iTunes/iTunesSD", under: root) else { return false }
        if !FileManager.default.fileExists(atPath: sd.path) { return true }
        // A leftover first-generation Shuffle library is independent of this
        // Video library. Refuse other companion formats and leave this file alone.
        guard let size = try? DeviceFiles.size(sd), let handle = try? FileHandle(forReadingFrom: sd) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 18), prefix.count == 18,
              prefix[3..<9] == Data([1, 6, 0, 0, 0, 18]) else { return false }
        let count = Int(prefix[0]) << 16 | Int(prefix[1]) << 8 | Int(prefix[2])
        return count != original.tracks.count && size == 18 + Int64(count) * 558
    }

    func appending(from generated: Data, original: DeviceLibrary, staged: DeviceLibrary,
                   adding newPaths: Set<String>) throws -> Data {
        let generatedSections = try Self.parse(generated).sections
        let generatedTracks = try Self.records(generatedSections[1], list: "mhlt", record: "mhit")
        let generatedAlbums = try Self.records(generatedSections[4], list: "mhla", record: "mhia")
        let albumByID = try Self.index(generatedAlbums, at: 16)
        guard original.tracks.map(\.id) == trackIDs.map(String.init),
              staged.tracks.count == generatedTracks.count, generatedTracks.count == tracks.count + newPaths.count,
              generatedTracks.count <= 20_000, Set(original.tracks.map(\.path)).count == tracks.count,
              Set(staged.tracks.map(\.path)).count == staged.tracks.count else { throw IPodDatabaseService.invalid }
        let oldOrdinals = Dictionary(uniqueKeysWithValues: original.tracks.enumerated().map { ($0.element.path, $0.offset) })
        let existingMaster = try master(Self.records(sections[3], list: "mhlp", record: "mhyp"))
        let knownIDs = tracks.flatMap { track in [track.word(16), track.word(0x120), track.word(0x1e0), track.word(0x1f4)] }
            + albums.map { $0.word(16) } + existingMaster.items.map { $0.word(20) }
        var nextID = (knownIDs.max() ?? 0) + 1
        guard nextID < Int(Int32.max) - newPaths.count * 6 else { throw IPodDatabaseService.invalid }
        func allocateID() -> Int { defer { nextID += 1 }; return nextID }
        func albumKey(_ track: DeviceTrack) -> [String] {
            [track.albumArtist.isEmpty ? track.artist : track.albumArtist, track.album]
        }
        var albumIDs: [[String]: Int] = [:]
        var artistIDs: [String: Int] = [:]
        var composerIDs: [String: Int] = [:]
        for (track, row) in zip(original.tracks, tracks) {
            albumIDs[albumKey(track)] = row.word(0x120)
            artistIDs[track.artist] = row.word(0x1e0)
            composerIDs[track.composer] = row.word(0x1f4)
        }
        guard let template = tracks.first else { throw IPodDatabaseService.invalid }
        var newTracks: [Data] = []
        var newAlbums: [Data] = []
        var ordinals: [Int] = []
        var persistentIDs = Set(original.tracks.map(\.persistentID))
        for (track, row) in zip(staged.tracks, generatedTracks) {
            guard String(row.word(16)) == track.id else { throw IPodDatabaseService.invalid }
            if let ordinal = oldOrdinals[track.path] {
                ordinals.append(ordinal)
                continue
            }
            guard newPaths.contains(track.path), track.category == .music, track.path.hasSuffix(".m4a"),
                  persistentIDs.insert(track.persistentID).inserted,
                  row.word(4) == 0x248, row.word(24) == template.word(24) else { throw IPodDatabaseService.invalid }
            var record = Data(row.prefix(0x248))
            record.append(Data(repeating: 0, count: 624 - 0x248))
            record.append(row.dropFirst(0x248))
            record.setWord(4, 624)
            record.setWord(8, record.count)
            record.setWord(16, allocateID())
            record.setWord(0x90, template.word(0x90))
            record.replaceSubrange(0x124..<0x12c, with: template[0x124..<0x12c])
            let key = albumKey(track)
            if albumIDs[key, default: 0] == 0 {
                guard var album = albumByID[row.word(0x120)], album.word(4) == 88 else { throw IPodDatabaseService.invalid }
                let albumID = allocateID()
                albumIDs[key] = albumID
                album.setWord(16, albumID)
                album.replaceSubrange(0x20..<0x28, with: row[0x70..<0x78])
                newAlbums.append(album)
            }
            if !track.artist.isEmpty && artistIDs[track.artist, default: 0] == 0 { artistIDs[track.artist] = allocateID() }
            if !track.composer.isEmpty && composerIDs[track.composer, default: 0] == 0 { composerIDs[track.composer] = allocateID() }
            record.setWord(0x120, albumIDs[key, default: 0])
            record.setWord(0x1e0, artistIDs[track.artist, default: 0])
            record.setWord(0x1f4, composerIDs[track.composer, default: 0])
            ordinals.append(tracks.count + newTracks.count)
            newTracks.append(record)
        }
        guard newTracks.count == newPaths.count, Set(ordinals).count == generatedTracks.count else { throw IPodDatabaseService.invalid }
        guard let last = existingMaster.items.last, last.word(100) < Int(Int32.max) - newTracks.count * 5
        else { throw IPodDatabaseService.invalid }
        let newMemberships = newTracks.enumerated().map { index, record in
            var item = last
            item.setWord(20, allocateID())
            item.setWord(24, record.word(16))
            item.setWord(100, last.word(100) + (index + 1) * 5)
            var id = UUID().uuid
            withUnsafeBytes(of: &id) {
                item.replaceSubrange(0x2c..<0x34, with: $0.prefix(8))
                item.replaceSubrange(0x3c..<0x44, with: $0.suffix(8))
            }
            return item
        }
        var result = header
        result.append(try Self.rebuild(sections[4], records: albums + newAlbums))
        result.append(try Self.rebuild(sections[1], records: tracks + newTracks))
        for type in [3, 2] {
            let old = try Self.records(sections[type], list: "mhlp", record: "mhyp")
            let generated = try Self.records(generatedSections[type], list: "mhlp", record: "mhyp")
            let playlist = try self.master(old)
            guard playlist.items == existingMaster.items, let generatedMaster = generated.first
            else { throw IPodDatabaseService.invalid }
            let indexes = try Self.sortIndexes(generatedMaster)
            var master = Data(playlist.record.prefix(playlist.record.word(4)))
            for var child in playlist.objects {
                if [52, 53].contains(child.word(12)) {
                    child = try Self.updateIndex(child, using: indexes, ordinals: ordinals, oldCount: tracks.count)
                }
                master.append(child)
            }
            for item in playlist.items { master.append(item) }
            for item in newMemberships { master.append(item) }
            master.setWord(8, master.count)
            master.setWord(16, staged.tracks.count)
            result.append(try Self.rebuild(sections[type], records: [master] + old.dropFirst()))
        }
        guard let extra = sections[5] else { throw IPodDatabaseService.invalid }
        result.append(extra)
        result.setWord(8, result.count)
        _ = try Self(result)
        return result
    }

    func addingArtwork(from generated: Data, to trackIDs: Set<String>) throws -> (database: Data, artworkIDs: Set<Data>) {
        let generatedTracks = try Self.records(Self.parse(generated).sections[1], list: "mhlt", record: "mhit")
        var artwork: [Data: Data] = [:]
        for track in generatedTracks {
            guard track.word(4) >= 0x164,
                  artwork.updateValue(track, forKey: Data(track[0x70..<0x78])) == nil else { throw IPodDatabaseService.invalid }
        }
        var updatedIDs = Set<Data>()
        let updated = try tracks.map { original in
            guard trackIDs.contains(String(original.word(16))) else { return original }
            let id = Data(original[0x70..<0x78])
            guard original[0xa4] != 1, let donor = artwork[id], donor[0xa4] == 1,
                  donor.word(0x160) > 0 else { throw IPodDatabaseService.invalid }
            var record = original
            for range in [0x7c..<0x7e, 0x80..<0x84, 0xa4..<0xa5, 0x160..<0x164] {
                record.replaceSubrange(range, with: donor[range])
            }
            updatedIDs.insert(id)
            return record
        }
        guard updatedIDs.count == trackIDs.count else { throw IPodDatabaseService.invalid }
        var result = header
        for type in [4, 1, 3, 2, 5] {
            guard let section = sections[type] else { throw IPodDatabaseService.invalid }
            result.append(try type == 1 ? Self.rebuild(section, records: updated) : section)
        }
        return (result, updatedIDs)
    }

    static func artworkIDs(in generated: Data, for tracks: [DeviceTrack]) throws -> Set<Data> {
        let ids = Set(tracks.map(\.id))
        let newRecords = try records(parse(generated).sections[1], list: "mhlt", record: "mhit")
            .filter { ids.contains(String($0.word(16))) }
        guard newRecords.count == ids.count, newRecords.allSatisfy({ $0.word(4) >= 0x164 && $0[0xa4] == 1 })
        else { throw IPodDatabaseService.invalid }
        return Set(newRecords.map { Data($0[0x70..<0x78]) })
    }

    private func master(_ playlists: [Data]) throws -> (record: Data, objects: [Data], items: [Data]) {
        guard let record = playlists.first, record.word(4) == 184, record.word(16) == tracks.count,
              record[20] == 1 else { throw IPodDatabaseService.invalid }
        let children = try Self.chunks(record, from: 184)
        let objectCount = record.word(12)
        guard objectCount <= children.count else { throw IPodDatabaseService.invalid }
        let objects = Array(children.prefix(objectCount))
        let items = Array(children.dropFirst(objectCount))
        guard objects.allSatisfy({ $0.hasTag("mhod") }),
              items.allSatisfy({ $0.hasTag("mhip") && $0.count == 120 && $0.word(4) == 76 && $0.word(16) == 0
                  && $0[76..<80] == Data("mhod".utf8) && $0.word(88) == 100 }),
              items.map({ $0.word(24) }) == trackIDs else { throw IPodDatabaseService.invalid }
        return (record, objects, items)
    }

    private static func sortIndexes(_ master: Data) throws -> [[Int]: Data] {
        var indexes: [[Int]: Data] = [:]
        for child in try chunks(master, from: master.word(4)) where child.hasTag("mhod") && [52, 53].contains(child.word(12)) {
            guard child.count >= 40, indexes.updateValue(child, forKey: [child.word(12), child.word(24)]) == nil
            else { throw IPodDatabaseService.invalid }
        }
        return indexes
    }

    private static func updateIndex(_ original: Data, using indexes: [[Int]: Data], ordinals: [Int], oldCount: Int) throws -> Data {
        let kind = original.word(12)
        let sort = original.word(24)
        if var generated = indexes[[kind, sort]] {
            if kind == 52 {
                guard generated.count == 72 + 4 * ordinals.count else { throw IPodDatabaseService.invalid }
                let positions = stride(from: 72, to: generated.count, by: 4).map { generated.word($0) }
                guard Set(positions) == Set(ordinals.indices) else { throw IPodDatabaseService.invalid }
                for (offset, position) in positions.enumerated() { generated.setWord(72 + 4 * offset, ordinals[position]) }
            }
            return generated
        }
        // Apple Video adds indexes for categories unavailable to libgpod. All new
        // items are music, so they join the existing default group in these indexes.
        var continued = original
        if kind == 52 {
            guard [0x23, 0x24, 0x1d, 0x1e, 0x1f].contains(sort), original.count == 72 + 4 * oldCount,
                  original.word(28) == oldCount else { throw IPodDatabaseService.invalid }
            for index in oldCount..<ordinals.count {
                continued.append(Data(repeating: 0, count: 4))
                continued.setWord(continued.count - 4, index)
            }
            continued.setWord(8, continued.count)
            continued.setWord(28, ordinals.count)
        } else {
            guard sort == 0x1d, original.count == 52, original.word(28) == 1,
                  original.word(44) == 0, original.word(48) == oldCount else { throw IPodDatabaseService.invalid }
            continued.setWord(48, ordinals.count)
        }
        return continued
    }

    private static func parse(_ data: Data) throws -> (header: Data, order: [Int], sections: [Int: Data]) {
        guard data.hasTag("mhbd"), data.count == data.word(8), (52...244).contains(data.word(4)),
              data.word(4) <= data.count, (1...10).contains(data.word(20)) else { throw IPodDatabaseService.invalid }
        let records = try chunks(data, from: data.word(4))
        guard records.count == data.word(20), records.allSatisfy({ $0.hasTag("mhsd") && $0.word(4) == 96 })
        else { throw IPodDatabaseService.invalid }
        return (Data(data.prefix(data.word(4))), records.map { $0.word(12) }, try index(records, at: 12))
    }

    private static func index(_ records: [Data], at position: Int) throws -> [Int: Data] {
        var result: [Int: Data] = [:]
        for record in records {
            guard record.count >= position + 4, result.updateValue(record, forKey: record.word(position)) == nil
            else { throw IPodDatabaseService.invalid }
        }
        return result
    }

    private static func records(_ section: Data?, list: String, record: String) throws -> [Data] {
        guard let section, section.count >= 188, section[96..<100] == Data(list.utf8), section.word(100) == 92
        else { throw IPodDatabaseService.invalid }
        let children = try chunks(section, from: 188)
        guard children.count == section.word(104), children.allSatisfy({ $0.hasTag(record) })
        else { throw IPodDatabaseService.invalid }
        return children
    }

    private static func rebuild(_ section: Data?, records: [Data]) throws -> Data {
        guard let section, section.count >= 188 else { throw IPodDatabaseService.invalid }
        var result = Data(section.prefix(188))
        result.setWord(104, records.count)
        for child in records { result.append(child) }
        result.setWord(8, result.count)
        return result
    }

    fileprivate static func chunks(_ data: Data, from start: Int) throws -> [Data] {
        guard (0...data.count).contains(start) else { throw IPodDatabaseService.invalid }
        var offset = start
        var children: [Data] = []
        while offset < data.count {
            let size = data.word(offset + 8)
            let headerSize = data.word(offset + 4)
            guard headerSize >= 12, size >= headerSize, size <= data.count - offset else { throw IPodDatabaseService.invalid }
            children.append(Data(data[offset..<(offset + size)]))
            offset += size
        }
        return children
    }
}

/// Keeps the original Apple artwork records and verifies that existing thumbnail
/// pixels stay in place before accepting new records from a staged libgpod write.
struct AppleMusicArtwork75 {
    private static let folder = "iPod_Control/Artwork"
    private let original: URL

    init(stage: StageDirectory) throws {
        original = stage.work.appendingPathComponent("original-artwork", isDirectory: true)
        let folder = stage.root.appendingPathComponent(Self.folder, isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: original)
    }

    func finish(at root: URL, adding ids: Set<Data>, control: ProcessControl) throws -> [(String, URL?)] {
        let folder = root.appendingPathComponent(Self.folder, isDirectory: true)
        let generated = folder.appendingPathComponent("ArtworkDB")
        let fs = FileManager.default
        let before = try fs.contentsOfDirectory(atPath: original.path)
        let after = try fs.contentsOfDirectory(atPath: folder.path)
        guard Set(before).isSubset(of: Set(after)) else { throw IPodDatabaseService.invalid }
        var changes: [(String, URL?)] = []
        for name in after.sorted() where name != "ArtworkDB" {
            guard name.range(of: #"^F(1028|1029)_[1-9][0-9]*\.ithmb$"#, options: .regularExpression) != nil
            else { throw IPodDatabaseService.invalid }
            let new = folder.appendingPathComponent(name)
            if before.contains(name) {
                let old = original.appendingPathComponent(name)
                try Self.requireUnchangedPrefix(old, in: new, control: control)
                if try DeviceFiles.size(old) == DeviceFiles.size(new) { continue }
            }
            changes.append((Self.folder + "/" + name, new))
        }
        let bytes = try Data(contentsOf: generated)
        let donor = try Self.parse(bytes)
        let added = donor.images.filter { ids.contains(Data($0[20..<28])) }
        guard added.count == ids.count else { throw IPodDatabaseService.invalid }
        if before.contains("ArtworkDB") {
            let apple = try Self.parse(Data(contentsOf: original.appendingPathComponent("ArtworkDB")))
            let imageIDs = Set(apple.images.map { $0.word(16) })
            let newIDs = Set(added.map { $0.word(16) })
            guard newIDs.count == ids.count, imageIDs.isDisjoint(with: newIDs), !newIDs.contains(0),
                  Set(apple.images.map { Data($0[20..<28]) }).isDisjoint(with: ids),
                  let maxID = newIDs.max(), maxID < Int(UInt32.max) else { throw IPodDatabaseService.invalid }
            var images = apple.imageSection
            for entry in added { images.append(entry) }
            images.setWord(8, images.count)
            images.setWord(104, apple.images.count + added.count)
            var database = apple.header + images + apple.remainingSections
            database.setWord(8, database.count)
            database.setWord(28, max(apple.header.word(28), maxID + 1))
            _ = try Self.parse(database)
            try database.write(to: generated, options: .atomic)
        } else {
            guard before.isEmpty, added.count == donor.images.count else { throw IPodDatabaseService.invalid }
        }
        changes.append((Self.folder + "/ArtworkDB", generated))
        return changes
    }

    private static func parse(_ data: Data) throws -> (header: Data, imageSection: Data, images: [Data], remainingSections: Data) {
        guard data.hasTag("mhfd"), data.word(4) == 132, data.word(8) == data.count, data.word(20) == 3
        else { throw IPodDatabaseService.invalid }
        let sections = try AppleMusicDatabase75.chunks(data, from: 132)
        guard sections.count == 3, sections.map({ $0.word(12) }) == [1, 2, 3],
              sections.allSatisfy({ $0.hasTag("mhsd") && $0.word(4) == 96 && $0.count >= 188 }),
              sections[0][96..<100] == Data("mhli".utf8), sections[0].word(100) == 92,
              sections[1][96..<100] == Data("mhla".utf8), sections[1].word(104) == 0,
              sections[2][96..<100] == Data("mhlf".utf8) else { throw IPodDatabaseService.invalid }
        let images = try AppleMusicDatabase75.chunks(sections[0], from: 188)
        guard images.count == sections[0].word(104),
              images.allSatisfy({ $0.hasTag("mhii") && $0.word(4) == 152 }),
              Set(images.map { $0.word(16) }).count == images.count else { throw IPodDatabaseService.invalid }
        return (Data(data.prefix(132)), sections[0], images, sections[1] + sections[2])
    }

    private static func requireUnchangedPrefix(_ old: URL, in new: URL, control: ProcessControl) throws {
        let original = try FileHandle(forReadingFrom: old)
        let updated = try FileHandle(forReadingFrom: new)
        defer { try? original.close(); try? updated.close() }
        while let block = try original.read(upToCount: 1024 * 1024), !block.isEmpty {
            try control.check()
            guard try updated.read(upToCount: block.count) == block else { throw IPodDatabaseService.invalid }
        }
    }
}

private extension Data {
    func hasTag(_ tag: String) -> Bool { prefix(4) == Data(tag.utf8) }

    func word(_ offset: Int) -> Int {
        guard offset >= 0, offset + 4 <= count else { return -1 }
        return Int(self[offset]) | Int(self[offset + 1]) << 8 | Int(self[offset + 2]) << 16 | Int(self[offset + 3]) << 24
    }

    mutating func setWord(_ offset: Int, _ value: Int) {
        for byte in 0..<4 { self[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
    }
}
