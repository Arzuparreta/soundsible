import Foundation
import SoundsibleContract
import SoundsibleCore

/// Choosing where playback happens: this device or another paired one, and
/// moving what plays between them.
@MainActor
@Observable
final class ConnectSheetModel {
    private let transfers = ScopedTask()
    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    private var scope: AccountScope? {
        app.map { AccountScope(generation: $0.session.pairingGeneration, accountID: $0.session.stationAccount?.id ?? "") }
    }

    /// A hand-over is in flight; the next one waits for it.
    var isTransferring: Bool { transfers.isRunning(in: scope) }

    func refreshDevices() async {
        await app?.player.remote.refreshDevices()
    }

    func select(_ target: RemoteTarget) async {
        await app?.player.remote.select(target)
    }

    /// Runs `operation` unless a hand-over is already running.
    func transfer(_ operation: @escaping @MainActor @Sendable () async -> Void) async {
        guard let scope else { return }
        _ = try? await transfers.run(in: scope) { await operation() }
    }

    func transferHere(from deviceID: String) async {
        await transfer { [weak self] in await self?.app?.player.remote.transferHere(from: deviceID) }
    }

    func transfer(to deviceID: String) async {
        await transfer { [weak self] in await self?.app?.player.remote.transfer(to: deviceID) }
    }
}
