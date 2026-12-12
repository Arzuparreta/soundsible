import SoundsibleDesign
import UIKit
import SwiftUI

@main
struct SoundsibleApp: App {
    // `@State` and not `@StateObject`: these models are `@Observable`, and the
    // Combine-era wrappers cannot see them at all.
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
                .task {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
                    Log.lifecycle.notice("Launched Soundsible \(version, privacy: .public) (\(build, privacy: .public))")
                    model.offline.restoreDownloads()
                    await model.start()
                }
        }
        // Background playback is the app's reason to exist, and whether a
        // failure happened before or after the screen locked is the first
        // thing anyone debugging it needs to know.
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
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == OfflineStore.sessionIdentifier else {
            completionHandler()
            return
        }
        OfflineStore.shared.handleBackgroundEvents(completionHandler)
    }
}
