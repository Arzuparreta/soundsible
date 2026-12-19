import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct LibraryMaintenanceView: View {
    var body: some View {
        ScreenHost(make: LibraryMaintenanceModel.init) { LibraryMaintenanceViewContent(screen: $0) }
    }
}

private struct LibraryMaintenanceViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: LibraryMaintenanceModel
    @State private var confirmPurge = false
    @State private var confirmRepair = false

    private var stationSettings: StationSettingsStore { app.stationSettings }

    var body: some View {
        List {
            scanSection
            loudnessSection
            repairSection
            SettingsNoticeSection(notice: screen.runner.notice)
        }
        .settingsScreen(StationMessages.shell("settings.libraryCard"))
        .task {
            screen.bind(app)
            await screen.refresh()
        }
        .refreshable { await screen.refresh() }
        .confirmationDialog(
            StationMessages.main("settings.purgeTitle"),
            isPresented: $confirmPurge,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("settings.purgeConfirm"), role: .destructive) {
                Task { await screen.purgeMissing() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.main("settings.purgeMsg"))
        }
        .confirmationDialog(
            StationMessages.main("settings.repairTitle"),
            isPresented: $confirmRepair,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("settings.repairConfirm"), role: .destructive) {
                Task { await screen.repairLibrary(dryRun: false) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.shell("settings.repairMsg"))
        }
    }

    private var scanSection: some View {
        SettingsSection(StationMessages.shell("settings.group.sync"), footer: StationMessages.shell("settings.note.sync")) {
            if let scan = stationSettings.libraryScanStatus {
                let isScanning = LibraryMaintenanceModel.isScanning(scan.state)
                SettingsTagRow(
                    title: StationMessages.shell("settings.rescan"),
                    tag: scan.state,
                    tone: isScanning ? .accent : .neutral
                )
                if scan.discovered > 0 {
                    SettingsValueRow(
                        StationMessages.shell("common.loading"),
                        value: StationMessages.native(
                            "maintenance.scanProgress",
                            params: ["processed": "\(scan.processed)", "total": "\(scan.discovered)"]
                        )
                    )
                    if isScanning {
                        ProgressView(value: Double(scan.processed), total: Double(max(scan.discovered, 1)))
                            .settingsRowChrome()
                    }
                }
                if let error = scan.error, !error.isEmpty {
                    Text(error).themedFont(.caption, ink: .danger).settingsRowChrome()
                }
            } else if screen.loading {
                SettingsLoadingRow()
            }

            SettingsActionRow(StationMessages.shell("settings.rescan")) {
                Task { await screen.rescan() }
            }
            .disabled(screen.runner.isWorking)

            SettingsActionRow(StationMessages.native("settings.reloadStation")) {
                Task { await screen.reloadStation() }
            }
            .disabled(screen.runner.isWorking)
        }
    }

    private var loudnessSection: some View {
        SettingsSection(StationMessages.native("maintenance.loudness")) {
            if let loudness = stationSettings.loudnessStatus {
                SettingsTagRow(
                    title: StationMessages.native("maintenance.loudness"),
                    tag: loudness.activity,
                    tone: loudness.enabled ? .accent : .neutral
                )
                if let measured = loudness.measured {
                    SettingsValueRow(StationMessages.native("maintenance.measured"), value: "\(measured)")
                }
                if let pending = loudness.pending, pending > 0 {
                    SettingsValueRow(StationMessages.native("maintenance.pending"), value: "\(pending)")
                }
                if let unmeasurable = loudness.unmeasurable, unmeasurable > 0 {
                    SettingsValueRow(StationMessages.native("maintenance.unmeasurable"), value: "\(unmeasurable)")
                }
                if let failed = loudness.failed, failed > 0 {
                    SettingsValueRow(StationMessages.native("maintenance.failed"), value: "\(failed)")
                }
            } else {
                SettingsCaptionRow(StationMessages.shell("common.loading"))
            }
        }
    }

    private var repairSection: some View {
        SettingsSection(
            StationMessages.shell("settings.group.maintenance"),
            footer: StationMessages.shell("settings.note.maintenance")
        ) {
            SettingsActionRow(StationMessages.native("maintenance.dryRun")) {
                Task { await screen.repairLibrary(dryRun: true) }
            }
            .disabled(screen.runner.isWorking)

            SettingsActionRow(StationMessages.shell("settings.repair"), role: .destructive) {
                confirmRepair = true
            }
            .disabled(screen.runner.isWorking)

            SettingsActionRow(StationMessages.shell("settings.purgeFiles"), role: .destructive) {
                confirmPurge = true
            }
            .disabled(screen.runner.isWorking)
        }
    }
}
