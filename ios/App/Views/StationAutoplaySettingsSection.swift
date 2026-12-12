import SwiftUI

struct StationAutoplaySettingsSection: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        if player.canEditAutoplayDefault {
            Section {
                if player.autoplayDefault != nil {
                    Toggle(isOn: Binding(
                        get: { player.autoplayDefault ?? false },
                        set: { player.setAutoplayDefault($0) }
                    )) {
                        Text(StationMessages.shell("settings.autoplay"))
                    }
                    .disabled(player.isLoadingAutoplayDefault || player.isSavingAutoplayDefault
                        || player.autoplaySettingsError == "common.loadFailed")
                } else {
                    Text(StationMessages.shell("settings.autoplay"))
                }

                if player.isLoadingAutoplayDefault || player.isSavingAutoplayDefault {
                    ProgressView()
                }
                if let error = player.autoplaySettingsError {
                    Text(StationMessages.shell(error))
                        .foregroundStyle(.secondary)
                    if error == "common.loadFailed" {
                        Button(StationMessages.shell("common.retry")) {
                            player.refreshAutoplayDefault()
                        }
                    }
                }
            } footer: {
                Text(StationMessages.shell("settings.note.autoplay"))
            }
            .task { player.refreshAutoplayDefault() }
        }
    }
}
