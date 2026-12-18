import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SettingsNotice: Equatable {
    var tone: DesignStatusTone = .danger
    let message: String
}

@MainActor @Observable
final class SettingsActionRunner {
    var isWorking = false
    var notice: SettingsNotice?

    var errorMessage: String? {
        get { notice?.tone == .danger ? notice?.message : nil }
        set { notice = newValue.map { SettingsNotice(tone: .danger, message: $0) } }
    }

    @discardableResult
    func perform(
        logLabel: String,
        failureMessage: String? = nil,
        pendingMessage: String? = nil,
        _ operation: @MainActor () async throws -> Void
    ) async -> Bool {
        isWorking = true
        notice = pendingMessage.map { SettingsNotice(tone: .info, message: $0) }
        defer { isWorking = false }
        do {
            try await operation()
            if notice?.message == pendingMessage {
                notice = nil
            }
            return true
        } catch is CancellationError {
            if notice?.message == pendingMessage {
                notice = nil
            }
            return false
        } catch {
            Log.network.error("\(logLabel, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            notice = SettingsNotice(tone: .danger, message: failureMessage ?? error.localizedDescription)
            return false
        }
    }

    func setInfo(_ message: String) {
        notice = SettingsNotice(tone: .info, message: message)
    }

    func setError(_ message: String) {
        notice = SettingsNotice(tone: .danger, message: message)
    }

    func clear() {
        notice = nil
    }
}

struct SettingsNoticeSection: View {
    let notice: SettingsNotice?

    var body: some View {
        if let notice {
            FormNoticeSection(tone: notice.tone, message: notice.message)
        }
    }
}

func stationRoleLabel(_ role: String) -> String {
    role == "admin"
        ? StationMessages.shell("users.roleAdmin")
        : StationMessages.shell("users.roleMember")
}
