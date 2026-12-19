import SwiftUI
import UniformTypeIdentifiers

struct IPodDeviceView: View {
    @Environment(IPodManager.self) private var manager
    @Environment(AppModel.self) private var converter
    let device: MountedDevice
    let page: DevicePage

    @State private var draft: ImportDraft?
    @State private var edit: TrackEdit?
    @State private var playlistEdit: PlaylistEdit?
    @State private var coverSearch: Track?
    @State private var showCoverSearch = false
    @State private var coverTrack: DeviceTrack?
    @State private var askDelete = false
    @State private var askRecovery = false
    @State private var restore: DeviceBackup?
    @State private var askRestore = false
    @State private var selection = Set<String>()
    @State private var search = ""
    @State private var group = ""
    @State private var genre = ""
    @State private var composer = ""
    @State private var auditFilter = AuditFilter.all
    @State private var showUnregistered = false
    @State private var sort = [KeyPathComparator(\DeviceTrack.title)]
    @State private var dropTarget = false

    private enum AuditFilter: String, CaseIterable {
        case all, duplicates, missing
        var title: String {
            switch self {
            case .all: tr("Все треки", "All Tracks")
            case .duplicates: tr("Возможные дубликаты", "Possible Duplicates")
            case .missing: tr("Отсутствующие файлы", "Missing Files")
            }
        }
    }

    private var library: DeviceLibrary? { manager.library }
    private var actions: Bool { !manager.busy && !converter.isConverting && !manager.loading }
    private var writable: Bool { actions && manager.canWrite }
    private var importable: Bool {
        actions && (page.category != nil || page == .photos) &&
        (manager.firmware == .rockbox || library?.identity.videoPreset != nil)
    }

    var body: some View {
        Group {
            if manager.loading && library == nil && ![.backups, .settings].contains(page) {
                ProgressView(tr("Чтение iPod…", "Reading iPod…"))
            } else {
                switch page {
                case .overview: overview
                case .photos: photoLibrary
                case .backups: backupList
                case .settings: settings
                default: libraryTable
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(page.title)
        .toolbar {
            ToolbarItemGroup {
                if importable {
                    Button { pickImports() } label: { Label(tr("Добавить…", "Add…"), systemImage: "plus") }
                        .keyboardShortcut("i", modifiers: [.command, .shift])
                    if page.category == .music {
                        Button { importConvertedOutputs() } label: {
                            Label(tr("Из конвертера", "From Converter"), systemImage: "arrow.down.to.line")
                        }
                        .disabled(converter.iPodTransferOutputs.isEmpty)
                        .help(tr("Перенести готовые файлы конвертации", "Transfer completed conversion files"))
                        if manager.importsMusicToApple75 {
                            Button { manager.addEmbeddedArtwork(to: artworkTargets) } label: {
                                Label(tr("Добавить обложки из файлов", "Add Artwork from Files"), systemImage: "photo.badge.plus")
                            }
                            .disabled(!manager.canAppendApple75 || artworkTargets.isEmpty)
                            .help(tr("Добавить встроенные обложки к трекам без обложки", "Add embedded artwork to tracks missing artwork"))
                        }
                    }
                }
                if let tracks = library?.tracks, !tracks.isEmpty {
                    Menu {
                        Button(tr("Экспортировать всю медиатеку…", "Export Entire Library…")) {
                            manager.export(tracks, playlists: library?.playlists ?? [])
                        }
                        if !visible.isEmpty && ![.overview, .settings, .backups, .photos].contains(page) {
                            Button(tr("Экспортировать текущий список…", "Export This View…")) {
                                manager.export(visible, playlists: selectedPlaylist.map { [$0] } ?? [])
                            }
                        }
                        if !chosen.isEmpty {
                            Button(tr("Экспортировать выбранные…", "Export Selection…")) {
                                manager.export(chosen, playlists: selectedPlaylist.map { [$0] } ?? [])
                            }
                        }
                    } label: { Label(tr("Экспорт", "Export"), systemImage: "square.and.arrow.up") }
                    .disabled(!actions)
                }
                Button { manager.select(device, mode: manager.firmware) } label: {
                    Label(tr("Обновить", "Refresh"), systemImage: "arrow.clockwise")
                }.disabled(!actions)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            guard importable, !providers.isEmpty else { return false }
            loadURLs(from: providers) { urls in draft = makeDraft(urls.map { .init(url: $0) }) }
            return true
        }
        .overlay {
            if dropTarget && importable {
                RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, style: .init(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.06)).padding(8).allowsHitTesting(false)
            }
        }
        .sheet(item: $draft) { item in
            IPodImportView(draft: item, preset: library?.identity.videoPreset)
        }
        .sheet(isPresented: $showUnregistered) {
            VStack(alignment: .leading, spacing: 12) {
                Text(tr("Файлы вне медиатеки", "Unregistered Files")).font(.headline)
                List(manager.audit?.unregistered ?? [], id: \.self) { Text($0).textSelection(.enabled) }
                HStack {
                    Spacer()
                    Button(tr("Закрыть", "Close")) { showUnregistered = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(16).frame(width: 520, height: 330)
        }
        .sheet(item: $edit) { item in
            EditDeviceTrack(item: item) { fields in
                manager.edit(["edits": [["id": item.track.id, "tags": fields]]])
            }
        }
        .sheet(item: $playlistEdit) { item in
            EditDevicePlaylist(item: item) { name, members in
                var changes: [String: Any] = ["name": name, "tracks": members]
                if let existing = item.playlist { changes["id"] = existing.id }
                manager.edit(["playlists": [changes]])
            }
        }
        .sheet(isPresented: $showCoverSearch) {
            if let coverSearch, let coverTrack {
                CoverSearchView(targets: [coverSearch]) { url in
                    manager.edit(["edits": [["id": coverTrack.id, "cover": url.path]]])
                }
            }
        }
        .confirmationDialog(tr("Удалить выбранные треки с iPod?", "Delete Selected Tracks from the iPod?"),
                            isPresented: $askDelete) {
            Button(tr("Удалить \(chosen.count)", "Delete \(chosen.count)"), role: .destructive) {
                manager.edit([:], removing: chosen)
                selection.removeAll()
            }
        } message: { Text(tr("Tonica сначала сохранит копию базы и удаляемых файлов.", "Tonica will back up the database and deleted files first.")) }
        .confirmationDialog(tr("Восстановить прерванную операцию?", "Recover the Interrupted Operation?"), isPresented: $askRecovery) {
            Button(tr("Восстановить", "Recover"), action: manager.recover)
        }
        .confirmationDialog(tr("Восстановить выбранную копию?", "Restore the Selected Backup?"), isPresented: $askRestore) {
            if let restore { Button(tr("Восстановить", "Restore")) { manager.restore(restore) } }
        } message: { Text(tr("Медиатека вернётся к состоянию на момент копии.", "The iPod library will return to its state at the time of the backup.")) }
        .onChange(of: selection) { _, selected in
            manager.cover(selected.count == 1 ? chosen.first : nil)
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .center, spacing: 26) {
                    IPodIllustration()
                        .frame(width: 92, height: 143)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 9) {
                        Label(tr("Подключён", "Connected"), systemImage: "circle.fill")
                            .font(.caption.weight(.medium)).foregroundStyle(.green)
                        Text(library?.name.isEmpty == false ? library?.name ?? device.name : device.name)
                            .font(.largeTitle.weight(.semibold))
                        Text(library?.identity.videoPreset?.name ?? library?.identity.generation ?? device.name)
                            .foregroundStyle(.secondary)
                        if let firmware = library?.identity.firmware, !firmware.isEmpty { Text(firmware).font(.callout.monospaced()) }
                    }
                    Spacer()
                    Button { manager.eject() } label: { Label(tr("Извлечь", "Eject"), systemImage: "eject") }
                        .disabled(!actions || !device.isPhysicalExternal)
                }
                Divider()
                storage
                Divider()
                HStack(spacing: 28) {
                    stat(tr("Треки", "Tracks"), library?.tracks.filter { !$0.category.video }.count)
                    stat(tr("Видео", "Videos"), library?.tracks.filter { $0.category.video }.count)
                    if manager.capabilities?.photos == true { stat(tr("Фотографии", "Photos"), manager.photos?.count) }
                }
                if manager.pending {
                    notice(tr("Требуется восстановление", "Recovery Required"),
                           tr("Откройте «Резервные копии», чтобы отменить незавершённую запись.", "Open Backups to recover the interrupted write."),
                           symbol: "exclamationmark.triangle")
                } else if importable {
                    notice(tr("Перетащите музыку на iPod", "Drop Music onto This iPod"),
                           tr("Добавьте треки, папки или M3U8, чтобы увидеть план переноса.", "Drop tracks, folders or M3U8 playlists to preview the transfer."),
                           symbol: "arrow.down.document")
                }
                if let report = manager.report {
                    Text(tr("Копирование: \(report.copied) · Конвертация: \(report.converted) · Пропущено: \(report.skipped)",
                            "Copy: \(report.copied) · Convert: \(report.converted) · Skipped: \(report.skipped)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(30)
        }
    }

    private var storage: some View {
        let used = min(device.capacity, max(0, device.capacity - device.available))
        let videos = min(used, library?.tracks.filter { $0.category.video }.reduce(0) { $0 + $1.size } ?? 0)
        let music = min(max(0, used - videos), library?.tracks.filter { !$0.category.video }.reduce(0) { $0 + $1.size } ?? 0)
        let categories: [(String, Color, Int64)] = [
            (tr("Музыка и аудио", "Music and Audio"), .pink, music),
            (tr("Видео", "Video"), .blue, videos),
            (tr("Прочее", "Other"), .gray, max(0, used - music - videos)),
            (tr("Свободно", "Free"), Color.secondary.opacity(0.25), max(0, device.available))]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("Накопитель", "Storage")).font(.headline)
                Spacer()
                Text(bytes(device.capacity)).foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.offset) { _, item in
                        item.1.frame(width: proxy.size.width * Double(item.2) / Double(max(1, device.capacity)))
                    }
                }
            }.frame(height: 12).clipShape(Capsule()).accessibilityHidden(true)
            HStack(spacing: 18) {
                ForEach(Array(categories.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) { Circle().fill(item.1).frame(width: 7, height: 7); Text(item.0) }
                        Text(bytes(item.2)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
            }.font(.caption)
        }
    }

    private var categoryTracks: [DeviceTrack] {
        let all = library?.tracks ?? []
        switch page {
        case .video: return all.filter { $0.category.video }
        case .podcasts: return all.filter { $0.category == .podcast || $0.category == .videoPodcast }
        case .audiobooks: return all.filter { $0.category == .audiobook }
        case .playlists: return all
        default: return all.filter { $0.category == .music }
        }
    }

    private var selectedPlaylist: DevicePlaylist? { library?.playlists.first { $0.id == group } }
    private var visible: [DeviceTrack] {
        var tracks = categoryTracks
        switch page {
        case .albums: if !group.isEmpty { tracks = tracks.filter { $0.album == group } }
        case .artists: if !group.isEmpty { tracks = tracks.filter { $0.artist == group } }
        case .playlists:
            if let selectedPlaylist {
                let byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
                var seen = Set<String>()
                tracks = selectedPlaylist.tracks.filter { seen.insert($0).inserted }.compactMap { byID[$0] }
            }
        default: break
        }
        if !genre.isEmpty { tracks = tracks.filter { $0.genre == genre } }
        if !composer.isEmpty { tracks = tracks.filter { $0.composer == composer } }
        if !search.isEmpty {
            tracks = tracks.filter {
                [$0.title, $0.artist, $0.album, $0.genre, $0.composer, $0.format].contains { $0.localizedStandardContains(search) }
            }
        }
        if let audit = manager.audit {
            if auditFilter == .duplicates { tracks = tracks.filter { audit.duplicates.contains($0.id) } }
            if auditFilter == .missing { tracks = tracks.filter { audit.missing.contains($0.id) } }
        }
        return selectedPlaylist == nil ? tracks.sorted(using: sort) : tracks
    }

    private var chosen: [DeviceTrack] { visible.filter { selection.contains($0.id) } }

    private var libraryTable: some View {
        VStack(spacing: 0) {
            libraryFilters
            Divider()
            HSplitView {
                ZStack {
                    Table(visible, selection: $selection, sortOrder: $sort) {
                        TableColumn(tr("Название", "Title"), value: \.title)
                        TableColumn(tr("Исполнитель", "Artist"), value: \.artist)
                        TableColumn(tr("Альбом", "Album"), value: \.album)
                        TableColumn(tr("Время", "Time"), value: \.duration) { track in
                            Text(track.duration > 0 ? track.durationText : "—").monospacedDigit()
                        }.width(55)
                        TableColumn(tr("Формат", "Format"), value: \.format).width(min: 68, ideal: 90)
                    }
                    .contextMenu(forSelectionType: String.self) { ids in
                        let tracks = visible.filter { ids.contains($0.id) }
                        if let track = tracks.first, tracks.count == 1 {
                            Button(tr("Воспроизвести", "Play")) { manager.play(track) }.disabled(!actions)
                            if writable && manager.firmware == .apple {
                                Button(tr("Редактировать данные…", "Edit Metadata…")) { edit = .init(track: track) }
                                Button(tr("Заменить обложку…", "Replace Artwork…")) { pickCover(track) }
                                Button(tr("Найти обложку в интернете…", "Find Artwork Online…")) { findCover(track) }
                                if track.hasArtwork {
                                    Button(tr("Убрать обложку", "Remove Artwork")) {
                                        manager.edit(["edits": [["id": track.id, "cover": NSNull()]]])
                                    }
                                }
                            }
                        }
                        if !tracks.isEmpty {
                            Button(tr("Экспортировать…", "Export…")) { manager.export(tracks, playlists: selectedPlaylist.map { [$0] } ?? []) }
                                .disabled(!actions)
                            if writable && manager.firmware == .apple {
                                Button(tr("Удалить…", "Delete…"), role: .destructive) {
                                    selection = ids
                                    askDelete = true
                                }
                            }
                        }
                    } primaryAction: { ids in
                        if ids.count == 1, let track = visible.first(where: { ids.contains($0.id) }), actions { manager.play(track) }
                    }
                    .onDeleteCommand { if writable && manager.firmware == .apple && !chosen.isEmpty { askDelete = true } }
                    if visible.isEmpty {
                        ContentUnavailableView(search.isEmpty ? tr("В списке нет треков", "No Tracks in This View")
                                                               : tr("Треки не найдены", "No Tracks Found"), systemImage: page.symbol)
                            .allowsHitTesting(false)
                    }
                }.frame(minWidth: 440)
                if chosen.count == 1, let track = chosen.first {
                    trackDetails(track).frame(minWidth: 210, idealWidth: 245, maxWidth: 330)
                }
            }
            HStack {
                Text(tr("Треки: \(visible.count) · Выбрано: \(chosen.count)", "Tracks: \(visible.count) · Selected: \(chosen.count)"))
                Spacer()
                if manager.playing != nil { Button(tr("Остановить", "Stop"), action: manager.stopPlayback) }
                if let audit = manager.audit {
                    Button(tr("Незарегистрированных: \(audit.unregistered.count)", "Unregistered: \(audit.unregistered.count)")) {
                        showUnregistered = true
                    }.buttonStyle(.link).disabled(audit.unregistered.isEmpty)
                }
            }.font(.caption).foregroundStyle(.secondary).padding(10)
        }
    }

    private var libraryFilters: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(tr("Поиск по медиатеке", "Search Library"), text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 270)
                if page == .albums || page == .artists {
                    let choices = page == .albums ? categoryTracks.map(\.album) : categoryTracks.map(\.artist)
                    filter(page.title, items: choices, selected: $group)
                }
                if page == .playlists {
                    Picker(tr("Плейлист", "Playlist"), selection: $group) {
                        Text(tr("Все треки", "All Tracks")).tag("")
                        ForEach(library?.playlists ?? []) { Text($0.name).tag($0.id) }
                    }.frame(maxWidth: 250)
                    if writable && manager.firmware == .apple {
                        Button(tr("Создать…", "New…")) {
                            playlistEdit = .init(playlist: nil, available: categoryTracks, selection: Set(chosen.map(\.id)))
                        }
                        if let playlist = selectedPlaylist, playlist.editable {
                            Button(tr("Редактировать…", "Edit…")) {
                                playlistEdit = .init(playlist: playlist, available: categoryTracks, selection: Set(playlist.tracks))
                            }
                        }
                    }
                }
                Spacer()
                Button { manager.auditLibrary() } label: {
                    Label(tr("Проверить файлы", "Check Files"), systemImage: "checkmark.magnifyingglass")
                }.disabled(!actions)
            }
            if manager.audit != nil || categoryTracks.contains(where: { !$0.genre.isEmpty || !$0.composer.isEmpty }) {
                HStack {
                    if manager.audit != nil {
                        Picker(tr("Проверка", "Audit"), selection: $auditFilter) {
                            ForEach(AuditFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.frame(maxWidth: 225)
                    }
                    filter(tr("Жанр", "Genre"), items: categoryTracks.map(\.genre), selected: $genre)
                    filter(tr("Композитор", "Composer"), items: categoryTracks.map(\.composer), selected: $composer)
                    Spacer()
                }
            }
        }.padding(14)
    }

    private func filter(_ label: String, items: [String], selected: Binding<String>) -> some View {
        let names = Set(items.filter { !$0.isEmpty }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return Picker(label, selection: selected) {
            Text(tr("Все", "All")).tag("")
            ForEach(names, id: \.self) { Text($0).tag($0) }
        }.frame(maxWidth: 205).disabled(names.isEmpty)
    }

    private func trackDetails(_ track: DeviceTrack) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                CoverThumb(image: manager.previewCover, size: 130)
                Text(track.title).font(.title3.bold())
                Text(track.artist).foregroundStyle(.secondary)
                Button { manager.play(track) } label: {
                    Label(manager.playing == track.id ? tr("Остановить", "Stop") : tr("Воспроизвести", "Play"),
                          systemImage: manager.playing == track.id ? "stop.fill" : "play.fill")
                }.disabled(!actions)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    row(tr("Альбом", "Album"), track.album)
                    row(tr("Жанр", "Genre"), track.genre)
                    row(tr("Композитор", "Composer"), track.composer)
                    row(tr("Формат", "Format"), track.format)
                    row(tr("Размер", "Size"), bytes(track.size))
                    if track.bitrate > 0 { row(tr("Битрейт", "Bitrate"), "\(track.bitrate) kb/s") }
                    if track.number > 0 { row(tr("Номер", "Track No."), "\(track.number)") }
                    if track.year > 0 { row(tr("Год", "Year"), "\(track.year)") }
                    if manager.firmware == .apple {
                        row(tr("Рейтинг", "Rating"), "\(Double(track.rating) / 20) / 5")
                        row(tr("Прослушивания", "Plays"), "\(track.playCount)")
                    }
                }.font(.callout)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private var photoLibrary: some View {
        Group {
            if let photos = manager.photos {
                List(photos.albums, id: \.self) { photo in
                    LabeledContent(photo.name, value: "\(photo.count)")
                }
                .safeAreaInset(edge: .bottom) {
                    Text(tr("Фотографий в базе: \(photos.count)", "Photos in Database: \(photos.count)"))
                        .foregroundStyle(.secondary).padding(10)
                }
            } else {
                ContentUnavailableView(tr("Photo Database недоступна", "Photo Database Unavailable"), systemImage: "photo")
            }
        }
    }

    private var backupList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if manager.firmware == .apple {
                    Button(tr("Копия баз", "Back Up Databases")) { manager.createBackup(full: false) }
                }
                Button(tr("Полная копия", "Full Backup")) { manager.createBackup(full: true) }
                Spacer()
                if manager.pending {
                    Button(tr("Восстановить операцию…", "Recover Operation…")) { askRecovery = true }
                        .disabled(device.isReadOnly || !device.isPhysicalExternal)
                        .buttonStyle(.borderedProminent)
                }
            }.padding(16).disabled(!actions || manager.key == nil)
            Divider()
            if manager.backups.isEmpty {
                ContentUnavailableView(tr("Резервных копий пока нет", "No Backups Yet"), systemImage: "externaldrive.badge.timemachine")
            } else {
                List(manager.backups) { backup in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(backupTitle(backup.kind)).font(.headline)
                            Text(backup.date, format: .dateTime.year().month().day().hour().minute())
                        }
                        Spacer()
                        Text(bytes(backup.files.reduce(0) { $0 + $1.size })).foregroundStyle(.secondary)
                        Button(tr("Экспорт…", "Export…")) { manager.exportBackup(backup) }.disabled(!actions)
                        if manager.firmware == .apple {
                            Button(tr("Восстановить…", "Restore…")) {
                                restore = backup
                                askRestore = true
                            }.disabled(!manager.canRestore || !actions)
                        }
                    }.padding(.vertical, 4)
                }
            }
        }
    }

    private var settings: some View {
        Form {
            Section(tr("Устройство", "Device")) {
                LabeledContent(tr("Точка монтирования", "Mount Point"), value: device.root.path)
                LabeledContent(tr("Файловая система", "Filesystem"), value: device.filesystem)
                if let serial = [device.usbSerial, library?.identity.serial].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    LabeledContent(tr("Серийный номер", "Serial Number"), value: serial)
                }
                if let model = library?.identity.model, !model.isEmpty {
                    LabeledContent(tr("Модель", "Model"), value: model)
                }
                LabeledContent(tr("Уровень поддержки", "Support Level"),
                               value: manager.importsMusicToApple75 ? tr("Импорт AAC (M4A)", "AAC (M4A) import")
                                   : manager.capabilities?.support.rawValue ?? DeviceSupport.readOnly.rawValue)
                LabeledContent(tr("Запись", "Write Access"), value: manager.capabilities?.writes == true
                    ? tr("Доступна", "Available") : tr("Только чтение", "Read Only"))
            }
            Section(tr("Режим работы", "Firmware Mode")) {
                if device.apple && device.rockbox {
                    Picker(tr("Целевая прошивка", "Target Firmware"), selection: Binding(
                        get: { manager.firmware }, set: { manager.select(device, mode: $0) })) {
                        ForEach(DeviceFirmware.allCases) { Text($0.name).tag($0) }
                    }.disabled(!actions)
                } else {
                    LabeledContent(tr("Целевая прошивка", "Target Firmware"), value: manager.firmware.name)
                }
                if let current = library?.identity.videoPreset, let profile = IPodVideoProfile.forPreset(current.id) {
                    LabeledContent(tr("Профиль видео", "Video Profile"), value: profile.description)
                }
            }
        }.formStyle(.grouped)
    }

    private func makeDraft(_ inputs: [TransferInput]) -> ImportDraft {
        .init(inputs: inputs, category: page.category ?? .music, isPhoto: page == .photos, mode: manager.firmware)
    }

    private func pickImports() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = tr("Предпросмотр", "Preview")
        if panel.runModal() == .OK { draft = makeDraft(panel.urls.map { .init(url: $0) }) }
    }

    private func importConvertedOutputs() {
        let outputs = converter.iPodTransferOutputs
        guard !outputs.isEmpty else { return }
        draft = makeDraft(outputs.map { .init(url: $0) })
    }

    private var artworkTargets: [DeviceTrack] {
        let targets = selection.isEmpty ? library?.tracks ?? [] : chosen
        return targets.filter { $0.category == .music && !$0.hasArtwork }
    }

    private func pickCover(_ track: DeviceTrack) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            manager.edit(["edits": [["id": track.id, "cover": url.path]]])
        }
    }

    private func findCover(_ track: DeviceTrack) {
        let source = Track(url: URL(fileURLWithPath: "/"))
        source.title = track.title
        source.artist = track.artist
        source.album = track.album
        coverTrack = track
        coverSearch = source
        showCoverSearch = true
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
    private func stat(_ label: String, _ count: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(count.map { $0.formatted() } ?? "—").font(.title2.monospacedDigit().weight(.medium))
            Text(label).font(.callout).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
    private func row(_ label: String, _ value: String) -> some View {
        GridRow { Text(label).foregroundStyle(.secondary); Text(value.isEmpty ? "—" : value) }
    }
    private func notice(_ title: String, _ description: String, symbol: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(description).foregroundStyle(.secondary)
            }
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }
    private func backupTitle(_ kind: DeviceBackup.Kind) -> String {
        switch kind {
        case .quick: tr("Базы и служебные файлы", "Databases and Service Files")
        case .full: tr("Полная медиатека", "Full Library")
        case .transaction: tr("Автоматически перед записью", "Automatic Before Write")
        }
    }
}

private struct IPodIllustration: View {
    var body: some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.black.opacity(0.9))
                .overlay {
                    Image(systemName: "music.note").font(.title3.weight(.light)).foregroundStyle(.white.opacity(0.76))
                }.frame(height: 51)
            Circle()
                .fill(Color.gray.opacity(0.45))
                .overlay { Circle().fill(Color(white: 0.78)).frame(width: 23) }
                .frame(width: 55, height: 55)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.84), in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.black.opacity(0.28)) }
    }
}
