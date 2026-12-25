# Configuration Reference

> **DocC mirror:** Also available as the `ConfigurationReference` article in the `ShipItKit` DocC archive.

All config file keys, environment variables, and CLI flags.

`Shipfile.yml` is only the default config filename. ShipIt reads `./Shipfile.yml` when `--shipfile` is omitted, but any YAML file path works with `--shipfile <path>`.

For config-backed CLI commands, the selected file must exist. A missing `./Shipfile.yml` or missing `--shipfile <path>` target causes the command to exit with code `2`.

## Priority Order

```
CLI flags  >  Shipfile.yml (config file)  >  SHIPIT_* env vars  >  .env file  >  Built-in defaults
```

`.env` values are loaded into the environment (see below), so they sit just under real `SHIPIT_*` env vars.

Relative filesystem paths are resolved against the directory containing the loaded Shipfile.
This applies to Xcode containers, build/export outputs, signing assets, version/project specs,
and Android Gradle or keystore paths. Absolute paths are preserved.

> **Secrets exception:** inline secrets prefer the environment over the config file. The raw ASC private key reads `ASC_PRIVATE_KEY` (env) **before** `app_store_connect.private_key` (Shipfile) so CI secrets win over anything committed. See the **Secrets bypass** note below.

### `.env` file auto-loading

ShipIt automatically loads a `.env` file from the same directory as `Shipfile.yml` before resolving configuration. Variables defined in `.env` are only set if not already present in the environment (real env vars always take precedence).

Supported formats:
- `KEY=VALUE`
- `export KEY=VALUE`
- Quoted values (`KEY="value"` or `KEY='value'`)
- Comments (`# ...`) and blank lines are ignored

Use `shipit generate` to create a `.env` file with signing credentials. The file is automatically added to `.gitignore`.

## Environment variable naming convention

Shipfile YAML keys map to env vars by upper-casing and joining path segments with `_`, prefixed with `SHIPIT_`. Nested keys use `__` (double-underscore) as the section separator.

| Shipfile key | Environment variable |
|---|---|
| `app.scheme` | `SHIPIT_APP__SCHEME` |
| `app.bundle_id` | `SHIPIT_APP__BUNDLE_ID` |
| `app.team_id` | `SHIPIT_APP__TEAM_ID` |
| `app_store_connect.key_id` | `SHIPIT_APP_STORE_CONNECT__KEY_ID` |
| `app_store_connect.issuer_id` | `SHIPIT_APP_STORE_CONNECT__ISSUER_ID` |
| `build.configuration` | `SHIPIT_BUILD__CONFIGURATION` |
| `archive.export_method` | `SHIPIT_ARCHIVE__EXPORT_METHOD` |
| `code_signing.git_url` | `SHIPIT_CODE_SIGNING__GIT_URL` |

**Secrets bypass:** `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY`, `ASC_PRIVATE_KEY_PATH`, and `VAULT_PASSWORD` are also read directly (without the `SHIPIT_` prefix) for compatibility with standard CI secret naming.

## Top-Level Structure

```yaml
platform:
app:
app_store_connect:
code_signing:
build:
archive:
export:
testflight:
screenshots:
metadata:
versioning:
project_generation:
notifications:
workflows:
# Platform-specific overrides (merged on top of shared config)
ios:
android:
```

## `platform`

| Key | Type | Default | Description |
|---|---|---|---|
| `platform` | string | auto-detected | `ios` or `android`. When omitted, `SHIPIT_PLATFORM` then the project files decide; see [platform detection](#platform-detection). |

## `app`

| Key | Type | Description |
|---|---|---|
| `workspace` | string | Path to `.xcworkspace` |
| `project` | string | Path to `.xcodeproj` (used when `workspace` is nil) |
| `scheme` | string | Xcode scheme for build and test |
| `bundle_id` | string | App bundle identifier. Optional if it can be inferred from Xcode build settings |
| `team_id` | string | Apple Developer Team ID. Optional if it can be inferred from Xcode build settings |

Where to find these values manually:

- `bundle_id`: your target's bundle identifier in Xcode Signing settings or `PRODUCT_BUNDLE_IDENTIFIER` in build settings
- `team_id`: the 10-character Apple Developer Team ID for the team selected in Xcode Signing, also shown in the Apple Developer account / Certificates, IDs & Profiles

## `app_store_connect`

For App Store Connect API actions, provide `key_id`, `issuer_id`, and exactly one private key source: `private_key` or `key_path`.

`issuer_id` is not inside the `.p8` file. Copy it from the App Store Connect API Keys page.

You can omit this whole section if you only use local Xcode actions such as `build`, `test`, `archive`, or `export`.

Find these values in App Store Connect:
1. Open `Users and Access`.
2. Open `Integrations`.
3. Open `App Store Connect API`.
4. Create or select an API key.
5. Copy `Key ID` and `Issuer ID`.
6. Download the `.p8` file and use it via `private_key` or `key_path`.

If ShipIt cannot infer `app.team_id`, use the team selected in Xcode for the app target. The value you need is the Apple Developer Team ID, not the App Store Connect issuer ID.

| Key | Type | Env Var | Description |
|---|---|---|---|
| `key_id` | string | `ASC_KEY_ID` | API key ID |
| `issuer_id` | string | `ASC_ISSUER_ID` | Issuer ID |
| `key_path` | string | — | Path to `.p8` key file |
| `private_key` | string | `ASC_PRIVATE_KEY` | Raw `.p8` contents |

## `code_signing`

| Key | Type | Default | Description |
|---|---|---|---|
| `type` | string | `vault` | `automatic`, `vault`, or `manual` |
| `storage` | string | `git` | `git`, `s3`, or `gcs` |
| `git_url` | string | — | URL of the certificate repo |
| `app_identifier` | string | — | Bundle ID for matching |
| `profile_type` | string | — | `appstore`, `adhoc`, `development` |
| `p12_path` | string | — | Local `.p12` certificate path for manual signing |
| `p12_base64` | string | — | Base64-encoded `.p12` certificate for CI/manual signing |
| `p12_password` | string | — | `.p12` certificate password |
| `provisioning_profile_path` | string | — | Local `.mobileprovision` path for manual signing |
| `provisioning_profile_base64` | string | — | Base64-encoded `.mobileprovision` for CI/manual signing |

Set `VAULT_PASSWORD` env var for the encrypted repo passphrase.

With `type: automatic`, ShipIt passes `-allowProvisioningUpdates` to Xcode build/archive/export operations and writes `signingStyle=automatic` into export options. When App Store Connect API credentials (`ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_PRIVATE_KEY` / `ASC_PRIVATE_KEY_PATH`) are configured, ShipIt also passes `-authenticationKeyID`, `-authenticationKeyIssuerID`, and `-authenticationKeyPath` so automatic signing can authenticate to Apple's provisioning servers in headless CI where no Apple ID is signed in to Xcode. A raw `ASC_PRIVATE_KEY` is written to a temporary owner-only `.p8` file for the duration of the command.

With `type: manual`, `shipit sign sync` installs the configured `.p12` certificate and provisioning profile. Without `--ci` they go into the login keychain and the key partition list is not set, so macOS may prompt before `codesign` can use the key. Local paths are preferred when they exist; base64 values are used as a CI fallback.

## `build`

| Key | Type | Default | Description |
|---|---|---|---|
| `configuration` | string | `Release` | Build configuration |
| `derived_data_path` | string | — | Custom derived data path |
| `xcargs` | map | `{}` | Extra flags for `xcodebuild` |

## `archive`

| Key | Type | Default | Description |
|---|---|---|---|
| `export_method` | string | `app-store` | `app-store`, `ad-hoc`, `enterprise`, `development` |
| `include_symbols` | bool | `true` | Include dSYMs |
| `include_bitcode` | bool | — | Include bitcode (deprecated Xcode 14+) |
| `output_path` | string | — | Output path for `.xcarchive` |

## `export`

| Key | Type | Description |
|---|---|---|
| `archive_path` | string | Path to `.xcarchive`. Defaults to `archive.output_path`, then `./build/<app.scheme>.xcarchive`. Needed when the archive step sets its own `output_path` or `scheme` |
| `output_directory` | string | Output directory for IPA |

## `testflight`

| Key | Type | Default | Description |
|---|---|---|---|
| `skip_waiting_for_build_processing` | bool | `false` | Skip Apple's processing wait. Cannot be combined with `groups` |
| `distribute_external` | bool | `false` | Submit the build for beta app review, unless Apple approved it or is reviewing it, and distribute it to external testers. Needs an external group in `groups`; an external group without it stops the step before the upload |
| `groups` | list | `[]` | Beta group names. An unknown name fails before the upload |
| `changelog` | string | — | What testers read as "What to Test", set in the app's primary language. At most 4000 characters. A `${VAR}` that is not set stops the step before the upload |

## `screenshots`

| Key | Type | Default | Description |
|---|---|---|---|
| `devices` | list | `[]` | Simulator device names |
| `locales` | list | `[en-US]` | Locale identifiers |
| `scheme` | string | — | Screenshot UI test scheme |
| `output_directory` | string | `./screenshots` | Output directory. With `shipit snapshot --clear`, only images in this run's `locale/device/` directories are removed; see [Screenshots](features.md#screenshots). |

## `frame` action options

`shipit frame` and the `frame` workflow step run fastlane's `frame_screenshots` action (frameit) on the
screenshots directory. frameit has no output option: it frames every `*.png` under the directory,
recursively, and writes `<name>_framed.png` beside each original, overwriting an earlier framed file and
leaving the original unchanged. ShipIt passes frameit the absolute directory, so the result does not depend
on where fastlane starts. It needs `fastlane` and ImageMagick on `PATH`.

| Option | Type | Default | Description |
|---|---|---|---|
| `screenshots_directory` | string | `screenshots.output_directory` (`./screenshots`) | Directory of raw screenshots, searched recursively for PNG files. A `Framefile.json` in it adds titles and backgrounds. |
| `output_directory` | string | — | Copy the framed screenshots here, keeping their `locale/device/` sub-directories. Without it they stay beside the originals. Originals are never copied. |

The result reports `framedCount` and `framedFiles` (the framed files this run wrote or rewrote, relative to
`outputDirectory`) and `outputDirectory` (the copy destination, or the screenshots directory). The action
fails, instead of reporting zero, when the directory has no PNGs to frame or fastlane succeeds without
writing a framed file (frameit skips screenshots whose device it cannot recognise). The earlier `force`
option is removed: frameit always overwrites.

## `metadata`

| Key | Type | Default | Description |
|---|---|---|---|
| `directory` | string | `./metadata` | Metadata directory |
| `submit_for_review` | bool | `false` | Submit for review after `upload`, which waits up to 30 minutes for App Store Connect to list the build and up to 30 more for Apple to process it, then submits exactly that build. A `metadata` push submits only when its own step sets `submit_for_review`: the build this run uploaded, or the one already attached to the version when the run uploaded none |
| `automatic_release` | bool | `false` | Release after approval. When `false`, someone releases the version by hand, also with `phased_release` |
| `phased_release` | bool | `false` | Roll the version out in phases once it is released. It does not release the version; set `automatic_release` for that |

## `versioning`

ShipItSwifty follows Apple's two-version model:

| Plist key | Format | Meaning |
|---|---|---|
| `CFBundleShortVersionString` | `MAJOR.MINOR.PATCH` | User-facing marketing version (e.g. `2.4.1`). Bumped manually for releases. |
| `CFBundleVersion` | plain integer | Internal build number (e.g. `317`). Auto-incremented on every beta run. |

The `versioning` section controls how `CFBundleVersion` is incremented. `CFBundleShortVersionString` is only changed when the `version` action is called with `bump: major`, `bump: minor`, or `bump: patch`.

| Key | Type | Default | Description |
|---|---|---|---|
| `strategy` | string | `sequential` | `sequential` — adds 1 each run (guarantees a plain integer). `timestamp` — uses `YYYYMMDDHHmm` format. |
| `source` | string | `xcodeproj` | `xcodeproj` — reads `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` from `xcodebuild -showBuildSettings`; falls back to `agvtool`, then `plutil` on Info.plist. Writes go to the literal values in `project.pbxproj`. `asc` — iOS only: `bump: build` writes the highest build number uploaded to App Store Connect plus one (`1` when there are no builds) to the project: the file in `spec_path`, else the `.xcodeproj` (`pubspec.yaml` for Flutter). Needs `app.bundle_id` and App Store Connect credentials. `project_spec` — reads/writes version values directly in a YAML spec file (XcodeGen/Tuist). `xcconfig` — reads/writes named keys directly in an `.xcconfig` file (set `spec_path` to the file and `marketing_key`/`build_key` to the variable names); use when the version lives in an `.xcconfig` referenced via `$(VAR)` from the project so the `$(VAR)` indirection is preserved. `kmp` — reads/writes `versionName`/`versionCode` in `gradle.properties`. `gradle` — reads/writes `versionName`/`versionCode` directly in `build.gradle.kts` or `build.gradle`; default for Android projects. `pubspec` — reads/writes the `version: X.Y.Z+B` key in `pubspec.yaml`; default for Flutter projects (`flutter build` stamps the native projects from it, so writing `xcodeproj`/`gradle` directly would be overwritten). |
| `spec_path` | string | — | Path to the version source file. Required when `source: project_spec` (e.g. `project.yml`) or `source: xcconfig` (e.g. `Config/Version.xcconfig`). For `source: pubspec`, defaults to `pubspec.yaml` at the project root. |
| `build_key` | string | — | Key for the build number in the spec file (YAML, e.g. `settings.CURRENT_PROJECT_VERSION`) or `.xcconfig` (e.g. `JOT_BUILD_NUMBER`). |
| `marketing_key` | string | — | Key for the marketing version in the spec file (YAML, e.g. `settings.MARKETING_VERSION`) or `.xcconfig` (e.g. `JOT_MARKETING_VERSION`). |

#### `source: xcconfig` example

For a project that keeps its version as a single source of truth in an `.xcconfig` file referenced
from the `.xcodeproj` via build-setting indirection:

```
// Config/Version.xcconfig
JOT_MARKETING_VERSION = 1.0.0
JOT_BUILD_NUMBER = 1
```
```
// project.pbxproj
MARKETING_VERSION = "$(JOT_MARKETING_VERSION)"
CURRENT_PROJECT_VERSION = "$(JOT_BUILD_NUMBER)"
```
```yaml
# Shipfile.yml
versioning:
  source: xcconfig
  spec_path: Config/Version.xcconfig
  marketing_key: JOT_MARKETING_VERSION
  build_key: JOT_BUILD_NUMBER
```

ShipIt rewrites only those two lines, leaving the `$(JOT_MARKETING_VERSION)` references in the
`.xcodeproj` intact. (The `xcodeproj` source would instead stamp literal values into the project's
build configurations, breaking the indirection — so prefer `xcconfig` for this layout.)

#### `source: pubspec` example (Flutter)

Flutter treats the pubspec `version:` key as the single source of truth — `flutter build` stamps
`CFBundleShortVersionString`/`CFBundleVersion` and `versionName`/`versionCode` from it on every
build, so bumping the native project files directly does not stick. `pubspec` is the default
source when the resolved build system is Flutter; the config below is only needed to override
the file location:

```yaml
# Shipfile.yml
versioning:
  source: pubspec            # default for build_system: flutter
  spec_path: pubspec.yaml    # optional; defaults to pubspec.yaml at the project root
```

The part before `+` is the marketing version, the part after is the build number
(`version: 1.2.3+45` → marketing `1.2.3`, build `45`). When the `+build` suffix is absent the
build number reads as `0`, so the first `bump: build` writes `+1`. Only the top-level
`version:` key is rewritten; comments and the rest of the file are preserved.

### `version` action options

The `version` action accepts a `bump` option that selects which counter to change:

| `bump` value | Changes | Leaves untouched |
|---|---|---|
| `build` | `CFBundleVersion` (integer) | `CFBundleShortVersionString` |
| `patch` | Patch segment of `CFBundleShortVersionString` | Major and minor segments, `CFBundleVersion` |
| `minor` | Minor segment; resets patch to `0` | Major segment, `CFBundleVersion` |
| `major` | Major segment; resets minor and patch to `0` | `CFBundleVersion` |

The step reads every write back and fails when the new value did not take effect. It also fails, without changing the file, when:

- the current version is not `MAJOR[.MINOR[.PATCH]]` (for example `1.2.3-rc.1`), or the build number is not a whole number. Use `bump: set` for the next value.
- a Gradle `versionName` or `versionCode` is not a literal, such as a version-catalog reference.
- `MARKETING_VERSION` comes from an `.xcconfig` file with `source: xcodeproj`. Use `source: xcconfig`.
- a project spec sets the same key to different values. Equal values in several targets are all updated.

With `source: project_spec` and `project_generation` configured, the project is regenerated after the bump.

### Version bump ordering and recovery

**Recommended order:** place `version` *after* steps that can fail (e.g. `test`, `archive`) and pair it with an immediate `git` commit step. This way a failed early step never touches version files, and a failed late step leaves the bump committed to git — recoverable with a plain `git revert`.

```yaml
workflows:
  beta:
    - action: test
    - action: archive
    - action: version          # bump only after build succeeds
      options: { bump: build }
    - action: git              # commit immediately so git is the rollback mechanism
      options:
        operation: commit      # commits the files the version step wrote; set `paths` for others
        commit_message: "chore: bump build number [skip ci]"
    - action: export
    - action: testflight
```

If a workflow fails after the bump but before the git commit, restore with:

```bash
git restore MyApp.xcodeproj/project.pbxproj   # xcodeproj source
# git restore project.yml                      # project_spec source
# git restore gradle.properties                # kmp source
```

**Preview before bumping:** use `--dry-run` to see the computed before/after values without writing anything:

```bash
swift run shipit version --bump build --dry-run
swift run shipit version --bump patch --dry-run --output json
```

### Beta workflow pattern (local-only, Apple semantics)

For a local beta that increments the build number, runs tests, then archives and exports:

```yaml
versioning:
  strategy: sequential   # CFBundleVersion stays a plain integer
  source: xcodeproj      # reads/writes MARKETING_VERSION + CURRENT_PROJECT_VERSION in .xcodeproj

workflows:
  beta:
    - action: version
      options:
        bump: build        # increments CFBundleVersion only; marketing version unchanged
    - action: test
      options:
        destinations:
          - "platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2"
        retry_on_failure: true   # retry each failing test once before surfacing a failure
        # only_testing:           # narrow to specific targets, e.g. [ExampleAppTests/CoreTests]
        # skip_testing:           # skip slow targets, e.g. [ExampleAppUITests]
    - action: archive
    - action: export       # exports IPA locally; no upload to App Store Connect
```

Use `xcodebuild -showdestinations -scheme <Scheme>` (or `shipit ai session --goal local`) to
discover destination strings that are valid on your machine before filling in the `destinations` array.
You can list multiple destinations to run tests on several simulators or devices in one step.

**How `source: xcodeproj` is resolved:**

1. `xcodebuild -showBuildSettings` — reads `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` directly from Xcode build settings. This is the primary path for modern Xcode projects.
   A literal version in the target's own Info.plist wins over the build setting. The settings are read for `build.configuration`.
2. `xcrun agvtool` — fallback for projects that have `VERSIONING_SYSTEM = apple-generic` but not the newer `MARKETING_VERSION` key.
3. `plutil` on `Info.plist` — last resort for legacy projects.

To add a TestFlight upload later, append a `testflight` step and uncomment the `app_store_connect` section.

## `test` action options

The `test` action is configured inline in a workflow step. It does **not** have a top-level Shipfile section.

| Option | Type | Default | Description |
|---|---|---|---|
| `destinations` | list | — | One or more xcodebuild destination strings; omitted/empty uses simulator discovery. Each entry triggers a separate `test-without-building` pass; pass/fail/skip counts are aggregated. Discover valid values with `xcodebuild -showdestinations -scheme <Scheme>`. |
| `destination` | string | — | Legacy single-destination string. Promoted to a one-element `destinations` list internally. Prefer `destinations` for new configuration. |
| `scheme` | string | `app.scheme` | Xcode scheme containing the test targets. Falls back to `app.scheme` when omitted. |
| `configuration` | string | `Debug` | Build configuration used for test compilation. |
| `enable_code_coverage` | bool | — | Enable `-enableCodeCoverage YES`. By default ShipIt saves unique result bundles; coverage is retained within them. |
| `result_bundle_path` | string | — | Explicit initial bundle path for a single-plan/single-destination run. By default ShipIt saves each plan/destination/attempt separately. |
| `test_plan` | string | — | Named `.xctestplan` to run. |
| `test_plans` | list | — | Multiple compatible named plans sharing one build; exclusive with `test_plan`. |
| `test_products_path` | string | unique run directory | New `.xctestproducts` output path for the shared build. |
| `build_for_testing_only` | bool | false | Build once into `test_products_path` and stop without running tests, so separate jobs can run them with `use_test_products`. Native iOS only; exclusive with `use_test_products` and `legacy_combined_test`. |
| `use_test_products` | string | — | Existing `.xctestproducts` bundle to run with `test-without-building`, skipping the build (the report has no `buildSeconds`). Native iOS only; the bundle must exist, and `test_products_path` must not also be set. |
| `serial` | bool | false | Force `-parallel-testing-enabled NO`; clone errors also trigger one sticky fallback per destination. |
| `skip_macro_validation` | bool | false | Pass `-skipMacroValidation` during the shared build. |
| `erase_simulator` | bool | false | Erase the selected simulator before execution; refuses an already booted device. |
| `legacy_combined_test` | bool | false | Use the previous combined `xcodebuild test` behavior. |
| `only_testing` | list | — | Restrict to specific targets or test cases. Each entry maps to `-only-testing`. |
| `skip_testing` | list | — | Skip specific targets or test cases. Each entry maps to `-skip-testing`. |
| `retry_on_failure` | bool | `false` | Pass `-retry-tests-on-failure` to retry each failing test once. |
| `rerun_failed_tests` | object | — | Selectively rerun only the failed tests when the runner supports it. Supports `enabled` and `max_attempts` (default `2`, including the initial run). Set `1` to disable additional attempts; larger limits are honored, with early exit after recovery. Supported for Android unit tests (`kind: unit`; failed tests come from JUnit XML or the Gradle log and are re-run with `--tests`) for native iOS across plans/destinations (failed tests come from each xcresult and use `-only-testing` with configuration filters), for Flutter machine-output runs, React Native (Jest) runs, and SwiftPM (`swift-test`) runs. Root-scoped Android unit runs use `--continue` to finish independent modules and collect their reports; module-scoped runs read only the selected module. The step fails if any test fails again, including a new initialization failure; if every failure passes on rerun it succeeds and reports the tests as flaky. |
| `report_path` | string | — | Optional path to write the structured JSON `TestRunReport` for CI artifact upload. |
| `infrastructure_retry` | object | — | Retry the entire test invocation for transient infrastructure failures. Presence enables retries; omit to disable. Recommended default: `{ max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }`. |

`retry_on_failure`, `rerun_failed_tests`, and `infrastructure_retry` solve different problems. Use `retry_on_failure` for xcodebuild's built-in one-pass iOS retry behavior. Use `rerun_failed_tests` when you want ShipIt to collect the initial failures, rerun those specific tests (up to `max_attempts` total attempts, stopping early on recovery), and emit flaky/persistent failure information in `TestRunReport`. Use `infrastructure_retry` for whole-run failures such as simulator launch crashes, Android emulator disconnects, Flutter tool crashes, or JS worker failures.

Native iOS also has one retry that needs no setting: when `xcodebuild` can no longer find a destination that
already ran tests in this run, the same attempt is repeated once after 30 seconds.

Every test run writes a `TestRunReport` (schema version 2) that separates three things: the `runner` (the tool that ran the tests), the `buildSystem` (how the project is built) and `destinations` (where the tests ran: `platform`, `kind`, `name`, `scope`). Each test points at one destination by `destinationID` and carries `attempts`; a test that failed and then passed has `attempts > 1` and is counted as flaky. Each attempt keeps its logs and native artifacts under `build/test-runs/`, with a `command.json` recording the exact command and its duration; the report's `buildSeconds` and per-attempt `durationSeconds` / `overhead_seconds` show where the time went. See the Test Workflows and Test Results articles in the DocC documentation.

`shipit generate` enables this retry policy on generated test steps by default; interactive generation lets users opt out. `shipit ai session` preserves that default in its prompt rather than asking agents to recreate it.

## `test-results` action options

Use `test-results` to parse xcresult, JUnit (Android/KMP), Swift Testing events, Flutter machine events, Jest or portable ShipIt results without running tests. Explicit artifacts work without a Shipfile.

| Option | Type | Default | Description |
|---|---|---|---|
| `inputs` | list | — | Explicit artifact inputs; CLI `--input` is repeatable. |
| `input_format` | string | detect | `xcresult`, `junit`, `swift`, `flutter`, `jest`, `shipit`, `manifest`. Ambiguous input requires an override. |
| `runner` | string | from the artifact | Tool that produced the results: `xcodebuild`, `gradle`, `swift-test`, `flutter-test` or `jest`. Needed only for JUnit XML, which Gradle and `swift test` both write. |
| `build_system` | string | from the Shipfile | `native`, `kmp`, `flutter` or `react_native`, for results read outside a Shipfile. A framework is a build system, never a platform. |
| `repeated_cases` | string | `automatic` | What several JUnit XML entries with one name are. `attempts`: tries of one test, as a retry plugin writes them; the last one decides. `separate`: tests of their own, as in a parameterized test. `automatic` looks for retries in the Gradle project around the file. When that project is not there, it cannot be known: the entries count as separate, and a warning says so if one of them failed. |
| `coverage_inputs` / `coverage_format` | list / string | — | Preserve coverage separately; format is `swift`, `lcov`, `jacoco`, or `kover`. |
| `evidence_paths` | list | — | Additional screenshots, videos, logs and native artifacts to copy. |
| `export_directory` | string | — | Create a new portable export with originals, extracted evidence, manifest and relative index links. |
| `format` | string | `text` | Output format hint: `text`, `json`, or `markdown`. |
| `platform` | string | resolved platform | Explicit platform override when parsing outside a Shipfile-backed context. |
| `xcresult_path` | string | this run's `test` steps | Path to a `.xcresult` bundle (iOS). Required unless an earlier `test` step in the same workflow run wrote one; bundles from earlier runs are never picked. |
| `report_path` | string | auto-discover | Explicit path to a JUnit XML report directory (Android). Falls back to common Gradle `build/test-results/...` locations. |
| `failed_only` | bool | `false` | Only include failed and errored tests in the parsed output. |
| `include_passed` | bool | `true` | Include passed tests in the parsed output. |
| `report_output_path` | string | — | Optional path to write the structured JSON report to disk. |

CLI flag names differ from the action keys: `--xcresult` → `xcresult_path`, `--report` (JUnit directory) → `report_path`, `--report-path` (JSON output file) → `report_output_path`, `--input` → `inputs`, `--evidence` → `evidence_paths`, `--coverage-input` → `coverage_inputs`. On `shipit test`, `--report-path` and the `report_path` key both mean the JSON output file.

**Destination string format**

```
platform=iOS Simulator,name=<SimulatorName>,OS=<Version>
platform=iOS,name=<DeviceName>
platform=macOS
```

Run `xcodebuild -showdestinations -scheme <Scheme>` (with `-workspace` or `-project` as appropriate)
to list all valid destination strings for your scheme on the current machine. Alternatively, run
`shipit ai session --goal local` which calls destination discovery automatically and includes the
results in `nextQuestion` so an AI agent can ask which destinations to use.

## `project_generation`

Configuration for automatic project file generation (XcodeGen, Tuist) before Xcode-dependent steps.

| Key | Type | Default | Description |
|---|---|---|---|
| `tool` | string | — | Generation tool to use: `xcodegen` or `tuist` |
| `command` | string | — | Custom shell command to run for generation (overrides `tool`; runs as written, so pass the spec yourself) |
| `spec_path` | string | — | Path to the project spec file (e.g. `project.yml` for XcodeGen). Passed as `--spec` to the default XcodeGen command |
| `output_project` | string | — | Expected output `.xcodeproj` path (used to verify generation succeeded) |
| `auto_generate` | bool | `true` | Automatically run generation before Xcode-dependent actions. Set to `false` to skip. |

## `notifications.slack`

| Key | Type | Description |
|---|---|---|
| `webhook_url` | string | Incoming webhook URL (use `${SLACK_WEBHOOK_URL}`) |
| `channel` | string | Default Slack channel |
| `on_success` | bool | Notify on success |
| `on_failure` | bool | Notify on failure |

## Firebase App Distribution action

Use `firebase-app-distribution` in an iOS or Android workflow to upload a signed IPA, APK, or AAB and release it to Firebase tester groups or individual testers.

```yaml
workflows:
  staging:
    steps:
      - action: firebase-app-distribution
        options:
          app_id: ${FIREBASE_IOS_QA_APP_ID}
          artifact_path: ./build/staging-export/MyApp.ipa
          groups: [qa-testers]
          release_notes: "Staging candidate"
```

| Option | Type | Default | Description |
|---|---|---|---|
| `app_id` | string | — | Required Firebase app ID. It must be explicit; ShipIt does not infer it from local Firebase config files. |
| `artifact_path` | string | — | Required signed `.ipa`, `.apk`, or `.aab` path. Its platform must match `app_id`. |
| `groups` | string array | `[]` | Firebase tester-group aliases. At least one group or tester is required. |
| `testers` | string array | `[]` | Individual tester email addresses. |
| `release_notes` | string | — | Release notes shown to testers. A `${VAR}` that is not set stops the step before the upload. |
| `service_account_path` | string | — | Path to a Google service-account JSON key. Inline key JSON in Shipfile is rejected. |
| `workload_identity_provider` | string | — | Full Workload Identity provider resource name for keyless GitHub Actions authentication. Must be paired with `service_account_email`. |
| `service_account_email` | string | — | Service account to impersonate through Workload Identity Federation. Must be paired with `workload_identity_provider`. |
| `dry_run` | bool | `false` | Validate the artifact and planned audience without uploading. |
| `timeout_seconds` | integer | `300` | Maximum time to wait for Firebase to process the upload. |

Credential resolution prefers a complete Workload Identity Federation pair, then `service_account_path`, `FIREBASE_SERVICE_ACCOUNT_JSON` (raw JSON), and finally `GOOGLE_APPLICATION_CREDENTIALS` (path). The WIF identifiers can instead come from `GOOGLE_WORKLOAD_IDENTITY_PROVIDER` and `GOOGLE_SERVICE_ACCOUNT_EMAIL`.

For keyless authentication, grant the target service account `roles/iam.workloadIdentityUser` to the repository identity and allow GitHub to mint an OIDC token:

```yaml
permissions:
  contents: read
  id-token: write
```

## `workflows`

Workflows can be defined as a plain array of steps (legacy) or as an object with optional workflow-level overrides:

```yaml
# Legacy format: plain array of steps
workflows:
  beta:
    - action: archive
    - action: export
    - action: testflight

# New format: object with workflow-level overrides
workflows:
  release:
    build_variant: prodRelease
    steps:
      - action: archive
      - action: play-store
        options:
          track: production
```

### Workflow-level overrides

| Key | Type | Description |
|---|---|---|
| `build_variant` | string | Overrides `android.build_variant` for all steps in this workflow. Used by `archive` and `build`, and by conventional artifact path discovery in `play-store` and `validate_bundle`. |
| `flavor` | string | Overrides `android.gradle_properties.flavor` for all steps in this workflow. Used by `archive` and `build`, and by conventional artifact path discovery (native, KMP and Flutter). |
| `steps` | array | Required when using the object format. The ordered sequence of action steps. |

### Step fields

Each step:

| Key | Description |
|---|---|
| `action` | Registered action name |
| `id` | Optional unique name, so later steps can read this step's results ([passing results between steps](#passing-results-between-steps)) |
| `options` | Optional key-value map passed to the action |

Use these AI-oriented commands to inspect the supported workflow surface:

```bash
swift run shipit ai session --goal beta
swift run shipit schema --output json
swift run shipit inspect project --output json
swift run shipit generate --goal beta
swift run shipit validate yml --shipfile ./Shipfile.yml --output json
```

`ai session` always emits JSON and is intended for AI/tooling integrations rather than direct human consumption.

Workflow notes:

- `export` can write an IPA into `export.output_directory`.
- `testflight` and `upload` can reuse that exported IPA automatically when they run after `export` in the same workflow and no explicit `ipa` / `ipa_path` is set.
- `validate` reports an error when `testflight` or `upload` has no explicit IPA and no prior export context, or follows an `archive` that no `export` turned into an IPA. An IPA from an earlier run is never used after an `archive` step.
- An Android `archive` returns the AAB this build wrote. It fails when there is none, when several cannot be told apart, or when the output holds bundles of several flavors and no `flavor` is set, even if this build rewrote only one of them.
- An Android `build` that produces APKs of several variants, such as a flavored project built without `flavor`, reports no `apkPath` and logs a warning that lists them.

## `custom_actions`

User-defined composite actions — reusable, parameterized sequences of built-in actions (or other custom actions). Use these to avoid duplicating step blocks across workflows (for example sharing `test → archive → export` between `beta` and `adhoc`).

```yaml
custom_actions:
  <composite-name>:
    description: "Human-readable summary (optional)."
    parameters:
      <param-name>:
        type: string        # string | bool | int | number | array | object | any
        required: true       # defaults to true when no default is set
        default: <value>     # optional fallback when call site omits the value
        description: "..."
    steps:
      - action: <registered-action-or-other-composite>
        options:
          <option>: "{{param.<param-name>}}"
```

Invocation is identical to a built-in action — a workflow step uses `action: <composite-name>` and forwards call-site values via its `options:` block:

```yaml
custom_actions:
  build_and_sign:
    description: "Test, archive, and export the app with a chosen export method."
    parameters:
      method:
        type: string
        required: true
    steps:
      - action: test
      - action: archive
      - action: export
        options:
          export_method: "{{param.method}}"

workflows:
  beta:
    - action: build_and_sign
      options:
        method: app-store
    - action: testflight
  adhoc:
    - action: build_and_sign
      options:
        method: ad-hoc
    - action: notify
```

### Parameter reference syntax: `{{param.NAME}}`

Inside a step's `options:` block, string values may reference declared parameters using `{{param.NAME}}`. This delimiter is chosen to stay out of the way of every common template system that surrounds a Shipfile:

| System | Template syntax | Safe alongside `{{param.X}}`? |
|---|---|---|
| Shipfile `${ENV_VAR}` expansion | `${FOO}` | ✅ Different delimiter. Env expansion runs *before* composite substitution, so you can freely mix: `key: "{{param.track}}-${DEPLOY_ENV}"`. |
| GitHub Actions | `${{ env.X }}`, `${{ secrets.X }}` | ✅ Different delimiter (leading `$` + double braces). |
| CircleCI parameters | `<< parameters.X >>` | ✅ Different delimiter. |
| Xcode Cloud / shell | `$VAR`, `${VAR}` | ✅ Different delimiter. |

Rules:

- Only string **leaves** in a step's `options:` are scanned. Keys and non-string scalars are untouched.
- When a string is *exactly* `{{param.NAME}}`, the underlying typed JSON value is substituted (`bool`, `int`, `array`, `object`). When it appears inline with other text, the value is stringified.
- Unknown parameter references cause `shipit validate yml` to report an error rather than silently expanding to an empty string.

### Validation rules

`shipit validate yml` enforces:

- Custom action names must not collide with built-in action names.
- `steps:` must contain at least one step.
- Each step's `action:` must resolve to a built-in or another declared custom action.
- Each `{{param.NAME}}` reference inside a step's options must match a declared parameter.
- Required parameters must be supplied at the call site (or have a `default:`).
- The graph of composite-to-composite references must be acyclic.

### AI-session integration

`shipit ai session` includes the user's custom actions in the generated agent prompt (name, description, and declared parameters). Agents are instructed to prefer invoking an existing composite over duplicating its step sequence in a new workflow.

## Workflow tokens & step conditions

Top-level workflow steps support reserved interpolation tokens and an optional `when:` condition. These let a workflow tag the version it just released without external shell/`jq` glue — the whole release runs as one `shipit run release`.

### Reserved tokens

| Token | Resolves to |
|---|---|
| `{{version}}` | The marketing version (e.g. `1.2.3`), from a prior `version` step or the current versioning source. |
| `{{build_number}}` | The build number (e.g. `42`). |
| `{{version_changed}}` | `true`/`false` — whether any step so far changed the marketing version (`false` after only build bumps). |

Rules:

- Tokens are substituted into string leaves of a step's `options:` **and** into its `when:` value, at run time.
- Values come from the most recent `version` step's result, including one inside a custom action. Before any `version` step runs they are seeded best-effort from the current versioning source (and `{{version_changed}}` is `false`).
- A step whose options still hold one of these tokens fails. When no earlier step can provide it, the workflow fails before the first step. Unknown `{{names}}` are left literal.
- These are **distinct** from composite `{{param.NAME}}` references and from Shipfile `${ENV_VAR}` expansion. Resolution is scoped to top-level workflow steps; `shipit validate yml` rejects them inside `custom_actions`. Declare a parameter there and pass the token from the calling step.

### `when:` conditions

Use `when: "{{version_changed}}"` or a quoted boolean. Values `true`, `1` and `yes` run the step. Values `false`, `0` and `no` skip it. Invalid conditions fail validation and unresolved conditions stop execution.

Test steps can also supply `{{test_output_directory}}`, `{{test_report_path}}`, `{{test_result_bundle}}` and `{{coverage_path}}` in options and artifact paths when those outputs exist.

### Example: tag the released version

```yaml
platform: android

workflows:
  release:
    - action: version
      options: { bump: patch }        # or { bump: ${RELEASE_BUMP} } to drive from CI
    - action: archive
    - action: play-store
      options: { track: production }
    - action: git
      options: { operation: commit, commit_message: "chore: release v{{version}} (build {{build_number}})" }
    - action: git
      when: "{{version_changed}}"      # skipped on build-only bumps
      options: { operation: tag, tag_name: "v{{version}}" }
    - action: git
      options: { operation: push, push_tags: true }
```

`git` steps publish only what the workflow made:

- `commit` commits `paths`, or by default the files that earlier `version` steps wrote. Other changes, staged or not, stay out. It fails when there is nothing to commit.
- `push` with `push_tags: true` pushes the tags that earlier steps created, or `tag_name`. Other local tags are never pushed.
- `push` needs `branch` on a detached HEAD, which is what many CI checkouts have: `{ operation: push, branch: main, push_tags: true }`.

`shipit generate --goal release` scaffolds this workflow (including the git commit/tag/push tail) for both iOS and Android.

## Environment Variables Summary

| Variable | Maps To |
|---|---|
| `ASC_KEY_ID` | `app_store_connect.key_id` |
| `ASC_ISSUER_ID` | `app_store_connect.issuer_id` |
| `ASC_PRIVATE_KEY` | `app_store_connect.private_key` |
| `ASC_PRIVATE_KEY_PATH` | `app_store_connect.key_path` |
| `VAULT_PASSWORD` | Code signing passphrase |
| `SLACK_WEBHOOK_URL` | `notifications.slack.webhook_url` |
| `SHIPIT_APP__SCHEME` | `app.scheme` |
| `SHIPIT_APP__BUNDLE_ID` | `app.bundle_id` |
| `SHIPIT_APP__TEAM_ID` | `app.team_id` |

## `android`

Platform-specific Android configuration. These values are merged on top of shared config when `--platform android` is active or the platform is auto-detected as Android.

| Key | Type | Default | Env Var | Description |
|---|---|---|---|---|
| `build_system` | string | `native` | `SHIPIT_ANDROID__BUILD_SYSTEM` | Build system that produces the Android artifact. One of `native`, `flutter`, `react_native`, `kmp`. See [Build systems](#build-systems). |
| `module` | string | `app` | — | Gradle module to build/bundle |
| `build_variant` | string | `release` | — | Gradle build variant (e.g. `release`, `debug`) |
| `build_type` | string | `aab` | — | `aab` (Android App Bundle) or `apk` |
| `package_name` | string | — | `SHIPIT_ANDROID__PACKAGE_NAME` | Android application ID (e.g. `com.example.app`) |
| `keystore_path` | string | — | `SHIPIT_ANDROID__KEYSTORE_PATH` | Path to the release keystore |
| `keystore_alias` | string | — | `SHIPIT_ANDROID__KEY_ALIAS` | Key alias in the keystore |
| `rollout_fraction` | float | — | — | Staged rollout fraction, greater than 0 and less than 1 (Play rejects 0 and 1; omit for a full rollout). A `play-store` step's own `rollout_fraction` option overrides it, and the `play-store` CLI inherits it when `--rollout` is omitted. `shipit validate yml` and `--dry-run` both reject an out-of-range value. A staged release stays unfinished until it is completed in Play Console, so the next upload to that track [stops](#unfinished-releases-on-the-track) |
| `gradle_properties` | map | `{}` | — | Extra `-P key=value` properties passed to Gradle |
| `gradlew_path` | string | — | `SHIPIT_ANDROID__GRADLEW_PATH` | Explicit path to the `gradlew` script (auto-detected when omitted) |
| `gradle_project_dir` | string | Shipfile directory | `SHIPIT_ANDROID__GRADLE_PROJECT_DIR` | Directory containing the Gradle root project |
| `gradle_flags` | array | `[]` | — | Extra Gradle flags such as `--configuration-cache` or `--stacktrace` |

### Unfinished releases on the track

A `play-store` upload stops when the track has a draft, staged or halted release, because the new release can
take its place. Set `replace_unfinished_release: true` on the step to upload anyway. A full rollout then replaces
every release on the track. A staged one (`rollout_fraction`) replaces every unfinished release, drafts included,
and keeps the completed release that users already have.

### Which artifact `play-store` and `validate_bundle` use

`aab_path` and `apk_path` are mutually exclusive on `play-store`; a relative path resolves against the
working directory. Without either:

1. Inside a workflow run, the artifact an earlier `archive` step (`aabPath`) or `build` step (`apkPath`)
   reported is used, including steps inside custom actions. One bundle wins over APKs. Several bundles,
   or several APKs and no bundle, is an error that lists them and asks for `aab_path` or `apk_path`.
2. If such a step failed under `continue_on_failure`, was skipped by `when:`, or reported no artifact,
   and nothing else was produced, the run fails rather than upload a file left by an earlier build.
3. Outside a workflow, or when no `archive` or `build` step ran, the conventional path is used. Native
   and KMP: `<gradle_project_dir>/<module>/build/outputs/bundle/<flavor><Variant>/<module>-<flavor>-<variant>.aab`,
   using `build_variant` and `flavor` (step option, workflow override, then `android.build_variant` and
   `android.gradle_properties.flavor`). Flutter and React Native paths resolve against the working directory.

`archive` and `build` report absolute paths. To split build and upload across CI jobs, set
`output_path` on a native or KMP `archive` (or `--output-path`) and pass the same path as `aab_path` (or `--aab`) to
`play-store` in the upload job.

### AndroidCLI (preview, opt-in)

AndroidCLI complements the existing Gradle/ADB pipeline; it does not build release artifacts. Direct commands are available through `shipit android-cli`, while workflow actions require explicit opt-in:

```yaml
android:
  cli:
    enabled: true
    executable_path: android
    sdk_path: /opt/android-sdk
```

| Key | Default | Env Var | Description |
|---|---|---|---|
| `cli.enabled` | `false` | `SHIPIT_ANDROID__CLI__ENABLED` | Enables `android-*` workflow actions. |
| `cli.executable_path` | `android` | `SHIPIT_ANDROID__CLI__EXECUTABLE_PATH` | Executable name or path. Relative paths resolve from the Shipfile directory; bare names use `PATH`. |
| `cli.sdk_path` | — | `SHIPIT_ANDROID__CLI__SDK_PATH` | SDK path forwarded as AndroidCLI's global `--sdk`. |

ShipIt requires AndroidCLI 1.0 or newer when enabled. It never downloads, initializes, updates, or installs skills automatically. Environment- or device-changing workflow operations require `allow_mutation: true`.

AndroidCLI is preview software and reports basic command/option telemetry as described in Google's documentation; it does not report command output or user-supplied identifiers. AndroidCLI emulator management is currently unavailable on Windows. ShipIt retains Gradle, Emulator, and ADB for build operations and capabilities AndroidCLI does not expose.

### Google Play credentials

Set these environment variables for Google Play upload actions:

| Variable | Description |
|---|---|
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | Full JSON content of the service account key file |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON_PATH` | Path to the service account key JSON file |

Lookup notes:

- `package_name` is your Android `applicationId`, usually from `app/build.gradle` or `app/build.gradle.kts`
- Create the service account in Google Cloud, enable the `Google Play Developer API`, then invite that service account in Play Console `Users and permissions`
- Give the service account Play Console permissions that match the rollout you want to perform

> **Keystore passwords:** set `SHIPIT_ANDROID__KEYSTORE_PASSWORD` and `SHIPIT_ANDROID__KEY_PASSWORD` in the environment or `.env`. They have no Shipfile key: `shipit validate yml` rejects `android.keystore_password` and `android.key_password`.

## `ios`

Platform-specific iOS settings, used when the platform is iOS. Only the keys below are accepted; everything else stays at the top level.

| Key | Type | Default | Env Var | Description |
|---|---|---|---|---|
| `build_system` | string | `native` | `SHIPIT_IOS__BUILD_SYSTEM` | Build system that produces the iOS artifact. One of `native`, `flutter`, `react_native`, `kmp`. See [Build systems](#build-systems). |
| `kmp_shared_module` | string | `shared` | `SHIPIT_IOS__KMP_SHARED_MODULE` | Gradle module containing KMP framework/test tasks |
| `kmp_build_target` | string | `IosSimulatorArm64` | `SHIPIT_IOS__KMP_BUILD_TARGET` | KMP target linked before local `xcodebuild build` |
| `kmp_archive_target` | string | `IosArm64` | `SHIPIT_IOS__KMP_ARCHIVE_TARGET` | KMP target linked before `xcodebuild archive` |
| `kmp_test_task` | string | `iosSimulatorArm64Test` | `SHIPIT_IOS__KMP_TEST_TASK` | KMP Gradle task used by `shipit test --platform ios` |
| `scheme` | string | — | — | iOS-specific Xcode scheme override |
| `workspace` | string | — | — | iOS-specific Xcode workspace override |
| `project` | string | — | — | iOS-specific Xcode project override |

```yaml
ios:
  build_system: native      # native (default) | flutter | react_native | kmp
  scheme: MyApp
archive:
  export_method: app-store
```

## Platform detection

Used when neither `--platform`, `platform:` nor `SHIPIT_PLATFORM` names one. `ai`, `generate`, `suggest-config`,
`inspect`, `doctor` and workflow runs all read the same result:

| Project files | Finding | Platform used |
|---|---|---|
| Gradle files at the root (`gradlew`, `build.gradle[.kts]`, `settings.gradle[.kts]`) | Android | Android |
| `*.xcworkspace` or `*.xcodeproj` at the root | iOS | iOS |
| Both of the above at the root | both | Android |
| Flutter or React Native with `ios/` and `android/`, or neither yet | both | iOS |
| Flutter or React Native with only one of the two directories | that platform | that platform |
| Kotlin Multiplatform with an Xcode project in a subdirectory | both | Android |
| No root marker and no `Package.swift`: Xcode or Gradle files a few directories down (an Xcode project at any depth when Gradle files are found) | iOS, Android or both | Android if only Gradle, else iOS |
| Nothing, including a Swift package with no root marker | unknown | iOS |

"both" and "unknown" are reported as guesses. `doctor` stays quiet for a plain Swift package.

## Build systems

`build_system` is **orthogonal** to `platform`: a single Kotlin Multiplatform or Flutter source tree can produce both an iOS `.ipa` and an Android `.aab`. Setting `build_system` tells ShipItSwifty *how* the native artifact is compiled before the regular distribution pipeline (sign / archive / export / TestFlight / Play Store) runs.

| Value | Compilation step (iOS) | Compilation step (Android) | Available |
|---|---|---|---|
| `native` (default) | `xcodebuild` | `gradlew assemble` / `bundle` | ✅ Always |
| `kmp` | build: `:<shared>:link…IosSimulatorArm64` → `xcodebuild`; archive: `:<shared>:link…IosArm64` → `xcodebuild archive` | `gradlew :androidApp:assembleRelease` / `:androidApp:bundleRelease` | ✅ This release |
| `flutter` | `flutter build ipa` (IPA at `build/ios/ipa/`; no export step) | build: `flutter build apk`; archive: `flutter build appbundle` → `build/app/outputs/bundle/release/app-release.aab` | ✅ This release |
| `react_native` | Metro bundle → `xcodebuild archive` + export | build: `npx react-native build-android --mode=release`; archive: `npx react-native build-android --mode=release --tasks bundleRelease` → `android/app/build/outputs/bundle/release/app-release.aab` | ✅ This release |

### Auto-detection

When `build_system` is unset, ShipItSwifty inspects the project root and resolves it automatically:

| Project marker | Detected value |
|---|---|
| `pubspec.yaml` of an app: a `flutter:` key or the Flutter SDK dependency (a plugin package does not count) | `flutter` — activates Flutter runtime build paths |
| `package.json` declaring `react-native` or `expo` in `dependencies` or `devDependencies` | `react_native` — activates RN runtime build paths |
| A Gradle module (the root, a first-level directory or one `settings.gradle(.kts)` includes) that applies the Kotlin Multiplatform plugin, directly or by a version-catalog alias, or has `src/commonMain`. Declaring the plugin with `apply false` does not count | `kmp` |
| none of the above | `native` |

You can override the resolved value via `--platform` plus the `SHIPIT_IOS__BUILD_SYSTEM` / `SHIPIT_ANDROID__BUILD_SYSTEM` environment variables, or by setting `build_system:` explicitly under the relevant Shipfile block.

### KMP example

```yaml
ios:
  build_system: kmp
  scheme: iosApp
  workspace: iosApp/iosApp.xcworkspace
  kmp_shared_module: shared
  kmp_build_target: IosSimulatorArm64
  kmp_archive_target: IosArm64
android:
  build_system: kmp
  module: androidApp
  gradle_project_dir: .
versioning:
  source: kmp           # reads/writes versionName + versionCode in gradle.properties
  spec_path: gradle.properties
```

The KMP iOS path links the configured shared framework target via Gradle before invoking `xcodebuild`, so the Xcode wrapper can resolve the framework import. The Android path is identical to a regular module-qualified Android Gradle build.

## `coverage` action options

The `coverage` action reads native coverage artifacts — it does not generate them. Configure it inline in workflow steps or use as a standalone command.

These are the workflow-step option keys (the `shipit schema` contract). The `shipit coverage` CLI flags
use shorter spellings: `--xcresult`, `--report`, `--targets`, `--files`, `--include-target`, `--exclude-target`.
The platform comes from the project (or `--platform` on the CLI), not from a step option.

| Option | Type | Default | Description |
|---|---|---|---|
| `xcresult_path` | string | this run's `test` step | `.xcresult` bundle path (iOS). Required unless an earlier `test` step in the same workflow run wrote exactly one; bundles from earlier runs are never picked |
| `report_path` | string | auto-discovered | Explicit coverage report path: JaCoCo/Kover XML (Android) or an LCOV / SwiftPM LLVM JSON file |
| `input_format` | string | auto-detected | Portable encoding: `swift`, `lcov`, `jacoco`, or `kover` |
| `runner` | string | `unknown` | Tool that wrote an LCOV input (`flutter-test` or `jest`); LCOV does not say. Ignored for other formats |
| `source_roots` | list | `[]` | Source directories to include (Swift/LCOV inputs) |
| `exclude_previews` | bool | `false` | Exclude Swift `#Preview` regions (Swift/LCOV inputs) |
| `minimum_coverage` | number | — | Required line coverage percentage (0...100); applies to every format and fails on empty coverage |
| `first_party_only` | bool | `true` | Suppress test bundles, SPM deps, and known vendor prefixes |
| `summary` | bool | `false` | Print a single overall coverage line |
| `show_targets` | bool | `false` | Show per-target/module breakdown |
| `show_files` | bool | `false` | Show per-file breakdown |
| `show_functions` | bool | `false` | Show per-function breakdown when available (iOS only) |
| `include_targets` | list | `[]` | Include only these targets (overrides first-party filter) |
| `exclude_targets` | list | `[]` | Exclude specific targets |
| `sort` | string | `coverage` | `coverage` (lowest first) or `name` |
| `limit` | int | — | Cap number of entries shown |
| `format` | string | `text` | `text`, `json`, or `markdown` |

## Linux and Docker support

Android actions (build, test, archive, lint, play-store, validate bundle) and all config resolution run natively on Linux. iOS-specific actions (`xcodebuild`-backed, code signing, TestFlight, etc.) are gated behind `#if os(macOS)`.

Use the Makefile targets for Docker-based development and CI:

| Target | Description |
|---|---|
| `make build-linux` | Build via direct volume mount |
| `make test-linux` | Run Linux-compatible tests |
| `make test-linux-coverage` | Tests + `--enable-code-coverage` |
| `make shell-linux` | Interactive container shell |
| `make docker-build` | Build local image (caches SPM deps as a layer) |
| `make docker-test` | Run tests inside local image |

## `shipit generate` — guided setup

`shipit generate --goal <local|beta|release>` is the recommended first command. It:

1. Inspects the project directory for Xcode workspaces/projects, `gradlew`, `pubspec.yaml`, etc.
2. Auto-detects platform, scheme, bundle ID, team ID, and build system.
3. Prompts interactively for missing or ambiguous values.
4. Writes `Shipfile.yml` with comments and env var references.
5. For Android signing, guides keystore discovery and offers three persistence options:
   - **`.env` file** (recommended for local dev) — uses `${VAR_NAME}` references for values already in env, inlines only user-provided values. Auto-adds `.env` to `.gitignore`.
   - **Shell profile** (`~/.zshrc` or `~/.bashrc`) — appends `export` lines.
   - **Manual** — prints the required export lines for you to handle.
6. Runs `shipit doctor` to validate the environment.

## Test workflows and Swift packages

Top-level `test_workflow` (or `SHIPIT_TEST_WORKFLOW`) selects a named workflow for unqualified
`shipit test`. `shipit test --workflow <name>` overrides it; workflow selection is exclusive
with direct test options. `swift-test`, `swift-format` and `swiftlint` are ordinary workflow actions.

`swift-test` options: `package_path` (default `.`), `scratch_path`, `filter`, `skip`,
`environment` (string map), `enable_code_coverage`, `output_directory` (must be new),
`rerun_failed_tests`, `infrastructure_retry` and `parallel_workers` (maximum XCTest worker
processes; `1` runs XCTest cases one at a time for suites that share state — Swift Testing
parallelism is set in code with `.serialized`). It saves Swift Testing events, attachments,
stdout/stderr and a final report, and snapshots full-run coverage before selective reruns.
`swift-format` accepts `paths`, `configuration`, and `report_path`; it lints without rewriting.

`swiftlint` runs `swiftlint lint` and fails on any violation; `strict: false` fails only on
errors. It accepts `paths`, `configurations` (a parent-child chain), `reporter`,
`working_directory` (the directory SwiftLint runs in; relative `paths` and `configurations`
resolve against it) and `report_path` (relative to where shipit runs). When the configuration has
an `included` list, SwiftLint ignores directory arguments, so set `only_paths: true` to lint
exactly `paths`: their Swift files are handed to SwiftLint as a file list, and the configuration's
`excluded` still applies. SwiftLint must be installed on the host.

```yaml
custom_actions:
  ui_test_lint:
    steps:
      - action: swiftlint
        options:
          paths: [AppUITests]
          only_paths: true
          report_path: ./build/lint/swiftlint.txt
```

`shipit generate --goal local` (and `shipit ai session --goal local`) on a directory with a root
`Package.swift` suggest a `tests` workflow selected by `test_workflow`. A package the host can build
gets a `swift-test` step. A package whose sources import a framework the host lacks (such as UIKit)
without a `canImport`/`os(...)` guard cannot run under `swift test`, so it gets a `test` step with
the scheme Xcode generates for the package directory instead: the package name when it has at most
one product, `<name>-Package` when it has several. That step runs `xcodebuild` on a simulator with
no `app.project`/`app.workspace`. `shipit inspect project --output json` reports what was detected
under `swiftPackage`.

`coverage` accepts `input_format: swift|lcov|jacoco|kover` with `report_path`. LCOV comes from
both `flutter test` and Jest and does not say which, so set `runner: flutter-test|jest` to label it;
without it the runner is `unknown`. Swift/LCOV inputs
support `source_roots` and `exclude_previews`; `minimum_coverage` applies to every format and
rejects empty coverage. Kotlin Native/JS coverage is unavailable through these formats.

Workflow object syntax accepts `continue_on_failure: true` for independent checks. The default
remains fail-fast and any failed step makes the whole workflow fail. Every step, including custom
action steps, may declare `artifacts: [{ name: results, paths: [build/results], retention_days: 14 }]`.
Names use letters/numbers/underscore/hyphen; retention is 1–90 days. Missing optional matches
become diagnostics. Test runs already keep their evidence under
`build/workflow-artifacts/<run_id>/`, which is staged and uploaded as a whole; a declared path inside it
is referenced in place in the step manifest instead of being copied. `{{run_id}}` resolves in top-level step options and artifact paths to keep
attempts and exports separate. See [test workflow examples](testing.md#test-workflows-and-portable-evidence)
and [CI export](ci-setup.md#exporting-test-workflows).

## Passing results between steps

Assign a unique `id` to a top-level producer. Use a complete `{{steps.id.field}}` value in a later step's options (not in `when` or artifact paths). The value retains its JSON type. Inspect `shipit schema --action build --output json` for encoded names and optional fields.

```yaml
platform: android
workflows:
  local:
    - action: build
      id: compiled
    - action: validate_bundle
      options:
        apk_path: "{{steps.compiled.apkPath}}"
```

IDs start with a letter or underscore and may also contain digits and hyphens. Forward references, duplicate IDs and embedded references inside longer strings fail validation. A skipped producer or an absent optional field fails the consuming step. Use IDs only on top-level steps.

See the [generated action result reference](action-results.md).
