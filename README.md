# ClipSync

Universal-clipboard-style sync between a Mac and an Android device over LAN.
Copy on one, paste on the other. Text and PNG images. No cloud, no account.

## Status

MVP. Same Wi-Fi only. Designed for personal use; the pairing handshake assumes a benign LAN.

## Architecture

See [PROTOCOL.md](PROTOCOL.md) for the wire protocol.

- **Mac** (`mac/`) — SwiftPM executable. AppKit menu-bar app. WebSocket server on `NWListener` (Network.framework) with self-signed TLS. mDNS publish via `NetService`.
- **Android** (`android/`) — Kotlin / Jetpack Compose. OkHttp WebSocket client with cert pinning. `NsdManager` for discovery. Foreground service keeps the connection alive. An `AccessibilityService` is used to read the clipboard from background on Android 10+.

## Build & run — Mac

Requirements: macOS 14+, Xcode 16+ (Swift 6 toolchain).

```bash
cd mac
swift run ClipSync
```

Or open the folder in Xcode (`File > Open` → `mac/Package.swift`) and Run.

On first launch the Mac asks for **Local Network** permission. Approve it, otherwise mDNS discovery and the listener silently fail. After approval, the menu-bar icon shows "Waiting for pairing…". Click it → **Show pairing QR**.

## Build & run — Android

Requirements: Android Studio Koala+ (AGP 8.5+), JDK 17, an Android 10+ device or emulator.

```bash
cd android
./gradlew installDebug
```

Or open `android/` in Android Studio and Run.

After install, open the app. It will:

1. Prompt for **Notifications** permission.
2. Prompt to enable the **ClipSync Accessibility Service** (Settings → Accessibility → ClipSync → On). This is what makes background clipboard reads possible on Android 10+. Without it the app only syncs while open.
3. Show a **Pair** button.

Tap **Pair**, scan the QR shown on the Mac, and you're connected.

## Verification

- `pbcopy <<< "hola mundo"` on the Mac → switch to Android Notes → long-press → Paste → "hola mundo" appears within a second.
- Long-press a paragraph in Chrome on Android → Copy → on Mac, `pbpaste` should output it.
- Take a screenshot on Mac (`Cmd+Shift+Ctrl+4`) → on Android, paste into Google Keep or WhatsApp.
- Long-press an image in Chrome on Android → Copy image → on Mac, paste into Preview (`Cmd+N` with image in pasteboard).

## Troubleshooting

- **Android cannot find Mac:** confirm both are on the same Wi-Fi. Some routers have "AP isolation" enabled which blocks mDNS — disable it. Mac must have **Local Network** permission granted in System Settings → Privacy & Security → Local Network.
- **Pairing QR rescanned but Android says "auth failed":** the Mac regenerated its TLS cert (e.g. you deleted the keychain entry). Re-pair.
- **Android stopped syncing in background:** check that the Accessibility Service is still enabled (the OS sometimes disables them after updates). Also check the persistent ClipSync notification is visible — if not, the foreground service was killed and the app needs to be reopened.
- **Image not pasting on Mac:** ClipSync writes images as PNG. Some apps only accept TIFF; try pasting in Preview or Notes first to confirm the image is in the pasteboard.

## Limitations (MVP)

- Same LAN only. No relay.
- No clipboard history.
- One paired peer at a time.
- Self-signed TLS + PSK; safe against passive eavesdroppers but a motivated attacker on your Wi-Fi during the *initial pairing* could intercept. Re-pair if you suspect this.
- 10 MiB maximum payload per copy.
