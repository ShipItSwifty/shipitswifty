# Actions Catalog

Every built-in action that ships with ShipItKit, what it does, and the result it returns.

## Overview

Each action is a `Sendable` value type conforming to ``Action`` with typed `Options` and `Result`. They are registered in the shared ``ActionRegistry`` at process start and are callable both from `shipit` subcommands and from `Shipfile.yml` workflows.

The full configuration schema for any action is also returned by:

```bash
shipit schema --action build --output json
```

## Build & test

> **Cross-platform build systems:** When `ios.build_system:` / `android.build_system:` resolves to `kmp` (or, in future releases, `flutter` / `react_native`), ``BuildAction``, ``ArchiveAction``, and ``TestAction`` run build-system-specific Gradle steps before the regular pipeline. Distribution actions further down this catalog are artifact-path driven. See <doc:KMPIntegration>.

| Action | iOS | Android | KMP | Notes |
|---|:-:|:-:|:-:|---|
| ``BuildAction`` | ✅ | ✅ | ✅ | `xcodebuild build` / `gradlew :<module>:assemble<Variant>`; KMP iOS links the shared framework via Gradle first |
| ``TestAction`` | ✅ | ✅ | ✅ | Multi-destination on iOS; unit/instrumented/e2e on Android with device strategy support; KMP iOS dispatches to `gradlew :shared:iosSimulatorArm64Test`. Cross-platform infrastructure retry available via `infrastructure_retry` config — see <doc:ConfigurationReference> |
| ``SwiftTestAction`` | — | — | — | SwiftPM tests (Swift Testing and XCTest) with selective reruns that reuse built products, per-attempt evidence and coverage. Platform-independent; see <doc:TestWorkflows> |
| ``SwiftFormatAction`` | — | — | — | Strict, non-mutating `swift format lint` |
| ``SwiftLintAction`` | — | — | — | SwiftLint, strict by default; `only_paths` lints exactly the given folders |
| ``TestResultsAction`` | ✅ | ✅ | ✅ | Reads xcresult, JUnit XML, Swift Testing events, Flutter events and Jest JSON into `ParsedTestRun` / `TestRunReport` without running tests, and can export portable evidence. See <doc:TestResults>. |
| ``ArchiveAction`` | ✅ | ✅ | ✅ | KMP iOS links the device framework target before `xcodebuild archive`; Android uses `gradlew :<module>:bundle<Variant>` |
| ``CoverageAction`` | ✅ | ✅ | ⚠️ | Reads `.xcresult` / JaCoCo XML. KMP support inherits per-target behaviour — see <doc:Coverage> |
| ``LintAction`` | ✅ | ✅ | ✅ | `xcodebuild analyze` / `gradlew lint` |

## Distribution prep

| Action | iOS | Android | Notes |
|---|:-:|:-:|---|
| ``ArchiveAction`` | ✅ | ✅ | Produces `.xcarchive` (iOS) or `.aab` / APK (Android) |
| ``ExportAction`` | ✅ | — | `xcodebuild -exportArchive` with auto-generated export options |
| ``SignAction`` | ✅ | — | Vault-style cert/profile sync |
| ``ProvisionAction`` | ✅ | — | Profile / App ID / device management via ASC |
| ``GenerateProjectAction`` | ✅ | — | Auto-runs XcodeGen / Tuist |

## Distribution upload

| Action | iOS | Android | Notes |
|---|:-:|:-:|---|
| ``UploadAction`` | ✅ | — | App Store upload via ``AppStoreConnectClient`` |
| ``TestFlightAction`` | ✅ | — | Build → tester groups → external distribution |
| ``MetadataAction`` | ✅ | — | Push/pull localized App Store metadata |
| ``PrecheckAction`` | ✅ | — | Validate metadata against Apple guidelines |
| ``ValidateArchiveAction`` | ✅ | — | Static validation of `.xcarchive` / `.ipa` |
| ``ValidateBundleAction`` | — | ✅ | Static validation of `.aab` / APK |
| ``PlayStoreAction`` | — | ✅ | Edit→upload→track→commit via Google Play API |
| ``FirebaseAppDistributionAction`` | ✅ | ✅ | Upload→poll→release notes→distribute to tester groups |

## Versioning & screenshots

| Action | iOS | Android | Notes |
|---|:-:|:-:|---|
| ``VersionAction`` | ✅ | ✅ | `agvtool` / project_spec / ASC sync — see <doc:Versioning> |
| ``SnapshotAction`` | ✅ | — | Capture via UI tests on a simulator matrix |
| ``FrameAction`` | ✅ | — | Frame screenshots with device chrome |

## Notifications & ops

| Action | iOS | Android | Notes |
|---|:-:|:-:|---|
| ``NotifyAction`` | ✅ | ✅ | Slack, Teams, Discord, webhook, macOS notifications |
| ``DsymAction`` | ✅ | — | Upload dSYMs to Firebase / custom destinations |

## AndroidCLI integration

These Android-only workflow actions mirror Google's preview AndroidCLI. They require `android.cli.enabled: true`; direct passthrough remains available through `shipit android-cli`. Every action accepts an `operation`, optional raw `arguments`, and `allow_mutation`. Device- or environment-changing operations fail unless `allow_mutation: true` is explicit.

| Actions | Purpose |
|---|---|
| `android-create`, `android-init` | Create or initialize Android projects |
| `android-describe`, `android-info` | Inspect projects and the local Android environment |
| `android-layout`, `android-screen` | Inspect UI layout, resolve elements, and capture screens |
| `android-run`, `android-install` | Launch or install prebuilt APKs |
| `android-emulator`, `android-sdk` | Manage emulators and SDK packages |
| `android-docs`, `android-help` | Search/fetch documentation and inspect command help |
| `android-skills` | Find, list, add, or remove AndroidCLI skills |
| `android-studio` | Analyze projects and interact with Android Studio declarations/previews |
| `android-update`, `android-version` | Update AndroidCLI or report its version |

AndroidCLI does not replace ``BuildAction``, ``TestAction``, ``ArchiveAction``, or ``LintAction``; those retain their Gradle-backed implementations.

## Calling an action from Swift

Every action follows the same pattern:

```swift
let result = try await BuildAction().run(
    with: .init(scheme: "MyApp", configuration: .release),
    context: context
)
print("App at: \(result.appPath ?? "?")")
```

## Calling an action from a workflow

```yaml
workflows:
  release:
    - action: archive
      options: { export_method: app-store }
    - action: export
    - action: testflight
      options: { groups: ["Internal QA"] }
```

YAML keys are snake-case and decoded to camelCase Swift properties.

## Calling an action from the CLI

Every action also has a matching `shipit` subcommand. Run `shipit help <subcommand>` for the full option list:

```bash
shipit build --scheme MyApp
shipit testflight --changelog "Bug fixes." --groups "Internal QA"
shipit play-store --track internal
```

## Action result envelope

Every action returns an ``ActionResultEnvelope``:

```json
{
  "action": "build",
  "status": "success",
  "payload": {
    "appPath": "/Users/me/Library/Developer/Xcode/DerivedData/.../MyApp.app",
    "exitCode": 0,
    "warnings": 0
  }
}
```

See <doc:OutputFormats> for human vs. JSON rendering.

## See also

- <doc:Workflows>
- <doc:OutputFormats>
- <doc:ConfigurationReference>
- ``Action``
- ``ActionDescriptor``
- ``ActionRegistry``
