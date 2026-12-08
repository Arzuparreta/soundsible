# iOS development from Linux

How a person or an agent installs, drives and observes the iOS app on a real
iPhone from a Linux machine, with no Mac and no paid Apple Developer account.
User-facing installation is in [`docs/IOS.md`](../../IOS.md); this page is for
whoever is changing the app.

Everything below was run on 2026-12-08 against an iPhone 14 on iOS 27.3,
connected over USB to a CachyOS workstation, with a free Apple ID. Each step
says whether it worked; where it did not, the failure is recorded so nobody
spends an afternoon rediscovering it.

## The shape of it

There is no iOS Simulator on Linux — it only exists inside Xcode on macOS — so
development happens on a physical phone:

| Step | Where | Tool |
| --- | --- | --- |
| Build the app | GitHub Actions `macos-26` runner (`ios-build.yml`) | `xcodebuild`, unsigned |
| Sign and install a build | This machine, phone on USB | `plumesign` (Impactor's CLI) |
| Launch, screenshot, tap, read the screen | This machine, phone on USB | `pymobiledevice3` |
| Read the app's logs | This machine, phone on USB | `pymobiledevice3 syslog` |
| Read and symbolicate crashes | This machine | `pymobiledevice3 crash` + `scripts/ios_symbolicate.py` |
| Keep everyday installs signed | The phone itself | SideStore + LocalDevVPN |

`scripts/ios_device.sh` wraps every phone-side step. Start with
`scripts/ios_device.sh doctor`.

## The development loop

```sh
scripts/ios_device.sh doctor              # tools, device, Developer Mode, DDI, installed bundle
scripts/ios_device.sh mount               # after every phone reboot
scripts/ios_device.sh install pr:123      # or branch:<name>, run:<id>, path/to/Soundsible.ipa
scripts/ios_device.sh launch
scripts/ios_device.sh ui                  # what is on screen, as text
scripts/ios_device.sh screenshot          # prints a 1/3-size PNG to look at, then the full one
scripts/ios_device.sh tap 0.30 0.67       # fractions of the screen from the top left
scripts/ios_device.sh drag 0.5 0.8 0.5 0.3
scripts/ios_device.sh button home
scripts/ios_device.sh logs 30             # the app's own log, for 30 seconds
scripts/ios_device.sh logs 30 --all       # everything the Soundsible process writes
scripts/ios_device.sh crashes --pull      # downloads the app's .ips reports
scripts/ios_device.sh symbolicate ~/.cache/soundsible-ios/crashes/Soundsible-….ips
```

A build only reaches the phone after CI has built it: push the branch, wait
for the CI run's `ios / app` job, then `install branch:<name>`. CI builds iOS
only when `ios/**` or `ios-build.yml` changed; for any other branch, start the
build by hand with `gh workflow run ios-build.yml --ref <branch>` and install
it with `run:<id>`.

### Reading the screen and touching it

* `ui` walks the foreground app's accessibility elements and prints their
  labels in focus order — the fastest way to know which screen is showing and
  what a list contains. It returns nothing while the phone is locked; set
  **Settings → Display & Brightness → Auto-Lock → Never** for a session.
* The accessibility service gives no element positions (`Frame` reads back
  `null`), so taps are aimed from a screenshot: `tap x y` takes fractions of
  the screen, `x = pixel_x / width`, `y = pixel_y / height`, measured on either
  PNG `screenshot` prints.
* Taps, drags and the home button go through CoreDevice
  (`pymobiledevice3 developer core-device hid`). A tap takes about a second.
* Typing text is untested.
* `ui` moves the accessibility focus through every element, and a list
  scrolls to follow it: after `ui` a long list sits at its end. Read the
  screen with a screenshot when the scroll position matters.
* `launch` kills the app before starting it. To come back to a running app —
  to check that playback survived the background — tap its icon instead.
* A phone woken with `button home` turns its screen off again within seconds,
  so a lock-screen check is `button home`, then the tap at once, then a
  screenshot after another `button home`.

### Logs

The app logs through `os.Logger`, every logger under the subsystem
`com.soundsible.player`. `logs` keeps only that subsystem; the unfiltered
process wrote close to 4 000 lines in 15 seconds when this was measured, almost
all of it from system frameworks.

Two rules for app code, both because the log is read from another machine:

* Interpolated values are hidden as `<private>` unless the call says
  `privacy: .public`. Mark everything that is not a secret public — paths,
  status codes, track IDs, error descriptions. Never log a token, a pairing
  code or request headers.
* Log failures where they are caught. A `catch` that only sets a UI string
  leaves nothing to read when a person reports "it said it failed".

`App/Support/Log.swift` holds the shared loggers. `LoggingTransport` logs
every request the API client sends (method, path, status, bytes, time);
streams, artwork and downloads bypass that client and log their own failures.

### Callbacks from Apple frameworks

The app target defaults to main-actor isolation, and Swift 6 checks that
isolation when a closure runs, not only when it compiles. A closure written in
a main-actor type is main-actor isolated; when a framework calls it from its
own queue the check fails with `_dispatch_assert_queue_fail` and the app dies
with `EXC_BREAKPOINT`. That was the crash on the first track: MediaPlayer
calls `MPMediaItemArtwork`'s request handler on its own queue.

So every closure that an Apple framework stores and calls back later —
artwork handlers, remote command targets, KVO change handlers — is built in a
`nonisolated` function, where it carries no isolation, and reaches the main
actor itself. `NowPlayingPublisher.artwork(for:)`,
`RemoteCommandBridge.addTarget` and `DualDeckPlayer.observeStatus` are the
pattern. Callbacks delivered on `.main` (a periodic time observer on the main
queue, a capture delegate set with `queue: .main`) pass the check.

### Crashes

iOS writes a JSON crash report (`.ips`) and names the system's frames in it,
but leaves the app's own frames as offsets (`Soundsible + 0x17ba0`). Naming
those needs the debug symbols of that exact build, so `ios-build.yml` uploads a
`soundsible-ios-dsym` artifact next to the IPA: the dSYM and
`Soundsible.symbols.txt`, a symbol table demangled on the macOS runner.
Releases attach it too.

`install` remembers which CI run it installed, and `symbolicate` fetches that
run's symbols. `scripts/ios_symbolicate.py` checks that the report's binary
UUID matches the dSYM and warns when it does not. File and line numbers need
`llvm-symbolizer`; function names do not.

A build installed from a local file, or by SideStore from a release, has no
recorded run. Pass `run:<id>` to `symbolicate` (for a release, the run of the
tag's Release workflow).

## One-time setup

### On the computer

```sh
sudo pacman -S usbmuxd                    # the USB channel to the phone
uv tool install --python 3.13 pymobiledevice3
```

`plumesign` is the command-line half of
[Impactor](https://github.com/khcrysalis/Impactor): download
`plumesign-linux-x86_64` from its releases into `~/AppImages/` (or point
`PLUMESIGN` at it) and log in once:

```sh
script -qfec "~/AppImages/plumesign-linux-x86_64 account login -u <apple-id>" /dev/null
```

It asks for the password and the two-factor code. The account is saved in
`~/.config/PlumeImpactor/`, including the private key of the development
certificate it creates.

`plumesign` misbehaves in two ways that `ios_device.sh install` works around:
it refuses to run without a terminal, and `--udid` reports "Device ID … not
found" for a device that is connected. The script runs it under `script` and
answers its device prompt with a carriage return. The first install of an app
that uses app groups can fail with "Application Group … is not available";
running it again worked.

### On the phone

1. Connect it, tap **Trust**.
2. Install anything signed (SideStore below), then enable
   **Settings → Privacy & Security → Developer Mode** and confirm after the
   restart.
3. `scripts/ios_device.sh mount` mounts the Developer Disk Image that
   screenshots, launching and the HID tools need. iOS unmounts it on every
   reboot.

### SideStore, so installs renew without the computer

A free Apple ID signs for seven days. SideStore renews on the phone itself,
through LocalDevVPN. Setting it up on iOS 27 took several detours:

* **Install:** patch `ALTAppGroups` first (below), then
  `plumesign sign -p SideStore.ipa --apple-id --register-and-install`
  (SideStore's GitHub releases). The GUI installers (iloader, Impactor) need a
  desktop session; this machine usually has none.
* **`ALTAppGroups` must name the signed app group.** `plumesign` renames the
  app group entitlement to `group.com.SideStore.SideStore.<team>` but leaves
  `ALTAppGroups` in `Info.plist` as `group.com.SideStore.SideStore`.
  SideStore 0.7.0-alpha looks its shared container up through that key, gets
  none, and on every launch reruns its maintenance passes: it signs out, drops
  the certificate's private key, deactivates it and resets the anisette
  settings. Its console log (`/Documents/ConsoleLogs` in SideStore's
  container) shows `reconcileSelfReinstallation: Failed to get App Group
  container.` followed by `Clearing all Keychain items`. Before signing, set
  `ALTAppGroups` in `Payload/SideStore.app/Info.plist` and in
  `PlugIns/AltWidgetExtension.appex/Info.plist` to
  `["group.com.SideStore.SideStore.<team>"]`. An installed SideStore can be
  fixed in place: sign the patched IPA with `plumesign sign … -o <out.ipa>`
  and install it with `pymobiledevice3 apps install <out.ipa>`, which keeps
  its data. The first launch afterwards still runs the passes once, so set
  the anisette server and the certificate up again that one time. Its
  database also moves into the shared container then, so SideStore forgets
  its sources and the apps it installed (the apps stay on the phone): add the
  source again and install each app from it, which updates the copy already
  there and keeps its data. Certificate Management lists certificates only
  after signing in. SideStore's
  `main` branch reads the groups from the entitlements instead, so releases
  after 0.7.0-alpha should not need this.
* **Pairing file:** SideStore on iOS 26.4+ needs a *Remote Pairing* file, not
  the lockdown pairing record most tools write. With the old one, installs fail
  with "utun is present but no ipsec/IKEv2 interface found". Generate it with
  [`idevice-tools`](https://github.com/jkcoxson/idevice)
  `remotepairing_lockdown pair <hostname> rp.plist` and copy it into SideStore's
  Documents as both `ALTPairingFile.mobiledevicepairing` and
  `rp_pairing_file.plist` (`afcclient --documents <sidestore-bundle> put …`;
  `afcclient` will not overwrite, so `rm` first). Health Check then shows the
  pairing file verified.
* **LocalDevVPN 1.3+:** Tunnel IP `10.7.0.2/30`, Device IP `10.7.0.1/32`, then
  reboot the phone.
* **Signing in** failed with `ADI native error (-45063)` while
  *On-Device Anisette* was on. Turn it off under **Settings → User
  Customizations** and tap **Restart Now** in the alert — dismissing the alert
  discards the change. Then pick `https://mac-ani.jkcoxson.com` in **Anisette
  Servers**, set **Anisette Client Configuration → Client Info** to
  `<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>`,
  **Reset adi.pb** keeping headers, and sign in. Never tap **Reset to
  Defaults** there.
* **One certificate for everything.** A free account holds one development
  certificate, and `plumesign` created it. SideStore offers to revoke it on
  sign-in: **don't** — that invalidates SideStore itself and every app
  `plumesign` installed. Instead give SideStore the same certificate: in
  **Certificate Management**, long-press the account's certificate,
  **Add pKey (.der)**, pick a copy of `~/.config/PlumeImpactor/keys/<team>/key.pem`
  put in SideStore's Documents as `key.pem`, then swipe right → **Activate**,
  then sign in. The maintainer keeps that copy on the phone so the key can be
  added again without the computer; leave it there.
* **When SideStore signs itself out** it also deactivates the certificate,
  and the next sign-in offers to revoke again. Re-activate it in Certificate
  Management first. If it happens on every launch, `ALTAppGroups` is wrong
  (above).

SideStore counts against the free account's limit of three signed apps, as
does Soundsible. A third app (WebDriverAgent, say) would use the last slot.

## What does not work, and why

| Tried | Result |
| --- | --- |
| iOS Simulator, T3 Code device tools | Need Xcode, so a Mac. |
| `idevice-tools screenshot` | Hangs: its userspace TCP stack loops on an out-of-order segment. `pymobiledevice3` works. |
| `idevice-tools screencaptureservice` | "ServiceNotFound" on iOS 27. |
| `idevice-tools hid tap` | Reports success, nothing happens. Its `drag` and `button` work; `pymobiledevice3`'s `tap` works. |
| Pressing an element by accessibility label | The focus moves to it but it is not activated — the call needs an entitlement only Apple's processes carry. |
| Element positions from accessibility | `Frame` and similar attributes read back `null`. |
| CoreDevice lock state | "not implemented" on iOS 27.3; a locked phone shows up as `ui` printing nothing. |
| Typing text | Untested (`core-device universal-hid-service type` exists). |
| WebDriverAgent | Untried. It would give element positions and real taps by label, at the cost of building it on the macOS runner and the third app slot. |
