import CoreSpotlight
import SoundsibleDesign
import SwiftUI
import UIKit

@main
struct SoundsibleApp: App {
    @UIApplicationDelegateAdaptor(OfflineAppDelegate.self) private var appDelegate
    /// Built with the process, not with a window: Siri and Shortcuts start the
    /// app in the background with no scene, and their actions need the model.
    private let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = AppModel()
        self.model = model
        SiriActions.shared.app = model
    }

    private var preferredScheme: ColorScheme? {
        switch model.preferences.themeMode {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        case .custom:
            let derived = CustomThemeColor.deriveCustomColors(
                model.preferences.customSeeds,
                scheme: model.preferences.customScheme
            )
            return derived.scheme == .dark ? .dark : .light
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(preferredScheme)
                .environment(model)
                .environment(model.player)
                .environment(model.offline)
                .environment(model.preferences)
                .environment(model.stationSettings)
                .environment(model.haptics)
                .task {
                    let version = AppFormatters.appVersion.isEmpty ? "?" : AppFormatters.appVersion
                    let build = AppFormatters.buildNumber.isEmpty ? "?" : AppFormatters.buildNumber
                    Log.lifecycle.notice("Launched Soundsible \(version, privacy: .public) (\(build, privacy: .public))")
                    model.offline.restoreDownloads()
                    await model.start()
                }
                .onOpenURL { url in
                    if let target = DeepLinkRouter.parse(url: url) {
                        model.deepLinks.handle(target)
                    }
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                          let target = DeepLinkRouter.parseSpotlightIdentifier(id) else { return }
                    model.deepLinks.handle(target)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            Log.lifecycle.notice("Scene phase: \(String(describing: phase), privacy: .public)")
            if phase == .active {
                Task { await model.refreshSession() }
            }
            if phase == .background {
                model.player.podcast.flush()
            }
        }
    }
}

final class OfflineAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == OfflineStore.sessionIdentifier else {
            completionHandler()
            return
        }
        OfflineStore.shared.handleBackgroundEvents(completionHandler)
    }
}
