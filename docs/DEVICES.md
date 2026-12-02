# Apps, devices & remote control

[Back to guides](README.md)

Soundsible runs once on your server and plays across your browsers, desktop, and mobile devices.

## Supported platforms

| Platform | How you listen | Status |
| --- | --- | --- |
| **Any browser** | Web player or installable PWA at `http://<server>:5005/player/`. | Ready. |
| **Windows 11** (x64, ARM64) | [Desktop app](DESKTOP_BETA.md) that runs the server locally or connects to one you already run. | Beta. Unsigned installer, so Windows warns about an unknown publisher. |
| **Android** | APK attached to every [release](https://github.com/Arzuparreta/soundsible/releases) with offline copies and Android Auto. [Android guide](ANDROID_ALPHA.md) | Alpha. Tested on an emulator; Bluetooth and individual cars unverified. Manual updates. |
| **iPhone / iPad** | Browser/PWA works today. A [native iOS app](IOS.md) exists in the repository, but has never been run on a real device — contributors interested in testing or porting it are welcome. | Native app unverified. |
| **Other music apps** | Any [OpenSubsonic](OPENSUBSONIC.md) client can play your saved library; search, downloads, and DJ mode stay in Soundsible. | Depends on the client app. |
| **macOS, Linux** | Run the server [natively](INSTALL.md) or with [Docker](DOCKER.md) and listen in your browser or PWA. [Why there is no Linux app](DESKTOP_BETA.md#no-linux-app) | Ready via browser/PWA. |

## Control another device

When Soundsible is open on more than one device with the same account, you can control one device's playback from another without moving the audio.

1. Open the **Devices** sheet from the speaker icon in the desktop player bar or the top bar of the open player (Now Playing or DJ). In the Android app, use the **Devices** button at the top of the screen.
2. Select any online device in the list.

While another device is selected:

- Its current song, progress, queue, and DJ route appear in the player as if they were local.
- The controlled device's name stays visible in the mini-player pill on phones, in the open player's header, and in the desktop player bar. In the Android app, the **Devices** button shows it ("Playing on …").
- Every play, queue, radio, and DJ action — from Library, Search, Discover, Podcasts, menus, and keyboard shortcuts — runs on that device instead of starting audio locally.
- Controls the target device does not support (such as remote volume on Android) are hidden. The Android app also hides controls that only act on the phone itself while it controls another device: closing the player, autoplay, and the radio style.
- To return to local playback, open **Devices** and choose **This device**.

If this device has nothing loaded when you open Soundsible and another device on your account is already playing, the player attaches to that device automatically so you can control it right away.

## Move music between devices

Open **Devices** to transfer an active session:

- **Move music here** appears beside an idle device when this device has music loaded. Selecting it transfers playback to that device and switches control to it.
- **Listen here** appears beside a device with music when this device is idle. Selecting it brings playback to this device and switches control back here.
- When both devices have music loaded, no transfer button is shown so neither session is overwritten by accident.

If the destination browser requires a tap before it can start audio, Soundsible keeps the source playing and lets you know.

## When a device is offline or needs an update

- **Not reachable**: If the device you are controlling disconnects, Soundsible stays on it rather than switching silently. Open **Devices** (or tap the mini-player pill) to **Try again** once it is back or **Use this device** to return to local playback.
- **Update Soundsible on this device to control it**: An online device running an older app version that predates the remote-control protocol appears muted in the list and cannot be controlled until Soundsible is updated on that device.
