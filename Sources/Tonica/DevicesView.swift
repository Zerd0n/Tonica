import SwiftUI

struct DevicesView: View {
    var embedded = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var family: DeviceFamily?
    @State private var firmware = DeviceFirmware.apple
    @State private var query = ""
    @State private var favoritesOnly = false

    private var devices: [DevicePreset] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return DeviceCatalog.all.filter { preset in
            preset.firmware == firmware && (family == nil || family == preset.family)
                && (!favoritesOnly || model.device.favorites.contains(preset.id))
                && (term.isEmpty || ("\(preset.name) \(preset.year)").localizedStandardContains(term))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                browser
                    .frame(minWidth: 250, idealWidth: 270, maxWidth: 300, maxHeight: .infinity, alignment: .top)
                if let preset = model.device.preset, preset.firmware == firmware {
                    DeviceDetailsView(preset: preset)
                        .id(preset.id)
                        .frame(minWidth: 460, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(tr("Выберите устройство", "Choose a Device"), systemImage: "ipod")
                        .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack {
                if model.device.isEnabled {
                    Button(tr("Обычная конвертация", "Standard Conversion")) {
                        model.device.isEnabled = false
                        if !embedded { dismiss() }
                    }
                }
                Spacer()
                if !embedded {
                    Button(tr("Закрыть", "Close")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                Button(tr("Использовать пресет", "Use Preset")) {
                    model.device.isEnabled = true
                    if !embedded { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.device.preset?.firmware != firmware)
            }
            .padding(14)
        }
        .frame(width: embedded ? nil : 825, height: embedded ? nil : 610)
        .onAppear {
            if model.device.preset == nil, let initial = DeviceCatalog.byID["ipod-5"] {
                model.device.select(initial)
            }
            firmware = model.device.preset?.firmware ?? .apple
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Устройства", "Devices")).font(.headline)
                .padding(.horizontal, 12)
            TextField(tr("Поиск модели или года", "Search models or years"), text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
            Picker(tr("Прошивка", "Firmware"), selection: $firmware) {
                ForEach(DeviceFirmware.allCases) { Text($0.name).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            HStack {
                Picker(tr("Семейство", "Family"), selection: $family) {
                    Text(tr("Все семейства", "All Families")).tag(DeviceFamily?.none)
                    ForEach(DeviceFamily.allCases) { Text($0.name).tag(Optional($0)) }
                }
                .labelsHidden()
                Toggle(isOn: $favoritesOnly) {
                    Image(systemName: favoritesOnly ? "star.fill" : "star")
                }
                .toggleStyle(.button)
                .accessibilityLabel(tr("Только избранные", "Favorites Only"))
                .help(tr("Только избранные", "Favorites Only"))
            }
            .padding(.horizontal, 12)

            if devices.isEmpty {
                ContentUnavailableView(tr("Модели не найдены", "No Matching Devices"), systemImage: "magnifyingglass")
            } else {
                List(selection: Binding<String?>(
                    get: { model.device.presetID },
                    set: { id in
                        if let id, let preset = DeviceCatalog.byID[id] { model.device.select(preset) }
                    }
                )) {
                    ForEach(devices) { preset in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).lineLimit(1)
                                Text(String(preset.year)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if model.device.favorites.contains(preset.id) {
                                Image(systemName: "star.fill").foregroundStyle(.secondary)
                                    .accessibilityLabel(tr("Избранный пресет", "Favorite Preset"))
                            }
                        }
                        .tag(preset.id)
                        .contextMenu {
                            Button(favoriteTitle(preset)) { model.device.toggleFavorite(preset.id) }
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(maxHeight: .infinity)
                .accessibilityLabel(tr("Модели iPod", "iPod models"))
            }
        }
        .padding(.top, 14)
    }

    private func favoriteTitle(_ preset: DevicePreset) -> String {
        model.device.favorites.contains(preset.id) ? tr("Убрать из избранного", "Remove Favorite")
            : tr("Добавить в избранное", "Add Favorite")
    }
}

private struct DeviceDetailsView: View {
    @Environment(AppModel.self) private var model
    @State private var showTechnicalDetails = false
    @State private var showStorage = false
    let preset: DevicePreset

    var body: some View {
        @Bindable var device = model.device
        let formats = preset.formats(updated: device.updatedFirmware)
        let favorite = device.favorites.contains(preset.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preset.name).font(.title2.bold())
                        Text("\(String(preset.year)) · \(preset.firmware.name)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { device.toggleFavorite(preset.id) } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                    }
                    .accessibilityLabel(favorite ? tr("Убрать из избранного", "Remove Favorite")
                                                : tr("Добавить в избранное", "Add Favorite"))
                    .help(favorite ? tr("Убрать из избранного", "Remove Favorite") : tr("Добавить в избранное", "Add Favorite"))
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent(tr("Аудиоформаты", "Audio formats"), value: formats.map { $0.format.title }.joined(separator: ", "))
                        LabeledContent(tr("Обложки", "Artwork"), value: artworkDescription)
                        if let note = preset.compatibilityNote { Text(note).font(.callout).foregroundStyle(.secondary) }
                        if let option = preset.firmwareOption {
                            Toggle(tr("Установлена прошивка \(option.name)", "Firmware \(option.name) is installed"),
                                   isOn: Binding(get: { device.updatedFirmware }, set: device.setUpdatedFirmware))
                                .help(tr("Включает \(option.adds.format.title) для обновлённой прошивки.",
                                         "Enables \(option.adds.format.title) for updated firmware."))
                        }
                        DisclosureGroup(tr("Характеристики и источники", "Specifications and Sources"), isExpanded: $showTechnicalDetails) {
                            technicalDetails(formats)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Picker(tr("Качество", "Quality"), selection: $device.quality) {
                        ForEach(preset.qualities(updated: device.updatedFirmware)) { Text($0.name).tag($0) }
                    }
                    if device.quality == .custom {
                        customSettings
                    } else {
                        Text(device.settingsDescription).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Toggle(tr("Умная конвертация", "Smart Conversion"), isOn: $device.smart)
                        .help(tr("По возможности копирует аудио и не превращает исходники с потерями в Lossless.",
                                 "Copies compatible audio when possible and keeps lossy sources in a lossy format."))
                    if preset.artworkPixels != nil {
                        Toggle(tr("Оптимизировать обложки для устройства", "Optimize Artwork for Device"), isOn: $device.optimizeArtwork)
                    } else {
                        Toggle(tr("Пропустить встроенные обложки", "Omit Embedded Artwork"), isOn: $device.optimizeArtwork)
                    }
                    if preset.firmware == .rockbox && preset.artworkPixels != nil {
                        Toggle(tr("Сохранять cover.jpg в папке альбома", "Save cover.jpg in Album Folder"), isOn: $device.exportAlbumCover)
                    }
                    Button(tr("Сбросить настройки профиля", "Reset Preset Settings")) { device.reset() }
                }

                Divider()
                DisclosureGroup(tr("Калькулятор памяти", "Storage Calculator"), isExpanded: $showStorage) {
                    if showStorage { StorageCalculatorView(preset: preset).padding(.top, 8) }
                }
            }
            .padding(20)
        }
    }

    private var artworkDescription: String {
        guard let size = preset.artworkPixels else { return preset.artwork.displayName }
        return tr("JPEG, до \(size) пикс. по длинной стороне", "JPEG, up to \(size) px on the longest edge")
    }

    private func technicalDetails(_ formats: [DocumentedAudio]) -> some View {
        let limits = preset.limits(updated: model.device.updatedFirmware)
        return VStack(alignment: .leading, spacing: 6) {
            Text(tr("Опубликованные битрейты", "Published bitrates")).font(.callout.bold())
            ForEach(formats.filter { $0.bitrate != nil }, id: \.format) { format in
                if let rate = format.bitrate {
                    Text("\(format.format.title) · \(rate.lowerBound)–\(rate.upperBound) \(tr("кбит/с", "kbps"))")
                }
            }
            if formats.allSatisfy({ $0.bitrate == nil }) {
                Text(tr("Нет числового диапазона в указанных источниках.", "No numeric range in the listed sources."))
                    .foregroundStyle(.secondary)
            }
            if !preset.extraAACProfiles.isEmpty {
                LabeledContent(tr("Воспроизведение AAC", "AAC playback"),
                               value: ([AACProfile.lc] + preset.extraAACProfiles).map(\.title).joined(separator: ", "))
            }
            Text(tr("Параметры Tonica", "Tonica encoding settings")).font(.callout.bold()).padding(.top, 4)
            let sampleRates = Set(limits.formats.flatMap { limits.sampleRates(for: $0) }).sorted()
                .map { (Double($0) / 1000).formatted() }.joined(separator: ", ")
            let depths = Set(limits.formats.flatMap { limits.depths(for: $0) }).filter { $0 > 0 }.sorted()
                .map(String.init).joined(separator: ", ")
            Text("\(sampleRates) \(tr("кГц", "kHz")) · \(depths) \(tr("бит", "bit")) · \(tr("моно или стерео", "mono or stereo"))")
            Text(tr("Точные пределы зависят от прошивки. Размер обложки — рекомендация.",
                    "Exact limits depend on firmware. Artwork dimensions are a recommendation."))
                .foregroundStyle(.secondary)
            ForEach(preset.sources, id: \.url) { Link($0.title, destination: $0.url) }
        }
        .font(.callout)
        .padding(.top, 6)
    }

    private var customSettings: some View {
        let device = model.device
        let limits = preset.limits(updated: device.updatedFirmware)
        let audio = device.custom ?? preset.recommendation(.custom, updated: device.updatedFirmware)
        return Group {
            Picker(tr("Формат", "Format"), selection: Binding(get: { audio.format }, set: device.setCustomFormat)) {
                ForEach(limits.formats) { Text($0.title).tag($0) }
            }
            Picker(tr("Частота", "Sample rate"), selection: edit(\.sampleRate, audio: audio)) {
                ForEach(limits.sampleRates(for: audio.format), id: \.self) {
                    Text("\((Double($0) / 1000).formatted()) \(tr("кГц", "kHz"))").tag($0)
                }
            }
            if audio.format.isLossless {
                Picker(tr("Разрядность", "Bit depth"), selection: edit(\.bitDepth, audio: audio)) {
                    ForEach(limits.depths(for: audio.format), id: \.self) { Text("\($0) \(tr("бит", "bit"))").tag($0) }
                }
            } else {
                Picker(tr("Битрейт", "Bitrate"), selection: edit(\.bitrate, audio: audio)) {
                    ForEach(limits.bitrates(for: audio.format), id: \.self) { Text("\($0) \(tr("кбит/с", "kbps"))").tag($0) }
                }
            }
            Picker(tr("Каналы", "Channels"), selection: edit(\.channels, audio: audio)) {
                Text(tr("Моно", "Mono")).tag(1)
                Text(tr("Стерео", "Stereo")).tag(2)
            }
            if !limits.permits(audio) {
                Label(tr("Несовместимые настройки", "Incompatible Settings"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private func edit(_ key: WritableKeyPath<DeviceAudioSettings, Int>, audio: DeviceAudioSettings) -> Binding<Int> {
        Binding(get: { audio[keyPath: key] }, set: { value in
            var config = model.device.custom ?? audio
            config[keyPath: key] = value
            model.device.custom = config
        })
    }
}

private struct StorageCalculatorView: View {
    @Environment(AppModel.self) private var model
    @State private var custom = false
    let preset: DevicePreset

    var body: some View {
        @Bindable var device = model.device
        let capacities = Set(preset.capacitiesGB + [128, 256, 512, 1000]).sorted()
        let estimate = model.storageEstimate(for: preset)
        VStack(alignment: .leading, spacing: 7) {
            Picker(tr("Накопитель", "Capacity"), selection: Binding<Double?>(
                get: { custom || !capacities.contains(device.capacityGB) ? nil : device.capacityGB },
                set: { value in
                    custom = value == nil
                    if let value { device.capacityGB = value }
                }
            )) {
                ForEach(capacities, id: \.self) {
                    Text($0 == 1000 ? tr("1 ТБ", "1 TB") : "\($0.formatted()) \(tr("ГБ", "GB"))").tag(Optional($0))
                }
                Text(tr("Свой объём…", "Custom Capacity…")).tag(Double?.none)
            }
            if custom || !capacities.contains(device.capacityGB) {
                TextField(tr("Объём в ГБ", "Capacity in GB"), value: $device.capacityGB, format: .number)
                if estimate.percentUsed == nil {
                    Text(tr("Введите положительный объём.", "Enter a positive capacity.")).foregroundStyle(.orange)
                }
            }
            Text(tr("Проверьте совместимость модифицированного накопителя отдельно.",
                    "Check compatibility of modified storage separately."))
                .foregroundStyle(.secondary)
            LabeledContent(tr("Треков", "Tracks"), value: estimate.count.formatted())
            LabeledContent(tr("Исходные файлы", "Source Size"), value: byteCount(estimate.sourceBytes))
            LabeledContent(tr("После конвертации, оценка", "Converted Size, Estimate"), value: byteCount(estimate.outputBytes))
            if let percent = estimate.percentUsed {
                ProgressView(value: min(percent, 100), total: 100) {
                    LabeledContent(tr("Заполнение", "Capacity Used"), value: (percent / 100).formatted(.percent.precision(.fractionLength(1))))
                }
                LabeledContent(tr("Свободно", "Free Space"), value: byteCount(estimate.freeBytes))
            }
            LabeledContent(estimate.savedBytes < 0 ? tr("Увеличение", "Size Increase") : tr("Экономия", "Space Saved"),
                           value: byteCount(abs(estimate.savedBytes)))
            if estimate.includesCompressedLossless {
                Text(tr("Размер ALAC и FLAC указан приблизительно.", "ALAC and FLAC sizes are approximate."))
                    .foregroundStyle(.secondary)
            }
            if estimate.unknownCount > 0 {
                Text(tr("Треков без оценки: \(estimate.unknownCount).", "Tracks without an estimate: \(estimate.unknownCount)."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func byteCount(_ bytes: Double) -> String {
        let bounded = bytes.isFinite ? min(max(0, bytes), Double(Int64.max).nextDown) : 0
        return Int64(bounded).formatted(.byteCount(style: .file))
    }
}
