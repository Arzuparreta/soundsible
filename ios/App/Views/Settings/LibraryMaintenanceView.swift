import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct LibraryMaintenanceView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var loading = false
    @State private var busyAction = false
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var confirmPurge = false
    @State private var confirmRepair = false

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

    var body: some View {
        Form {
            scanSection
            loudnessSection
            repairSection

            if let statusMessage {
                Section {
                    NoticeBanner(tone: statusIsError ? .danger : .info, message: statusMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle(StationMessages.shell("settings.libraryCard"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog(
            StationMessages.main("settings.purgeTitle"),
            isPresented: $confirmPurge,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("settings.purgeConfirm"), role: .destructive) {
                Task { await purgeMissing() }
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
                Task { await repairLibrary(dryRun: false) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.shell("settings.repairMsg"))
        }
    }

    @ViewBuilder
    private var scanSection: some View {
        Section {
            if let scan = stationSettings.libraryScanStatus {
                let isScanning = ["queued", "scanning", "running"].contains(scan.state)
                HStack {
                    Text(StationMessages.shell("settings.rescan"))
                    Spacer()
                    StatusTag(scan.state, tone: isScanning ? .accent : .neutral)
                }
                if scan.discovered > 0 {
                    LabeledContent(
                        StationMessages.shell("common.loading"),
                        value: StationMessages.native(
                            "maintenance.scanProgress",
                            params: ["processed": "\(scan.processed)", "total": "\(scan.discovered)"]
                        )
                    )
                    if isScanning {
                        ProgressView(value: Double(scan.processed), total: Double(max(scan.discovered, 1)))
                    }
                }
                if let error = scan.error, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else if loading {
                ProgressView(StationMessages.shell("common.loading"))
            }

            Button(StationMessages.shell("settings.rescan")) {
                Task { await rescan() }
            }
            .disabled(busyAction)

            Button(StationMessages.native("settings.reloadStation")) {
                Task { await reloadStation() }
            }
            .disabled(busyAction)
        } header: {
            Text(StationMessages.shell("settings.group.sync"))
        } footer: {
            Text(StationMessages.shell("settings.note.sync"))
        }
    }

    @ViewBuilder
    private var loudnessSection: some View {
        Section {
            if let loudness = stationSettings.loudnessStatus {
                HStack {
                    Text(StationMessages.native("maintenance.loudness"))
                    Spacer()
                    StatusTag(loudness.activity, tone: loudness.enabled ? .accent : .neutral)
                }
                if let measured = loudness.measured {
                    LabeledContent(StationMessages.native("maintenance.measured"), value: "\(measured)")
                }
                if let pending = loudness.pending, pending > 0 {
                    LabeledContent(StationMessages.native("maintenance.pending"), value: "\(pending)")
                }
                if let unmeasurable = loudness.unmeasurable, unmeasurable > 0 {
                    LabeledContent(StationMessages.native("maintenance.unmeasurable"), value: "\(unmeasurable)")
                }
                if let failed = loudness.failed, failed > 0 {
                    LabeledContent(StationMessages.native("maintenance.failed"), value: "\(failed)")
                }
            } else {
                Text(StationMessages.shell("common.loading"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(StationMessages.native("maintenance.loudness"))
        }
    }

    private var repairSection: some View {
        Section {
            Button(StationMessages.native("maintenance.dryRun")) {
                Task { await repairLibrary(dryRun: true) }
            }
            .disabled(busyAction)

            Button(StationMessages.shell("settings.repair"), role: .destructive) {
                confirmRepair = true
            }
            .disabled(busyAction)

            Button(StationMessages.shell("settings.purgeFiles"), role: .destructive) {
                confirmPurge = true
            }
            .disabled(busyAction)
        } header: {
            Text(StationMessages.shell("settings.group.maintenance"))
        } footer: {
            Text(StationMessages.shell("settings.note.maintenance"))
        }
    }

    private func refresh() async {
        guard let station = connection else { return }
        loading = true
        defer { loading = false }
        await stationSettings.refreshLibraryMaintenance(using: model.client, station: station)
    }

    private func rescan() async {
        guard let station = connection else { return }
        busyAction = true
        statusIsError = false
        statusMessage = StationMessages.main("settings.toast.scanning")
        defer { busyAction = false }
        do {
            try await stationSettings.triggerLibraryScan(using: model.client, station: station)
            for _ in 0..<40 {
                guard let scan = stationSettings.libraryScanStatus else { break }
                if !["queued", "scanning", "running"].contains(scan.state) { break }
                try? await Task.sleep(for: .milliseconds(500))
                await stationSettings.refreshLibraryMaintenance(using: model.client, station: station)
            }
            if let scan = stationSettings.libraryScanStatus,
               !["queued", "scanning", "running"].contains(scan.state) {
                if scan.state == "failed" {
                    statusIsError = true
                    statusMessage = scan.error ?? StationMessages.main("settings.toast.scanFailed")
                } else {
                    statusMessage = StationMessages.main(
                        "settings.toast.scanned",
                        params: [
                            "added": "\(scan.added)",
                            "failed": "\(scan.failed)",
                            "updated": "\(scan.updated)",
                        ]
                    )
                }
            }
            await model.refreshCollection()
        } catch {
            Log.network.error("Library rescan failed: \(error.localizedDescription, privacy: .public)")
            statusIsError = true
            statusMessage = StationMessages.main("settings.toast.scanFailed")
        }
    }

    private func reloadStation() async {
        busyAction = true
        statusIsError = false
        statusMessage = StationMessages.main("settings.toast.syncing")
        defer { busyAction = false }
        await model.refreshSession()
        await refresh()
        if let failure = model.collectionFailure {
            statusIsError = true
            statusMessage = failure
        } else {
            statusMessage = StationMessages.main("settings.toast.synced")
        }
    }

    private func purgeMissing() async {
        guard let station = connection else { return }
        busyAction = true
        statusIsError = false
        statusMessage = StationMessages.main("settings.toast.purging")
        defer { busyAction = false }
        do {
            let result = try await model.client.purgeMissingLibraryFiles(using: station)
            let count = result.removed ?? 0
            statusMessage = StationMessages.main("settings.toast.purged", params: ["count": "\(count)"])
            await model.refreshCollection()
        } catch {
            Log.network.error("Purge missing failed: \(error.localizedDescription, privacy: .public)")
            statusIsError = true
            statusMessage = StationMessages.main("settings.toast.purgeFailed")
        }
    }

    private func repairLibrary(dryRun: Bool) async {
        guard let station = connection else { return }
        busyAction = true
        statusIsError = false
        statusMessage = StationMessages.main(dryRun ? "settings.toast.repairScanning" : "settings.toast.repairing")
        defer { busyAction = false }
        do {
            _ = try await model.client.repairLibrary(dryRun: dryRun, using: station)
            statusMessage = StationMessages.main(dryRun ? "settings.toast.repairScanned" : "settings.toast.repaired")
            if !dryRun {
                await model.refreshCollection()
            }
        } catch {
            Log.network.error("Library repair failed: \(error.localizedDescription, privacy: .public)")
            statusIsError = true
            statusMessage = StationMessages.main("settings.toast.repairFailed")
        }
    }
}
