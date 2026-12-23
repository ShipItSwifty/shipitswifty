# Flutter Quickstart

Check, test and build a Flutter app with ShipItSwifty, then add signing and distribution.

`build_system: flutter` drives `build`, `archive`, `test` and `lint` through the `flutter` tool on both
platforms. The steps under [Verified locally](#verified-locally) need no signing credentials. The steps
under [Signing and distribution](#signing-and-distribution) do, and are marked as not verified here.

## Prerequisites

- `shipit` on your `PATH`
- Flutter (`flutter doctor` reports the toolchain for the platform you build)
- A Flutter app with `pubspec.yaml`, `android/` and `ios/`

## Verified locally

Run every command from the directory that holds `pubspec.yaml`, not from `android/` or `ios/`.

### 1. Fetch dependencies and inspect

```bash
flutter pub get
shipit inspect project
```

A Flutter app with both directories is reported as `ios and android`. Commands that need one platform
tell you which they assumed, so pass `--platform` or set `platform:` in the Shipfile.

### 2. Generate one Shipfile per platform

Each run targets one platform, so keep two Shipfiles:

```bash
shipit generate --goal local --platform android --non-interactive --skip-doctor-prompt
mv Shipfile.yml Shipfile.android.yml
shipit generate --goal beta --platform ios --non-interactive --skip-doctor-prompt
mv Shipfile.yml Shipfile.ios.yml
```

The Android file has a `local` workflow (`lint`, `test`, `build`). The iOS file has a `beta` workflow
(`test`, `archive`). Neither needs an Xcode scheme: the Flutter tool picks it.

### 3. Check the setup

```bash
shipit validate yml --shipfile Shipfile.android.yml
shipit validate yml --shipfile Shipfile.ios.yml
# macOS only
shipit doctor --shipfile Shipfile.android.yml
```

`shipit doctor` exists only in the macOS build. On Linux, rely on `validate yml` and `flutter doctor`.

### 4. Lint, test and build on Android

```bash
shipit run local --shipfile Shipfile.android.yml --dry-run
shipit run local --shipfile Shipfile.android.yml
```

This runs `flutter analyze`, `flutter test` and `flutter build apk --release`. The APK is written to
`build/app/outputs/flutter-apk/app-release.apk`. A new Flutter project signs release builds with the
debug key, which the Play Store does not accept.

### 5. Build the app bundle and preview the upload

```bash
shipit archive --shipfile Shipfile.android.yml
shipit play-store --shipfile Shipfile.android.yml --aab build/app/outputs/bundle/release/app-release.aab \
  --package-name com.example.app --track internal --dry-run
```

`archive` runs `flutter build appbundle`. The dry run uploads nothing and needs no credentials. Replace
`com.example.app` with your `applicationId`, or set `android.package_name` in the Shipfile.

### 6. Lint and test for iOS

```bash
shipit lint --shipfile Shipfile.ios.yml
shipit test --shipfile Shipfile.ios.yml
shipit run beta --shipfile Shipfile.ios.yml --dry-run
```

On macOS, `doctor --shipfile Shipfile.ios.yml` checks the Xcode toolchain too. Building the iOS app needs signing, below.

## Versioning

`version: X.Y.Z+B` in `pubspec.yaml` is the source of truth (`versioning.source: pubspec`).
`flutter build` stamps the native projects from it, so do not version them directly.

## Signing and distribution

These need credentials, and were **not run** while writing this guide.

- **Android:** configure release signing in `android/app/build.gradle.kts` as described in the
  [Flutter Android deployment guide](https://docs.flutter.dev/deployment/android), rebuild the bundle, then run
  `play-store` without `--dry-run`.
- **iOS:** set up signing for the `Runner` target, then `shipit run beta --shipfile Shipfile.ios.yml`
  produces an IPA under `build/ios/ipa/` (no export step). Add a `testflight` step once App Store Connect
  credentials are configured.

See [Credential lookup](credential-lookup.md), [Security](security.md) and the
[Configuration reference](configuration-reference.md#build-systems).
