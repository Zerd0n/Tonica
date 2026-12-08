import SwiftUI

struct SettingsBar: View {
    @Environment(AppModel.self) private var model
    @State private var showWarnings = false
    @State private var warnings = ""
    let onShowDevices: () -> Void

    var body: some View {
        if let preset = model.device.activePreset {
            HStack(spacing: 10) {
                Label("\(preset.name) · \(preset.firmware.name)", systemImage: "ipod")
                    .font(.headline)
                Text("\(model.device.quality.name) · \(model.device.settingsDescription)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button(tr("Настроить…", "Configure…"), action: onShowDevices)
                Button(tr("Обычный режим", "Standard Mode")) { model.device.isEnabled = false }
            }
            .disabled(model.isConverting)
            .padding(.horizontal, 16)
            .padding(.top, 12)
        } else {
            standardSettings
        }

        HStack(spacing: 14) {
            destinationControls
                .disabled(model.isConverting)

            Spacer(minLength: 0)

            if model.tracks.contains(where: { $0.outputURL != nil }) && !model.isConverting {
                Button(tr("Показать результат", "Show Result")) { model.revealOutputs() }
            }

            if model.isImporting {
                ProgressView(tr("Импорт в «Музыку»…", "Importing into Music…")).controlSize(.small)
            } else if model.isConverting {
                ProgressView(value: model.overallProgress).frame(width: 120)
                Button(role: .cancel) { model.stop() } label: { Label(tr("Стоп", "Stop"), systemImage: "stop.fill") }
                    .controlSize(.large)
            } else {
                Button {
                    let notices = model.conversionWarnings()
                    if notices.isEmpty {
                        model.convertAll()
                    } else {
                        warnings = notices.joined(separator: "\n")
                        showWarnings = true
                    }
                } label: {
                    Label(model.selection.isEmpty ? tr("Конвертировать все", "Convert All") : tr("Конвертировать выбранные (\(model.selection.count))", "Convert Selected (\(model.selection.count))"),
                          systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.conversionQueue.isEmpty || !model.ffmpegAvailable)
                .confirmationDialog(tr("Проверьте параметры конвертации", "Review Conversion Settings"),
                                    isPresented: $showWarnings, titleVisibility: .visible) {
                    Button(tr("Продолжить", "Continue")) { model.convertAll() }
                    Button(tr("Отмена", "Cancel"), role: .cancel) {}
                } message: { Text(warnings) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var standardSettings: some View {
        @Bindable var model = model
        let fmt = model.settings.format
        return HStack(alignment: .center, spacing: 18) {
            Picker(tr("Формат:", "Format:"), selection: $model.settings.format) {
                Section(tr("Без потерь", "Lossless")) {
                    ForEach(OutputFormat.allCases.filter(\.isLossless)) { Text($0.title).tag($0) }
                }
                Section(tr("Сжатие с потерями", "Lossy")) {
                    ForEach(OutputFormat.allCases.filter { !$0.isLossless }) { Text($0.title).tag($0) }
                }
            }
            .frame(width: 270)
            .onChange(of: model.settings.format) { _, new in
                if !new.bitrates.contains(model.settings.bitrate) { model.settings.bitrate = new.defaultBitrate }
            }

            if !fmt.bitrates.isEmpty {
                Picker(tr("Битрейт:", "Bitrate:"), selection: $model.settings.bitrate) {
                    ForEach(fmt.bitrates, id: \.self) { Text("\($0) \(tr("кбит/с", "kbps"))").tag($0) }
                }
                .frame(width: 180)
            } else {
                Picker(tr("Разрядность:", "Bit depth:"), selection: $model.settings.bitDepth) {
                    Text(tr("Авто", "Auto")).tag(0)
                    Text(tr("16 бит", "16 bit")).tag(16)
                    Text(tr("24 бит", "24 bit")).tag(24)
                }
                .frame(width: 180)
                .help(tr("«Авто» сохраняет 24 бита у hi‑res исходников, иначе 16 бит", "Auto keeps 24-bit depth for hi-res sources, otherwise 16-bit"))
            }

            Picker(tr("Частота:", "Sample rate:"), selection: $model.settings.sampleRate) {
                Text(tr("Как в исходнике", "Same as source")).tag(0)
                Text(tr("44,1 кГц", "44.1 kHz")).tag(44100)
                Text(tr("48 кГц", "48 kHz")).tag(48000)
                if fmt.isLossless {
                    Text(tr("88,2 кГц", "88.2 kHz")).tag(88200)
                    Text(tr("96 кГц", "96 kHz")).tag(96000)
                }
            }
            .frame(width: 210)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .disabled(model.isConverting)
    }

    private var destinationControls: some View {
        @Bindable var model = model
        let supportsCover = model.device.activePreset != nil || model.settings.format.supportsCover
        let rockbox = model.device.activePreset?.firmware == .rockbox
        return HStack(spacing: 12) {
            if rockbox {
                LabeledContent(tr("Папка Rockbox", "Rockbox Folder"),
                               value: (model.settings.location == .customFolder ? model.settings.outputFolder?.lastPathComponent : nil)
                                  ?? tr("Не выбрана", "Not Chosen"))
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Picker(tr("Сохранять:", "Save to:"), selection: $model.settings.location) {
                    Text(tr("Рядом с исходником", "Next to source")).tag(OutputLocation.nextToSource)
                    Text(model.settings.outputFolder?.lastPathComponent ?? tr("В папку…", "Choose folder…")).tag(OutputLocation.customFolder)
                }
                .frame(width: 290)
                .onChange(of: model.settings.location) { _, new in
                    if new == .customFolder, model.settings.outputFolder == nil { model.chooseOutputFolder() }
                    if model.settings.outputFolder == nil { model.settings.location = .nextToSource }
                }
            }
            Button(tr("Папка…", "Folder…")) { model.chooseOutputFolder() }

            Toggle(tr("Сохранять обложку исходника", "Keep original cover"), isOn: $model.settings.keepCover)
                .disabled(!supportsCover)
                .help(tr("Переносить встроенную обложку в новый файл", "Copy the embedded cover to the new file"))
            Toggle(tr("Перезаписывать файлы", "Overwrite files"), isOn: $model.settings.overwrite)
                .help(tr("Иначе к имени добавляется номер", "Otherwise a number is added to the filename"))
        }
    }
}
