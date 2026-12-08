import SwiftUI

struct MusicImportView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Импорт в «Музыку»", "Import into Music")).font(.headline)
            Toggle(tr("Импортировать после конвертации", "Import after Conversion"), isOn: $model.musicOptions.automatic)
            Toggle(tr("Добавлять в отдельный плейлист", "Add to a Separate Playlist"), isOn: $model.musicOptions.usePlaylist)
            if model.musicOptions.usePlaylist {
                TextField(tr("Название плейлиста", "Playlist Name"), text: $model.musicOptions.playlistName)
            }
            Divider()
            if model.isImporting {
                ProgressView(tr("Импорт в «Музыку»…", "Importing into Music…")).controlSize(.small)
            } else {
                Button(tr("Импортировать выбранные результаты", "Import Selected Results")) { model.importSelectedOutputs() }
                    .disabled(model.isConverting || !model.selectedTracks.contains(where: \.isConvertedOutput))
            }
            Text(tr("При первом импорте macOS может запросить разрешение на автоматизацию. Для синхронизации iPod используйте Finder.",
                    "macOS may request Automation access on first import. Use Finder to sync your iPod."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 330)
    }
}
