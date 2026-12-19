import SwiftUI
import UniformTypeIdentifiers

struct ImportDraft: Identifiable {
    let id = UUID()
    let inputs: [TransferInput]
    let category: MediaCategory
    let isPhoto: Bool
    let mode: DeviceFirmware
}

struct IPodImportView: View {
    @Environment(IPodManager.self) private var manager
    @Environment(AppModel.self) private var converter
    @Environment(\.dismiss) private var dismiss
    let draft: ImportDraft
    let preset: DevicePreset?

    @State private var category: MediaCategory = .music
    @State private var skipDuplicates = true
    @State private var artwork = true
    @State private var frame = 0.0
    @State private var album = ""
    @State private var originals = false
    @State private var subtitle: URL?
    @State private var preview: TransferReport?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.isPhoto ? tr("Импорт фотографий", "Import Photos") : tr("Импорт на устройство", "Import to Device"))
                .font(.title2.bold())
            Form {
                if draft.isPhoto {
                    TextField(tr("Фотоальбом", "Photo Album"), text: $album)
                    Toggle(tr("Копировать оригиналы", "Keep Original Photos"), isOn: $originals)
                } else {
                    if draft.category.video {
                        Picker(tr("Категория", "Category"), selection: $category) {
                            ForEach(MediaCategory.allCases.filter(\.video)) { Text($0.title).tag($0) }
                        }
                    }
                    Toggle(tr("Пропускать возможные дубликаты", "Skip Possible Duplicates"), isOn: $skipDuplicates)
                    Toggle(tr("Добавлять обложки", "Include Artwork"), isOn: $artwork)
                    if draft.category.video, let id = preset?.id, let profile = IPodVideoProfile.forPreset(id) {
                        LabeledContent(tr("Параметры", "Output Profile"), value: profile.description)
                        if artwork {
                            TextField(tr("Кадр обложки, секунды", "Artwork Frame, Seconds"), value: $frame, format: .number)
                        }
                        HStack {
                            Button(tr("Субтитры SRT…", "SRT Subtitles…"), action: subtitles)
                            if let subtitle {
                                Text(subtitle.lastPathComponent).lineLimit(1)
                                Button(tr("Убрать", "Remove")) { self.subtitle = nil }
                            }
                        }
                    }
                }
            }.disabled(manager.busy)
            Divider()
            if let preview {
                VStack(alignment: .leading, spacing: 8) {
                    if !draft.isPhoto {
                        Text(tr("Копирование: \(preview.copied) · Конвертация: \(preview.converted) · Пропущено: \(preview.skipped)",
                                "Copy: \(preview.copied) · Convert: \(preview.converted) · Skipped: \(preview.skipped)"))
                            .font(.headline)
                        Text(tr("Оценка размера", "Estimated Size") + " · " +
                            ByteCountFormatter.string(fromByteCount: preview.estimatedBytes, countStyle: .file))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(preview.lines.enumerated()), id: \.offset) { _, line in
                                Text(line).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.padding(.vertical, 4)
                    }.frame(minHeight: 85, maxHeight: 260)
                }
            } else if let progress = manager.progress, manager.busy {
                JobProgressView(progress: progress, started: manager.started, cancel: manager.cancel)
            } else {
                Text(tr("Предпросмотр анализирует файлы без записи на iPod.", "Preview analyzes the files without writing to the iPod."))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            }
            if !canWrite && !manager.busy {
                Text(tr("Устройство доступно только для чтения.", "This device is read-only."))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(tr("Закрыть", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Предпросмотр", "Preview")) { run(dryRun: true) }.disabled(!ready)
                Button(tr("Перенести", "Transfer")) {
                    run(dryRun: false)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready || !canWrite || preview == nil || (preview?.copied ?? 0) + (preview?.converted ?? 0) == 0)
            }
        }
        .padding(22)
        .frame(width: 615)
        .onAppear {
            category = draft.category
            album = draft.inputs.count == 1 && draft.inputs[0].url.hasDirectoryPath ? draft.inputs[0].url.lastPathComponent
                : tr("Импорт Tonica", "Tonica Import")
            run(dryRun: true)
        }
        .onChange(of: category) { _, _ in preview = nil }
        .onChange(of: skipDuplicates) { _, _ in preview = nil }
        .onChange(of: artwork) { _, _ in preview = nil }
        .onChange(of: frame) { _, _ in preview = nil }
        .onChange(of: subtitle) { _, _ in preview = nil }
        .onChange(of: album) { _, _ in preview = nil }
        .onChange(of: originals) { _, _ in preview = nil }
    }

    private var ready: Bool {
        !manager.busy && !converter.isConverting && (!draft.isPhoto || !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var appendOnly: Bool { !draft.isPhoto && draft.category == .music && manager.importsMusicToApple75 }
    private var canWrite: Bool { manager.canWrite || (appendOnly && manager.canAppendApple75) }

    private func run(dryRun: Bool) {
        preview = nil
        let publish: (() -> Void)? = dryRun ? { preview = manager.report } : nil
        if draft.isPhoto {
            manager.importPhotos(draft.inputs.map(\.url), album: album, originals: originals, dryRun: dryRun, completion: publish)
        } else {
            manager.transfer(draft.inputs, options: .init(category: category, dryRun: dryRun,
                skipDuplicates: skipDuplicates, artwork: artwork, frameTime: frame, subtitle: subtitle), completion: publish)
        }
    }

    private func subtitles() {
        let picker = NSOpenPanel()
        if let srt = UTType(filenameExtension: "srt") { picker.allowedContentTypes = [srt] }
        if picker.runModal() == .OK { subtitle = picker.url }
    }
}

struct TrackEdit: Identifiable {
    let track: DeviceTrack
    var id: String { track.id }
}

struct EditDeviceTrack: View {
    @Environment(\.dismiss) private var dismiss
    let item: TrackEdit
    let save: ([String: String]) -> Void
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var albumArtist = ""
    @State private var genre = ""
    @State private var composer = ""
    @State private var number = 0
    @State private var disc = 0
    @State private var year = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Данные трека", "Track Metadata")).font(.title2.bold())
            Form {
                TextField(tr("Название", "Title"), text: $title)
                TextField(tr("Исполнитель", "Artist"), text: $artist)
                TextField(tr("Альбом", "Album"), text: $album)
                TextField(tr("Исполнитель альбома", "Album Artist"), text: $albumArtist)
                TextField(tr("Жанр", "Genre"), text: $genre)
                TextField(tr("Композитор", "Composer"), text: $composer)
                TextField(tr("Номер трека", "Track Number"), value: $number, format: .number)
                TextField(tr("Диск", "Disc"), value: $disc, format: .number)
                TextField(tr("Год", "Year"), value: $year, format: .number)
            }
            HStack {
                Spacer()
                Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Сохранить", "Save")) {
                    save(["title": title, "artist": artist, "album": album, "albumArtist": albumArtist,
                          "genre": genre, "composer": composer, "number": String(number), "disc": String(disc), "year": String(year)])
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          !(0...Int(Int32.max)).contains(number) || !(0...Int(Int32.max)).contains(disc) || !(0...9999).contains(year))
            }
        }.padding(20).frame(width: 455)
        .onAppear {
            title = item.track.title
            artist = item.track.artist
            album = item.track.album
            albumArtist = item.track.albumArtist
            genre = item.track.genre
            composer = item.track.composer
            number = item.track.number
            disc = item.track.disc
            year = item.track.year
        }
    }
}

struct PlaylistEdit: Identifiable {
    let id = UUID()
    let playlist: DevicePlaylist?
    let available: [DeviceTrack]
    let selection: Set<String>
}

struct EditDevicePlaylist: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(IPodManager.self) private var manager
    let item: PlaylistEdit
    let save: (String, [String]) -> Void
    @State private var name = ""
    @State private var query = ""
    @State private var selection = Set<String>()
    @State private var askDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.playlist == nil ? tr("Новый плейлист", "New Playlist") : tr("Редактировать плейлист", "Edit Playlist"))
                .font(.title2.bold())
            TextField(tr("Название", "Name"), text: $name)
            TextField(tr("Найти трек", "Find Track"), text: $query).textFieldStyle(.roundedBorder)
            List {
                ForEach(item.available.filter {
                    query.isEmpty || ("\($0.title) \($0.artist) \($0.album)").localizedStandardContains(query)
                }) { track in
                    Toggle(isOn: Binding(get: { selection.contains(track.id) }, set: {
                        if $0 { selection.insert(track.id) } else { selection.remove(track.id) }
                    })) {
                        Text(track.title).lineLimit(1)
                        if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(.secondary) }
                    }.toggleStyle(.checkbox)
                }
            }.frame(height: 270)
            HStack {
                if item.playlist != nil {
                    Button(tr("Удалить плейлист…", "Delete Playlist…"), role: .destructive) { askDelete = true }
                }
                Spacer()
                Button(tr("Отмена", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Сохранить", "Save")) {
                    let retained = (item.playlist?.tracks ?? []).filter(selection.contains)
                    let additions = selection.subtracting(retained)
                    save(name, retained + item.available.filter { additions.contains($0.id) }.map(\.id))
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 470)
        .onAppear {
            name = item.playlist?.name ?? ""
            selection = item.selection
        }
        .confirmationDialog(tr("Удалить плейлист?", "Delete Playlist?"), isPresented: $askDelete) {
            if let playlist = item.playlist {
                Button(tr("Удалить", "Delete"), role: .destructive) {
                    manager.edit(["playlists": [["id": playlist.id, "delete": true]]])
                    dismiss()
                }
            }
        }
    }
}
