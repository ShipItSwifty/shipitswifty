# ShipItSwifty — Feature Catalog

> **DocC mirror:** A condensed catalog with cross-links to action symbols lives in the `ActionsCatalog` article in the `ShipItKit` DocC archive. This file remains the authoritative roadmap.

This document covers the planned feature surface, current v1 scope, the long-term roadmap, and a comparison with common release automation tools.

## v1 MVP scope

| Area | Included in v1.0 | Deferred |
|---|---|---|
| **CLI** | `generate`, `schema`, `inspect project`, `suggest-config`, `ai session`, `validate` (`yml`, `metadata`, `archive`, `bundle`, `all`), `build`, `test`, `swift-test`, `swift-format`, `test-results`, `coverage`, `ci export`, `ci report`, `ci issues`, `archive`, `lint`, `export`, `sign sync`, `testflight`, `play-store`, `metadata`, `version`, `notify`, `capabilities`, `plan`, `run`, `runs`, `env`, `doctor` | Advanced git automation, PR creation, sales/finance reporting |
| **Code signing** | Vault-style sync from Git-backed encrypted storage | S3/GCS backends, certificate lifecycle beyond core sync |
| **Distribution** | TestFlight upload, metadata push/pull, App Store submission primitives | Full review automation coverage |
| **Screenshots** | Capture + upload basics | Framing, visual diffing, preview video processing |
| **Plugins** | Statically linked Swift package plugins at startup | Arbitrary runtime loading |

---

## Feature catalog

### AI-assisted configuration

| Feature | Description |
|---|---|
| **Schema export** | `shipit schema --output json` exposes the full Shipfile and workflow action contract. Use `--workflow <local\|beta\|release>` for a goal-scoped subset |
| **Project inspection** | `shipit inspect project --output json` discovers workspaces, projects, schemes, `.xctestplan` files, bundle IDs, team IDs, and related release files |
| **Guided Shipfile generation** | `shipit generate --goal <local\|beta\|release>` inspects iOS/Android project files, confirms inferred values, writes `Shipfile.yml`, and offers to run `doctor`. Generated test steps enable `infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }` by default; interactive generation lets the user opt out. A single detected iOS `.xctestplan` is selected automatically; multiple plans are surfaced for confirmation. For `--goal release`, the generated workflow includes a commit/tag/push tail (`v{{version}}`, gated by `when: "{{version_changed}}"`); generate offers to drive the bump from CI via `${RELEASE_BUMP}` and prints the CI prerequisites (full-history checkout, write permission, git identity). For Android signing, guides keystore discovery (detects existing env vars or `.env` values), prompts for missing credentials, and offers three persistence options: `.env` file (recommended for local dev), shell profile (~/.zshrc), or manual export. When writing `.env`, uses `${VAR_NAME}` references for values already set in the environment — only inlines literals for user-provided values. |
| **Config suggestion** | `shipit suggest-config --goal <local\|beta\|release>` produces a YAML draft plus missing-value hints without writing it |
| **AI session** | `shipit ai session --goal <local\|beta\|release>` returns a **versioned, stable JSON contract** (v3) containing inferred config with confidence + provenance, secret descriptors, ambiguity flags, readiness diagnosis, next deterministic action, agent system prompt, and the single best follow-up question to ask the user. The prompt preserves the generated infrastructure-retry default and tells agents how to use a detected iOS test plan or ask about multiple plans. Also available under `shipit ai`: `shipit ai prompt` (just the `agentPrompt` field) and `shipit ai instructions` (ShipItSwifty's own operating guidance for agents, no project inspection required). |
| **AI skills (playbooks)** | `shipit ai skills list` / `shipit ai skills show <id>` print a small, built-in catalog of task-oriented agent playbooks (`react-native-setup`, `firebase-distribution`, `migrate-from-fastlane`, `kmp-dual-platform`, `custom-actions`, `test-workflows`, `investigate-test-failures`, `store-release-preflight`, `flutter-setup`) — short, curated "how to do X" guides distinct from the full reference docs, defined in `AISkillsCatalog.swift`. Fixed and in-binary; not an installable package registry. |
| **Validation** | `shipit validate` (default: yml) checks YAML parsing, top-level schema, workflow action options, and common semantic mistakes. `shipit validate metadata` runs precheck rules over every store text field (`--fail-on-warnings` fails on warnings too; its JSON output lists violations then warnings). `shipit validate archive` validates xcarchive / ipa bundle readiness for upload. `shipit validate bundle` validates Android AAB/APK bundles via `bundletool validate`; when no explicit `aab_path` / `apk_path` is provided it validates the artifact an earlier `archive` or `build` step of the same workflow run reported, else the conventional native Gradle, Flutter, or React Native output. `shipit validate all` runs all stages. |

### Environment and credential management

| Feature | Description |
|---|---|
| **`.env` auto-loading** | ShipIt automatically loads `KEY=VALUE` pairs from a `.env` file in the Shipfile's directory before running any action. Existing process environment variables take precedence (are never overwritten). |
| **Smart `.env` generation** | When `shipit generate` writes a `.env` file and a value is already set in the process environment, it writes a `${VAR_NAME}` reference instead of inlining the literal — keeping the file portable and secret-free. |
| **Shell profile export** | `shipit generate` can alternatively append `export` lines to `~/.zshrc` or `~/.bashrc`. Detects which profile exists, avoids duplicates, and offers overwrite if signing vars already present. |
| **Config resolution priority** | CLI flags > `Shipfile.yml` > `SHIPIT_*` process environment > `.env` file > built-in defaults. Shipfile supports `${ENV_VAR}` expansion. |

### Linux and Docker support

| Feature | Description |
|---|---|
| **Linux builds** | Android actions (build, test, archive, lint, play-store, validate bundle) run natively on Linux. iOS-specific actions are gated behind `#if os(macOS)`. |
| **Docker workflow** | `make build-linux` / `make test-linux` / `make shell-linux` — uses direct volume mount for fast iteration. `make docker-build` / `make docker-test` builds a local image with SPM dependency caching. |
| **CI parity** | Same `swift build && swift test` on both macOS and Linux. Tests auto-skip macOS-only targets on Linux. |

### Workflow composition

| Feature | Description |
|---|---|
| **Custom actions** | Under `custom_actions:` in `Shipfile.yml`, define reusable parameterized step sequences and invoke them from workflows the same way as built-in actions. Supports declared parameters (with `type`, `required`, `default`), `{{param.NAME}}` substitution in step options (CI-safe — does not collide with `${ENV_VAR}`, GitHub Actions `${{ }}`, or CircleCI `<< >>`), nested composites with cycle detection, and collision detection against built-in action names. `shipit validate yml` enforces all of these rules. `shipit ai session` surfaces declared composites to agents so they reuse instead of duplicate. |
| **Workflow tokens** | Top-level workflow steps can reference reserved tokens in their `options` and `when` values: `{{version}}` and `{{build_number}}` resolve from a prior `version` step (or the current versioning source), and `{{version_changed}}` is `true`/`false`. This lets a release tag the version it just bumped (`git` `tag_name: "v{{version}}"`) in a single `shipit run` — no external `jq`/env glue. Distinct from `{{param.NAME}}`; resolved at run time for top-level steps. A token with no value fails the step. |
| **Conditional steps** | Any workflow step may carry `when: "<expr>"`. Reserved tokens are substituted, then the result is evaluated for truthiness (`true`/`1`/`yes`); when falsy the step is skipped (status `skipped`) and the workflow continues. Used by the generated `release` scaffold to gate the `git` tag step with `when: "{{version_changed}}"` so build-only bumps don't re-tag. |
| **Release scaffold** | `shipit generate --goal release` emits a ready-to-edit `release` workflow for iOS and Android that bumps the marketing version (`bump: patch`, overridable via `${RELEASE_BUMP}`), builds/tests, distributes, then commits and tags `v{{version}}` (conditionally) and pushes. |

### Building

| Feature | Description |
|---|---|
| **Build** | `xcodebuild build` — configurable scheme, workspace/project, configuration, destination, build settings. xcodebuild output streams live to the console, and a summary (`** … SUCCEEDED **` plus warning/error counts) is printed even without `--verbose`. |
| **Archive** | `xcodebuild archive` → `.xcarchive`. Output streams live and a summary is printed even without `--verbose`. |
| **Export** | `xcodebuild -exportArchive` with export options plist generation |
| **Clean** | Clear derived data for reproducible builds |
| **SPM Build** | `swift build` for Swift Package Manager projects |
| **xcframework** | Build & package multi-platform xcframeworks |

### Testing

| Feature | Status | Description |
|---|---|---|
| **Unit Tests** | Implemented | Native iOS builds once with `build-for-testing` into an `.xctestproducts` bundle, then runs `test-without-building` per plan and destination, each with its own result bundle. `legacy_combined_test: true` restores the older single `xcodebuild test` invocation. Also runs Android (Gradle), Flutter, React Native (Jest), KMP and SwiftPM (`swift-test`) tests |
| **Build-once, test-many** | Implemented | `test_plans` group compatible `.xctestplan` targets so each plan runs once per destination from the shared build. If simulator cloning fails, ShipIt falls back to serial runs once per destination without rebuilding; ordinary assertion failures never trigger that fallback |
| **Build once, test on many jobs** | Implemented | `shipit test --build-for-testing-only --test-products-path <path>` builds the `.xctestproducts` bundle and stops; `shipit test --use-test-products <path>` runs it with `test-without-building` (no build, no `buildSeconds`). Combine with `--only-testing` / `--skip-testing` to shard across simulators. Native iOS only. |
| **CI test reporting** | Implemented | `shipit ci report` turns one or more `TestRunReport`s into a Markdown job summary (`--summary-path`), GitHub annotations (`--annotations`, file/line when the runner reported them), a result JSON (`--result-path`) and a policy exit code (`11` for a consistently failing test or a broken run; `--fail-on-flaky` also fails flaky). `shipit ci issues` keeps one GitHub issue per consistently failing test (found again by a fingerprint marker, reopened on recurrence, closed after N clean runs) and one rolling issue for flaky tests; issues hold test ids and links only. `GITHUB_TOKEN` needs `issues: write`. |
| **GitHub Action** | Implemented | `actions/test` is a composite action over the CLI: modes `build-for-testing`, `test-without-building` and `full`, retries and flaky classification from the CLI, job summary, annotations and issues. See `actions/test/README.md`. |
| **Simulator recovery between retries** | Implemented | Before a rerun or infrastructure retry, a simulator that stopped answering is restarted (shutdown + boot, never erase) through mobile-kits; a responsive one is restarted only after an infrastructure failure and only if the run booted it. |
| **Missing destination retry** | Implemented | Native iOS: when `xcodebuild` cannot find a destination that already ran tests in this run, or cannot find a simulator while listing no simulators at all, the same attempt is repeated once after 30 seconds, without `infrastructure_retry`. |
| **UI Tests** | Implemented | `--only-testing` / `--skip-testing` target filtering; run on any simulator or device destination |
| **Multi-destination runs** | Implemented | `destinations` array — each entry triggers a separate `xcodebuild test` pass; pass/fail/skip counts are aggregated across all destinations. Supports simulators, physical devices, and mixed matrices in one step. |
| **Destination discovery** | Implemented | mobile-kits' `DestinationDiscovery` runs `xcodebuild -showdestinations` for the scheme and returns typed `XcodeBuildDestination` rows, simulators first. A non-zero exit that still lists destinations is not an error; one that lists none stops the step with `ShipItError.invalidConfiguration` (exit code 2) naming the exit status and the end of `xcodebuild`'s output, and a missing `xcodebuild` is `missingTool`. `ai session` and `suggest-config` tell agents to run the same command rather than inventing simulator names. |
| **No-destination guard** | Implemented | When `destinations` (and the legacy `destination`) are both absent, the action auto-discovers a suitable iPhone simulator. If no iPhone simulator is available, it throws `ShipItError.invalidConfiguration` with an actionable message listing what was found. |
| **Automatic destination discovery** | Implemented | When no destinations are configured, the test action picks an iPhone simulator from `xcodebuild -showdestinations`: highest OS version, then Pro models, then name, preferring one that is shut down and not claimed by another tool. Generic rows (`Any iOS Simulator Device`, `Any Mac`), Mac and device rows are never chosen, and a simulator listed once per architecture counts once. The chosen simulator is always passed as `platform=iOS Simulator,id=<udid>`, which names exactly one device. |
| **Named simulator destinations** | Implemented | A `destinations` entry without `id=` (`platform=iOS Simulator,name=iPhone 17,OS=27.3`) is resolved to one simulator before the run so it can be claimed, booted and reset. `OS=latest` picks the newest listed runtime and `arch=` narrows the rows; a value that still matches several simulators fails with `invalidConfiguration` listing them. Entries pass to `xcodebuild` unchanged. |
| **Code Coverage** | Implemented | `-enableCodeCoverage YES`; auto-derives `./build/<scheme>-tests.xcresult` when coverage enabled and no explicit path given; any existing bundle at the resolved path is removed before xcodebuild runs, making repeated local and CI runs safe without manual cleanup |
| **Test Result Parsing** | Implemented | Structured pass/fail/skip counts from xcodebuild/Gradle output. When available, ShipIt also captures named passed/failed tests from tool output or JUnit XML reports so workflow summaries can list concrete test names instead of only counts. |
| **Structured test artifact parsing** | Implemented | `shipit test-results` and `TestResultsAction` parse native `.xcresult` and Gradle JUnit XML artifacts into `ParsedTestRun` and `TestRunReport`, with optional JSON report export for CI artifacts. JUnit XML does not say whether a repeated name is a retry: inside its Gradle project ShipIt can tell, elsewhere `--repeated-cases attempts\|separate` (`repeated_cases`) says so, and a run it cannot decide keeps the entries separate and warns. |
| **Test Plans** | Implemented | `--test-plan` selects a named `.xctestplan` |
| **Retry on Failure** | Implemented | `retry_on_failure: true` passes `-retry-tests-on-failure` to xcodebuild |
| **Selective failed-test reruns** | Implemented | `rerun_failed_tests: { enabled: true, max_attempts: 2 }` reruns failing native iOS tests by plan, destination, and configuration, Android JVM tests, Flutter tests, React Native (Jest) tests, and SwiftPM tests up to `max_attempts` total attempts (including the initial run), stopping early on recovery, then reports flaky vs persistent failures in `TestRunReport`. Failed tests are read back from the xcresult / JUnit XML (console log fallback) after the runner exits non-zero; root-scoped Android runs collect reports across modules, while module-scoped runs ignore unrelated reports. Newly reported rerun failures remain failures; the step still fails if any test fails again, and passes (with `flakyTests` populated) if every failure passes on rerun. |

### Coverage Reporting

`shipit coverage` wraps and normalises native coverage artifacts — it does **not** generate coverage data itself.

| Feature | Status | Description |
|---|---|---|
| **iOS coverage summary** | Implemented | Reads `.xcresult` bundles via `xcrun xccov view --report --json`. Reads `--xcresult`, or in a workflow the bundle an earlier `test` step of the same run wrote; bundles from earlier runs are never picked. Test bundles do not count towards first-party coverage unless named in `include_targets`. |
| **Android coverage summary** | Implemented | Parses JaCoCo XML reports generated by `./gradlew jacocoTestReport`. Auto-discovers common Gradle output paths; supports explicit `--report <path>` override. |
| **SwiftPM coverage** | Implemented | Reads SwiftPM LLVM JSON coverage from `swift test --enable-code-coverage` (`input_format: swift`). Supports `source_roots` and `exclude_previews`. |
| **LCOV coverage** | Implemented | Reads LCOV files from Flutter and Jest. LCOV does not record its producer, so pass `runner: flutter-test` or `jest`; without it the runner is labeled `unknown`. |
| **Kover coverage** | Implemented | Reads Kover XML for JVM/KMP projects (`input_format: kover`). Kotlin Native and JS coverage are unavailable through these formats. |
| **Coverage gates** | Implemented | `minimum_coverage` applies to every format; zero executable lines fail the gate instead of passing vacuously. |
| **First-party filtering** | Implemented | `--first-party-only` suppresses test bundles (`.xctest`), Swift package dependencies, and known vendor prefixes (Google, Firebase, etc.) by default. |
| **Target / module breakdown** | Implemented | `--targets` shows per-target (iOS) or per-module (Android) coverage. Aggregates JaCoCo packages into logical modules using the org-prefix convention. |
| **File breakdown** | Implemented | `--files` shows per-file coverage within each target/module. |
| **Include / exclude filters** | Implemented | `--include-target` / `--exclude-target` for surgical control. Include list overrides the first-party filter. |
| **Sorting and limiting** | Implemented | `--sort coverage` (default, lowest first — most actionable) or `--sort name`. `--limit <n>` caps output length. |
| **Output formats** | Implemented | `--format text` (human-readable with bar charts), `--format json` (stable, machine-readable), `--format markdown` (PR comments / CI summaries). |
| **Dry-run support** | Implemented | `--dry-run` prints what would be read without invoking `xccov` or reading the report. |
| **Workflow integration** | Implemented | `coverage` is a first-class workflow action; can follow a `test` step in `Shipfile.yml`. |

### Code signing

| Feature | Description |
|---|---|
| **Sync (vault-style)** | Encrypted certs & profiles in a Git repo (v1); S3/GCS backends planned |
| **Manual signing assets** | Install local or base64-provided `.p12` certificates and `.mobileprovision` profiles with path-first CI fallback |
| **Automatic signing in CI** | `build`/`archive`/`export` pass `-allowProvisioningUpdates` plus ASC API key flags (`-authenticationKeyID/IssuerID/Path`) when credentials are set, so automatic signing reaches Apple in headless CI with no signed-in Apple ID |
| **Certificate Create** | Generate signing certificates via ASC API |
| **Profile Generate** | Create provisioning profiles via ASC API |
| **Device Register** | Register new UDIDs via ASC API |
| **Keychain Management** | Create/unlock temporary keychains on CI (`security` CLI). Without `--ci`, `sign sync` imports into the login keychain and does not set the key partition list, so `codesign` may prompt |
| **Notarize** | macOS app notarization via `xcrun notarytool` |

### Screenshots

| Feature | Description |
|---|---|
| **Capture** | Launch simulators per device/locale matrix, run UI test suite |
| **Organize** | Sort into `locale/device/` matching ASC upload format |
| **Clear** | `--clear` / `clear: true` removes only `png`, `jpg` and `jpeg` files directly inside this run's `locale/device/` directories. Other files, locales and devices are kept. A symlinked capture directory, an invalid locale or device name, or an output directory that is the filesystem root, the home directory, the working directory, the project root or an ancestor of those is rejected before any capture. |
| **Frame** | Runs fastlane's `frame_screenshots` (frameit) over the screenshots directory: every PNG gets a device frame, written next to the original as `<name>_framed.png` (an existing framed file is overwritten, originals are untouched). `--output-directory` / `output_directory` copies the framed files, with their `locale/device/` folders, into another directory. Needs `fastlane` and ImageMagick on `PATH`; a missing `fastlane` is reported as a missing tool. Fails when the directory has no PNGs or fastlane writes no framed file. A `Framefile.json` in the directory adds titles and backgrounds |
| **Upload** | Batch upload to ASC per locale/display size |
| **Diff** | Visual diff against previously uploaded screenshots |

### App Store metadata

| Feature | Description |
|---|---|
| **Direction** | `pull` is the default when neither flag is set. A write needs an explicit `push: true` (`--push`). `pull` with `push`, `pull: false` without `push: true`, and `submit_for_review: true` on a pull are errors (exit 2) raised before any network call. `--dry-run --output json` reports the resolved `operation`, `directory`, `submitForReview`, `automaticRelease` and `phasedRelease`. |
| **Pull** | Download current metadata from ASC into local files (`metadata/en-US/description.txt`, etc.) |
| **Push** | Upload name, subtitle, description, keywords, `release_notes.txt`. Before any App Store Connect call the directory is checked: no locale directory, an unreadable field file, no non-empty field in any locale, or a `${VAR}` in a file (files are sent as written, never expanded) is an error (exit 2) naming the locale and file. The push edits the version (and app info) whose state allows it, not the newest one, and creates a version only when every other one is live or replaced; an empty file leaves its field untouched. The result reports `appStoreVersionID`, `submittedForReview` and `reviewSubmissionID` (`nil` / `false` on pull). `submit_for_review` is off unless this step or `--submit-for-review` sets it (`metadata.submit_for_review` applies to `upload`). After one `upload` or `testflight` step in the same run it submits the build that step uploaded, checked and processed before anything is pushed; with no such step, the build already attached to the version. Before such a step, or after several, it is an error in `shipit validate yml` and at run time. It submits exactly the version that was synced; one already waiting for review, or live, is an error |
| **Partial failure** | Nothing is rolled back. The error names the step that failed and what was already changed, for example `Failed to submit the review submission. Already completed: created review submission …`, and an error log records a sync that completed before a failed submission. Exit 2 means the store's state or the input stands in the way (a version in review, no editable app info, an unknown bundle ID): fix that first. Exit 30 means App Store Connect or the connection failed: running the push again is safe, since it updates the same version and reuses the draft review submission |
| **Precheck** | Validate the length of all six store text fields (name, subtitle, description, keywords, release notes, promotional text), unreadable files, a `${VAR}` left in a file, and missing locale directories before upload; empty release notes and name wording advisories (matched on whole words) are warnings, and `--fail-on-warnings` makes them fail. Exit code 50 either way. Also available as `shipit validate metadata` |
| **Archive readiness** | `shipit validate archive` — pre-upload checks: icon alpha, Info.plist completeness, bundle ID format, version keys, iPad orientation, and archive structure |
| **Localization** | Upsert app-info and app-store-version localizations per locale |

### Versioning

ShipItSwifty follows Apple's two-version model:

| Plist key | Format | Role |
|---|---|---|
| `CFBundleShortVersionString` | `MAJOR.MINOR.PATCH` | User-facing marketing version. Changed only on explicit `bump: major/minor/patch`. |
| `CFBundleVersion` | plain integer | Internal build counter. Incremented on every beta run via `bump: build`. |

| Feature | Description |
|---|---|
| **Bump Build** | Increment `CFBundleVersion` only (`bump: build`). `CFBundleShortVersionString` is left untouched. Supports `sequential` (integer +1) and `timestamp` (`YYYYMMDDHHmm`) strategies. |
| **Bump Version** | Increment a segment of `CFBundleShortVersionString` (`bump: major/minor/patch`). `CFBundleVersion` is left untouched. Every write is read back, and a value that did not take effect fails the step. |
| **Version Source — xcodeproj** | Reads `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` directly from Xcode build settings via `xcodebuild -showBuildSettings`. Writes the literal values in `project.pbxproj`; `agvtool` writes versions kept in Info.plist files. Falls back to agvtool read and then `plutil` on Info.plist for legacy projects without those build settings. |
| **Version Source — asc** | `bump: build` writes the highest build number uploaded to App Store Connect plus one to the project. iOS only; needs credentials and `app.bundle_id`. |
| **Version Source — project_spec** | Reads and writes version values directly in a YAML project spec file (e.g. XcodeGen `project.yml`). Performs line-by-line replacement to preserve formatting, comments, and structure. Configurable via `versioning.spec_path`, `versioning.build_key`, `versioning.marketing_key`. Falls back to `project_generation.spec_path` when `versioning.spec_path` is not set. Updates every target that sets the key, then regenerates the project. |
| **Version Source — xcconfig** | Reads and writes named keys directly in an `.xcconfig` file via line-based replacement. Configure with `versioning.spec_path` (the `.xcconfig` path), `versioning.marketing_key`, and `versioning.build_key`. Use when the version is a single source of truth in an `.xcconfig` referenced via `$(VAR)` from the `.xcodeproj` (e.g. `Config/Version.xcconfig`); only the named keys are rewritten, so the `$(VAR)` indirection survives. |
| **Version Source — kmp** | Reads and writes `versionName` / `versionCode` in `gradle.properties` for KMP projects that share version values across platforms. |
| **Version Source — gradle** | Reads and writes `versionName` / `versionCode` literals directly in `build.gradle.kts` or `build.gradle`; a value that is not a literal fails. Default versioning source for Android projects. |
| **Version Source — pubspec** | Reads and writes the `version: X.Y.Z+B` key in `pubspec.yaml` via line-based replacement (marketing version before `+`, build number after). Default versioning source for Flutter projects — `flutter build` stamps the native projects from pubspec, so writing `xcodeproj`/`gradle` directly would be overwritten. Configure the file location with `versioning.spec_path` (defaults to `pubspec.yaml`). Pure file I/O (Linux-compatible). |
| **Version Target Override** | The `version` action accepts a `target` option (`source_of_truth`, `project_spec`, `xcodeproj`, `kmp`, `gradle`, `xcconfig`, or `pubspec`) to override the configured versioning source per-step, enabling workflows that write to the spec file even when the default source is `xcodeproj`. |
| **Version dry-run preview** | `shipit version --bump patch --dry-run` shows the current and next version without writing changes. Useful for CI validation and agent verification before committing to a bump. |
| **Git Tag** | Auto-tag releases with version |
| **Git Commit / Push** | `commit` takes `paths`, or the files `version` steps wrote. `push` takes `branch` (needed on a detached HEAD) and, with `push_tags`, sends only the tags this workflow created |
| **Changelog** | Generate from git commits between tags |

### Project Generation

For iOS projects that use spec-driven project tools (XcodeGen, Tuist, etc.), ShipItSwifty can auto-generate the `.xcodeproj` before any Xcode-dependent workflow step.

| Feature | Status | Description |
|---|---|---|
| **Auto-generation** | Implemented | When `project_generation.tool` is configured in Shipfile.yml, `Workflow.run()` automatically generates the Xcode project before the first Xcode-dependent step (build, test, archive, etc.), including when those steps are reached through nested `custom_actions`. Skips generation when the output project already exists. |
| **`generate_project` action** | Implemented | Explicit action for project generation. Supports `command`, `spec_path`, `output_project`, and `force` options. Runs the configured command through `/bin/bash -c` so quoted arguments and non-trivial shell command strings are preserved. |
| **XcodeGen support** | Implemented | Default command for `tool: xcodegen` is `xcodegen generate`. Custom commands are supported for non-standard invocations. |
| **Auto-generate toggle** | Implemented | `project_generation.auto_generate: false` disables auto-generation; the `generate_project` action must be invoked explicitly. |
| **Spec validation** | Implemented | Generation validates that the spec file exists before running and that the output project was created after the command completes. |

### Distribution

| Feature | Description |
|---|---|
| **Upload to App Store** | IPA upload + optional review submission of exactly that build. Before the upload the IPA's bundle ID is checked, and with a submission its version must match the App Store version being prepared (exit 2, nothing uploaded). Then it waits up to 30 minutes for App Store Connect to list the build and up to 30 more for Apple to process it, logging progress every minute. A failure after the upload exits 30 and says not to upload the build again. `--dry-run` checks the bundle ID of an IPA that exists, and reports the IPA, its version, and `submitForReview`, `automaticRelease` and `phasedRelease` as they would apply; it does not ask App Store Connect whether the version can be submitted |
| **Upload to TestFlight** | Binary upload, What to Test (`changelog`, `--changelog`) and distribution to existing groups. `distribute_external: true` (`--distribute-external`) submits the build for beta app review, unless Apple approved it or is reviewing it, and adds the external groups; external testers get it once Apple approves. TestFlight can need up to 30 minutes more to prepare the build for that. A changelog that still holds an unset `${VAR}` stops the step before the upload, and `shipit validate yml` warns about it. `--dry-run` runs every check that needs no store, including the bundle ID of an IPA that exists, and does not look up groups. An unknown group, an external group without `distribute_external`, `distribute_external` without an external group, and an empty or too long changelog fail before the upload; a build Apple rejects, or has not processed within 30 minutes of listing it when groups are set, fails the step. A store error after the upload exits 30 and says not to upload the build again. Groups cannot be combined with `skip_waiting_for_build_processing` |
| **Manage Beta Groups** | Existing group lookup and distribution |
| **Submit for Review** | Via `shipit upload`, which attaches the build it uploaded, and `shipit metadata --push`, which submits the build uploaded earlier in the same workflow run or, with none, the build already attached to the version. Creates a review submission (or reuses the app's draft), adds the version and submits it. A draft that holds other items stops the submit (exit 2); submit or remove it in App Store Connect first |
| **Phased Release** | Created when review submission is requested. It starts when the version is released: after approval with `automatic_release: true`, otherwise when someone releases it by hand, which `shipit validate yml` warns about |

### Notifications

| Feature | Description |
|---|---|
| **Slack** | Slack webhook messages |
| **Custom Webhook** | POST JSON to any URL |
| **macOS Notification** | Local notification for interactive use |
| **Microsoft Teams / Discord** | Deferred |

### Source control

| Feature | Description |
|---|---|
| **Ensure Clean** | Fail if working tree is dirty |
| **Commit Version Bump** | Auto-commit after version increment |
| **Tag Release** | Create annotated git tag |
| **Push** | Push commits & tags to remote |
| **Changelog** | Generate from commits/PRs between refs |
| **Create PR** | Open pull request via GitHub API |

---

## Android support (v1)

Android support ships in v1 alongside iOS. Platform is [auto-detected from project files](#platform-aware-commands) or set explicitly with `--platform android`.

### Android actions

| Action | CLI | Description |
|---|---|---|
| **AndroidCLI integration** | `shipit android-cli <command>` and `android-*` workflow actions | Opt-in typed support for all AndroidCLI 1.0 command families: create/describe, deploy/run, emulator and SDK management, layout/screen inspection, docs, skills, and Android Studio integration. Gradle remains the build/test/archive/lint engine; mutating workflow operations require `allow_mutation: true`, and mutating `shipit android-cli` invocations require `--allow-mutation`. Both `shipit android-cli` and the `android-*` workflow actions enforce the AndroidCLI 1.0+ minimum version check and pick up `android.cli.executable_path` / `android.cli.sdk_path` from Shipfile.yml when present. |
| **Build** | `shipit build --platform android` | `./gradlew assembleRelease` (or configured variant). Gradle output streams live and a build summary is printed even without `--verbose`. The result has no `apkPath`, and a warning lists the APKs, when the build produced several variants. |
| **Archive** | `shipit archive --platform android` | `./gradlew bundleRelease` — produces an `.aab`. Gradle output streams live to the console during the (often multi-minute) build, and a build summary (`BUILD SUCCESSFUL …`, the `actionable tasks: … from cache …` cache-effectiveness line, and any build-scan URL) is always printed even without `--verbose`. `--output-path` copies the produced `.aab` to a deterministic path for build/upload job splits. Android `aabPath` (archive) and `apkPath` (build) results are absolute paths. Without `flavor`, output with bundles of several flavors is an error. |
| **Test** | `shipit test --platform android` | `./gradlew test` (unit) or `./gradlew connectedAndroidTest` (instrumented). Instrumented runs support connected devices, named AVD boot, and Gradle Managed Devices. Connected/named runs share device claims with Amoo and restrict resets, execution, and evidence to owned devices. |
| **Lint** | `shipit lint --platform android` | `./gradlew lint` |
| **Play Store** | `shipit play-store` | Upload an AAB or APK to Google Play via service account JWT auth. Inside a workflow run without `aab_path` / `apk_path` it uploads the artifact an earlier `archive` or `build` step reported (the single AAB, else the single APK); several candidates, or a producer step that failed, was skipped or reported nothing, is an error instead of a silent fallback. Outside a workflow, or when no producer step ran, it uses the conventional output path, which honors `build_variant`, `flavor` and `android.gradle_project_dir`. The result reports the uploaded `artifactPath`, `artifactKind`, `artifactSource` (`explicit`, `workflow_step` or `conventional`) and the producing step. Requires `track` on the workflow step. `aab_path` and `apk_path` are mutually exclusive. `rollout_fraction` must be greater than 0 and less than 1; omit it for a full rollout. A release note or `release_name` that still holds an unset `${VAR}` stops the step before the upload, and `shipit validate yml` warns about it. A track with a draft, staged or halted release stops the upload before the artifact is sent; `replace_unfinished_release` (`--replace-unfinished-release`) uploads anyway and replaces every unfinished release, drafts included; a staged upload keeps the completed one, a full rollout replaces that too. That stop exits 2. A commit whose outcome is not known exits 30: check the track in Play Console before uploading again. `--dry-run` validates the same plan as a real run (no credentials needed) and reports the artifact path, whether it exists, the track and the rollout, but does not read the track, so it cannot report an unfinished release; `shipit validate yml` reports the same errors statically. |
| **Validate Bundle** | `shipit validate bundle` | `bundletool validate --bundle` for AABs plus ZIP/size/extension checks for AAB/APK pre-upload validation. Without an explicit path it checks the artifact an earlier `archive` or `build` step of the workflow run reported, else the conventional native Gradle, Flutter, or React Native output path. |

### Android Shipfile example

```yaml
platform: android

android:
  module: app
  build_variant: release
  package_name: com.example.myapp

workflows:
  beta:
    - action: test
    - action: test
      options:
        kind: instrumented
        scope: root
        devices:
          strategy: named_emulators
          emulators: ["Pixel_9_API_35"]
          # prompt_locally: true  # optional local fallback if the configured AVD is unavailable
    - action: archive
    - action: play-store
      options:
        track: internal
```

### Platform-aware commands

All commands accept `--platform ios|android`. When omitted, the platform comes from the Shipfile's `platform:`,
then `SHIPIT_PLATFORM`, then [platform detection](configuration-reference.md#platform-detection). When the files
point at both platforms or neither, the platform is a guess and is reported as one: `generate` asks (or warns when it
cannot), `suggest-config` and `doctor` warn, `inspect` shows the finding, and `ai session` puts `platform` first in
`ambiguities`.

AI session is also platform-aware: `shipit ai session --goal beta --platform android` returns an Android-specific agent prompt and secret descriptors for Google Play service accounts.

---

## Cross-platform build systems

ShipItSwifty separates **target platform** (`ios`, `android`) from **build system** (`native`, `flutter`, `react_native`, `kmp`). A single Kotlin Multiplatform or Flutter source tree can ship to both stores from one Shipfile.

| Build system | iOS compile step | Android compile step | Distribution pipeline | Status |
|---|---|---|---|---|
| `native` (default) | `xcodebuild` | `gradlew assemble` / `bundle` | App Store Connect / Google Play | ✅ Implemented |
| `kmp` | `gradlew :shared:link…Framework…` → `xcodebuild` against wrapper | `gradlew :androidApp:assembleRelease` / `:androidApp:bundleRelease` | App Store Connect / Google Play (unchanged) | ✅ Implemented |
| `flutter` | `flutter build ipa` (IPA direct, no export step) | build: `flutter build apk`; archive: `flutter build appbundle` | App Store Connect / Google Play (unchanged) | ✅ Implemented |
| `react_native` | Metro bundle → `xcodebuild archive` + export | build: `npx react-native build-android`; archive: `npx react-native build-android --tasks bundleRelease` | App Store Connect / Google Play (unchanged) | ✅ Implemented |

Configure under the relevant Shipfile block:

```yaml
ios:
  build_system: kmp           # native (default) | flutter | react_native | kmp
  scheme: iosApp
  kmp_shared_module: shared
  kmp_build_target: IosSimulatorArm64
  kmp_archive_target: IosArm64
android:
  build_system: kmp
  module: androidApp
  gradle_project_dir: .
versioning:
  source: kmp
  spec_path: gradle.properties
```

Detection is automatic when `build_system` is omitted — see [`docs/configuration-reference.md`](configuration-reference.md#build-systems) for the detection table and CI overrides.

See [`docs/kmp-quickstart.md`](kmp-quickstart.md) for a worked KMP example.

---

## Android roadmap (v2+)

| Area | Status |
|---|---|
| Build (Gradle assemble) | **Implemented** |
| Archive (Gradle bundle → AAB) | **Implemented** |
| Test (unit + instrumented) | **Implemented** |
| Lint | **Implemented** |
| Play Store upload | **Implemented** |
| Bundle validation (bundletool) | **Implemented** |
| Firebase App Distribution | **Implemented** (cross-platform: IPA and APK/AAB; service-account JSON or keyless Workload Identity Federation authentication) |
| Screenshots (Screengrab + emulators) | Deferred |
| Play Console metadata API | Deferred |

---

## Tool wrappers

The typed command wrappers ShipIt runs (`xcodebuild`, `xcrun`/`simctl`/`xccov`/`xcresulttool`, Gradle,
`adb`, `emulator`, `bundletool`, Google's `android` CLI, `xcodegen`, `flutter`, `react-native`, `swift`,
`security`, `plutil`, `fastlane`) live in [`ShipItSwifty/cli-wrappers`](https://github.com/ShipItSwifty/cli-wrappers), one SwiftPM product per
tool. ShipItKit imports them explicitly and re-exports none of them; scripts that only need a wrapper
depend on `cli-wrappers` directly. See <https://github.com/ShipItSwifty/cli-wrappers#readme> for the full list and capabilities.

---

## Tool comparison

Migrating from `fastlane`? See the dedicated migration guide in [Walkthrough](walkthrough.md#migrating-from-fastlane).

| Common Tool | ShipItSwifty Equivalent | Notes |
|---|---|---|
| Archive / build | `shipit build` + `shipit archive` | Split into distinct steps |
| Test runner | `shipit test` | JSON structured output |
| Screenshot capture | `shipit snapshot` | SwiftyShell-driven simulator management |
| Screenshot framing | `shipit frame` | Device frame overlay |
| App Store upload | `shipit upload` + `shipit metadata` | Split metadata from binary upload |
| TestFlight upload | `shipit testflight` | Full TestFlight management |
| Code signing sync | `shipit sign sync` | Git/S3 encrypted cert vault |
| Certificate fetch | `shipit sign cert` | ASC API-driven |
| Profile fetch | `shipit sign profile` | ASC API-driven |
| App ID creation | `shipit provision` | App ID + capabilities; `--dry-run` previews the operation without contacting App Store Connect |
| Metadata validation | `shipit validate metadata` | Also available as `shipit precheck` (backwards-compat alias) |
| Archive validation | `shipit validate archive` | Pre-upload bundle readiness checks |
| Push certificates | `shipit sign push-cert` | Push notification certificates |
| Build number bump | `shipit version --bump build` | Multiple strategies |
| Version bump | `shipit version --bump minor` | SemVer support |
| Workflow file | `Shipfile.yml` workflows | YAML-based, Swift-native |
| App config | `Shipfile.yml` app section | Unified config |

Build progress remains live on stderr in JSON output mode; stdout contains the JSON result. Full child output remains captured for build and test parsing.

## Shared test workflows

Named test workflows compose Swift package checks and native sample UI plans. Packages that import
UIKit are detected and tested through `xcodebuild` on a simulator instead of `swift test`.
`swift-test` caps XCTest worker processes with `parallel_workers` for suites that share state. The `swiftlint`
workflow action lints Swift sources with SwiftLint, and `only_paths` lints exactly the given folders. Native iOS builds
once into `.xctestproducts`, saves one bundle per plan/destination/attempt, and falls back to
serial after a classified clone failure. SwiftPM, Flutter, React Native (Jest), Android JVM and Xcode selective
reruns share normalized identities and flaky reporting. Android/KMP JUnit, Flutter/Jest events,
Swift Testing streams and xcresult can be inspected/exported offline with originals, screenshots,
attachments and logs. Coverage adds SwiftPM LLVM JSON, LCOV (Flutter or Jest, labelled with `runner`) and Kover JVM XML.

Artifacts belong to any workflow/custom-action step. GitHub Actions export publishes declared
artifacts and failure evidence with `always()`. Other providers implement the public `CIProvider`
protocol. See [testing](testing.md#test-workflows-and-portable-evidence) for options and limits.

## Command cheat sheet

Common invocations. Run `shipit <command> --help` for every flag. From a source checkout, prefix with `swift run`.

```bash
# Swift package (library) tests
shipit swift-test --code-coverage --rerun-failed-tests
shipit swift-test --parallel-workers 1   # XCTest cases one at a time (suites sharing state)
shipit swift-format --configuration .swift-format

# Run CLI
shipit --help
shipit build --scheme MyApp
shipit sign sync --type appstore
shipit run beta --ci --output json

# Android build / test / archive
shipit build --platform android
shipit test --platform android
shipit test --rerun-failed-tests --max-rerun-attempts 2 --report-path ./artifacts/test-report.json
shipit archive --platform android
shipit lint --platform android
shipit play-store --platform android
shipit android-cli info
shipit android-cli emulator list
shipit android-cli skills list --long
shipit android-cli layout --pretty

# Validate subcommand family
shipit validate                          # default: validate yml
shipit validate yml                      # Shipfile structure and workflow semantics
shipit validate metadata                 # App Store metadata / precheck rules
shipit validate archive --archive-path ./build/MyApp.xcarchive
shipit validate archive --ipa ./build/export/MyApp.ipa
shipit validate bundle --aab ./build/app-release.aab      # Android AAB validation
shipit validate bundle --apk ./build/app-release.apk      # Android APK validation
shipit validate all                      # yml + metadata + archive in sequence
shipit precheck                          # backwards-compat alias: validate metadata

# AI-first entrypoint (canonical machine-oriented command)
shipit ai session --goal beta
shipit ai session --goal release --path /path/to/project
shipit ai session --goal beta --platform android   # Android-specific agent prompt
shipit ai prompt --goal beta               # just the recommended system prompt
shipit ai instructions                     # ShipItSwifty's own operating guidance for agents
shipit ai skills list                      # curated, built-in agent playbooks (no installation)
shipit ai skills show react-native-setup   # print one playbook

# Guided Shipfile generation
shipit generate --goal beta
shipit generate --goal beta --non-interactive

# Goal-scoped schema slice
shipit schema --workflow beta --output json

# Structured dry-run (returns JSON step list)
shipit run beta --dry-run --output json

# Coverage — read and summarize native coverage artifacts
shipit coverage --xcresult build/Tests.xcresult  # first-party default
shipit coverage --xcresult build/Tests.xcresult --first-party-only --targets  # per-target summary
shipit coverage --xcresult build/Tests.xcresult --files  # per-file breakdown
shipit coverage --xcresult build/Tests.xcresult --format json  # machine-readable output
shipit coverage --xcresult build/Tests.xcresult --format markdown  # PR comment / CI summary
shipit coverage --xcresult build/Tests.xcresult --summary  # single overall line
shipit coverage --platform android                  # Android (JaCoCo XML)
shipit coverage --platform android --report ./app/build/reports/jacoco/test/jacocoTestReport.xml
shipit coverage --xcresult build/Tests.xcresult --include-target MyFeatureKit  # include specific target
shipit coverage --xcresult build/Tests.xcresult --exclude-target GoogleSignIn  # exclude vendor targets
shipit coverage --xcresult build/Tests.xcresult --sort name --limit 10  # alphabetical, capped

# Build once, test on many jobs (native iOS)
shipit test --scheme MyApp --build-for-testing-only --test-products-path build/MyApp.xctestproducts
shipit test --scheme MyApp --use-test-products build/MyApp.xctestproducts --only-testing MyAppTests/CartTests --rerun-failed-tests --infrastructure-retry-attempts 3 --report-path build/report.json

# CI reporting from a TestRunReport (job summary, annotations, verdict, GitHub issues)
shipit ci report --report build/report.json --summary-path "$GITHUB_STEP_SUMMARY" --annotations --result-path build/result.json
shipit ci report --report shard-1/report.json --report shard-2/report.json --fail-on-flaky
GITHUB_TOKEN=... shipit ci issues --report build/report.json --repository owner/name --only-ref main --dry-run

# Test results — parse prior test artifacts into normalized reports
shipit test-results --xcresult ./build/MyApp-tests.xcresult
shipit test-results --platform android --report ./app/build/test-results/testDebugUnitTest
shipit test-results --input downloaded/TEST-CartTest.xml --repeated-cases attempts   # repeats are retries
shipit test-results --xcresult build/Tests.xcresult --failed-only --format markdown
shipit test-results --xcresult build/Tests.xcresult --report-path ./artifacts/test-results.json
```

### Planning a workflow with an agent

Run `shipit ai session --goal beta --compact` to get the version 3 session without the long prompt and suggested YAML. For an existing app Shipfile, check `readiness` and `nextAction`. An invalid file or absent goal workflow blocks execution. A ready session recommends a preview. Readiness does not verify remote permissions.

Use `shipit schema --action archive --output json` for a single action. Omit `--workflow` when selecting an action.

`shipit plan beta --output json` (or `shipit run beta --dry-run --output json`) checks workflow semantics and lists top-level steps in order. It replaces supplied options with `[REDACTED]`. Conditions may depend on earlier results, so the preview cannot predict every skip. Review signing, upload and publication steps before running the workflow.

In iOS workflows, `export` and Flutter `archive` require exactly one new or updated IPA. Automatic upload selection requires a single IPA from the current workflow. Supply an explicit IPA to upload an existing build.

`shipit sign import` is not implemented and fails; add the encrypted certificate and profile to the repository yourself.

Create the remote certificate repository before `shipit sign init`. Clone, commit and push failures stop initialization. Newly generated Android keystores use the store password for the key.

## Inspecting and recovering workflows

Start with `shipit capabilities --output json` to discover actions on this host without loading a project. Filter with `--platform android` or `--platform ios`. Inspect the result fields, credential families and possible effects before selecting an action. These describe what an action can do across configurations. Project scripts and plugins can do more.

Use `shipit doctor --output json` to check local tools and applicable App Store Connect credential presence. Doctor runs tool probes and skips remote authentication. Use `shipit plan beta --output json` to validate and preview the selected workflow. The `sources` map identifies where selected app, platform, build and test settings came from. A preview never executes workflow steps.

After approval, `shipit run beta --output ndjson` emits one JSON object per line. Track `runID` and the one-based step index. Events include `workflow_started`, `step_started`, `step_finished` and `workflow_finished`. A `step_finished` event carries the step `result` when there is one, and `message` for a step that failed. An `error` event carries `code`, `exitCode`, `retryPolicy` and `message`. Handle it and check the exit status. Tool logs go to stderr. See the [event schema](architecture.md#run---output-ndjson-events) and [diagnostic codes](architecture.md#diagnostic-codes-and-retry-policy).

Use `shipit runs list --output json` and `shipit runs show RUN_ID --output json` in the same working directory. The first returns an array and the second returns a single summary. Replace `RUN_ID` with the recorded UUID. A run whose process was killed reads as `interrupted`.

For a failed sequence of local checks, use `shipit runs resume RUN_ID --workflow checks --dry-run --output json` to review the remaining steps. Remove `--dry-run` to start a new run at the failed step. Only `lint`, `swiftlint`, `swift-test` and `test` steps can be resumed. Every step of the workflow must be one of those. Resume requires a run with status `failure` (not `interrupted` or `cancelled`), the same clean Git revision, a matching workflow fingerprint and a successful prefix. A clean revision includes no untracked files, so ignore `build/` in Git. It rejects custom actions, IDs, conditions, artifact declarations, tokens, collect-all workflows and release operations. Review external state manually after a failed upload or publication.
