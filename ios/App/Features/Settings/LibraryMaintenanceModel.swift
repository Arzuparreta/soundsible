import Foundation
import SoundsibleContract
import SoundsibleCore

/// Rescanning, loudness analysis and repair of the station's library.
@MainActor
@Observable
final class LibraryMaintenanceModel {
    private(set) var loading = false
    let runner = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    static func isScanning(_ state: String) -> Bool {
        ["queued", "scanning", "running"].contains(state)
    }

    func refresh() async {
        guard let app, let station = app.session.pairedConnection else { return }
        loading = true
        defer { loading = false }
        await app.stationSettings.refreshLibraryMaintenance(using: app.client, station: station)
    }

    func rescan() async {
        guard let app, let station = app.session.pairedConnection else { return }
        let settings = app.stationSettings
        await runner.perform(
            logLabel: "Library rescan",
            failureMessage: StationMessages.main("settings.toast.scanFailed"),
            pendingMessage: StationMessages.main("settings.toast.scanning")
        ) { [self] in
            try await settings.triggerLibraryScan(using: app.client, station: station)
            for _ in 0..<40 {
                guard let scan = settings.libraryScanStatus, Self.isScanning(scan.state) else { break }
                try? await Task.sleep(for: .milliseconds(500))
                await settings.refreshLibraryMaintenance(using: app.client, station: station)
            }
            if let scan = settings.libraryScanStatus, !Self.isScanning(scan.state) {
                if scan.state == "failed" {
                    runner.setError(scan.error ?? StationMessages.main("settings.toast.scanFailed"))
                } else {
                    runner.setInfo(StationMessages.main(
                        "settings.toast.scanned",
                        params: ["added": "\(scan.added)", "failed": "\(scan.failed)", "updated": "\(scan.updated)"]
                    ))
                }
            }
            await app.collectionStore.refresh()
        }
    }

    func reloadStation() async {
        guard let app else { return }
        await runner.perform(
            logLabel: "Reload station",
            pendingMessage: StationMessages.main("settings.toast.syncing")
        ) { [self] in
            await app.refreshSession()
            await refresh()
            if let failure = app.collectionStore.collectionFailure {
                runner.setError(failure)
            } else {
                runner.setInfo(StationMessages.main("settings.toast.synced"))
            }
        }
    }

    func purgeMissing() async {
        guard let app, let station = app.session.pairedConnection else { return }
        await runner.perform(
            logLabel: "Purge missing",
            failureMessage: StationMessages.main("settings.toast.purgeFailed"),
            pendingMessage: StationMessages.main("settings.toast.purging")
        ) { [self] in
            let result = try await app.client.purgeMissingLibraryFiles(using: station)
            runner.setInfo(StationMessages.main("settings.toast.purged", params: ["count": "\(result.removed ?? 0)"]))
            await app.collectionStore.refresh()
        }
    }

    func repairLibrary(dryRun: Bool) async {
        guard let app, let station = app.session.pairedConnection else { return }
        await runner.perform(
            logLabel: "Library repair",
            failureMessage: StationMessages.main("settings.toast.repairFailed"),
            pendingMessage: StationMessages.main(dryRun ? "settings.toast.repairScanning" : "settings.toast.repairing")
        ) { [self] in
            _ = try await app.client.repairLibrary(dryRun: dryRun, using: station)
            runner.setInfo(StationMessages.main(dryRun ? "settings.toast.repairScanned" : "settings.toast.repaired"))
            if !dryRun {
                await app.collectionStore.refresh()
            }
        }
    }
}
