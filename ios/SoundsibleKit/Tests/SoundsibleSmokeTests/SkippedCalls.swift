import XCTest

/// Client calls the smoke run does not make, and why. The engine behind it is
/// somebody's real library and account, so a call is skipped when it would
/// change or delete data the test did not create, start a download, or touch
/// station administration, sign-in or third-party accounts.
///
/// | Call | Reason |
/// | --- | --- |
/// | `login`, `previewInvite`, `acceptInvite`, `logout`, `changePassword`, `updateProfile` | Changes or ends the account session the smoke token belongs to. |
/// | `claimPairingCode`, `createPairingSession`, `openPairingDisplay`, `closePairingDisplay`, `confirmPairingSession`, `cancelPairingSession`, `revokePairedDevice`, `tvAuth*` | Creates, approves or revokes real device credentials. |
/// | `createStationUser`, `updateStationUser`, `setStationUserPassword`, `revokeStationUserSessions`, `deleteStationUser`, `createStationInvite`, `revokeStationInvite` | Station administration of real accounts. |
/// | `checkStationUpdates`, `applyStationUpdate`, `installStationComponent`, `uninstallStationComponent`, `deleteStationComponentData` | Changes or restarts the station. |
/// | `editTrackMetadata`, `uploadTrackArtwork`, `removeTrackArtwork`, `deleteFromLibrary`, `removeDownload`, `clearFailedDownloads`, `clearAllDownloads`, `requestLoudness`, `triggerLibraryScan`, `purgeMissingLibraryFiles`, `repairLibrary` | Modifies, deletes or rescans library files. |
/// | `rotateSubsonicPassword`, `revokeSubsonicPassword` | Replaces the real Subsonic credential. |
/// | `connectListenBrainz`, `connectMaloja`, `authorizeLastFm`, `completeLastFm`, `configureLastFmApp`, `clearLastFmApp`, `setScrobbleEnabled`, `disconnectScrobble`, `retryScrobble` | Third-party accounts and what gets scrobbled. |
/// | `uploadMigration`, `startMigration`, `controlMigration`, `decideMigrationTrack` | Creates migration jobs that import into the library. |
/// | `setLyricsOffset` | Writes the stored lyric timing of a real song. |
/// | `recordListeningEvent`, `updateDiscoveryLearning` (and the save, unsave, subscribe, download, not-interested commands) | Alters listening history, recommendation learning, bookmarks or starts downloads. |
/// | `registerDevice`, `publishPlaybackState`, `playOnDevice`, `sendDeviceCommand`, `transferPlayback` | Presence and playback state other devices would see, or control of a real player. |
/// | `djCancelWork` | Reached through the cancellation test in `DjWorkClientTests`, against a stub. |
enum SkippedCalls {}
