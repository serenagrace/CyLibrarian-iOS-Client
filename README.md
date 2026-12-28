# CyLibrarian for iOS

Native SwiftUI iPhone and iPad client for the private Canalave portal provided by
[CyLibrarian](https://github.com/serenagrace/CyLibrarian). Requires iOS 18 or later
and CyLibrarian server 2.4.1 or later. No third-party runtime dependencies.

## Features

- Paginated photo and text libraries, timeline navigation, strict server-ranked
  search, contributor/date/tag filters, and a separate developer-only NSFW view.
- Cached previews, pull-to-refresh, explicit retry states, surviving-item scroll
  anchors, long-press/range selection, and incremental bulk archive, tag, Trash,
  restore, and collection actions. Favorites remain in the individual item view.
- Native animated navigation and reversible drawer/page gestures, media expansion,
  image zoom, authenticated byte-range video playback, sharing, and saving originals.
- Collections, contributors, tags, face groups and assignment/merge tools, text
  reading/editing, series creation/reordering, tag/face review, pending analysis,
  suggested-deletion review, and ingest controls.
- Original-file Photos/Files uploads, URL submissions, and resumable Photos backup
  with selected albums, discovery delay, videos, and cellular policy.
- HTTPS-only portal connections, Keychain credentials, system/private-CA trust,
  and independently authenticated CA bootstrap. No insecure TLS switch.

## Connect

Open the sidebar and **Settings**. Enter the HTTPS origin, contributor, and portal
password, or explicitly enable password-free login for a portal configured that
way. Use the existing network or WireGuard tunnel; this app does not manage VPNs.
Import a trusted DER CA certificate or use **Download verified portal CA** when
the portal uses the Canalave private CA. Save, then refresh Photos.

Automatic backup starts **paused**. Grant Photos access, choose albums or all
accessible photos, and save the desired policy. **Ingest → Scan now** also works
while automatic backup is paused. Only locally available Photos originals are
read: iCloud-only resources are skipped, not downloaded. Accepted uploads are
recorded locally and checked against the server again daily. Asset modifications
restart discovery delay. Switching contributor or portal keeps separate records.

iOS background processing is opportunistic, not a guaranteed timer. It may stop
after force-quit, require unlocking after reboot, or defer because of power and
network conditions. Keep the app open for an immediate large initial backup.
Cancelling a scan retains accepted work. Live Photos upload their still original;
their paired motion resource is not separately uploaded.

## Build and test

Use macOS, Xcode 16 or later with an iOS 18+ SDK, and XcodeGen:

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project CyLibrarian.xcodeproj -scheme CyLibrarian \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  CODE_SIGNING_ALLOWED=NO test
```

Choose a simulator available on your Mac. GitHub Actions selects one dynamically,
runs unit/UI tests, builds an arm64+x86_64 simulator app, and archives for physical
iOS devices without signing. Test fixtures are DEBUG-only and enabled solely by
the UI-test launch argument; Release builds contain no fixture transport.

The Xcode project is generated from `project.yml`, not checked in. Bump versions
with `python3 bin/bump_version.py patch|minor|major|X.Y.Z`; the build number always
increments. Runtime version labels read the generated bundle metadata.

## Releases and device installation

`CyLibrarian-simulator.zip` is a simulator application, **not an iPhone IPA**:

```sh
unzip CyLibrarian-simulator.zip
xcrun simctl install booted CyLibrarian.app
xcrun simctl launch booted io.serenegrace.cylibrarian
```

`CyLibrarian-unsigned.xcarchive.zip` is an unsigned device archive. Open the
generated project in Xcode, choose your own Apple development team and unique
bundle identifier when necessary, then build to your device or create a signed
archive. TestFlight/App Store or distributable IPA releases require appropriate
Apple signing credentials and provisioning; none are included in this repository.
Never commit signing certificates, profiles, portal credentials, or private CAs.

Preview storage is bounded to 64 MiB in memory and 512 MiB/30 days on disk.
Full-size image display is downsampled to 4096 pixels; sharing/saving downloads
the unchanged original. Photos uploads stream from files with SHA-256 preflight.
Files are uploaded individually rather than as Android's archive batches.

## License

See [LICENSE](LICENSE).
