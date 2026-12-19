import SwiftUI

enum DevicePage: String, CaseIterable {
    case overview, music, albums, artists, playlists, video, photos, podcasts, audiobooks, backups, settings

    var title: String {
        switch self {
        case .overview: tr("Обзор", "Overview")
        case .music: tr("Музыка", "Music")
        case .albums: tr("Альбомы", "Albums")
        case .artists: tr("Исполнители", "Artists")
        case .playlists: tr("Плейлисты", "Playlists")
        case .video: tr("Видео", "Video")
        case .photos: tr("Фотографии", "Photos")
        case .podcasts: tr("Подкасты", "Podcasts")
        case .audiobooks: tr("Аудиокниги", "Audiobooks")
        case .backups: tr("Резервные копии", "Backups")
        case .settings: tr("Настройки", "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "info.circle"
        case .music: "music.note"
        case .albums: "square.stack"
        case .artists: "music.mic"
        case .playlists: "music.note.list"
        case .video: "film"
        case .photos: "photo.on.rectangle"
        case .podcasts: "microphone"
        case .audiobooks: "book"
        case .backups: "externaldrive.badge.timemachine"
        case .settings: "gearshape"
        }
    }

    var category: MediaCategory? {
        switch self {
        case .video: .movie
        case .podcasts: .podcast
        case .audiobooks: .audiobook
        case .music, .albums, .artists, .playlists, .overview: .music
        case .photos, .backups, .settings: nil
        }
    }
}

struct TonicaWorkspace: View {
    private enum Route: Hashable {
        case converter, queue, history, presets
        case device(String), page(DevicePage)
    }

    @Environment(AppModel.self) private var converter
    @Environment(IPodManager.self) private var devices
    @State private var route: Route? = .converter
    @State private var converterHistory: [IPodManager.JobResult] = []

    var body: some View {
        @Bindable var manager = devices
        NavigationSplitView {
            List(selection: $route) {
                Section {
                    Label(tr("Конвертер", "Converter"), systemImage: "waveform").tag(Route.converter)
                    Label(tr("Очередь", "Queue"), systemImage: "list.bullet.rectangle").tag(Route.queue)
                    Label(tr("История", "History"), systemImage: "clock.arrow.circlepath").tag(Route.history)
                    Label(tr("Пресеты", "Presets"), systemImage: "slider.horizontal.3").tag(Route.presets)
                } header: {
                    TonicaLogo()
                        .frame(width: 132, height: 36, alignment: .leading)
                        .padding(.vertical, 6)
                }
                Section {
                    ForEach(devices.devices) { device in
                        Label(device.name, systemImage: "ipod").tag(Route.device(device.id))
                            .accessibilityLabel(device.name)
                    }
                    Button { devices.addMount() } label: {
                        Label(tr("Открыть том…", "Open Volume…"), systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.plain)
                    .disabled(devices.busy)
                } header: {
                    HStack {
                        Text(tr("Устройства", "Devices"))
                        Spacer()
                        Button { devices.scan() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(tr("Обновить список устройств", "Refresh Devices"))
                    }
                }
                if let current = devices.current {
                    Section(devices.library?.name.isEmpty == false ? devices.library!.name : current.name) {
                        ForEach(pages, id: \.self) { page in
                            Label(page.title, systemImage: page.symbol).tag(Route.page(page))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 270)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if devices.busy, route != .queue, let progress = devices.progress {
                        JobProgressView(progress: progress, started: devices.started, cancel: devices.cancel)
                            .padding(12)
                            .background(.bar)
                    }
                }
        }
        .task { devices.startDiscovery() }
        .onChange(of: route) { _, value in
            if case .device(let id) = value, id != devices.current?.id, !devices.busy {
                devices.select(devices.devices.first { $0.id == id })
            }
        }
        .onChange(of: devices.current?.id) { _, new in
            if let new {
                if case .device = route { route = .device(new) }
                else if !(route.map { if case .page = $0 { return true }; return false } ?? false) { route = .device(new) }
            } else if case .page = route {
                route = .converter
            } else if case .device = route {
                route = .converter
            }
        }
        .onChange(of: converter.isConverting) { old, new in
            guard old && !new else { return }
            let done = converter.tracks.filter { $0.status == .done }.count
            let failed = converter.tracks.filter { if case .failed = $0.status { return true }; return false }.count
            converterHistory.insert(.init(title: tr("Конвертация", "Conversion"),
                summary: tr("Готово: \(done) · Ошибок: \(failed)", "Completed: \(done) · Failed: \(failed)"), failed: failed > 0), at: 0)
        }
        .alert("Tonica", isPresented: Binding(get: { manager.error != nil }, set: { if !$0 { manager.error = nil } })) {
            Button(tr("Закрыть", "Close")) { manager.error = nil }
        } message: { Text(manager.error ?? "") }
    }

    private var pages: [DevicePage] {
        let caps = devices.capabilities
        return DevicePage.allCases.filter { page in
            switch page {
            case .video: caps?.video == true || devices.library?.tracks.contains(where: { $0.category.video }) == true
            case .photos: caps?.photos == true
            case .podcasts: caps?.podcasts == true || devices.library?.tracks.contains(where: { $0.category == .podcast }) == true
            case .audiobooks: caps?.podcasts == true || devices.library?.tracks.contains(where: { $0.category == .audiobook }) == true
            default: true
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch route {
        case .converter, nil: ContentView().disabled(devices.busy)
        case .presets: DevicesView(embedded: true).disabled(converter.isConverting || devices.busy)
        case .queue: queue
        case .history: history
        case .device(let id):
            if let device = devices.current, device.id == id {
                IPodDeviceView(device: device, page: .overview).id(id)
            } else {
                ContentUnavailableView(tr("Выберите подключённый iPod", "Select a Connected iPod"), systemImage: "ipod")
            }
        case .page(let page):
            if let device = devices.current {
                IPodDeviceView(device: device, page: page).id(device.id + devices.firmware.rawValue + page.rawValue)
            } else {
                ContentUnavailableView(tr("Подключите iPod", "Connect an iPod"), systemImage: "ipod")
            }
        }
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let progress = devices.progress {
                JobProgressView(progress: progress, started: devices.started, cancel: devices.cancel)
                    .padding(20)
                Divider()
            }
            if converter.isConverting {
                HStack {
                    ProgressView(tr("Конвертация", "Conversion"), value: converter.overallProgress)
                    Button(tr("Отменить", "Cancel"), action: converter.stop)
                }.padding(16)
            }
            if let retry = devices.retry {
                Button(tr("Повторить операцию", "Retry Operation"), action: retry)
                    .disabled(converter.isConverting || devices.busy).padding(16)
            }
            if converter.tracks.isEmpty && !devices.busy && devices.retry == nil {
                ContentUnavailableView(tr("Очередь пуста", "Queue Is Empty"), systemImage: "list.bullet.rectangle")
            } else {
                List(converter.tracks) { track in
                    HStack {
                        Text(track.title).lineLimit(1)
                        Spacer()
                        StatusCell(track: track)
                    }
                }
            }
        }
        .navigationTitle(tr("Очередь", "Queue"))
    }

    private var history: some View {
        let items = (converterHistory + devices.history).sorted { $0.date > $1.date }
        return Group {
            if items.isEmpty {
                ContentUnavailableView(tr("История пока пуста", "No Recent Operations"), systemImage: "clock")
            } else {
                List(items) { item in
                    HStack {
                        Image(systemName: item.failed ? "exclamationmark.circle" : "clock")
                            .foregroundStyle(item.failed ? Color.orange : .secondary)
                        VStack(alignment: .leading) {
                            Text(item.title).font(.headline)
                            Text(item.summary).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.date, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }.navigationTitle(tr("История", "History"))
    }
}

struct JobProgressView: View {
    let progress: TransferProgress
    let started: Date?
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(progress.phase).font(.headline)
                    if !progress.file.isEmpty { Text(progress.file).lineLimit(1).foregroundStyle(.secondary) }
                    Spacer()
                    if progress.expectedBytes > 0, progress.bytes > 0, let started {
                        let rate = Double(progress.bytes) / max(1, Date.now.timeIntervalSince(started))
                        let seconds = max(0, Double(progress.expectedBytes - progress.bytes) / rate)
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file))/s · \(Int(seconds)) s")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else if progress.total > 0 {
                        Text("\(progress.done) / \(progress.total)").font(.caption.monospacedDigit())
                    }
                }
                if progress.expectedBytes > 0 {
                    ProgressView(value: Double(min(progress.bytes, progress.expectedBytes)), total: Double(progress.expectedBytes)).labelsHidden()
                } else if progress.total > 0 {
                    ProgressView(value: Double(progress.done), total: Double(progress.total)).labelsHidden()
                } else { ProgressView().progressViewStyle(.linear) }
            }
            Button(tr("Отменить", "Cancel"), action: cancel)
        }
        .accessibilityElement(children: .contain)
    }
}
