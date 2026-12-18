import Foundation
import SoundsibleContract
import SoundsibleCore

/// About: app and station versions, station updates and installable components.
@MainActor
@Observable
final class StationSystemModel {
    private(set) var release: ReleaseInfo?
    private(set) var checkingUpdates = false
    private(set) var applyingUpdate = false
    private(set) var busyComponentID: String?
    var deleteComponentDataTarget: StationComponentInfo?
    let runner = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    func refresh() async {
        guard let app else { return }
        release = try? await app.client.latestRelease()
        guard let station = app.session.pairedConnection else { return }
        async let updates: Void = loadUpdates(app, station)
        async let components: Void = loadComponents(app, station)
        _ = await (updates, components)
    }

    private func loadUpdates(_ app: AppModel, _ station: ServerConnection) async {
        do {
            try await app.stationSettings.refreshUpdates(using: app.client, station: station)
        } catch {
            Log.network.debug("Station updates load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func loadComponents(_ app: AppModel, _ station: ServerConnection) async {
        do {
            try await app.stationSettings.refreshComponents(using: app.client, station: station)
        } catch {
            Log.network.debug("Station components load failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func checkUpdates() async {
        guard let app, let station = app.session.pairedConnection else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        await runner.perform(
            logLabel: "Check station updates",
            failureMessage: StationMessages.shell("updates.checkFailed")
        ) {
            try await app.stationSettings.checkUpdates(using: app.client, station: station)
        }
    }

    func applyUpdate() async {
        guard let app, let station = app.session.pairedConnection else { return }
        applyingUpdate = true
        defer { applyingUpdate = false }
        let succeeded = await runner.perform(logLabel: "Apply station update") {
            _ = try await app.client.applyStationUpdate(using: station)
        }
        if succeeded {
            await refresh()
        }
    }

    func install(_ component: StationComponentInfo) async {
        await componentAction(component, logLabel: "Install component", refreshSession: true) { client, station in
            _ = try await client.installStationComponent(component.id, using: station)
        }
    }

    func uninstall(_ component: StationComponentInfo) async {
        await componentAction(component, logLabel: "Uninstall component", refreshSession: true) { client, station in
            _ = try await client.uninstallStationComponent(component.id, using: station)
        }
    }

    func deleteComponentData(_ component: StationComponentInfo) async {
        await componentAction(component, logLabel: "Delete component data") { client, station in
            _ = try await client.deleteStationComponentData(component.id, using: station)
        }
    }

    private func componentAction(
        _ component: StationComponentInfo,
        logLabel: String,
        refreshSession: Bool = false,
        action: @MainActor (SoundsibleClient, ServerConnection) async throws -> Void
    ) async {
        guard let app, let station = app.session.pairedConnection else { return }
        busyComponentID = component.id
        defer { busyComponentID = nil }
        await runner.perform(
            logLabel: logLabel,
            failureMessage: StationMessages.shell("components.actionFailed")
        ) {
            try await action(app.client, station)
            try await app.stationSettings.refreshComponents(using: app.client, station: station)
            if refreshSession {
                await app.refreshSession()
            }
        }
    }
}
