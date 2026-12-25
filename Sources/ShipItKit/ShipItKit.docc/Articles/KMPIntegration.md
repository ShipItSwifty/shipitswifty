# Kotlin Multiplatform integration

Ship a Kotlin Multiplatform Mobile project to the App Store and Google Play from a single Shipfile.

## Overview

Kotlin Multiplatform (KMP) projects produce two artifacts from one source tree: an iOS `.framework` (and the Xcode wrapper that hosts it) and a regular Android `.aab`. ShipItKit models this with **two orthogonal axes** on ``ResolvedConfig``:

| Axis | Type | Set per | Meaning |
|---|---|---|---|
| ``Platform`` | `.ios` / `.android` | invocation (`--platform`) | which side of the distribution pipeline to run |
| `AppFramework` (MobileCore) | `.native` / `.kmp` / `.flutter` / `.reactNative` | `ios.build_system:` / `android.build_system:` | how the native artifact is compiled before distribution |

A native iOS project is `Platform.ios` + `AppFramework.native`. A KMP project is `Platform.ios` (or `.android`) + `AppFramework.kmp`. ``BuildAction``, ``ArchiveAction``, and ``TestAction`` dispatch on `AppFramework` (MobileCore) because they compile or validate target artifacts. Later distribution actions (``SignAction``, ``ExportAction``, ``TestFlightAction``, ``PlayStoreAction``, ``UploadAction``) remain artifact-path driven.

## How the iOS path works

When the resolved iOS build system is `AppFramework.kmp``, the build and archive actions link the KMP framework before invoking `xcodebuild`:

```
BuildAction   → gradlew :shared:linkReleaseFrameworkIosSimulatorArm64 → xcodebuild build
ArchiveAction → gradlew :shared:linkReleaseFrameworkIosArm64          → xcodebuild archive
```

``BuildAction`` defaults to the simulator target (`IosSimulatorArm64`) for local builds. ``ArchiveAction`` defaults to the device target (`IosArm64`) for App Store archives. Override the module and target with `ios.kmp_shared_module`, `ios.kmp_build_target`, and `ios.kmp_archive_target` when your project does not use the standard KMP layout.

The Gradle link task is incremental — re-running it on an unchanged shared module is essentially free.

## How the Android path works

The KMP Android target is a regular Android Gradle module. ``BuildAction`` and ``ArchiveAction`` dispatch to the same code that drives `AppFramework.native` Android builds: `gradlew :<module>:assembleRelease` for APKs, `gradlew :<module>:bundleRelease` for AABs.

## Versioning

KMP projects typically keep their version in `gradle.properties`:

```properties
versionName=1.2.3
versionCode=45
```

Set ``ResolvedConfig/versioningSource`` to `"kmp"` (`source: kmp` in Shipfile) and ShipItKit will read/write those keys directly. Bumping the build number via ``VersionBumper`` updates `versionCode`; bumping the marketing version updates `versionName`. The next `gradlew` invocation picks up the new values on both targets.

Custom key names are supported via `versioning.marketing_key` and `versioning.build_key`.

## Test action

For KMP iOS tests, ``TestAction`` dispatches to `gradlew :shared:iosSimulatorArm64Test` rather than `xcodebuild test`. Override it with `ios.kmp_test_task` and `ios.kmp_shared_module` when needed. The Android side reuses the native test path — set `kind: unit` for JVM tests or `kind: instrumented` for on-device tests, with `scope` and `devices` controlling task qualification and device provisioning.

### Reading KMP results

A KMP run is `runner: gradle` with `buildSystem: kmp`, and its tests are spread across destinations taken from the
Gradle task that wrote them: `iosSimulatorArm64Test` is an iOS simulator, `testDebugUnitTest` is Android on the
host JVM, `jvmTest` is the JVM. Each test refers to its destination, so the same test running on iOS and on the
JVM stays two tests and you can see which target failed. Gradle's `--tests` filter cannot select Kotlin/Native
tests, so a rerun for them is reported as unsupported. To inspect saved XML outside a Shipfile, pass
`--runner gradle --build-system kmp` to `shipit test-results`. See <doc:TestResults>.

## Minimal Shipfiles

A Shipfile targets one platform, and steps take no `platform` option, so keep one Shipfile per store.

```yaml
# Shipfile.yml — iOS
platform: ios

app:
  scheme: iosApp
  workspace: iosApp/iosApp.xcworkspace
  bundle_id: com.example.iosApp
  team_id: ABCD123456

ios:
  build_system: kmp
  kmp_shared_module: shared
  kmp_build_target: IosSimulatorArm64
  kmp_archive_target: IosArm64
  kmp_test_task: iosSimulatorArm64Test

versioning:
  source: kmp
  spec_path: gradle.properties

workflows:
  beta:
    - action: test
    - action: archive
    - action: export
    - action: testflight
```

```yaml
# Shipfile.android.yml — Android
platform: android

android:
  build_system: kmp
  module: androidApp
  gradle_project_dir: .
  package_name: com.example.androidapp

versioning:
  source: kmp
  spec_path: gradle.properties

workflows:
  beta:
    - action: test
    - action: archive
    - action: play-store
      options: { track: internal }
```

Run the Android one with `shipit run beta --shipfile Shipfile.android.yml`.

## Auto-detection

When `build_system` is omitted, ``ConfigResolver`` activates KMP, Flutter, or React Native automatically from project markers.

| Project marker | Detected value |
|---|---|
| `build.gradle.kts` applying `kotlin("multiplatform")` or `org.jetbrains.kotlin.multiplatform` | `.kmp` |
| `pubspec.yaml` containing `flutter:` | `.flutter` |
| `package.json` containing `react-native` | `.reactNative` |

For Flutter and React Native usage, see <doc:FlutterAndReactNative>.

The same `AppFramework` value applies to both iOS and Android in a single project — you cannot have an iOS KMP wrapper alongside a native Android Gradle module from the same Shipfile; that's two projects.

## CI requirements

KMP iOS builds need both `xcodebuild` and `gradlew`, so they run on macOS runners with a JDK 17+ available. Android-only KMP builds can run from Linux as long as JDK 17+ and the Android SDK are installed.

The `doctor` command is platform-scoped. For iOS it checks the full Xcode toolchain and App Store Connect credentials; for Android those iOS-specific checks are skipped. On top of that, `doctor` adds two probes when the resolved build system is `.kmp`:

- `java on PATH (for Gradle/Kotlin)`
- `gradlew present in project root`

These fire only when needed; pure-native projects don't see them.

## Topics

### Core types

- `AppFramework` (MobileCore)
- ``IOSConfig/buildSystem``
- ``IOSConfig/kmpSharedModule``
- ``IOSConfig/kmpBuildTarget``
- ``IOSConfig/kmpArchiveTarget``
- ``IOSConfig/kmpTestTask``
- ``AndroidConfig/buildSystem``
- ``AndroidConfig/gradleProjectDir``
- ``ResolvedConfig/iosBuildSystem``
- ``ResolvedConfig/androidBuildSystem``

### Auto-detection

- `FrameworkDetector.detect(in:)` (MobileProject)
- ``ProjectInspection/detectedBuildSystem``
- ``ProjectInspection/buildSystemFiles``

### Related

- <doc:Architecture>
- <doc:ConfigurationReference>
- <doc:Versioning>
- <doc:AndroidAndGooglePlay>
