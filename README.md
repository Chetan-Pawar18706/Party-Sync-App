# Party Sync

![Party Sync home screen](docs/screenshot.png)

Party Sync plays the **same song on several devices at once, in sync**, over a
single Wi-Fi network or phone hotspot. One device hosts the room and controls
the music; the other devices join and follow.

Everything stays on your local network: no internet connection, accounts,
cloud services or databases are used.

> The screenshot above is the real home screen, rendered from the widget tree at
> 1280×900. It does not include the native Windows window frame.

---

## What it does

- **Host:** pick a song, see connected devices, play/pause/seek, set a master
  volume for every device, and control each device's volume or mute separately.
  Picking another song stages it; the current song keeps playing until every
  guest has the new file and the host presses **Play new song**.
- **Guests:** find rooms automatically over UDP broadcast, or connect by IP.
  Each guest has a −1000…+1000 ms delay trim in 5 ms steps, saved per device
  and audio route.
- **Sync V2:** one monotonic stopwatch drives every schedule; 12 pings 80 ms
  apart every 10 s, high-RTT samples are discarded and the offset is the median
  of the best three. Starts use a muted 350 ms warm start and a 2 s shared
  instant. Playback reports drift every 2 s and corrects with bounded speed
  changes or a seek.
- **Calibration:** host **Calibrate all** / **Test beat** and guest
  **Calibrate this device** use a click track and the microphone.
- **Background audio (Android):** a foreground service keeps playback and the
  sync timers alive when the screen is off.

## Supported platforms

| Platform | Status |
| --- | --- |
| Windows 10/11 (x64) | Primary target |
| Android 7.0+ (API 24+) | Supported |
| iOS, macOS, Linux | Not configured yet — see [Future platforms](#future-platforms) |

---

## Before you start (setup)

You need **Flutter 3.50 or newer** (Dart 3.14+).

1. Install Flutter: <https://docs.flutter.dev/get-started/install>
2. Check your setup:

   ```powershell
   flutter doctor
   ```

3. Platform-specific tools:

   - **Windows builds:** install Visual Studio 2022 with the
     **Desktop development with C++** workload and a **Windows 10/11 SDK**.
   - **Android builds:** install Android Studio (or the Android SDK
     command-line tools), then accept the licenses:

     ```powershell
     flutter doctor --android-licenses
     ```

## 1. Get the dependencies

From the project folder:

```powershell
flutter pub get
```

## 2. Run the app while developing

List the connected devices/emulators:

```powershell
flutter devices
```

Run on Windows:

```powershell
flutter run -d windows
```

Run on an Android device or emulator (replace `<android-id>` with the id from
`flutter devices`, for example `emulator-5554`):

```powershell
flutter run -d <android-id>
```

## 3. Build release versions

Android APK:

```powershell
flutter build apk --release
```

The APK is written to `build\app\outputs\flutter-apk\app-release.apk`.

Windows (x64):

```powershell
flutter build windows --release
```

The Windows release bundle is written to
`build\windows\x64\runner\Release\`.

> Before publishing an Android release, configure your own signing key in
> `android/app/build.gradle.kts`. The project currently signs release builds
> with the debug key so that local `flutter run --release` works.

## 4. Build the Windows installer

The installer is built with [Inno Setup 6](https://jrsoftware.org/isinfo.php).

1. Build the Windows release bundle first:

   ```powershell
   flutter build windows --release
   ```

2. Compile the installer from the project folder:

   ```powershell
   iscc installer.iss
   ```

   Or open `installer.iss` in the Inno Setup IDE and press <kbd>F9</kbd>.

3. The result is:

   ```text
   installers\PartySync-Setup-1.0.0.exe
   ```

The installer copies the release bundle, creates Start-menu and optional
desktop shortcuts, and adds Windows Firewall rules for **TCP 8080** (WebSocket
and song transfer) and **UDP 45454** (room discovery). The rules are removed
again on uninstall. It asks for administrator rights because firewall rules
need elevation.

### Portable version (no installer)

Zip the release bundle and run the executable anywhere:

```powershell
flutter build windows --release
Compress-Archive -Path build\windows\x64\runner\Release\* -DestinationPath PartySync-1.0.0-portable.zip -Force
```

On first launch Windows may ask for firewall access. Allow it on **private**
networks so guests can connect. If you dismissed the prompt, run the following
as administrator:

```powershell
netsh advfirewall firewall add rule name="Party Sync TCP 8080" dir=in action=allow protocol=TCP localport=8080 profile=private,domain
netsh advfirewall firewall add rule name="Party Sync UDP 45454" dir=in action=allow protocol=UDP localport=45454 profile=private,domain
```

---

## How to test

You need **one host and two guests** on the same network. A phone hotspot is
the most reliable setup because it avoids router features that block
device-to-device traffic.

1. **Set up the network.** Turn on the hotspot on one phone (or use one Wi-Fi
   router) and connect the host and both guest devices to it. Disable mobile
   data on the guests if you want to be sure everything is local.
2. **Start the host.** On the host device, open Party Sync, give it a clear
   name, tap **Create Room (Host)**, then pick a song. Use a track with a clear
   beat or strong transients (drums, clicks, a metronome-like intro) — it makes
   timing differences much easier to hear.
3. **Join the guests.** On each guest, tap **Join Room**. The room should
   appear in the list within a second or two. If it does not, enter the host's
   IP address manually (the host screen shows it) and tap **Scan again**.
4. **Check readiness.** Wait until both guests show as **Ready** on the host.
   The first join downloads the song, so it can take a moment.
5. **Play.** Press **Play** on the host. All three devices should start within
   a few tens of milliseconds of each other.
6. **Watch sync health.** Guest Details shows offset, RTT, jitter, drift and
   the output route. On the host, device tiles show green (<30 ms), amber
   (30–80 ms) or red (>80 ms) drift. A red device is re-synced automatically
   after 5 s, or use its **Re-sync** button immediately.
7. **Stage a new song.** While the first song is playing, pick another file on
   the host. Both guests should keep playing the first song; their guest cards
   show `Next song: ... downloading N%` and then `Next song ready: ...`. The
   host banner shows `x of y devices have it`. **Play new song** stays disabled
   until all devices are ready, then reads **Every device has the new song**.
   All three devices switch at the same instant. **Cancel** drops the staged
   song without stopping playback.
8. **Calibrate.** Use **Calibrate all** (or **Calibrate this device** on one
   guest) and grant microphone access when prompted. Use the phone speaker for
   the first pass — Bluetooth adds its own delay. Keep the trim if calibration
   cannot find at least five clear clicks. **Test beat** plays the same click
   track without recording.
9. **Adjust each guest.** If one device sounds early or late, use that guest's
   **Delay trim** slider:
   - **positive** values start that device **earlier**,
   - **negative** values start it **later**.
   Adjust in small steps (5–20 ms) and listen for the beat lining up. The trim
   is saved on that device and audio route and is also used by drift correction.
   Turning on Bluetooth or wired headphones shows **Output changed - calibrate
   again**.
10. **Stress it.** Pause, resume, seek, and let it play for several minutes.
    Devices should stay aligned thanks to the periodic drift correction. Also
    try turning a guest's screen off to verify background playback on Android.
    Enable **Debug sync log** in guest Details to record offset, RTT, drift and
    corrections.

---

## Troubleshooting

### A room does not show up in the guest list

- **Same network?** The host and guest must be on the same Wi-Fi/hotspot/LAN
  subnet. A guest on mobile data cannot see the room.
- **Firewall?** On Windows, allow Party Sync through Windows Firewall for
  private networks (the installer does this automatically). See the commands
  in [Portable version](#portable-version-no-installer).
- **Router AP/client isolation:** many guest Wi-Fi networks and some routers
  block device-to-device traffic. Turn off "AP isolation"/"client isolation",
  or use a phone hotspot instead.
- **VPN or proxy:** turn it off on both devices; it can hide the local network.
- **Fallback:** type the host's IP address in the manual IP field on the Join
  screen. The host shows its IP on the dashboard.

### The music is out of sync

- Use each guest's **Delay trim** (see [How to test](#how-to-test)). Start with
  small ±10–20 ms changes.
- Make sure both devices use the same output (built-in speaker/headphones).
  Bluetooth speakers add their own latency and can differ by 100 ms or more.
- Keep the host and guests on the same access point. Roaming between mesh
  nodes mid-song can cause a short correction.
- If one device is consistently late, a small negative trim on the *other*
  devices or a positive trim on that device will align them.

### Windows shows a firewall prompt

This is normal: the host listens on TCP 8080 and discovery uses UDP 45454.
Choose **Allow access** and tick **Private networks**. If the prompt was
dismissed, add the rules manually with the `netsh` commands above or reinstall
using the installer.

### Other common issues

- **"Port 8080 already in use":** close the other application using that port
  and start the room again.
- **"No Wi-Fi or LAN network detected" banner:** connect Wi-Fi or Ethernet; the
  banner disappears automatically once a network is available.
- **Host cannot read the song:** keep the original audio file where it is. The
  host streams it from that path; moving or deleting it breaks playback and
  guest downloads.

---

## Android configuration (technical notes)

`android/app/src/main/AndroidManifest.xml` declares the local-network
permissions:

- `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`
- `CHANGE_WIFI_MULTICAST_STATE` (receive UDP room beacons)
- `NEARBY_WIFI_DEVICES` (Android 13+, discovery without location access)
- `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK`
- `POST_NOTIFICATIONS`, `WAKE_LOCK`, `RECORD_AUDIO` (optional tap-to-calibrate)

`android:usesCleartextTraffic="true"` is required because the host serves the
song over plain HTTP on the LAN.

The minimum SDK is **24** (Android 7.0). This is the lowest version supported by
the current `audio_session`/`shared_preferences` plugins and satisfies the 21+
requirement.

### Background playback

`PlaybackService.kt` is a small custom foreground service. `just_audio` already
plays audio natively; the service keeps the app process and its Dart timers
(clock sync, drift correction, auto-reconnect) alive when the app is
backgrounded or the screen is off. It starts when a room is created/joined and
stops when the room is closed or the guest leaves. On Android 13+ the ongoing
notification appears only if notification permission is granted; playback is
unaffected either way.

---

## Future platforms

### iOS (not configured)

- Add `NSLocalNetworkUsageDescription` to `Info.plist`.
- Request the multicast entitlement `com.apple.developer.networking.multicast`
  (requires an Apple request) to receive UDP room beacons.
- Add `UIBackgroundModes` → `audio`.
- Allow cleartext local HTTP (`NSAllowsLocalNetworking`) so the song download
  works.
- Keep a manual-IP fallback: multicast/local-network discovery may be blocked.

### macOS (not configured)

- Add `com.apple.security.network.client` and
  `com.apple.security.network.server` to the debug and release entitlements.
- Add `com.apple.developer.networking.multicast` (Apple request required) for
  discovery; otherwise guests must enter the host IP manually.

### Linux (not configured)

- Ship the release bundle with the `media_kit` audio libraries.
- Open inbound **TCP 8080** and **UDP 45454** in the firewall, e.g.
  `ufw allow 8080/tcp` and `ufw allow 45454/udp`.
- If sandboxed (Flatpak/Snap), allow network access and broadcast/multicast
  traffic.

---

## Known limitations

- **LAN only and unauthenticated.** Anyone on the same network can join a room.
  There is no encryption, password or access control yet.
- **Discovery is same-subnet only.** UDP broadcast does not cross subnets,
  VLANs, VPNs or networks with client isolation. Manual IP entry is the
  fallback.
- **One active plus one staged song.** There is no full queue/playlist; a newly
  picked song is staged while playback continues, then replaces the current
  song when started.
- **The host is the clock and the server.** Closing the host app ends the room.
- **Host file is referenced in place.** The song is streamed from its original
  path; it is not copied into app storage.
- **Sync is as good as the network and audio hardware.** Clock offset is
  measured per connection; drift up to 15 ms is ignored, 15–250 ms is corrected
  with speed changes, and more than 250 ms triggers a seek. Bluetooth output
  latency is measured only when you run calibration; the result is saved for
  that audio route.
- **Volume behavior varies by OS/OEM.** Master volume uses the system volume;
  per-device volume uses the player volume. Mute semantics differ between
  Windows and Android.
- **Android release builds use the debug signing key** until you configure a
  release keystore.
- **The installer is unsigned**, so Windows SmartScreen may warn about it.
- **iOS, macOS and Linux are not implemented.**

## What is still untested

- **Real multi-device sync.** The clock/drift math and app UI are covered by
  automated tests, but no physical 1-host + 2-guest session has been run in
  this environment, so real-world drift and audio latency are unmeasured.
- **Windows release build and installer.** The machine used for development
  lacks the Windows 10/11 SDK and C++ toolchain, and Inno Setup is not
  installed, so `flutter build windows --release` and `iscc installer.iss` have
  not been executed here. `flutter analyze` is clean and `flutter test` passes.
- **Android build and runtime.** the Android SDK command-line tools and
  licenses are missing, so the APK, the Kotlin foreground service and
  background playback with the screen off have not been compiled or tested.
- **Firewall rules.** The `netsh` rules in `installer.iss` have not been run on
  a real Windows installation.
- **iOS, macOS and Linux** configuration and packaging.

## Project layout

```text
lib/
  main.dart                  app bootstrap and theme
  models.dart                protocol constants and models
  sync_clock.dart            monotonic NTP-style clock measurement
  sync_logic.dart            pure scheduling/drift/staged-song helpers
  audio_calibration.dart     click track, mic recorder and delay analysis
  host_service.dart          HTTP/WebSocket/UDP host, transport and volume
  guest_service.dart         discovery client, download, scheduled playback
  discovery.dart             UDP room advertiser and listener
  background_playback.dart   Android foreground-service bridge
  ui/                        home, host, join and guest screens
test/
  sync_clock_test.dart       clock-offset and sample-selection tests
  sync_logic_test.dart       scheduled-start and drift-correction tests
  widget_test.dart           home screen smoke test
installer.iss                Windows installer (Inno Setup)
docs/screenshot.png          home screen screenshot used above
```
