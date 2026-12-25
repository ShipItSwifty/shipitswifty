# ShipItSwifty — Architecture

> **DocC mirror:** Also available as the `Architecture` and `CoreConcepts` articles in the `ShipItKit` DocC archive.

ShipItSwifty is a pure-Swift CLI toolkit for automating iOS and Android app release workflows, built entirely in Swift 6.

| Principle | Detail |
|---|---|
| **Swift-native** | Swift 6, `async/await`, actors, `Sendable` throughout. No Ruby. |
| **Shell-powered** | `SwiftyShell` for type-safe, testable shell operations. |
| **CI-first** | Non-interactive by default, machine-readable JSON output, meaningful exit codes. |
| **Local-first** | Same commands on dev Mac and CI. Future server is a separate package on top of `ShipItKit`. |
| **Extensible** | Static-link plugin architecture — add custom actions without forking the core. |

---

## Layer diagram

```
┌─────────────────────────────────────────────────────────────────────┐
│                         User / CI Runner                            │
│   $ shipit archive --scheme MyApp --export-method app-store         │
└──────────────┬──────────────────────────────────────────────────────┘
               ▼
┌──────────────────────────┐
│        CLI (shipit)       │   Swift Argument Parser
│   Parses args, loads      │   Reads Shipfile.yml
│   config, orchestrates    │   Outputs JSON / human
└──────────┬───────────────┘
           ▼
┌──────────────────────────────────────────────────────────┐
│                      ShipItKit                            │
│  ┌──────────┐ ┌──────────┐ ┌────────────┐ ┌───────────┐  │
│  │ Builder  │ │ Signer   │ │ Uploader   │ │Snapshotter│  │
│  └────┬─────┘ └────┬─────┘ └─────┬──────┘ └─────┬─────┘  │
│  ┌────▼─────────────▼─────────────▼───────────────▼────┐  │
│  │              SwiftyShell                             │  │
│  │  Command · Pipeline · Git · XcodeBuild · Xcrun      │  │
│  └─────────────────────────────────────────────────────┘  │
│  ┌─────────────────────────────────────────────────────┐  │
│  │         AppStoreConnectClient                       │  │
│  │  JWT Auth · REST · Upload · TestFlight · Metadata   │  │
│  └──────────────────────┬──────────────────────────────┘  │
└─────────────────────────┼─────────────────────────────────┘
                          ▼
            ┌─────────────────────────────┐
            │  App Store Connect API      │
            │  api.appstoreconnect.apple  │
            │  .com/v1/...               │
            └─────────────────────────────┘
```

| Layer | Responsibility |
|---|---|
| **CLI (`shipit`)** | Argument parsing, config loading, human/JSON output, exit codes |
| **ShipItKit** | All business logic: build, sign, upload, screenshots, versioning, API calls |
| **SwiftyShell** | Type-safe shell execution, pipelines, `MockExecutor` for tests |
| **AppStoreConnectClient** | JWT generation, REST client for ASC API, upload protocol |

---

## Core execution model

```
Shipfile.yml / CLI flags / env vars / .env file
        ↓
  CLIHelpers.loadDotEnv()  →  fills unset env vars from .env
        ↓
  ConfigResolver  →  ResolvedConfig
        ↓
  ActionContext (shell, logger, config, AppStoreConnectClient, platform)
        ↓
  ActionRegistry (actor) — maps action names → ActionDescriptors
        ↓
  Workflow.run(context:registry:)  →  executes WorkflowStep[] sequentially
        ↓
  Action.run(with:context:)  →  ActionResultEnvelope (JSON-serializable)
```

### Platform × AppFramework

`Platform` (`.ios` / `.android`) and `AppFramework` (`.native` / `.flutter` / `.reactNative` / `.kmp`) are deliberately **orthogonal axes** in `ResolvedConfig`:

```
                       iOS pipeline                     Android pipeline
                  ┌─────────────────────────┐     ┌──────────────────────────┐
.native           │ xcodebuild              │     │ gradlew assemble/bundle  │
.kmp              │ gradlew link… → xcb     │     │ gradlew bundleRelease    │
.flutter          │ flutter build ipa (IPA direct) │     │ apk build / aab archive  │
.reactNative      │ Metro → xcodebuild archive     │     │ rn build / bundle task   │
                  └────────────┬────────────┘     └────────────┬─────────────┘
                               ▼                                ▼
                       ┌────────────────────────────────────────────┐
                       │  Distribution actions (sign · archive ·    │
                       │  export · testflight · play-store · upload │
                       │  · dsym · frame · snapshot)                │
                       │                                            │
                       │  Artifact-path driven — unchanged across   │
                       │  build systems.                            │
                       └────────────────────────────────────────────┘
```

- `AppFramework` (from `MobileCore`, formerly `BuildSystem`) controls **how the native artifact is compiled** — it is set per platform via `ios.build_system:` / `android.build_system:` (default `.native`).
- `BuildAction`, `ArchiveAction`, and `TestAction` dispatch on `AppFramework`; later distribution actions read artifact paths and stay unchanged.
- For KMP iOS, build/archive actions run the Gradle framework-link task before `xcodebuild`, using simulator targets for local builds and device targets for archives.

See `docs/configuration-reference.md#build-systems` for the user-facing reference and `docs/kmp-quickstart.md` for a worked KMP example.

---

## Package dependencies

```swift
// swift-tools-version: 6.2
// platforms: [.macOS(.v26)]
// swiftLanguageModes: [.v6]

dependencies: [
    // Shell execution
    .package(url: "https://github.com/maniramezan/SwiftyShell.git", .upToNextMinor(from: "0.7.0")),
    .package(url: "https://github.com/maniramezan/SwiftyTerminal.git", .upToNextMinor(from: "0.1.0")),
    .package(url: "https://github.com/ShipItSwifty/cli-wrappers.git", .upToNextMinor(from: "0.3.3")),
    .package(url: "https://github.com/ShipItSwifty/mobile-kits.git", .upToNextMinor(from: "0.3.3")),
    // DocC
    .package(url: "https://github.com/swiftlang/swift-docc-plugin", from: "1.5.0"),
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.7.1"),
    // App Store Connect + Xcode Cloud client (ES256 JWT lives here)
    .package(url: "https://github.com/ShipItSwifty/app-store-connect-mcp.git", .upToNextMinor(from: "0.7.0")),
    // Google service-account auth + Google Play Developer API
    .package(url: "https://github.com/ShipItSwifty/google-play-store-mcp.git", .upToNextMinor(from: "0.5.2")),
    // YAML config
    .package(url: "https://github.com/jpsim/Yams", from: "6.2.1"),
    // Code signing
    .package(url: "https://github.com/apple/swift-crypto", from: "5.1.1"),
    // Logging
    .package(url: "https://github.com/apple/swift-log", from: "1.12.0"),
    // Shared test helpers (test targets only)
    .package(url: "https://github.com/maniramezan/SwiftTestCommons.git", .upToNextMinor(from: "0.7.0")),
]
```

**Products:**
- `.executable("shipit", targets: ["ShipItCLI"])`
- `.library("ShipItKit", targets: ["ShipItKit"])`

Typed tool wrappers come from [`cli-wrappers`](https://github.com/ShipItSwifty/cli-wrappers) (one product per tool) and are imported explicitly where used; ShipItKit re-exports none of them.

---

## Core type definitions

### `Action` protocol

```swift
public protocol Action: Sendable {
    associatedtype Options: Codable & Sendable
    associatedtype Result: Codable & Sendable

    static var name: String { get }
    static var description: String { get }

    func run(with options: Options, context: ActionContext) async throws -> Result
}
```

### `ActionDescriptor` (type-erased wrapper)

```swift
public struct ActionDescriptor: Sendable {
    public let name: String
    public let description: String
    public let runJSON: @Sendable (_ options: JSONValue?, _ context: ActionContext) async throws -> ActionResultEnvelope
}
```

### `ActionResultEnvelope`

```swift
public struct ActionResultEnvelope: Codable, Sendable {
    public let action: String
    public let status: String
    public let payload: JSONValue?
    /// Wall-clock execution time in seconds; `nil` for steps that did not run (e.g. `skipped`).
    public let durationSeconds: Double?
}
```

Every action executed through `ActionDescriptor.runJSON` is timed, so `durationSeconds` is
populated for workflow steps. `shipit run … --output json` surfaces per-step timings under
`payload.stepTimings` (`index`, `action`, `status`, `durationSeconds`) alongside the total
`duration`, and the human output appends `(<duration>)` to each step.

> **Note:** long-running build/archive/test invocations stream their output live (SwiftyShell
> `.tee`) in human/CI mode, but fall back to silent capture under `--output json` so the streamed
> build log never interleaves with — and corrupts — the JSON result on stdout.

### `JSONValue`

Lossless JSON/YAML-compatible value type used for dynamically-typed action options:

```swift
@frozen
public enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}
```

### `ActionRegistry`

```swift
public actor ActionRegistry {
    public func register(_ descriptor: ActionDescriptor) async throws   // throws .duplicateAction
    public func descriptor(named name: String) async -> ActionDescriptor?
    public func allDescriptors() async -> [ActionDescriptor]
}
```

### `ActionContext`

```swift
public struct ActionContext: Sendable {
    public let shell: ShellContext          // SwiftyShell context
    public let logger: ShipItLogger         // structured logger
    public let config: ResolvedConfig       // merged config
    public let appStoreConnect: AppStoreConnectClient
    public let googlePlay: GooglePlayClient?  // nil when no service account configured
    public let platform: Platform           // .ios (default) or .android
}
```

### `Workflow` and `WorkflowStep`

```swift
public struct WorkflowStep: Codable, Sendable {
    public let artifacts: [ArtifactDeclaration]?
    public let id: String?
    public let action: String
    public let options: JSONValue?
    public let when: String?
}

public struct Workflow: Sendable {
    public let name: String
    public let steps: [WorkflowStep]

    public init(_ name: String, steps: [WorkflowStep])
    public init(_ name: String, @WorkflowBuilder _ builder: () -> [WorkflowStep])
    public func run(context: ActionContext, registry: ActionRegistry) async throws -> WorkflowResult
}

@resultBuilder
public enum WorkflowBuilder {
    public static func buildBlock(_ steps: WorkflowStep...) -> [WorkflowStep]
    public static func buildArray(_ components: [[WorkflowStep]]) -> [WorkflowStep]
    public static func buildOptional(_ component: [WorkflowStep]?) -> [WorkflowStep]
    public static func buildEither(first: [WorkflowStep]) -> [WorkflowStep]
    public static func buildEither(second: [WorkflowStep]) -> [WorkflowStep]
}
```

### `ShipItError`

```swift
public enum ShipItError: Error, Sendable {
    // Build/Test/Archive/Lint — exit 10–13
    case buildFailed(exitCode: Int, log: String)
    case testFailed(exitCode: Int, failureCount: Int, log: String)
    case archiveFailed(exitCode: Int, log: String)
    case lintFailed(exitCode: Int, log: String)

    // Code Signing — exit 20
    case signingResourceNotFound(description: String)
    case keychainError(underlying: Error)

    // API/Upload — exit 30
    case apiError(statusCode: Int, body: String)
    case jwtGenerationFailed(underlying: Error)
    case uploadFailed(asset: String, reason: String)

    // Screenshots — exit 40
    case screenshotCaptureFailed(device: String, locale: String, reason: String)

    // Metadata/Precheck — exit 50
    case precheckFailed(violations: [String], warnings: [String])

    // Config/General — exit 2
    case invalidConfiguration(reason: String)
    case unfinishedPlayRelease(track: String, reason: String)
    case duplicateAction(name: String)
    case missingTool(name: String)
}
```

---

## CLI commands and exit codes

```
shipit <command> [global options]

COMMANDS:
  generate      Guided project setup — generates Shipfile.yml
                  --goal <local|beta|release>  Template to generate (default: beta)
                  --non-interactive            Use ProjectInspector + ShipfileSuggester; no prompts
                  --output json                Emit structured JSON on success
  schema        Print machine-readable Shipfile and workflow schema
                  --workflow <local|beta|release>  Emit only sections/actions relevant to that goal
  inspect       Inspect project facts for AI-assisted config generation
  suggest-config Generate a suggested Shipfile for local, beta, or release goals
  ai            AI-agent oriented command group
    session       Stable, versioned JSON contract for AI agents (v3)
                    Returns: inferred config with confidence + provenance, secret descriptors,
                    ambiguity flags, readiness diagnosis, next action, agent prompt, next question
                    (the default subcommand: `shipit ai` == `shipit ai session`)
    prompt        Print just the `agentPrompt` field from the session payload
    instructions  Print ShipItSwifty's own operating guidance for agents (no project inspection)
    skills        Curated, built-in agent playbooks (list | show <id>) — no installation
  validate      Validate Shipfile syntax, schema, and workflow semantics
  build         Compile the app (iOS: xcodebuild build, Android: gradlew assemble)
  test          Run tests (iOS: xcodebuild test, Android: gradlew test / connectedAndroidTest)
  archive       Archive the app (iOS: xcodebuild archive → .xcarchive, Android: gradlew bundle → .aab)
  lint          Static analysis (iOS: xcodebuild analyze, Android: gradlew lint)
  export        Export IPA from archive (iOS only)
  sign          Code signing subcommands: init | sync | import | cleanup (iOS only)
  upload        Upload IPA to App Store Connect (iOS only)
  testflight    Upload to TestFlight & distribute to groups (iOS only)
  play-store    Upload AAB to Google Play via service account (Android only)
  android-cli   Mirror AndroidCLI create/describe/docs/emulator/info/init/install/layout/run/screen/sdk/skills/studio/update commands
  snapshot      Capture localized screenshots on simulators (iOS only)
  frame         Add device frames to screenshots (iOS only)
  version       Bump version / build number
  metadata      Pull / push App Store metadata
  precheck      Validate metadata before submission
  provision     Manage App IDs, devices, capabilities
  notify        Send build notifications
  validate      Validate Shipfile syntax, schema, and workflow semantics
    validate yml       Validate Shipfile YAML structure and workflow semantics
    validate metadata  Run precheck rules
    validate archive   Validate .xcarchive / .ipa bundle readiness (iOS only)
    validate bundle    Validate .aab / .apk bundle readiness via bundletool (Android only)
    validate all       Run all applicable stages
  capabilities      List the actions on this host, their possible effects, credential families and result fields
  plan <workflow>   Validate a workflow and preview its steps without running them (same as run --dry-run)
  run <workflow>    Execute a named workflow from Shipfile.yml (--output also accepts ndjson)
  runs              Local run history: list | show <id> | resume <id> --workflow <name>
  coverage      Read and summarize native code coverage artifacts (iOS: xcresult, Android: JaCoCo)
  test-results  Inspect and export saved test results across supported runners
  ci            Export CI jobs and report test results to CI
    ci export     Export a runnable CI job with artifact publication
    ci report     Job summary, annotations, and a pass/fail verdict from TestRunReport JSON
    ci issues     File, update, reopen and close GitHub issues for failing and flaky tests
  env           Print resolved config, env vars, and processed files
  doctor        Diagnose common setup issues for the selected Shipfile

GLOBAL OPTIONS:
  --shipfile <path>     Path to Shipfile.yml (default: ./Shipfile.yml, required for config-backed commands)
  --output <format>     human | json (default: human); `run` also accepts ndjson
  --color <mode>        auto | always | never (default: auto, human output only)
  --no-color            Disable color in human output
  --verbose             Debug logging
  --ci                  CI mode: non-interactive, stricter error handling
  --dry-run             Preview without executing
  --platform <p>        ios | android (auto-detected from project files when omitted)
```

### Exit codes

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | General error, including an action that completed but whose result could not be encoded |
| `2` | Invalid arguments / config, including missing Shipfile.yml, and a Play upload stopped by an unfinished release |
| `10` | Build failed |
| `11` | Test failed |
| `12` | Archive/export failed |
| `13` | Lint or formatting check failed (`lint`, `swift-format`, `swiftlint`) |
| `20` | Code signing error |
| `30` | Upload / API error, including a store connection that failed |
| `40` | Screenshot capture failed |
| `50` | Precheck validation failed |

### JSON output format

```json
{
  "action": "build",
  "status": "success",
  "payload": {
    "appPath": "/path/to/MyApp.app",
    "dsymPath": "/path/to/MyApp.app.dSYM",
    "exitCode": 0,
    "warnings": 3
  }
}
```

When an action finishes but its result cannot be encoded, `status` is `failure`, the exit code is 1 and the
payload holds `error`, `exitCode` and `actionCompleted: true`. The action already ran, so do not repeat it
(an upload or a release, for example) only to get the output.

### AI-friendly config workflow

`shipit ai session` is the canonical machine-oriented entrypoint. It returns a single, stable JSON envelope with everything an agent needs.

```bash
# Canonical AI entrypoint — versioned, stable JSON contract
swift run shipit ai session --goal beta

# Refresh after the user provides missing values
swift run shipit ai session --goal beta --path /path/to/project

# Inspect raw project facts
swift run shipit inspect project --output json

# Goal-scoped schema slice (beta only)
swift run shipit schema --workflow beta --output json

# Generate a Shipfile
swift run shipit generate --goal beta

# Validate the generated Shipfile before execution
swift run shipit validate yml --shipfile ./Shipfile.yml --output json

# Validate App Store metadata before submission
swift run shipit validate metadata --output json

# Validate an xcarchive before upload
swift run shipit validate archive --archive-path ./build/MyApp.xcarchive

# Run all validation stages (yml + metadata + archive)
swift run shipit validate all --output json

# Non-interactive generation (agents/CI)
swift run shipit generate --goal beta --non-interactive

# Validate and preview a workflow without executing it
swift run shipit plan beta --output json
```

#### `ai session` JSON contract (v3)

Version 3 validates existing Shipfiles before recommending `shipit plan`. The compact response omits `agentPrompt` and `suggestedShipfile`. A successful preview does not authenticate to stores.

The session can report `platform` in `ambiguities` (`options: ["ios", "android"]`) when the project targets both
platforms or cannot be identified. The rest of that payload assumes `appConfig` and the Shipfile for one of them, so
rerun with `--platform`. The platform is taken from `--platform`, the Shipfile, `SHIPIT_PLATFORM`, then
[detection](configuration-reference.md#platform-detection).

```json
{
  "action": "ai session",
  "status": "success | failure",
  "payload": {
    "version": "3",
    "goal": "local",
    "appConfig": [
      {
        "keyPath": "app.scheme",
        "value": "MyApp",
        "source": "detected | inferred | assumed | unresolved",
        "confidence": "high | medium | low | null",
        "why": "Scheme 'MyApp' matches the container name and is the only runnable scheme"
      },
      {
        "keyPath": "workflows.local[test].options.destinations",
        "value": null,
        "source": "unresolved",
        "confidence": null,
        "why": "Test destinations must be discovered via `xcodebuild -showdestinations` — ShipItSwifty never invents simulator names."
      }
    ],
    "missing": [
      { "keyPath": "workflows.local[test].options.destinations", "reason": "Destinations required for the test step.", "envVar": null }
    ],
    "ambiguities": [
      { "field": "app.scheme", "options": ["App", "AppExtension"], "message": "2 runnable schemes found." }
    ],
    "suggestedShipfile": "# Shipfile.yml ...",
    "readiness": {
      "goal": "local",
      "isReady": false,
      "blockers": [],
      "missingSecrets": [],
      "signingRisk": "low | medium | high",
      "unblockSteps": []
    },
    "nextAction": {
      "action": "resolve_blocker | resolve_ambiguity | create_shipfile | complete_config | preview_workflow",
      "command": "shipit generate --goal local",
      "reason": "No Shipfile.yml exists. Generate a starter config..."
    },
    "agentPrompt": "You are helping an iOS developer automate their app release...",
    "nextQuestion": "This workflow includes a test step. Do you want to run tests? If yes, I can discover available simulators and devices for your scheme using `xcodebuild -showdestinations`."
  }
}
```

> **Note (beta goal):** When `goal` is `beta`, `appConfig` does not include the destinations entry, and `nextQuestion` asks about TestFlight upload intent instead.

Exit code `2` when `isReady: false`. Check this to gate further steps.

#### `plan --output json` contract

`shipit plan <workflow>` and `shipit run <workflow> --dry-run` produce the same payload; `action` is `plan` or `run`.
Supplied options are replaced with `[REDACTED]`. `sources` names where selected settings came from: `cli`, `shipfile`,
`environment`, `detected`, `workflow`, `default` or `unset`. The `platform` entry instead reads `--platform`, `Shipfile`,
`SHIPIT_PLATFORM`, `detected Gradle project`, `detected Xcode project` or `default`. `env --output json` and
`doctor --output json` carry the same map, without workflow overrides.

```json
{
  "action": "plan",
  "status": "dry_run",
  "payload": {
    "workflow": "beta",
    "mode": "dry_run",
    "stepCount": 1,
    "sources": { "platform": "Shipfile", "build.configuration": "default" },
    "steps": [
      {
        "index": 1,
        "action": "archive",
        "id": null,
        "options": null,
        "when": null,
        "capabilities": {
          "possibleEffects": ["developer_portal_write", "filesystem", "network", "process", "signing"],
          "credentialFamilies": ["app_store_connect"],
          "reviewBeforeExecution": true
        }
      }
    ]
  }
}
```

`shipit capabilities --output json` returns `payload.version` (1), `payload.sessionVersion` and `payload.actions`, each
with `name`, `platforms`, `capabilities` (as above) and `results` (field name to Swift type name). `possibleEffects`
covers every configuration of an action: `arbitrary_command`, `developer_portal_write`, `device`, `distribution`,
`external_write`, `filesystem`, `git_write`, `keychain`, `network`, `process`, `signing`, `store_write` or `unknown`.
Credential families are `app_store_connect`, `google_auth`, `google_play` and `signing`.

#### `run --output ndjson` events

One JSON object per line on stdout; logs go to stderr. `--events` is the same switch. It cannot be combined with
`--dry-run`, and `runs resume` and `test` do not stream.

| `event` | Fields |
|---|---|
| `workflow_started` | `runID`, `workflow` |
| `step_started` | `runID`, `workflow`, `index` (one-based), `action` |
| `step_finished` | the `step_started` fields, `status` (`success`, `failure`, `skipped`, `cancelled`), `result` when the action returned a payload, `message` when the step threw |
| `workflow_finished` | `runID`, `workflow`, `status` (`success`, `failure`, `cancelled`) |
| `error` | `code`, `exitCode`, `retryPolicy`, `message` (no `runID`) |

`result` and `message` have secrets masked. With `continue_on_failure`, a failed step's `result` is `{"error": …}` and the
command exits 1 without an `error` event. Arguments that cannot be parsed produce only
`{"event":"error","code":"INVALID_CONFIGURATION"}` and exit 2.

---

## App Store Connect client

---

## `GooglePlayClient`

> Lives in the external **`GooglePlayKit`** package
> (`github.com/ShipItSwifty/google-play-store-mcp`), extracted from this repo, alongside
> `GoogleAuthKit` (service-account credentials, the RS256 JWT → OAuth2 exchange, and
> `WorkloadIdentityFederationClient`) and an MCP server exposing Play release state to agents.
> The package throws `GoogleAPIError`; ShipItKit maps it to `ShipItError` via
> `mappingGoogleErrors { }`.

```swift
public struct GooglePlayClient: Sendable {
    public init(credentials: GoogleServiceAccountCredentials, session: URLSession = .shared)
    public init(serviceAccountJSON: Data, session: URLSession = .shared) throws
    public init(serviceAccountJSONPath: String, session: URLSession = .shared) throws
    /// Test seam: a canned token skips RSA signing and the OAuth2 round trip.
    public init(tokenProvider: @escaping @Sendable () async throws -> String, session: URLSession)

    // Reads (each wraps itself in a throwaway edit that is always deleted, never committed)
    public func listTracks(packageName: String) async throws -> [GooglePlayTrack]
    public func getTrack(packageName: String, track: String) async throws -> GooglePlayTrack
    public func listBundles(packageName: String) async throws -> [GooglePlayBundle]
    public func listApks(packageName: String) async throws -> [GooglePlayApk]
    public func listReviews(packageName: String, maxResults: Int, translationLanguage: String?) async throws -> [GooglePlayReview]

    // Rollout control (each opens an edit and commits it)
    public func updateRollout(packageName: String, track: String, userFraction: Double) async throws -> GooglePlayTrack
    public func haltRollout(packageName: String, track: String) async throws -> GooglePlayTrack
}
```

`GooglePlayUploadService` wraps the transactional release workflow: create edit → upload
AAB/APK → assign to track → commit, deleting the edit if any step fails so an abandoned edit
never blocks a human in the Play Console.

> **API limitation:** `applications.dataSafety` is write-only. Nothing in the Play API reads back
> a published Data safety declaration or distinguishes it from an unpublished draft, so verifying
> one is a manual Play Console step.

### JWT authentication (RS256)

Service account JSON from Google Cloud Console. `GoogleAuthKit` extracts the `private_key` and
signs with RS256 via swift-crypto (`_RSA.Signing`), then exchanges the assertion for a
scope-limited OAuth2 access token.

| JWT field | Value |
|---|---|
| Algorithm | RS256 (RSA + SHA-256) |
| `iss` | Service account email |
| `scope` | `https://www.googleapis.com/auth/androidpublisher` |
| `aud` | `https://oauth2.googleapis.com/token` |
| `exp` | `iat` + 3600 s |

### Environment variables

| Variable | Description |
|---|---|
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | Full JSON content of the service account key |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON_PATH` | Path to the service account key JSON file |

---

## `AppStoreConnectClient`

> Lives in the external **`AppStoreConnectKit`** package
> (`github.com/ShipItSwifty/app-store-connect-mcp`), extracted from this repo. It
> also carries the Xcode Cloud read API (`ciProducts` / `ciWorkflows` /
> `ciBuildRuns` / `ciBuildActions` / `ciIssues` / `ciTestResults` / `ciArtifacts`
> + `ciFailureReport`) and an MCP server for CI-failure investigation. The package
> throws errors conforming to `AppStoreConnectError`; ShipItKit maps them, and any other
> failure inside the call, to `ShipItError` via `mappingASCErrors { }`.
> IPA upload lives in the macOS-only `AppStoreConnectUploadKit` product and takes a
> typed `ASCCredentials` + `ShellContext`.

```swift
public actor AppStoreConnectClient: Sendable {
    public init(keyID: String, issuerID: String, privateKeyData: Data, serverURL: URL? = nil)

    public func get<T: Decodable & Sendable>(_ path: String, query: [String: String] = [:]) async throws -> T
    public func post<B: Encodable & Sendable, R: Decodable & Sendable>(_ path: String, body: B) async throws -> R
    public func patch<B: Encodable & Sendable, R: Decodable & Sendable>(_ path: String, body: B) async throws -> R
    public func uploadAsset(at fileURL: URL, reservation: UploadReservation) async throws -> UploadCommit

    public var jwtGenerator: JWTGenerator { get }
    public var rateLimiter: RateLimiter { get }
}
```

### JWT authentication (ES256)

| JWT field | Value |
|---|---|
| Algorithm | ES256 (ECDSA with P-256 and SHA-256) |
| `kid` | Key ID from ASC → Users and Access → Integrations |
| `iss` | Issuer ID (team keys) |
| `exp` | ≤ 20 min for unscoped; up to 6 months for scoped GET-only |
| `aud` | `"appstoreconnect-v1"` |

```swift
public actor JWTGenerator {
    public static let defaultLifetime: Duration = .seconds(15 * 60)
    public func generateToken(scope: [String]? = nil, lifetime: Duration = .defaultLifetime) async throws -> String
    public func cachedOrNewToken() async throws -> String
}
```

### Asset upload protocol (multi-step)

1. **Reserve** — `POST` to create a resource record → returns upload operations
2. **Upload parts** — `PUT` each chunk to presigned S3 URLs
3. **Commit** — `PATCH` the resource with `uploaded: true` and MD5 checksum

Files are streamed in chunks — never fully loaded into memory (safe for 200 MB+ IPAs).

### Rate limiting

Apple returns `X-Rate-Limit: user-hour-lim:3500;user-hour-rem:2998` headers. `RateLimiter` parses these and pauses at 90% usage:

```swift
public actor RateLimiter: Sendable {
    public func throttleIfNeeded() async
    public func update(from headers: HTTPHeaders)
}
```

### ASC API resources used

| Resource Area | Key Endpoints | Feature |
|---|---|---|
| Apps | `GET /v1/apps` | List & identify apps |
| Builds | `GET /v1/builds` | Build listing, processing state |
| App Store Versions | `POST/PATCH /v1/appStoreVersions`, `PATCH /v1/appStoreVersions/{id}/relationships/build` | Create/manage versions, attach the uploaded build |
| Version Localizations | `POST/PATCH /v1/appStoreVersionLocalizations` | Description, keywords, release notes |
| Screenshots | `POST /v1/appScreenshots` | Upload screenshots |
| Beta Groups | `GET/POST /v1/betaGroups` | TestFlight group management |
| Beta Build Localizations | `POST /v1/betaBuildLocalizations` | "What to Test" per locale |
| Review Submissions | `GET/POST/PATCH /v1/reviewSubmissions`, `GET /v1/reviewSubmissions/{id}/items`, `POST /v1/reviewSubmissionItems` | Submit for review in three steps: create the submission (or reuse the draft), add the version, mark it submitted. A draft holding other items stops the submit |
| Certificates | `GET/POST /v1/certificates` | Create & download signing certs |
| Devices | `GET/POST /v1/devices` | Register devices |
| Bundle IDs | `GET/POST /v1/bundleIds` | Create/manage App IDs |
| Profiles | `GET/POST /v1/profiles` | Create provisioning profiles |

---

## Built-in actions

| Action | Platform | Description |
|---|---|---|
| `BuildAction` | iOS + Android | iOS: `xcodebuild build` → compiled products. Android: `./gradlew assemble<Variant>` → APK |
| `TestAction` | iOS + Android | iOS: `xcodebuild test` (multiple destinations, aggregate results). Android: `./gradlew test` (unit) or `./gradlew connectedAndroidTest` (instrumented) |
| `ArchiveAction` | iOS + Android | iOS: `xcodebuild archive` → `.xcarchive`. Android: `./gradlew bundle<Variant>` → `.aab` |
| `LintAction` | iOS + Android | iOS: `xcodebuild analyze`. Android: `./gradlew lint` |
| `ExportAction` | iOS only | `xcodebuild -exportArchive` → `.ipa` |
| `SignAction` | iOS only | Cert & profile sync via Git/S3 encrypted vault |
| `UploadAction` | iOS only | Upload IPA to ASC, optional review submission |
| `TestFlightAction` | iOS only | Upload to TestFlight, wait for processing, distribute |
| `PlayStoreAction` | Android only | Upload AAB to Google Play via service account |
| `ValidateBundleAction` | Android only | `bundletool validate --bundle` — pre-upload AAB/APK checks |
| `SnapshotAction` | iOS only | Simulator screenshot capture per locale/device |
| `FrameAction` | iOS only | Device frames via fastlane `frame_screenshots`; writes `*_framed.png` beside the originals |
| `VersionAction` | iOS + Android | Bump `CFBundleVersion` / `CFBundleShortVersionString` (iOS) or `versionCode`/`versionName` (Android) |
| `MetadataAction` | iOS only | Pull/push localized metadata; optional review submit |
| `PrecheckAction` | iOS only | Validate metadata before submission |
| `ProvisionAction` | iOS only | Create App IDs, register devices |
| `NotifyAction` | iOS + Android | Post to Slack or custom webhook |
| `GitAction` | iOS + Android | Git status, tagging, changelog |
| `DsymAction` | iOS only | Download/upload dSYM files |
| `CoverageAction` | iOS + Android | Read and summarize native coverage artifacts (`.xcresult` / JaCoCo XML) |
| `GenerateAction` | iOS + Android | Guided Shipfile generation with project inspection and interactive prompts |
| `GenerateProjectAction` | iOS only | Auto-generate `.xcodeproj` from spec file (XcodeGen/Tuist) before Xcode-dependent steps |
| `ValidateAction` | iOS + Android | Validate Shipfile syntax, schema, metadata, archive, or bundle |

---

## Introspection types

These types live in `Sources/ShipItKit/Introspection/` and power `ai session`, `suggest-config`, `inspect`, and `schema`.

| Type | Role |
|---|---|
| `ProjectInspector` | Discovers `.xcworkspace`/`.xcodeproj` (iOS) and Gradle files (`gradlew`, `build.gradle.kts`) (Android). Reports what `PlatformDetection` finds. Runs `xcodebuild -list` + `-showBuildSettings` to extract schemes, bundle IDs, team IDs on iOS. |
| `ShipfileSuggester` | Generates goal-appropriate `Shipfile.yml` YAML from a `ProjectInspection` |
| `BuiltInSchemaCatalog` | Static catalog of `SchemaField`/`SchemaSection`/`ActionSchema` descriptors for every Shipfile key and action option — both iOS and Android |
| `SchemaValidator` | Validates a `JSONValue` tree against `SchemaField` rules |
| `ShipfileValidator` | Full YAML parse + schema + semantic workflow rule validation |
| `AISessionBuilder` | Builds a versioned `AISessionPayload` from a `ProjectInspection` + goal + platform. Android gets a Play Store-oriented agent prompt, Google Play secret descriptors, and workflow guidance that reflects bundle auto-discovery and required Play track selection. |
| `DestinationDiscovery` (mobile-kits `MobileBuild`) | Runs `xcodebuild -showdestinations` and parses the output into `[XcodeBuildDestination]`; the `test` action uses it to auto-select an iPhone simulator and to resolve named simulator destinations, with the selection policy in `XcodeDestinationSelection` |

### AI session model types (`AISessionTypes.swift`)

| Type | Description |
|---|---|
| `InferenceSource` | How a value was determined: `detected`, `inferred`, `assumed`, `unresolved` |
| `InferenceConfidence` | Confidence level: `high`, `medium`, `low` |
| `InferredConfigEntry` | A config value with `source`, `confidence`, and `why` |
| `SecretDescriptor` | A required secret with `envVar`, `acceptedFormats`, `exampleSource`, `preferFile` |
| `AmbiguityFlag` | A field with multiple candidates that requires user confirmation |
| `NextAction` | The single next step: `action` (stable key), `command` (exact CLI), `reason` |
| `AIReadiness` | Readiness summary: `isReady`, `blockers`, `missingSecrets`, `signingRisk`, `unblockSteps` |
| `AISessionPayload` | The full versioned contract returned by `shipit ai session` |

---

## Linux and Docker support

Android actions, config resolution, validation, and all introspection types run on Linux. iOS-specific actions (anything backed by `xcodebuild`, `xcrun`, code signing, or ASC upload) are gated behind `#if os(macOS)`.

The Makefile provides Docker targets for local development and CI:

```bash
make build-linux            # swift build via volume mount
make test-linux             # swift test (skips macOS-only targets)
make test-linux-coverage    # same + --enable-code-coverage
make docker-build           # build local image with SPM dep caching
make docker-test            # run tests inside local image
```

Test targets are split so that `swift test` on Linux automatically skips macOS-only test suites without manual filtering.

---

## Future: service package

ShipItSwifty does not ship with a built-in server. If a hosted service becomes necessary (central credential management, webhooks, dashboards), it should be a separate package/repo built on top of `ShipItKit` — not part of this package.

## Test evidence and CI providers

`ResultInspection` dispatches artifact formats independently from release `Platform` and
`AppFramework`. Normalized test cases retain typed rerun selectors and optional dimensions.
`TestEvidenceRecorder` serializes attempt allocation/writes; native Xcode orchestration retains
shared build products and performs sequential plan/destination execution. `EvidenceExporter`
creates portable manifests with relative evidence links and optional extraction diagnostics.

`ArtifactDeclaration` belongs to `WorkflowStep`, including custom steps. Workflow execution
stages outputs after success/failure and records manifests before propagating errors. Independent
checks can opt into continuation while preserving a failed final status. `CIProvider` translates
these workflow contracts into provider jobs; `GitHubActionsProvider` is built in, while consumers may
statically register additional providers with `CIProviderRegistry`.

## Planning and execution contracts

`WorkflowPlan` validates a named workflow with the available action descriptors. The CLI shares that plan between previews, execution and recovery. The capabilities payload has its own version (1). The results dictionary (`ActionOutputs`) uses encoded field names and Swift type names. Regenerate it and the [result reference](action-results.md) with `python3 scripts/generate-action-contracts.py` after changing an action result. CI checks both outputs. `ActionCapabilities` is maintained by hand; an action it does not name reports `unknown`.

Each run through `shipit run`, `shipit runs resume` or a `shipit test` workflow writes `build/workflow-artifacts/<UUID>/run.json` under the current directory. A run still marked `running` whose process is gone reads as `interrupted`. See [events and recovery](features.md#inspecting-and-recovering-workflows).

## Diagnostic codes and retry policy

With `--output json`, a failed command reports `payload.code`, `payload.retryPolicy`, `payload.error`, `payload.exitCode` and `payload.suggestions`. A workflow that finishes with failed steps under `continue_on_failure` reports step statuses instead.

| `code` | Exit | `retryPolicy` |
|---|---|---|
| `BUILD_FAILED` | 10 | `fix_then_retry` |
| `TEST_FAILED` | 11 | `fix_then_retry` |
| `ARCHIVE_FAILED` | 12 | `fix_then_retry` |
| `LINT_FAILED` | 13 | `fix_then_retry` |
| `SIGNING_RESOURCE_NOT_FOUND`, `KEYCHAIN_ERROR` | 20 | `fix_then_retry` |
| `JWT_GENERATION_FAILED` | 30 | `fix_then_retry` |
| `API_ERROR`, `API_DECODING_FAILED`, `UPLOAD_FAILED` | 30 | `verify_remote_state_first` |
| `SCREENSHOT_CAPTURE_FAILED` | 40 | `fix_then_retry` |
| `PRECHECK_FAILED`, `VALIDATE_ARCHIVE_FAILED` | 50 | `fix_then_retry` |
| `INVALID_CONFIGURATION`, `UNFINISHED_PLAY_RELEASE`, `DUPLICATE_ACTION`, `MISSING_TOOL` | 2 | `fix_then_retry` |
| `COMMAND_FAILED`, `COMMAND_TIMED_OUT`, `CANCELLED`, `UNEXPECTED_ERROR` | 1 | `review_before_retry` |

- `fix_then_retry`: fix the cause and run again.
- `verify_remote_state_first`: a remote service may already have applied the change. Check it before retrying. Every failure after a finished upload has this policy, whatever caused it: a build number cannot be uploaded twice.
- `review_before_retry`: the failure is unclassified. Review external state first.

The policy describes the operation that failed. Earlier workflow steps, or earlier parts of one operation (a metadata sync before a failed submission), may already have published; read the error message.
