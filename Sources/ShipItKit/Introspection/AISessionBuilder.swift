import Foundation
import MobileCore

/// Builds a structured `AISessionPayload` from a project inspection.
///
/// This is the core logic behind `shipit ai session`. It produces a stable,
/// versioned JSON payload containing everything an AI agent needs to guide a
/// user through configuring and running a ShipItSwifty workflow.
///
/// ## Usage
/// ```swift
/// let inspection = try await ProjectInspector(rootPath: path).inspect()
/// let payload = AISessionBuilder().build(goal: .beta, inspection: inspection, hasExistingShipfile: false)
/// ```
public struct AISessionBuilder: Sendable {

    /// The current contract version. Increment on breaking `AISessionPayload` changes.
    public static let contractVersion = "3"

    public init() {}

    /// Builds a full `AISessionPayload` for the given goal and inspection result.
    ///
    /// - Parameters:
    ///   - goal: The distribution goal (`local`, `beta`, or `release`).
    ///   - inspection: Project inspection result from `ProjectInspector`.
    ///   - hasExistingShipfile: Whether a Shipfile already exists at the target path.
    ///   - platform: Target platform. Defaults to `.ios`. When `.android`, the agent prompt and
    ///     secret descriptors are adapted for the Android/Google Play workflow.
    ///   - customActions: User-defined composite actions declared in `Shipfile.custom_actions`.
    ///   - undecidedPlatform: Set when `platform` is only a guess (`.both` or `.unknown`). The payload then asks
    ///     for the platform in `ambiguities` before anything else.
    public func build(
        goal: SuggestionGoal,
        inspection: ProjectInspection,
        hasExistingShipfile: Bool,
        platform: Platform = .ios,
        customActions: [String: CustomActionConfig] = [:],
        undecidedPlatform: PlatformDetection.Finding? = nil,
        configuration: ResolvedConfig? = nil,
        validationFailed: Bool = false,
        commandPrefix: String = "shipit",
        commandFlags: String = ""
    ) -> AISessionPayload {
        let suggestion = ShipfileSuggester().suggest(goal: goal, platform: platform, from: inspection)
        let app = inspection.suggestedAppConfig
        let package = suggestion.kind == .swiftPackage ? inspection.swiftPackage : nil
        let appConfig: [InferredConfigEntry]
        if let package {
            let step =
                package.isHostTestable
                ? InferredConfigEntry(
                    keyPath: "workflows.tests[swift-test].options.package_path", value: .string("."), source: .detected,
                    confidence: .high, why: "Found Package.swift")
                : InferredConfigEntry(
                    keyPath: "workflows.tests[test].options.scheme", value: package.testScheme.map(JSONValue.string) ?? .null,
                    source: .detected, confidence: package.testScheme == nil ? .low : .medium,
                    why: "The package imports device-only frameworks, so it is tested through the scheme Xcode generates for it")
            appConfig = [
                InferredConfigEntry(
                    keyPath: "test_workflow", value: .string("tests"), source: .detected, confidence: .high,
                    why: "Swift package test workflow"),
                step,
            ]
        } else {
            appConfig = buildInferredConfig(app: app, inspection: inspection, goal: goal, platform: platform)
        }
        // A package test workflow runs on the host, so there is no platform to choose.
        let platformQuestion = package == nil ? buildPlatformAmbiguity(undecidedPlatform, goal: goal, assumed: platform) : nil
        let ambiguities =
            [platformQuestion].compactMap { $0 }
            + (configuration == nil ? buildAmbiguities(inspection: inspection, platform: platform) : [])
        let requiredSecrets = buildSecretDescriptors(for: goal, platform: platform)
        var readiness =
            package != nil
            ? AIReadiness(
                goal: goal.rawValue, isReady: suggestion.missingValues.isEmpty,
                blockers: suggestion.missingValues.map(\.reason), missingSecrets: [], signingRisk: "not_applicable",
                unblockSteps: suggestion.missingValues.map(\.reason))
            : buildReadiness(
                goal: goal,
                app: app,
                inspection: inspection,
                requiredSecrets: requiredSecrets,
                platform: platform
            )
        let nextAction: NextAction
        let missing = hasExistingShipfile ? [] : suggestion.missingValues
        if hasExistingShipfile {
            let workflow = package == nil ? goal.rawValue : configuration?.testWorkflow ?? ""
            let validate = "\(commandPrefix) validate yml\(commandFlags) --output json"
            let blocker: String?
            if validationFailed || configuration == nil {
                blocker = "The Shipfile could not be validated."
            } else if configuration?.workflows[workflow]?.steps.isEmpty != false {
                blocker = "The requested workflow is missing or empty."
            } else if !ambiguities.isEmpty {
                blocker = "Resolve project ambiguities before planning."
            } else {
                blocker = nil
            }
            var secrets: [SecretDescriptor] = []
            if let configuration, let steps = configuration.workflows[workflow]?.steps {
                var actions = Set(steps.map(\.action))
                var pending = Array(actions)
                while let name = pending.popLast() {
                    for child in configuration.customActions[name]?.steps ?? [] where actions.insert(child.action).inserted {
                        pending.append(child.action)
                    }
                }
                secrets = buildSecretDescriptors(for: .release, platform: platform).filter { secret in
                    switch secret.envVar {
                    case "GOOGLE_PLAY_SERVICE_ACCOUNT_JSON":
                        return actions.contains("play-store") && configuration.googlePlayServiceAccountData == nil
                    case "ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY_PATH":
                        guard !actions.isDisjoint(with: ["upload", "testflight", "metadata"]) else { return false }
                        if secret.envVar == "ASC_KEY_ID" { return configuration.ascKeyID?.isEmpty != false }
                        if secret.envVar == "ASC_ISSUER_ID" { return configuration.ascIssuerID?.isEmpty != false }
                        return configuration.ascPrivateKeyData == nil
                    default: return false
                    }
                }
            }
            let blockers = [blocker].compactMap { $0 } + secrets.map { "Missing \($0.envVar)" }
            readiness = AIReadiness(
                goal: goal.rawValue, isReady: blockers.isEmpty, blockers: blockers, missingSecrets: secrets,
                signingRisk: readiness.signingRisk, unblockSteps: blockers.isEmpty ? [] : [validate])
            if let blocker {
                nextAction = NextAction(action: "resolve_blocker", command: validate, reason: blocker)
            } else if !secrets.isEmpty {
                nextAction = NextAction(action: "resolve_blocker", reason: "Configure missing credentials before distribution.")
            } else {
                nextAction = NextAction(
                    action: "preview_workflow",
                    command: "\(commandPrefix) plan \(workflow)\(commandFlags) --ci --output json",
                    reason: "Review the validated workflow before execution. Remote access has not been verified.")
            }
        } else {
            nextAction = buildNextAction(
                goal: goal, readiness: readiness, ambiguities: ambiguities, platform: platform, commandPrefix: commandPrefix)
        }
        let goalPrompt =
            if let package {
                buildSwiftPackagePrompt(
                    package: package, readiness: readiness,
                    hasSampleTestStep: package.isHostTestable && (app.workspace ?? app.project) != nil,
                    customActions: customActions)
            } else {
                buildAgentPrompt(
                    goal: goal,
                    readiness: readiness,
                    platform: platform,
                    detectedBuildSystem: inspection.detectedBuildSystem,
                    testPlans: inspection.testPlans,
                    customActions: customActions
                )
            }
        let agentPrompt =
            (hasExistingShipfile ? nextAction.reason + "\n\n" : "")
            + [platformQuestion.map { "\($0.message)\n\n" }, goalPrompt].compactMap { $0 }.joined()
        let nextQuestion =
            (package != nil || hasExistingShipfile) && missing.isEmpty && ambiguities.isEmpty
            ? nil
            : buildNextQuestion(
                goal: goal,
                missingValues: missing,
                ambiguities: ambiguities,
                readiness: readiness,
                platform: platform
            )

        return AISessionPayload(
            version: Self.contractVersion,
            goal: goal.rawValue,
            appConfig: appConfig,
            missing: missing,
            ambiguities: ambiguities,
            suggestedShipfile: suggestion.yaml,
            readiness: readiness,
            nextAction: nextAction,
            agentPrompt: agentPrompt,
            nextQuestion: nextQuestion
        )
    }

    // MARK: - Inferred config

    private func buildInferredConfig(
        app: ProjectInspection.SuggestedAppConfig,
        inspection: ProjectInspection,
        goal: SuggestionGoal,
        platform: Platform
    ) -> [InferredConfigEntry] {
        switch platform {
        case .ios:
            return buildIOSInferredConfig(app: app, inspection: inspection, goal: goal)
        case .android:
            return buildAndroidInferredConfig(inspection: inspection, goal: goal)
        }
    }

    private func buildAndroidInferredConfig(
        inspection: ProjectInspection,
        goal: SuggestionGoal
    ) -> [InferredConfigEntry] {
        var entries: [InferredConfigEntry] = []

        // Gradle wrapper
        let hasGradlew = inspection.gradleFiles.contains("gradlew")
        if hasGradlew {
            entries.append(
                .init(
                    keyPath: "android.gradle_wrapper",
                    value: .string("./gradlew"),
                    source: .detected,
                    confidence: .high,
                    why: "Found gradlew in the project root"
                ))
        } else {
            entries.append(
                .init(
                    keyPath: "android.gradle_wrapper",
                    value: nil,
                    source: .unresolved,
                    why: "No gradlew found — Gradle wrapper is required for reproducible builds"
                ))
        }

        // Module (app is the convention; unresolved until confirmed)
        entries.append(
            .init(
                keyPath: "android.module",
                value: .string("app"),
                source: .assumed,
                confidence: .medium,
                why: "'app' is the default Android module name — confirm if multi-module project"
            ))

        // Build variant
        entries.append(
            .init(
                keyPath: "android.build_variant",
                value: .string("release"),
                source: .assumed,
                confidence: .high,
                why: "Release variant is standard for distribution builds"
            ))

        // Signing config
        entries.append(
            .init(
                keyPath: "android.signing.keystore_path",
                value: nil,
                source: .unresolved,
                why: "Signing keystore path must be provided for release builds (SHIPIT_ANDROID__KEYSTORE_PATH)"
            ))

        // Application ID
        entries.append(
            .init(
                keyPath: "android.application_id",
                value: nil,
                source: .unresolved,
                why: "Application ID must be read from build.gradle or provided explicitly"
            ))

        return entries
    }

    private func buildIOSInferredConfig(
        app: ProjectInspection.SuggestedAppConfig,
        inspection: ProjectInspection,
        goal: SuggestionGoal
    ) -> [InferredConfigEntry] {
        var entries: [InferredConfigEntry] = []
        let allSchemes = inspection.schemes
        let runnableSchemes = allSchemes.filter(\.likelyRunnable)

        // workspace / project
        if let workspace = app.workspace {
            entries.append(
                .init(
                    keyPath: "app.workspace",
                    value: .string(workspace),
                    source: .detected,
                    confidence: .high,
                    why: "Found .xcworkspace at \(workspace)"
                ))
        } else if let project = app.project {
            let conf: InferenceConfidence = inspection.xcodeContainers.count == 1 ? .high : .medium
            let why =
                inspection.xcodeContainers.count == 1
                ? "Found single .xcodeproj at \(project)"
                : "Multiple containers found; selected \(project) as the primary project"
            entries.append(
                .init(
                    keyPath: "app.project", value: .string(project), source: .detected, confidence: conf,
                    why: why))
        } else {
            entries.append(
                .init(
                    keyPath: "app.workspace",
                    value: nil,
                    source: .unresolved,
                    why: "No .xcworkspace or .xcodeproj found under the root path"
                ))
        }

        // scheme
        if let scheme = app.scheme {
            let containerBaseName = inspection.xcodeContainers.first
                .map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }
            let isExactNameMatch = containerBaseName == scheme
            let conf: InferenceConfidence
            let why: String
            if isExactNameMatch && runnableSchemes.count == 1 {
                conf = .high
                why = "Scheme '\(scheme)' matches the container name and is the only runnable scheme"
            } else if isExactNameMatch {
                conf = .high
                why = "Scheme '\(scheme)' matches the container name and is runnable"
            } else if runnableSchemes.count == 1 {
                conf = .medium
                why = "'\(scheme)' is the only runnable scheme (excludes test/watch/clip/package schemes)"
            } else {
                conf = .medium
                why =
                    "'\(scheme)' chosen as first runnable scheme among \(runnableSchemes.count) candidates"
            }
            entries.append(
                .init(
                    keyPath: "app.scheme", value: .string(scheme), source: .detected, confidence: conf,
                    why: why))
        } else {
            let why =
                allSchemes.isEmpty
                ? "No schemes found in container"
                : "No runnable scheme could be selected from \(allSchemes.count) discovered schemes"
            entries.append(.init(keyPath: "app.scheme", value: nil, source: .unresolved, why: why))
        }

        // bundle_id
        if let bundleID = app.bundleID {
            entries.append(
                .init(
                    keyPath: "app.bundle_id",
                    value: .string(bundleID),
                    source: .detected,
                    confidence: .high,
                    why:
                        "Read PRODUCT_BUNDLE_IDENTIFIER from xcodebuild -showBuildSettings for the selected scheme"
                ))
        } else {
            entries.append(
                .init(
                    keyPath: "app.bundle_id",
                    value: nil,
                    source: .unresolved,
                    why: "PRODUCT_BUNDLE_IDENTIFIER could not be read from build settings"
                ))
        }

        // team_id
        if let teamID = app.teamID {
            entries.append(
                .init(
                    keyPath: "app.team_id",
                    value: .string(teamID),
                    source: .detected,
                    confidence: .high,
                    why: "Read DEVELOPMENT_TEAM from xcodebuild -showBuildSettings for the selected scheme"
                ))
        } else {
            entries.append(
                .init(
                    keyPath: "app.team_id",
                    value: nil,
                    source: .unresolved,
                    why: "DEVELOPMENT_TEAM could not be read from build settings"
                ))
        }

        // Test destinations (local goal only)
        if goal == .local {
            entries.append(
                .init(
                    keyPath: "workflows.local[test].options.destinations",
                    value: nil,
                    source: .unresolved,
                    why:
                        "Test destinations must be discovered via `xcodebuild -showdestinations` — ShipItSwifty never invents simulator names. Run the discovery command and ask the user to choose."
                ))
        }

        if inspection.testPlans.count == 1, let testPlanPath = inspection.testPlans.first {
            let testPlan = URL(fileURLWithPath: testPlanPath).deletingPathExtension().lastPathComponent
            entries.append(
                .init(
                    keyPath: "workflows.\(goal.rawValue)[test].options.test_plan",
                    value: .string(testPlan),
                    source: .detected,
                    confidence: .high,
                    why: "Found the single .xctestplan at \(testPlanPath)"
                ))
        }

        // Assumed defaults
        entries.append(
            .init(
                keyPath: "build.configuration",
                value: .string("Release"),
                source: .assumed,
                confidence: .high,
                why: "Release is the standard configuration for distribution"
            ))
        entries.append(
            .init(
                keyPath: "archive.export_method",
                value: .string("app-store"),
                source: .assumed,
                confidence: goal == .local ? .medium : .high,
                why: "app-store is required for TestFlight and App Store distribution"
            ))
        entries.append(
            .init(
                keyPath: "code_signing.type",
                value: .string("automatic"),
                source: .assumed,
                confidence: .medium,
                why: "Automatic signing is the lowest-friction default; switch to manual or vault for CI environments"
            ))

        return entries
    }

    // MARK: - Ambiguities

    private func buildPlatformAmbiguity(
        _ finding: PlatformDetection.Finding?, goal: SuggestionGoal, assumed: Platform
    ) -> AmbiguityFlag? {
        let reason: String
        switch finding {
        case .both: reason = "This project targets both iOS and Android."
        case .unknown: reason = "No project files identify the target platform."
        case .ios, .android, nil: return nil
        }
        return AmbiguityFlag(
            field: "platform",
            options: [.string(Platform.ios.rawValue), .string(Platform.android.rawValue)],
            message:
                "\(reason) Everything here assumes \(assumed.rawValue) until the user chooses; then rerun "
                + "`shipit ai session --goal \(goal.rawValue) --platform <ios|android>`.")
    }

    private func buildAmbiguities(inspection: ProjectInspection, platform: Platform) -> [AmbiguityFlag] {
        switch platform {
        case .android:
            // Android ambiguities will be populated when multi-module detection is added
            return []
        case .ios:
            return buildIOSAmbiguities(inspection: inspection)
        }
    }

    private func buildIOSAmbiguities(inspection: ProjectInspection) -> [AmbiguityFlag] {
        var flags: [AmbiguityFlag] = []
        let runnableSchemes = inspection.schemes.filter(\.likelyRunnable)
        let workspaces = inspection.xcodeContainers.filter { $0.kind == "workspace" }
        let projects = inspection.xcodeContainers.filter { $0.kind == "project" }

        if runnableSchemes.count > 1 {
            flags.append(
                .init(
                    field: "app.scheme",
                    options: runnableSchemes.map { .string($0.name) },
                    message:
                        "\(runnableSchemes.count) runnable schemes found. Confirm the correct app scheme."
                ))
        }
        if !workspaces.isEmpty && !projects.isEmpty {
            flags.append(
                .init(
                    field: "app.workspace / app.project",
                    options: (workspaces + projects).map { .string($0.path) },
                    message:
                        "Both .xcworkspace and .xcodeproj files found. The workspace is preferred; confirm the correct container."
                ))
        }
        if workspaces.count > 1 {
            flags.append(
                .init(
                    field: "app.workspace",
                    options: workspaces.map { .string($0.path) },
                    message: "\(workspaces.count) workspaces found. Confirm which one is the primary app."
                ))
        }
        if inspection.testPlans.count > 1 {
            flags.append(
                .init(
                    field: "workflows.<name>[test].options.test_plan",
                    options: inspection.testPlans.map { .string(URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent) },
                    message: "\(inspection.testPlans.count) .xctestplan files found. Confirm which plan the test workflow should run."
                ))
        }
        return flags
    }

    // MARK: - Secrets

    private func buildSecretDescriptors(
        for goal: SuggestionGoal, platform: Platform
    )
        -> [SecretDescriptor]
    {
        switch platform {
        case .android:
            // Google Play credentials required for beta (Play Store upload) and release.
            guard goal == .beta || goal == .release else { return [] }
            return [
                SecretDescriptor(
                    keyPath: "environment.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON",
                    envVar: "GOOGLE_PLAY_SERVICE_ACCOUNT_JSON",
                    acceptedFormats: ["File path to service account JSON", "Raw JSON string"],
                    exampleSource:
                        "Google Cloud Console → IAM & Admin → Service Accounts → Create Key (JSON)",
                    preferFile: true,
                    description:
                        "Google Play service account JSON for authenticating to the Play Developer API"
                ),
                SecretDescriptor(
                    keyPath: "android.keystore_password",
                    envVar: "SHIPIT_ANDROID__KEYSTORE_PASSWORD",
                    acceptedFormats: ["Plain text password"],
                    exampleSource: "Your Android keystore file passphrase",
                    preferFile: false,
                    description: "Password for the Android signing keystore"
                ),
                SecretDescriptor(
                    keyPath: "android.key_password",
                    envVar: "SHIPIT_ANDROID__KEY_PASSWORD",
                    acceptedFormats: ["Plain text password"],
                    exampleSource: "Your Android signing key alias password",
                    preferFile: false,
                    description: "Password for the Android signing key alias within the keystore"
                ),
            ]
        case .ios:
            // ASC credentials are required for beta (TestFlight upload) and release (App Store).
            guard goal == .beta || goal == .release else { return [] }
            return [
                SecretDescriptor(
                    keyPath: "app_store_connect.key_id",
                    envVar: "ASC_KEY_ID",
                    acceptedFormats: ["Alphanumeric string (e.g. ABCD1234EF)"],
                    exampleSource:
                        "App Store Connect → Users and Access → Integrations → App Store Connect API",
                    preferFile: false,
                    description: "The Key ID of your App Store Connect API key"
                ),
                SecretDescriptor(
                    keyPath: "app_store_connect.issuer_id",
                    envVar: "ASC_ISSUER_ID",
                    acceptedFormats: ["UUID string (e.g. xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx)"],
                    exampleSource:
                        "App Store Connect → Users and Access → Integrations → App Store Connect API",
                    preferFile: false,
                    description: "The Issuer ID shown at the top of the App Store Connect API keys page"
                ),
                SecretDescriptor(
                    keyPath: "app_store_connect.key_path",
                    envVar: "ASC_PRIVATE_KEY_PATH",
                    acceptedFormats: [
                        "File path to .p8 file — use key_path in Shipfile or ASC_PRIVATE_KEY_PATH env var",
                        "Raw PEM content — use private_key in Shipfile or ASC_PRIVATE_KEY env var",
                    ],
                    exampleSource: "Downloaded once from App Store Connect when the API key was created",
                    preferFile: true,
                    description:
                        "The .p8 private key for your App Store Connect API key. Supply either the file path (key_path / ASC_PRIVATE_KEY_PATH) or raw content (private_key / ASC_PRIVATE_KEY)."
                ),
            ]
        }
    }

    // MARK: - Readiness

    private func buildReadiness(
        goal: SuggestionGoal,
        app: ProjectInspection.SuggestedAppConfig,
        inspection: ProjectInspection,
        requiredSecrets: [SecretDescriptor],
        platform: Platform
    ) -> AIReadiness {
        var blockers: [String] = []
        var unblockSteps: [String] = []

        switch platform {
        case .ios:
            if app.workspace == nil && app.project == nil {
                blockers.append("No Xcode workspace or project detected")
                unblockSteps.append(
                    "Run shipit ai session from the directory containing your .xcworkspace or .xcodeproj, or pass --path <dir>"
                )
            }
            if app.scheme == nil {
                blockers.append("No runnable scheme detected")
                unblockSteps.append(
                    "Confirm a scheme exists in Xcode, or pass --scheme <SchemeName> and re-run")
            }
            if (goal == .beta || goal == .release) && app.bundleID == nil {
                if goal == .release {
                    blockers.append(
                        "Bundle ID could not be detected — required for App Store Connect API calls")
                    unblockSteps.append(
                        "Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID=com.example.app")
                }
            }
            // ASC credentials are only a hard blocker for release.
            if goal == .release {
                blockers.append("App Store Connect API credentials are not verified")
                unblockSteps.append(
                    "Set ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY_PATH (or ASC_PRIVATE_KEY) before running the workflow"
                )
            }

        case .android:
            // Android: check for gradlew or build.gradle in the project root
            if goal == .beta || goal == .release {
                blockers.append("Google Play service account credentials are not verified")
                unblockSteps.append("Set GOOGLE_PLAY_SERVICE_ACCOUNT_JSON before running the workflow")
                blockers.append("Android signing keystore credentials are not verified")
                unblockSteps.append(
                    "Set SHIPIT_ANDROID__KEYSTORE_PATH, SHIPIT_ANDROID__KEYSTORE_PASSWORD, SHIPIT_ANDROID__KEY_ALIAS, SHIPIT_ANDROID__KEY_PASSWORD"
                )
            }
        }

        let signingRisk: String
        if platform == .android {
            signingRisk = "medium"
        } else if !inspection.ciFiles.isEmpty {
            signingRisk = "high"
            blockers.append("CI environment detected — Xcode automatic signing is unlikely to work in CI")
            unblockSteps.append(
                "Configure code_signing.type: manual with p12/provisioning profile assets, or use vault with shipit sign init --git-url <repo>"
            )
        } else if app.teamID != nil {
            signingRisk = "low"
        } else {
            signingRisk = "medium"
            unblockSteps.append(
                "Verify your Apple Developer Team ID is set via app.team_id or SHIPIT_APP__TEAM_ID")
        }

        return AIReadiness(
            goal: goal.rawValue,
            isReady: blockers.isEmpty,
            blockers: blockers,
            missingSecrets: requiredSecrets,
            signingRisk: signingRisk,
            unblockSteps: unblockSteps
        )
    }

    // MARK: - Next action

    private func buildNextAction(
        goal: SuggestionGoal,
        readiness: AIReadiness,
        ambiguities: [AmbiguityFlag],
        platform: Platform,
        commandPrefix: String
    ) -> NextAction {
        let platformFlag = platform == .android ? " --platform android" : ""
        if !ambiguities.isEmpty {
            return NextAction(
                action: "resolve_ambiguity",
                reason:
                    "Multiple options found for \(ambiguities.map(\.field).joined(separator: ", ")). Ask the user to confirm before generating config."
            )
        }
        if !readiness.isReady {
            let firstBlocker = readiness.blockers.first ?? "missing configuration"
            return NextAction(
                action: "resolve_blocker",
                reason: "Blocked: \(firstBlocker). Follow unblock_steps in the readiness section."
            )
        }
        return NextAction(
            action: "create_shipfile",
            command: "\(commandPrefix) generate --goal \(goal.rawValue)\(platformFlag)",
            reason: "No Shipfile exists. Generate a starter configuration."
        )
    }

    // MARK: - Agent prompt

    private func buildAgentPrompt(
        goal: SuggestionGoal,
        readiness: AIReadiness,
        platform: Platform,
        detectedBuildSystem: AppFramework? = nil,
        testPlans: [String] = [],
        customActions: [String: CustomActionConfig] = [:]
    ) -> String {
        let platformFlag = platform == .android ? " --platform android" : ""
        var lines: [String]

        switch platform {
        case .android:
            lines = [
                "You are helping a developer automate their Android app release pipeline using ShipItSwifty.",
                "Goal: \(goal.rawValue) distribution.",
                "",
                "ShipItSwifty supports fully custom workflows via `custom_actions:` in Shipfile.yml — users",
                "can compose any sequence of built-in actions (build, test, archive, lint, play-store, etc.)",
                "into reusable pipelines, not just the default workflows.",
                "",
                "Key commands:",
                "  shipit ai session --goal \(goal.rawValue) --platform android  # refresh session state",
                "  shipit validate yml --output json                              # check Shipfile structure",
                "  shipit validate bundle --aab <path> --output json              # validate AAB before upload",
                "  shipit generate --goal \(goal.rawValue) --platform android        # generate Shipfile.yml",
                "  shipit capabilities --platform android --output json          # actions, effects, credentials, results",
                "  shipit plan \(goal.rawValue)\(platformFlag) --ci --output json            # validate and preview, runs nothing",
                "  shipit run \(goal.rawValue)\(platformFlag) --ci --output ndjson           # run after approval, one event per line",
                "  shipit runs list --output json                                 # local run history",
                "  shipit schema --workflow \(goal.rawValue) --output json        # schema for this goal",
                "  shipit lint --platform android                                 # run Gradle lint",
                "  shipit play-store --platform android --aab <path> --track beta # upload to Google Play",
                "  shipit coverage --platform android --first-party-only --targets  # summarize JaCoCo coverage",
                "  shipit test-results --platform android --report <dir>          # parse JUnit XML into a structured report",
                "",
            ]
        case .ios:
            lines = [
                "You are helping a developer automate their iOS app release pipeline using ShipItSwifty.",
                "Goal: \(goal.rawValue) distribution.",
                "",
                "ShipItSwifty supports fully custom workflows via `custom_actions:` in Shipfile.yml — users",
                "can compose any sequence of built-in actions (build, test, archive, export, testflight, etc.)",
                "into reusable pipelines, not just the default workflows.",
                "",
                "Key commands:",
                "  shipit ai session --goal \(goal.rawValue)              # refresh this session state",
                "  shipit validate yml --output json                # check Shipfile structure and semantics",
                "  shipit validate metadata --output json           # check App Store metadata (precheck)",
                "  shipit validate archive --archive-path <path>   # check xcarchive / IPA before upload",
                "  shipit validate all --output json                # run all validation stages",
                "  shipit generate --goal \(goal.rawValue)                 # generate Shipfile.yml",
                "  shipit capabilities --output json                # actions, effects, credentials, results",
                "  shipit plan \(goal.rawValue) --ci --output json       # validate and preview, runs nothing",
                "  shipit run \(goal.rawValue) --ci --output ndjson      # run after approval, one event per line",
                "  shipit runs list --output json                   # local run history",
                "  shipit schema --workflow \(goal.rawValue) --output json # schema for this goal only",
                "  shipit coverage --xcresult <path> --targets      # summarize iOS coverage from xcresult",
                "  shipit test-results --xcresult <path>            # parse xcresult into a structured report",
                "",
            ]
        }

        if !readiness.isReady {
            lines.append(
                "Current status: NOT READY — \(readiness.blockers.count) blocker(s) must be resolved.")
            lines.append("Blockers: \(readiness.blockers.joined(separator: "; "))")
        } else {
            lines.append("Current status: READY — all required config values are present.")
        }

        if let detectedBuildSystem {
            lines += [
                "",
                "Detected build system: \(detectedBuildSystem.rawValue).",
            ]
            switch detectedBuildSystem {
            case .kmp:
                lines += [
                    "This is a Kotlin Multiplatform project. Set `build_system: kmp` on BOTH the `ios:` and",
                    "`android:` Shipfile blocks so the same source tree drives both stores.",
                    "Use `versioning.source: kmp` with `spec_path: gradle.properties` to share versionName/versionCode.",
                    "The KMP iOS path runs `gradlew :shared:link…Framework…` automatically before xcodebuild.",
                    "Distribution actions (sign / archive / testflight / play-store / upload) are unchanged.",
                ]
            case .flutter, .reactNative:
                lines += [
                    "This is a \(detectedBuildSystem.rawValue) project. Set `build_system: \(detectedBuildSystem.rawValue)` on BOTH the `ios:` and",
                    "`android:` Shipfile blocks so ShipIt uses the correct CLI for each platform.",
                    "Build, test, lint, archive, and distribution actions all dispatch on `build_system` automatically.",
                    "For Flutter, versioning defaults to `versioning.source: pubspec` — pubspec.yaml's `version: X.Y.Z+B` is the",
                    "single source of truth (`flutter build` stamps the native projects from it). Do NOT use `xcodeproj` or",
                    "`gradle` versioning sources on a Flutter project; the next `flutter build` overwrites those values.",
                    "Flutter iOS archive produces an IPA directly (no separate export step needed).",
                    "React Native iOS archive uses `xcodebuild archive` + export, same as native.",
                    "Distribution actions (testflight / play-store / upload) are unchanged.",
                ]
            case .native:
                break
            }
        }

        switch platform {
        case .android:
            lines += [
                "",
                "AndroidCLI integration is optional and disabled by default. Gradle remains the build/archive/test/lint engine.",
                "Enable supported AndroidCLI workflows with `android.cli.enabled: true`; use `shipit android-cli <command>` for the complete upstream command surface.",
                "AndroidCLI-backed workflow actions are named `android-<family>` and mutating operations require `allow_mutation: true`.",
                "Do not install skills automatically. Detect with `shipit android-cli skills list --long` and recommend only relevant official skills:",
                "  android-cli generally; testing-setup for test work; play-policy-insights and r8-analyzer for Play releases;",
                "  android-profiler for performance work; android-intent-security, agp-9-upgrade, or play-billing-library-version-upgrade only when project evidence matches.",
            ]
            if goal == .beta {
                lines += [
                    "",
                    "The default Android beta workflow is: lint → test → archive (bundleRelease) → validate bundle → play-store.",
                    "When the workflow includes Android instrumented tests, prefer explicit `devices` config so ShipIt can boot the intended AVD locally (`strategy: named_emulators`) or use Gradle Managed Devices in CI. On local interactive runs, ShipIt can fall back to prompting for another available AVD when the configured one is unavailable.",
                    "The `track` option is REQUIRED on the play-store step (e.g. options: { track: internal }). Valid tracks: internal, alpha, beta, production.",
                    "Inside one workflow run, validate_bundle and play-store use the AAB (else APK) that the archive (or build) step reported; no aab_path is needed. Outside a workflow they use the conventional output path. Set aab_path only when the run produces several artifacts or when uploading a file built in another job.",
                    "Google Play credentials (GOOGLE_PLAY_SERVICE_ACCOUNT_JSON) are required for Play Store upload.",
                    "Android signing requires SHIPIT_ANDROID__KEYSTORE_PATH, SHIPIT_ANDROID__KEYSTORE_PASSWORD, SHIPIT_ANDROID__KEY_ALIAS, SHIPIT_ANDROID__KEY_PASSWORD.",
                    "Ask which track to target before generating the workflow.",
                ]
            } else if goal == .release {
                lines += [
                    "",
                    "The Android release workflow targets the production track on Google Play (options: { track: production }).",
                    "The `track` option is REQUIRED on every play-store step. Valid tracks: internal, alpha, beta, production.",
                    "Staged rollout is supported via android.rollout_fraction (greater than 0 and less than 1) in Shipfile.yml.",
                    "A staged release stays unfinished until completed in Play Console, so the next play-store run on that track stops unless the step sets replace_unfinished_release: true, which replaces every unfinished release (draft, staged or halted) and, for a staged upload, keeps the completed one.",
                    "",
                    "Tag the released version inside the workflow — do NOT compute it with external shell/jq glue.",
                    "After the `version` step, later steps can reference `{{version}}` and `{{build_number}}` in their options (e.g. git tag_name: \"v{{version}}\").",
                    "Gate the `git` tag step with `when: \"{{version_changed}}\"` so build-only bumps don't re-tag the same version.",
                    "Use `bump: ${RELEASE_BUMP}` on the version step to drive the bump component (major|minor|patch|build) from CI.",
                ]
            }
        case .ios:
            if testPlans.count == 1, let path = testPlans.first {
                let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                lines += [
                    "",
                    "Detected test plan: \(path). The generated iOS test step uses `test_plan: \"\(name)\"`.",
                    "Keep that test plan unless the user explicitly chooses another one; do not invent plan names.",
                ]
            } else if testPlans.count > 1 {
                lines += [
                    "",
                    "Detected iOS test plans: \(testPlans.joined(separator: ", ")). Ask the user to choose one before setting `test_plan`; do not silently pick or invent a plan name.",
                ]
            }
            if goal == .local {
                lines += [
                    "",
                    "Test destination discovery:",
                    "  The local workflow includes a test step. When destinations are not configured,",
                    "  ShipItSwifty auto-discovers the best iPhone simulator via `xcodebuild -showdestinations`",
                    "  (highest OS version, Pro models preferred). You can still ask the user if they want to",
                    "  customize destinations, but auto-discovery handles the common case automatically.",
                    "  If the user wants explicit control, discover valid destinations with:",
                    "    xcodebuild -showdestinations -scheme <scheme> [-workspace <ws> | -project <proj>]",
                    "  Present simulators and physical devices separately. Allow multi-select.",
                    "  Save the chosen destinations into workflows.local[test].options.destinations[].",
                    "  If the user skips tests, remove the test step from the generated workflow.",
                ]
            }
            if goal == .beta {
                lines += [
                    "",
                    "Versioning (Apple two-version model):",
                    "  CFBundleShortVersionString — MAJOR.MINOR.PATCH marketing version. Never changed during beta runs.",
                    "  CFBundleVersion            — plain integer build counter. Incremented by `version` action with bump: build.",
                    "  versioning.strategy: sequential  (guarantees CFBundleVersion stays a plain integer)",
                    "  versioning.source: xcodeproj     (reads/writes Xcode build settings directly)",
                    "",
                    "  For XcodeGen / spec-driven projects where .xcodeproj is generated:",
                    "    versioning.source: project_spec  (reads/writes version values directly in the spec YAML file)",
                    "    versioning.spec_path: project.yml  (or auto-discovered from project_generation.spec_path)",
                    "    versioning.build_key / marketing_key can be customised if the project uses non-standard setting names.",
                    "    The `version` action accepts a `target: source_of_truth` option to override the config source per-step.",
                    "",
                    "  For projects whose version lives in an .xcconfig referenced via $(VAR) from the .xcodeproj",
                    "  (e.g. Config/Version.xcconfig with JOT_MARKETING_VERSION / JOT_BUILD_NUMBER):",
                    "    versioning.source: xcconfig      (rewrites only the named keys in the .xcconfig, preserving $(VAR) indirection)",
                    "    versioning.spec_path: Config/Version.xcconfig",
                    "    versioning.marketing_key / build_key: the .xcconfig variable names (e.g. JOT_MARKETING_VERSION / JOT_BUILD_NUMBER)",
                    "    Do NOT use versioning.source: xcodeproj here — it stamps literal values into the pbxproj and breaks the $(VAR) indirection.",
                    "",
                    "Project generation (XcodeGen / Tuist / other spec-driven tools):",
                    "  When project_generation.tool is set in Shipfile.yml, ShipItSwifty auto-generates the .xcodeproj",
                    "  before any Xcode-dependent workflow step (build, test, archive, etc.).",
                    "  project_generation.auto_generate: true (default) — skip generation when the output already exists.",
                    "  Use `generate_project` action explicitly to force regeneration.",
                    "",
                    "Test destination auto-discovery:",
                    "  When no `destinations` are configured for the test step, ShipItSwifty auto-discovers",
                    "  available iPhone simulators via `xcodebuild -showdestinations` and selects the best one",
                    "  (highest OS version, preferring Pro models). This eliminates manual simulator configuration",
                    "  for most projects.",
                    "",
                    "The default beta workflow is LOCAL-ONLY: version → archive → export.",
                    "App Store Connect credentials are NOT required for local-only beta.",
                    "Only ask about ASC credentials (ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY_PATH) after",
                    "the user confirms they want to upload to TestFlight.",
                    "On `testflight`, `changelog` sets What to Test. External groups need `distribute_external: true`, which submits the build for beta app review. Ask the user before setting it.",
                ]
            } else if goal == .release {
                lines += [
                    "",
                    "Versioning (Apple two-version model):",
                    "  CFBundleShortVersionString — MAJOR.MINOR.PATCH. Bump with `version` + bump: patch/minor/major.",
                    "  CFBundleVersion            — plain integer. Reset to 1 when marketing version is bumped.",
                    "",
                    "  For XcodeGen / spec-driven projects, use versioning.source: project_spec",
                    "  or the `target: source_of_truth` option on the version step to write to the spec file.",
                    "",
                    "App Review submission:",
                    "  Submit with `submit_for_review: true` on the `upload` step. It waits up to 30 minutes for App Store Connect to list the build and up to 30 more for Apple to process it, then submits that build, so give the CI job enough time.",
                    "  A `metadata` step with `push: true` and `submit_for_review: true` submits the build uploaded earlier in the same run, or the build already attached to the version when the run uploaded none. It is an error after several uploads.",
                    "  phased_release does not release the version. With metadata.automatic_release: false (the default) someone releases it by hand after approval, and the phased rollout starts then. Ask the user before setting automatic_release: true.",
                    "",
                    "Tag the released version inside the workflow — do NOT compute it with external shell/jq glue.",
                    "After the `version` step, later steps can reference `{{version}}` and `{{build_number}}` in their options (e.g. git tag_name: \"v{{version}}\").",
                    "Gate the `git` tag step with `when: \"{{version_changed}}\"` so build-only bumps don't re-tag the same version.",
                ]
            }
        }

        if goal == .beta || goal == .release {
            lines += [
                "",
                "Firebase App Distribution is available for pre-store tester distribution on both platforms.",
                "Use a `firebase-app-distribution` step with an explicit `app_id`, a signed `artifact_path` (IPA on iOS; APK or AAB on Android), and at least one `groups` alias or `testers` email.",
                "Never infer app_id from GoogleService-Info.plist or google-services.json; a stale file could silently target the wrong Firebase project.",
                "Prefer keyless Workload Identity Federation in GitHub Actions when available: pair `workload_identity_provider` with `service_account_email` (or GOOGLE_WORKLOAD_IDENTITY_PROVIDER + GOOGLE_SERVICE_ACCOUNT_EMAIL), add `permissions: { id-token: write }`, and grant roles/iam.workloadIdentityUser on the service account.",
                "Otherwise use `service_account_path`, FIREBASE_SERVICE_ACCOUNT_JSON, or GOOGLE_APPLICATION_CREDENTIALS. Never put inline credential JSON in Shipfile.yml.",
            ]
        }

        if !readiness.missingSecrets.isEmpty {
            lines += [
                "",
                "Required secrets (never ask the user for actual values — only ask if each is set):",
            ]
            for secret in readiness.missingSecrets {
                lines.append("  \(secret.envVar): \(secret.description)")
            }
        }
        lines += [
            "",
            "When config is incomplete, ask one focused question at a time, starting with the highest-impact missing value.",
            "Generated test steps enable `infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }` by default for transient test infrastructure failures.",
            "Preserve that default unless the user explicitly opts out or supplies a different retry policy.",
            "Use `retry_on_failure` only for iOS test re-runs of failing test cases; use `infrastructure_retry` for whole-invocation simulator, emulator, Flutter tool, or JS worker failures.",
            "Use `rerun_failed_tests: { enabled: true, max_attempts: 2 }` when the user wants one selective rerun pass plus structured flaky-test reporting. `max_attempts` includes the initial run; larger limits are honored and recovery stops retries early. It applies to SwiftPM, Flutter, React Native (Jest), Android JVM tests, and native iOS test workflows. Native iOS builds reusable products once, then runs every selected plan and destination with separate result bundles. Recovered failures pass and remain marked flaky.",
            "For Swift packages use a named workflow containing swift-test and optional swift-format/swiftlint/coverage steps; set test_workflow to make shipit test select it, or use shipit test --workflow <name>.",
            "For multiple compatible Xcode plans use test_plans; test builds once and reuses .xctestproducts. Clone failure falls back serially once per destination. Use serial: true to disable cloning or legacy_combined_test: true for the old invocation.",
            "Declare artifacts on any workflow step with name, paths, and retention_days. shipit ci export --provider github-actions needs an explicit runner and setup commands and emits always-upload steps. Other providers can implement CIProvider.",
            "To split native iOS testing across jobs, build once with `build_for_testing_only: true` (with `test_products_path`), upload the .xctestproducts bundle, and run each shard with `use_test_products` plus `only_testing`/`skip_testing`. On GitHub use the `actions/test` composite action, or `shipit ci report` (job summary, annotations, verdict) and `shipit ci issues` (one issue per consistently failing test, a rolling flaky issue) over `--report-path` output.",
            "Use continue_on_failure only for independent checks; the workflow still fails if any check fails. {{run_id}} provides a unique output directory per workflow run.",
            "Coverage reads Xcode, SwiftPM/LLVM JSON, JaCoCo/Kover JVM XML, and LCOV (Flutter or Jest: pass runner, since the file does not say which); use source_roots/exclude_previews/minimum_coverage for package gates. Kotlin Native/JS coverage is unavailable unless the toolchain provides a supported report.",
            "For Android instrumented tests, ask whether ShipIt should boot named local emulators (`devices.strategy: named_emulators`) or rely on CI-managed devices before generating the workflow.",
        ]

        lines += Self.testResultsGuidance
        lines.append("")

        lines += Self.customActionsGuidance(customActions)

        return lines.joined(separator: "\n")
    }

    /// The prompt for a Swift package: a test workflow, with none of the app identity, signing or store guidance
    /// an app release needs.
    private func buildSwiftPackagePrompt(
        package: SwiftPackageSummary, readiness: AIReadiness, hasSampleTestStep: Bool,
        customActions: [String: CustomActionConfig]
    ) -> String {
        var lines = [
            "You are helping a developer test a Swift package (a library) using ShipItSwifty.",
            "There is no app to sign or ship: no bundle ID, team, signing credentials, App Store Connect or Google Play setup is needed.",
            "",
            "Key commands:",
            "  shipit ai session --goal local                 # refresh this session state",
            "  shipit generate --goal local                   # generate Shipfile.yml with the `tests` workflow",
            "  shipit validate yml --output json              # check Shipfile structure and semantics",
            "  shipit plan tests --output json                # validate and preview, runs nothing",
            "  shipit runs list --output json                 # local run history",
            "  shipit test --output json                      # run the workflow named by test_workflow (`tests`)",
            "  shipit test --workflow <name> --output json    # run another test workflow",
        ]
        if package.isHostTestable {
            lines += [
                "  shipit swift-test --code-coverage --rerun-failed-tests  # run `swift test` directly, without a Shipfile",
                "  shipit coverage --input-format swift --report <report-dir>/coverage.json --source-root Sources/<Target>",
                "",
                "The package builds on this machine, so the `tests` workflow runs `swift-test` (`swift test` with Swift Testing events,",
                "per-attempt evidence and selective reruns of failed tests). Add `swift-format` for a formatting check, `swiftlint` for SwiftLint rules, and a `coverage`",
                "step with `minimum_coverage` for a gate.",
            ]
            if hasSampleTestStep {
                lines += [
                    "The workflow also runs the sample app's Xcode tests through a `test` step; resolve its scheme and test plan before running it.",
                    "That step needs a simulator; the package step does not.",
                ]
            }
        } else {
            lines += [
                "  shipit coverage --xcresult <result bundle>     # summarize coverage from the test run",
                "",
                "The package imports frameworks this machine cannot build (\(package.hostIncompatibleSources.prefix(3).joined(separator: ", "))),",
                "so `swift test` cannot run it. The `tests` workflow uses the `test` action instead, which runs `xcodebuild` from the",
                "package directory on an iOS simulator with the scheme Xcode generates for the package",
                "(`\(package.testScheme ?? "<scheme>")`; confirm with `xcodebuild -list` in the package directory).",
                "With no `destinations`, ShipIt picks the newest iPhone simulator. Do not add app.project or app.workspace: they would",
                "apply to the package test step too.",
            ]
        }
        lines.append("")
        if readiness.isReady {
            lines.append("Current status: READY — all required config values are present.")
        } else {
            lines.append("Current status: NOT READY — \(readiness.blockers.count) blocker(s) must be resolved.")
            lines.append("Blockers: \(readiness.blockers.joined(separator: "; "))")
        }
        lines += [
            "",
            "When config is incomplete, ask one focused question at a time, starting with the highest-impact missing value.",
            "Generated test steps enable `infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }` by default; preserve it unless the user opts out or supplies another policy.",
            "`rerun_failed_tests: { enabled: true, max_attempts: 2 }` reruns only the failed tests once and reports recoveries as flaky. `max_attempts` includes the initial run.",
            "Use continue_on_failure only for independent checks; the workflow still fails if any check fails. {{run_id}} provides a unique output directory per workflow run.",
            "Test evidence is staged under build/workflow-artifacts/<run-id>/ automatically. Declare `artifacts:` only for files outside it.",
            "shipit ci export --provider github-actions needs an explicit runner and setup commands and emits always-upload steps.",
        ]
        lines += Self.testResultsGuidance
        lines.append("")
        lines += Self.customActionsGuidance(customActions)
        return lines.joined(separator: "\n")
    }

    /// Custom composite actions are first-class. Always mention the feature; enumerate concrete ones when the
    /// resolved Shipfile defines any.
    private static func customActionsGuidance(_ customActions: [String: CustomActionConfig]) -> [String] {
        var lines = [
            "",
            "Custom actions:",
            "  Users can define reusable step sequences under `custom_actions:` in Shipfile.yml to avoid duplicating",
            "  step blocks across workflows (for example sharing `test → archive → export` between beta and ad-hoc).",
            "  Call them from workflow steps the same way as built-ins (`action: <name>` + optional `options:`).",
            "  Inside a composite's step options, reference declared parameters as `{{param.NAME}}` — this syntax",
            "  is chosen specifically to avoid collisions with Shipfile's `${ENV_VAR}` expansion, GitHub Actions",
            "  `${{ ... }}`, and CircleCI `<< ... >>` templating, so it is safe to use in any CI environment.",
            "",
            "Reserved workflow tokens (distinct from `{{param.NAME}}`):",
            "  In any top-level workflow step's options or `when`, `{{version}}` and `{{build_number}}` resolve from a",
            "  prior `version` step (or the current versioning source); `{{version_changed}}` is `true`/`false`.",
            "  Use these to tag the released version inside the workflow (git tag_name: \"v{{version}}\",",
            "  when: \"{{version_changed}}\") instead of capturing the version with external shell/jq glue.",
            "  A token with no value fails the step. Inside a custom action, pass it in as a parameter.",
            "  `git` commit takes the files `version` steps wrote, or `paths`. Push sends only tags this workflow created;",
            "  set `branch` on the push step when CI checks out a detached HEAD.",
        ]
        if !customActions.isEmpty {
            lines.append("  Defined in this project:")
            for (name, config) in customActions.sorted(by: { $0.key < $1.key }) {
                let params = (config.parameters ?? [:]).keys.sorted().joined(separator: ", ")
                let paramSuffix = params.isEmpty ? "" : "  (params: \(params))"
                let desc = config.description.map { " — \($0)" } ?? ""
                lines.append("    - \(name)\(paramSuffix)\(desc)")
            }
            lines.append(
                "  Prefer invoking an existing custom action over duplicating its step sequence in a new workflow."
            )
        }

        return lines
    }

    /// What an agent needs to read test results and evidence correctly, in place of scraping console output.
    static let testResultsGuidance: [String] = [
        "",
        "Test results and evidence (read these instead of scraping console output):",
        "  Every test run writes a typed report.json (schema version 2) beside per-attempt evidence under build/test-runs/<run>/attempt-N/: stdout.log, stderr.log, command.json (arguments with secrets redacted, exit_code, duration_seconds), results.json, and the runner's own results (.xcresult, events.jsonl, JUnit XML, Jest JSON). Workflows also stage evidence under build/workflow-artifacts/<run-id>/ with a manifest.",
        "  A result states who ran it, where, and on what framework as three separate things: `runner` (xcodebuild | gradle | swift-test | flutter-test | jest), `buildSystem` (native | kmp | flutter | react_native) and `destinations` (platform ios | android | macos | linux | jvm | js, kind simulator | emulator | device | host, the device name, and scope = the Gradle task or Xcode test plan). Each test refers to its destination by `destinationID` and carries `attempts` (executions, including a runner's own retries), `stackTrace` apart from `message`, and `metadata` (module, gradle_task, plan, configuration, language, device, flaky, first_failure). Never treat `kmp` or `flutter` as a platform: a KMP run spans ios, android and jvm destinations.",
        "  Read a failed run in this order: `summary` (`errored` above zero means something failed without a named failing test: a compile failure, a crash, no results, a Jest file that did not load, or failures the runner only counted. Check the logs and native results, and do not assume the tests passed), `persistentFailedTests` (message and stackTrace), `flakyTests` (passed only after a retry; `first_failure` says why it first failed), then `attempts` (reason: initial | failed_tests | infrastructure | serial_fallback; durationSeconds; metadata.overhead_seconds) to see where the time went. `buildSeconds` is the shared build that native iOS reuses for every plan and attempt.",
        "  A test that passed with attempts above 1 is flaky even though the run is green. Surface it; do not hide it. `summary.flaky` counts recoveries from any source: the workflow's reruns, or a retry plugin (Gradle test-retry) inside one run.",
        "  Exiting 0 with no results is a failure (Flutter, KMP, Android, Jest). Gradle reporting NO-SOURCE or SKIPPED for the test task is the one legitimate empty run.",
        "  Inspect saved artifacts without running tests: `shipit test-results --input <path> [--input-format xcresult|junit|swift|flutter|jest|shipit|manifest] [--runner gradle|swift-test|...] [--build-system kmp|native|flutter|react_native] [--export-directory <new directory>]`. JUnit XML needs --runner swift-test when it came from `swift test`, and --build-system kmp for Kotlin Multiplatform, because the file alone does not say. Coverage: `shipit coverage --input-format swift|lcov|jacoco|kover --report <path> [--runner flutter-test|jest] [--source-root <dir>] [--minimum-coverage <percent>]`.",
        "  Selective reruns depend on stable test identities, so do not rename or reformat IDs. A runner that cannot select a failed test reports that rerun as unsupported (Kotlin/Native targets in a KMP build).",
        "  Never edit report.json or saved evidence to change an outcome, and never mark a run green from the exit code alone when the report says otherwise.",
    ]

    // MARK: - Next question

    private func buildNextQuestion(
        goal: SuggestionGoal,
        missingValues: [SuggestedShipfile.MissingValue],
        ambiguities: [AmbiguityFlag],
        readiness: AIReadiness,
        platform: Platform
    ) -> String? {
        // Ambiguities first — must be resolved before config can be generated
        if let first = ambiguities.first {
            let opts = first.options.compactMap(\.stringValue).joined(separator: ", ")
            return "\(first.message) Options: \(opts)"
        }

        switch platform {
        case .android:
            // For Android, ask about Google Play credentials for beta/release
            if (goal == .beta || goal == .release) && !readiness.missingSecrets.isEmpty {
                return
                    "Do you have your Google Play service account JSON ready? You'll need: GOOGLE_PLAY_SERVICE_ACCOUNT_JSON, SHIPIT_ANDROID__KEYSTORE_PATH, SHIPIT_ANDROID__KEYSTORE_PASSWORD, SHIPIT_ANDROID__KEY_ALIAS, SHIPIT_ANDROID__KEY_PASSWORD."
            }
            // Check for remaining missing config values
            if let first = missingValues.first {
                let envSuffix = first.envVar.map { " (or set \($0))" } ?? ""
                return "What is the value for \(first.keyPath)? Reason: \(first.reason)\(envSuffix)"
            }
            if goal == .beta {
                return
                    "The Android beta workflow will build a release AAB and upload to the internal track on Google Play. Do you want to target a different track (alpha, beta, production)?"
            }

        case .ios:
            // For release, ASC secrets are a hard blocker — ask immediately.
            if goal == .release && !readiness.missingSecrets.isEmpty {
                return
                    "Do you have your App Store Connect API credentials ready? You'll need: ASC_KEY_ID, ASC_ISSUER_ID, and either ASC_PRIVATE_KEY or ASC_PRIVATE_KEY_PATH."
            }
            // For local goal, the test step requires destinations — ask about it first.
            if goal == .local,
                let testDestMissing = missingValues.first(where: { $0.keyPath.contains("destinations") })
            {
                _ = testDestMissing
                return """
                    This workflow includes a test step. Do you want to run tests? \
                    If yes, I can discover available simulators and devices for your scheme using \
                    `xcodebuild -showdestinations`. Would you like me to list them so you can choose \
                    which ones to run tests on? (simulators, physical devices, or a mix)
                    """
            }
            // Unresolved required config values (skip the test destinations one — already asked above)
            if let first = missingValues.first(where: { !$0.keyPath.contains("destinations") }) {
                let envSuffix = first.envVar.map { " (or set \($0))" } ?? ""
                return "What is the value for \(first.keyPath)? Reason: \(first.reason)\(envSuffix)"
            }
            // Beta: once config is complete, ask about TestFlight upload intent
            if goal == .beta {
                return
                    "The beta workflow will build and export the .ipa locally. Do you also want to upload to TestFlight? If yes, I'll add the App Store Connect credentials and a testflight step."
            }
        }

        return nil
    }
}
