import SoundsibleDesign
import SwiftUI
import UIKit

@main
struct SoundsibleApp: App {
    @UIApplicationDelegateAdaptor(OfflineAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppearanceStorage.colorMode) private var colorMode = BuiltInColorMode.defaultMode

    private var preferredScheme: ColorScheme? {
        switch colorMode.forcedScheme {
        case .dark: .dark
        case .light: .light
        case nil: nil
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
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
                    Log.lifecycle.notice("Launched Soundsible \(version, privacy: .public) (\(build, privacy: .public))")
                    model.offline.restoreDownloads()
                    await model.start()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            Log.lifecycle.notice("Scene phase: \(String(describing: phase), privacy: .public)")
            if phase == .active {
                Task { await model.refreshSession() }
            }
            if phase == .background {
                model.player.flushPodcastProgress()
            }
        }
    }
}

enum AppearanceStorage {
    static let colorMode = "appearance.colorMode"
    static let accentSource = "appearance.accentSource"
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
