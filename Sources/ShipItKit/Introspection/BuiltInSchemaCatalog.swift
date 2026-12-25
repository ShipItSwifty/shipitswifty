import FlutterKit
import Foundation
import GradleKit
import MobileCore
import XcodeBuildKit

public enum BuiltInSchemaCatalog {
    public static func shipfileFields() -> [SchemaField] {
        [
            .string(
                "platform",
                description:
                    "Target platform for this Shipfile. CLI --platform and SHIPIT_PLATFORM override this value.",
                allowedValues: ["ios", "android"],
                example: .string("ios"),
                envVar: "SHIPIT_PLATFORM"
            ),
            .object(
                "app",
                description: "Core app identity and Xcode container settings.",
                properties: [
                    .string(
                        "workspace", description: "Path to the Xcode workspace.",
                        example: .string("MyApp.xcworkspace"), envVar: "SHIPIT_APP__WORKSPACE"),
                    .string(
                        "project", description: "Path to the Xcode project when no workspace is used.",
                        example: .string("MyApp.xcodeproj"), envVar: "SHIPIT_APP__PROJECT"),
                    .string(
                        "scheme",
                        description: "Xcode scheme used for build, test, archive, and release automation.",
                        example: .string("MyApp"), envVar: "SHIPIT_APP__SCHEME"),
                    .string(
                        "bundle_id",
                        description:
                            "App bundle identifier. Optional when ShipIt can infer it from build settings.",
                        example: .string("com.example.myapp"), envVar: "SHIPIT_APP__BUNDLE_ID"),
                    .string(
                        "team_id",
                        description:
                            "Apple Developer Team ID. Optional when ShipIt can infer it from build settings.",
                        example: .string("ABCDE12345"), envVar: "SHIPIT_APP__TEAM_ID"),
                ]
            ),
            .object(
                "app_store_connect",
                description: "App Store Connect API credentials for ASC-backed actions.",
                properties: [
                    .string(
                        "key_id", description: "App Store Connect API key identifier.",
                        example: .string("ABC123XYZ9"), envVar: "ASC_KEY_ID", isSecret: true),
                    .string(
                        "issuer_id", description: "App Store Connect issuer identifier.",
                        example: .string("00000000-1111-2222-3333-444444444444"), envVar: "ASC_ISSUER_ID",
                        isSecret: true),
                    .string(
                        "key_path", description: "Path to the local .p8 key file.",
                        example: .string("./.secrets/AuthKey_ABC123XYZ9.p8"), envVar: "ASC_PRIVATE_KEY_PATH",
                        notes: ["Provide exactly one private key source."]),
                    .string(
                        "private_key", description: "Raw App Store Connect .p8 key contents.",
                        envVar: "ASC_PRIVATE_KEY", isSecret: true,
                        notes: [
                            "Prefer environment variables for CI secrets.",
                            "Provide exactly one private key source.",
                        ]),
                ]
            ),
            .object(
                "code_signing",
                description: "Code signing strategy and certificate storage configuration.",
                properties: [
                    .string(
                        "type", description: "Signing mode.", defaultValue: .string("vault"),
                        allowedValues: ["automatic", "vault", "manual"], example: .string("automatic")),
                    .string(
                        "storage", description: "Certificate storage backend for vault mode.",
                        defaultValue: .string("git"), allowedValues: ["git", "s3", "gcs"],
                        example: .string("git")),
                    .string(
                        "git_url", description: "Git repository URL used for certificate storage.",
                        example: .string("git@github.com:yourteam/certs.git"),
                        envVar: "SHIPIT_CODE_SIGNING__GIT_URL"),
                    .string(
                        "app_identifier", description: "Bundle identifier used when matching signing assets.",
                        example: .string("com.example.myapp")),
                    .string(
                        "profile_type", description: "Provisioning profile type.",
                        allowedValues: ["appstore", "adhoc", "development", "enterprise"],
                        example: .string("appstore")),
                    .string(
                        "p12_path",
                        description: "Path to a local .p12 certificate for manual signing. Preferred over p12_base64 when the file exists.",
                        example: .string("./.secrets/distribution.p12"), envVar: "SHIPIT_CODE_SIGNING__P12_PATH"),
                    .string(
                        "p12_base64",
                        description: "Base64-encoded .p12 certificate for CI/manual signing. Used when p12_path is absent or missing.",
                        envVar: "P12_BASE64", isSecret: true),
                    .string(
                        "p12_password", description: "Password for the .p12 certificate.",
                        envVar: "P12_PASSWORD", isSecret: true),
                    .string(
                        "provisioning_profile_path",
                        description:
                            "Path to a local .mobileprovision file for manual signing. Preferred over provisioning_profile_base64 when the file exists.",
                        example: .string("./.secrets/AppStore.mobileprovision"),
                        envVar: "SHIPIT_CODE_SIGNING__PROVISIONING_PROFILE_PATH"),
                    .string(
                        "provisioning_profile_base64",
                        description:
                            "Base64-encoded .mobileprovision content for CI/manual signing. Used when provisioning_profile_path is absent or missing.",
                        envVar: "PROVISIONING_PROFILE_BASE64", isSecret: true),
                ]
            ),
            .object(
                "build",
                description: "Shared xcodebuild settings.",
                properties: [
                    .string(
                        "configuration", description: "Build configuration name.",
                        defaultValue: .string("Release"), example: .string("Release"),
                        envVar: "SHIPIT_BUILD__CONFIGURATION"),
                    .string(
                        "derived_data_path", description: "DerivedData directory override.",
                        example: .string("./DerivedData"), envVar: "SHIPIT_BUILD__DERIVED_DATA_PATH"),
                    .object(
                        "xcargs",
                        description: "Additional xcodebuild settings written as key/value pairs.",
                        example: .object(["SWIFT_TREAT_WARNINGS_AS_ERRORS": .string("YES")]),
                        allowsAdditionalProperties: true,
                        additionalProperties: .string(
                            "<build-setting>", description: "String build setting value.")
                    ),
                ]
            ),
            .object(
                "archive",
                description: "Archive output settings.",
                properties: [
                    .string(
                        "export_method", description: "Distribution method used for archive/export operations.",
                        defaultValue: .string("app-store"),
                        allowedValues: ["app-store", "ad-hoc", "development", "enterprise"],
                        example: .string("app-store"), envVar: "SHIPIT_ARCHIVE__EXPORT_METHOD"),
                    .boolean(
                        "include_symbols", description: "Include dSYMs when archiving.",
                        defaultValue: .bool(true), example: .bool(true)),
                    .boolean(
                        "include_bitcode", description: "Include bitcode in export options when supported.",
                        example: .bool(false)),
                    .string(
                        "output_path",
                        description:
                            "Output path. iOS: the .xcarchive. Android: a deterministic copy destination for the produced .aab.",
                        example: .string("./build/MyApp.xcarchive"), envVar: "SHIPIT_ARCHIVE__OUTPUT_PATH"),
                ]
            ),
            .object(
                "export",
                description: "IPA export configuration.",
                properties: [
                    .string(
                        "archive_path", description: "Path to the input .xcarchive.",
                        example: .string("./build/MyApp.xcarchive")),
                    .string(
                        "output_directory", description: "Directory where the exported IPA will be written.",
                        example: .string("./build/export")),
                ]
            ),
            .object(
                "testflight",
                description: "Default TestFlight distribution settings.",
                properties: [
                    .boolean(
                        "skip_waiting_for_build_processing",
                        description: "Skip waiting for Apple's processing state. Cannot be combined with groups.",
                        defaultValue: .bool(false),
                        example: .bool(false)),
                    .boolean(
                        "distribute_external",
                        description:
                            "Submit the build for beta app review and distribute it to external testers. Needs an external group in groups, and an external group needs this.",
                        defaultValue: .bool(false), example: .bool(true)),
                    .array(
                        "groups", description: "Default beta group names.", defaultValue: .array([]),
                        example: .array([.string("Internal QA")]),
                        items: .string("group", description: "Beta group name.")),
                    .string(
                        "changelog",
                        description:
                            "What testers read as \"What to Test\", set in the app's primary language. At most 4000 characters. A ${VAR} that is not set stops the step before the upload.",
                        example: .string("Bug fixes and improvements")),
                ]
            ),
            .object(
                "screenshots",
                description: "Screenshot capture defaults.",
                properties: [
                    .array(
                        "devices", description: "Simulator device names to capture screenshots on.",
                        defaultValue: .array([]), example: .array([.string("iPhone 16")]),
                        items: .string("device", description: "Simulator device name.")),
                    .array(
                        "locales", description: "Locale identifiers to capture.",
                        defaultValue: .array([.string("en-US")]),
                        example: .array([.string("en-US"), .string("ja")]),
                        items: .string("locale", description: "Locale identifier.")),
                    .string(
                        "scheme", description: "UI test scheme used for screenshots.",
                        example: .string("MyAppScreenshots")),
                    .string(
                        "output_directory", description: "Directory where screenshots are written.",
                        defaultValue: .string("./screenshots"), example: .string("./screenshots")),
                ]
            ),
            .object(
                "metadata",
                description: "Metadata sync and App Store review defaults.",
                properties: [
                    .string(
                        "directory", description: "Directory containing metadata files.",
                        defaultValue: .string("./metadata"), example: .string("./metadata")),
                    .boolean(
                        "submit_for_review",
                        description:
                            "Submit the build for review after `upload`, once Apple has processed it. A `metadata` push submits only when its own step sets submit_for_review.",
                        defaultValue: .bool(false), example: .bool(false)),
                    .boolean(
                        "automatic_release",
                        description:
                            "Release automatically after approval. When false, someone releases the version by hand, also with phased_release.",
                        defaultValue: .bool(false), example: .bool(false)),
                    .boolean(
                        "phased_release", description: "Roll the version out in phases once it is released. Does not release it.",
                        defaultValue: .bool(false), example: .bool(true)),
                ]
            ),
            .object(
                "versioning",
                description:
                    "Version bump defaults. ShipItSwifty follows Apple's two-version model: CFBundleShortVersionString is the user-facing MAJOR.MINOR.PATCH marketing version; CFBundleVersion is the plain-integer internal build counter incremented on every beta run.",
                properties: [
                    .string(
                        "strategy",
                        description:
                            "How CFBundleVersion is incremented. `sequential` adds 1 each run (guarantees a plain integer, required by Apple). `timestamp` uses YYYYMMDDHHmm format.",
                        defaultValue: .string("sequential"),
                        allowedValues: ["sequential", "timestamp", "commitCount"],
                        example: .string("sequential")),
                    .string(
                        "source",
                        description:
                            "Where CFBundleVersion and CFBundleShortVersionString are read and written. `xcodeproj` reads/writes Xcode build settings directly in the .xcodeproj file. `project_spec` reads/writes a project spec YAML file (e.g. XcodeGen project.yml). `xcconfig` reads/writes named keys directly in an .xcconfig file (set spec_path to the file and marketing_key/build_key to the variable names) — use this when the version lives in an .xcconfig referenced via $(VAR) from the project. `asc` sets the build number to the highest build uploaded to App Store Connect plus one (iOS only; needs credentials and app.bundle_id) and writes it to the project: the file in spec_path, else the .xcodeproj (pubspec.yaml for Flutter). `kmp` reads/writes versionName/versionCode in gradle.properties. `gradle` reads/writes versionName/versionCode directly in build.gradle.kts or build.gradle. `pubspec` reads/writes the `version: X.Y.Z+B` key in pubspec.yaml — the default (and correct) source for Flutter projects, since `flutter build` stamps the native projects from it.",
                        defaultValue: .string("xcodeproj"),
                        allowedValues: ["xcodeproj", "project_spec", "xcconfig", "asc", "kmp", "gradle", "pubspec"],
                        example: .string("xcodeproj")),
                    .string(
                        "spec_path",
                        description:
                            "Path to the version source file. Required when source is `project_spec` (e.g. project.yml) or `xcconfig` (e.g. Config/Version.xcconfig). For project_spec, falls back to project_generation.spec_path if not set. For pubspec, defaults to pubspec.yaml at the project root.",
                        example: .string("./project.yml")),
                    .string(
                        "build_key", description: "Key for the build number in the project spec (YAML) or xcconfig file.",
                        defaultValue: .string("CURRENT_PROJECT_VERSION"),
                        example: .string("CURRENT_PROJECT_VERSION")),
                    .string(
                        "marketing_key", description: "Key for the marketing version in the project spec (YAML) or xcconfig file.",
                        defaultValue: .string("MARKETING_VERSION"), example: .string("MARKETING_VERSION")),
                ]
            ),
            .object(
                "project_generation",
                description:
                    "Project generation configuration for spec-driven projects (e.g. XcodeGen, Tuist). When configured, ShipIt auto-generates the Xcode project before any action that requires it.",
                properties: [
                    .string(
                        "tool", description: "Project generation tool name.",
                        allowedValues: ["xcodegen", "tuist"], example: .string("xcodegen")),
                    .string(
                        "command",
                        description:
                            "Shell command to run for project generation. Defaults to 'xcodegen generate' when tool is xcodegen.",
                        example: .string("xcodegen generate")),
                    .string(
                        "spec_path", description: "Path to the project spec file.",
                        example: .string("./project.yml")),
                    .string(
                        "output_project", description: "Path to the generated Xcode project.",
                        example: .string("./MyApp.xcodeproj")),
                    .boolean(
                        "auto_generate",
                        description: "Automatically generate the project when the output is missing.",
                        defaultValue: .bool(true), example: .bool(true)),
                ]
            ),
            .object(
                "notifications",
                description: "Notification defaults.",
                properties: [
                    .object(
                        "slack",
                        description: "Slack notification defaults.",
                        properties: [
                            .string(
                                "webhook_url", description: "Incoming Slack webhook URL.",
                                example: .string("${SLACK_WEBHOOK_URL}"), envVar: "SLACK_WEBHOOK_URL",
                                isSecret: true),
                            .string(
                                "channel", description: "Default Slack channel.", example: .string("#releases")),
                            .boolean(
                                "on_success", description: "Send Slack notifications on success.",
                                example: .bool(true)),
                            .boolean(
                                "on_failure", description: "Send Slack notifications on failure.",
                                example: .bool(true)),
                        ]
                    )
                ]
            ),
            .object(
                "ios",
                description:
                    "iOS-specific overrides merged on top of shared config when platform resolves to .ios. Useful in monorepo projects containing both iOS and Android targets.",
                properties: [
                    .string(
                        "build_system",
                        description:
                            "Build system that produces the iOS artifact. Defaults to 'native' for pure Swift/Xcode projects. Set to 'flutter', 'react_native', or 'kmp' when the iOS app is wrapped by a cross-platform tool.",
                        allowedValues: ["native", "flutter", "react_native", "kmp"],
                        example: .string("native"), envVar: "SHIPIT_IOS__BUILD_SYSTEM"),
                    .string(
                        "kmp_shared_module",
                        description: "KMP Gradle module containing shared iOS framework tasks.",
                        example: .string("shared"), envVar: "SHIPIT_IOS__KMP_SHARED_MODULE"),
                    .string(
                        "kmp_build_target",
                        description: "KMP iOS target used before local xcodebuild build runs.",
                        example: .string("IosSimulatorArm64"), envVar: "SHIPIT_IOS__KMP_BUILD_TARGET"),
                    .string(
                        "kmp_archive_target",
                        description: "KMP iOS target used before xcodebuild archive runs.",
                        example: .string("IosArm64"), envVar: "SHIPIT_IOS__KMP_ARCHIVE_TARGET"),
                    .string(
                        "kmp_test_task",
                        description: "KMP Gradle task used for iOS-side Kotlin tests.",
                        example: .string("iosSimulatorArm64Test"), envVar: "SHIPIT_IOS__KMP_TEST_TASK"),
                    .string(
                        "scheme", description: "iOS-specific Xcode scheme override.", example: .string("MyApp")),
                    .string(
                        "workspace", description: "iOS-specific Xcode workspace override.",
                        example: .string("MyApp.xcworkspace")),
                    .string(
                        "project", description: "iOS-specific Xcode project override.",
                        example: .string("MyApp.xcodeproj")),
                ]
            ),
            .object(
                "android",
                description:
                    "Android-specific configuration merged on top of shared config when platform resolves to .android.",
                notes: ["Set platform to android via --platform android or SHIPIT_PLATFORM=android."],
                properties: [
                    .object(
                        "cli",
                        description: "Opt-in integration with Google's preview AndroidCLI. Gradle remains the build engine.",
                        properties: [
                            SchemaField(
                                name: "enabled", type: .boolean,
                                description: "Enable AndroidCLI-backed actions and automatic integrations.",
                                defaultValue: .bool(false), envVar: "SHIPIT_ANDROID__CLI__ENABLED"),
                            .string(
                                "executable_path", description: "AndroidCLI executable name or path.",
                                defaultValue: .string("android"), example: .string("android"),
                                envVar: "SHIPIT_ANDROID__CLI__EXECUTABLE_PATH"),
                            .string(
                                "sdk_path", description: "Android SDK path forwarded as AndroidCLI --sdk.",
                                example: .string("/opt/android-sdk"), envVar: "SHIPIT_ANDROID__CLI__SDK_PATH"),
                        ]),
                    .string(
                        "build_system",
                        description:
                            "Build system that produces the Android artifact. Defaults to 'native' for pure Gradle projects. Set to 'flutter', 'react_native', or 'kmp' when the Android app is produced by a cross-platform tool.",
                        allowedValues: ["native", "flutter", "react_native", "kmp"],
                        example: .string("native"), envVar: "SHIPIT_ANDROID__BUILD_SYSTEM"),
                    .string(
                        "module", description: "Gradle module name (e.g. app). Defaults to 'app'.",
                        example: .string("app"), envVar: "SHIPIT_ANDROID__MODULE"),
                    .string(
                        "scope",
                        description:
                            "Default Android Gradle task scope: 'module' qualifies tasks with the module, 'root' runs the task from the Gradle root.",
                        allowedValues: ["module", "root"],
                        example: .string("module")),
                    .string(
                        "test_kind",
                        description:
                            "Default test kind: 'unit' for JVM tests (no device), 'instrumented' for on-device tests, 'e2e' for end-to-end.",
                        allowedValues: ["unit", "instrumented", "e2e"],
                        example: .string("unit")),
                    .object(
                        "test_devices",
                        description: "Default device configuration for Android instrumented tests.",
                        properties: [
                            .string(
                                "strategy", description: "Device provisioning strategy.",
                                allowedValues: ["none", "connected", "named_emulators", "managed"], example: .string("named_emulators")),
                            .array(
                                "emulators", description: "AVD names to boot (named_emulators strategy).",
                                example: .array([.string("Pixel_9_API_35")]),
                                items: .string("avd", description: "Android emulator AVD name.")),
                            .string(
                                "group", description: "Gradle managed device group name (managed strategy).",
                                example: .string("phoneAndTablet")),
                            .boolean(
                                "prompt_locally",
                                description:
                                    "Allow interactive emulator selection when not in CI when no AVDs are configured or the configured AVDs are unavailable locally.",
                                example: .bool(true)),
                        ]),
                    .string(
                        "build_variant",
                        description: "Gradle build variant (e.g. release, debug). Defaults to 'release'.",
                        example: .string("release"), envVar: "SHIPIT_ANDROID__BUILD_VARIANT"),
                    .string(
                        "build_type", description: "Output artifact type: aab or apk. Defaults to 'aab'.",
                        allowedValues: ["aab", "apk"], example: .string("aab"),
                        envVar: "SHIPIT_ANDROID__BUILD_TYPE"),
                    .string(
                        "package_name", description: "Android application package name.",
                        example: .string("com.example.myapp"), envVar: "SHIPIT_ANDROID__PACKAGE_NAME"),
                    .string(
                        "gradlew_path",
                        description: "Path to the gradlew wrapper script. Auto-detected if omitted.",
                        example: .string("./gradlew"), envVar: "SHIPIT_ANDROID__GRADLEW_PATH"),
                    .string(
                        "gradle_project_dir",
                        description: "Directory containing the Gradle root project. Defaults to the Shipfile directory.",
                        example: .string("."), envVar: "SHIPIT_ANDROID__GRADLE_PROJECT_DIR"),
                    .string(
                        "keystore_path", description: "Path to the Android keystore (.jks/.keystore) file.",
                        example: .string("./android-keystore.jks")),
                    .string(
                        "keystore_alias", description: "Signing key alias within the keystore.",
                        example: .string("upload"), envVar: "SHIPIT_ANDROID__KEY_ALIAS"),
                    .number(
                        "rollout_fraction",
                        description:
                            "Staged rollout fraction, strictly between 0 and 1 (Play rejects 0 and 1). Omit for full rollout.",
                        example: .double(0.1)),
                    .string(
                        "flavor",
                        description:
                            "Product flavor name (e.g. free, paid). Combined with build_variant for task names.",
                        example: .string("free")),
                    .array(
                        "gradle_flags",
                        description: "Additional Gradle flags passed to every gradlew invocation.",
                        example: .array([.string("--no-daemon")]),
                        items: .string("flag", description: "Gradle flag.")),
                    .object(
                        "gradle_properties",
                        description: "Extra -P key=value properties passed to every gradlew invocation.",
                        example: .object(["reactNativeArchitectures": .string("arm64-v8a")]),
                        allowsAdditionalProperties: true,
                        additionalProperties: .string("property", description: "Gradle property value.")
                    ),
                ]
            ),
            .string("test_workflow", description: "Workflow selected by unqualified shipit test"),
            .object(
                "workflows",
                description:
                    "Named workflows executed with `shipit run <workflow>`. A step's string options and its `when` may use reserved tokens: `{{version}}` and `{{build_number}}` resolve from a prior `version` step (or the current versioning source), and `{{version_changed}}` is `true`/`false`. A step may also carry `when: \"<expr>\"`; after token substitution the step runs only when the result is truthy (`true`/`1`/`yes`), otherwise it is skipped. Use these to tag a release inside the workflow (git `tag_name: \"v{{version}}\"`, `when: \"{{version_changed}}\"`) instead of external shell/jq glue. These are distinct from composite `{{param.NAME}}` references and resolved for top-level steps only.",
                notes: [
                    "Workflow names are dynamic keys.",
                    "Each workflow is an ordered list of action steps, or an object with workflow-level overrides and a `steps` array.",
                    "Reserved step tokens: {{version}}, {{build_number}}, {{version_changed}}, {{run_id}}, and the test-run tokens {{coverage_path}}, {{test_result_bundle}}, {{test_output_directory}}, {{test_report_path}}. Optional step `when:` gates execution on a truthy token.",
                    "Step shape: `{ action, options?, when?, artifacts? }`. `artifacts` is a list of `{ name, paths, retention_days }` collected after the step succeeds or fails (`name`: letters, digits, `_` or `-`; `retention_days`: 1...90).",
                    "`{{run_id}}` identifies the workflow run; use it to scope output and artifact paths so concurrent runs do not collide. Test evidence is staged under build/workflow-artifacts/<run-id>/ automatically, so declare `artifacts` only for extra files.",
                    "`continue_on_failure: true` is a workflow-level override (object format only, not per step): later steps still run after a failure and the workflow still fails. Use it only for independent checks.",
                ],
                allowsAdditionalProperties: true,
                additionalProperties: .any(
                    "<workflow>",
                    description:
                        "Workflow definition. Can be a plain array of steps (legacy) or an object with workflow-level overrides and a required `steps` array.",
                    notes: [
                        "Legacy format: a plain array of step objects [{action, options?}, ...].",
                        "New format: an object with a required `steps` array plus optional overrides and continue_on_failure.",
                        "Each step is `{ action, options?, when?, artifacts? }` (see the `workflows` notes for tokens and artifact rules).",
                        "Android overrides: `build_variant`, `flavor`.",
                        "iOS overrides: `app` (scheme, bundle_id, team_id, workspace, project), `build` (configuration, derived_data_path, xcargs), `archive` (export_method, output_path, include_symbols), `export` (archive_path, output_directory), and `code_signing`.",
                        "Overrides apply only while that workflow runs, so a staging workflow can coexist with production in one Shipfile without changing the top-level production defaults.",
                    ]
                )
            ),
            .object(
                "custom_actions",
                description:
                    "User-defined composite actions — reusable, parameterized sequences of built-in actions (or other custom actions). Invoked from workflow steps by name, just like built-in actions. Use `{{param.NAME}}` inside step options to reference declared parameters.",
                notes: [
                    "Custom-action names must not collide with built-in action names.",
                    "Parameter references use `{{param.NAME}}` — chosen to avoid collisions with Shipfile `${ENV_VAR}` expansion, GitHub Actions `${{ ... }}`, and CircleCI `<< ... >>` templating.",
                    "Composite references between custom actions are allowed but must be acyclic.",
                ],
                allowsAdditionalProperties: true,
                additionalProperties: customActionField()
            ),
        ]
    }

    private static func customActionField() -> SchemaField {
        .object(
            "<custom_action>",
            description: "A reusable composite action definition.",
            properties: [
                .string("description", description: "Human-readable description of the composite."),
                .object(
                    "parameters",
                    description:
                        "Declared call-site parameters referenced by `{{param.NAME}}` inside step options.",
                    allowsAdditionalProperties: true,
                    additionalProperties: .object(
                        "<parameter>",
                        description: "A single parameter declaration.",
                        properties: [
                            .string(
                                "type", description: "Value kind.", defaultValue: .string("string"),
                                allowedValues: ["string", "bool", "int", "number", "array", "object", "any"],
                                example: .string("string")),
                            .boolean(
                                "required",
                                description:
                                    "Whether the parameter must be supplied at the call site. Defaults to true when no default is set."
                            ),
                            .any(
                                "default", description: "Fallback value when the call site omits the parameter."),
                            .string("description", description: "Human-readable description of the parameter."),
                        ]
                    )
                ),
                .array(
                    "steps",
                    required: true,
                    description: "Ordered action steps the composite expands to.",
                    items: workflowStepField()
                ),
            ]
        )
    }

    public static func shipfileSections() -> [SchemaSection] {
        shipfileFields().map {
            SchemaSection(name: $0.name, description: $0.description, fields: $0.propertyValues)
        }
    }

    public static func actionSchemas() -> [ActionSchema] {
        var schemas: [ActionSchema] = [
            actionSchema(
                name: SwiftTestAction.name, description: SwiftTestAction.description, options: swiftTestOptions(),
                example: .object(["package_path": .string(".")])),
            actionSchema(
                name: SwiftFormatAction.name, description: SwiftFormatAction.description, options: swiftFormatOptions(),
                example: .object(["paths": .array([.string("Sources")])])),
            actionSchema(
                name: SwiftLintAction.name, description: SwiftLintAction.description, options: swiftLintOptions(),
                example: .object(["paths": .array([.string("AppUITests")]), "only_paths": .bool(true)])),
            actionSchema(
                name: BuildAction.name, description: BuildAction.description, options: buildOptions(),
                example: buildExample()),
            actionSchema(
                name: TestAction.name, description: TestAction.description, options: testOptions(),
                example: testExample()),
            actionSchema(
                name: CoverageAction.name, description: CoverageAction.description,
                options: coverageOptions(), example: coverageExample()),
            actionSchema(
                name: TestResultsAction.name, description: TestResultsAction.description,
                options: testResultsOptions(), example: testResultsExample()),
            actionSchema(
                name: ArchiveAction.name, description: ArchiveAction.description, options: archiveOptions(),
                example: archiveExample()),
            actionSchema(
                name: LintAction.name, description: LintAction.description, options: lintOptions(),
                example: lintExample()),
            actionSchema(
                name: PlayStoreAction.name, description: PlayStoreAction.description,
                options: playStoreOptions(), example: playStoreExample()),
            actionSchema(
                name: FirebaseAppDistributionAction.name,
                description: FirebaseAppDistributionAction.description,
                options: firebaseAppDistributionOptions(),
                example: firebaseAppDistributionExample()),
            actionSchema(
                name: ValidateBundleAction.name, description: ValidateBundleAction.description,
                options: validateBundleOptions(), example: validateBundleExample()),
            actionSchema(
                name: NotifyAction.name, description: NotifyAction.description, options: notifyOptions(),
                example: notifyExample()),
            actionSchema(
                name: GitAction.name, description: GitAction.description, options: gitOptions(),
                example: gitExample()),
            actionSchema(
                name: VersionAction.name, description: VersionAction.description, options: versionOptions(),
                example: versionExample()),
        ]
        schemas.append(contentsOf: androidCLIActionSchemas())
        #if os(macOS)
        schemas.append(contentsOf: [
            actionSchema(
                name: ExportAction.name, description: ExportAction.description, options: exportOptions(),
                example: exportExample()),
            actionSchema(
                name: SignAction.name, description: SignAction.description, options: signOptions(),
                example: signExample()),
            actionSchema(
                name: UploadAction.name, description: UploadAction.description, options: uploadOptions(),
                example: uploadExample()),
            actionSchema(
                name: TestFlightAction.name, description: TestFlightAction.description,
                options: testFlightOptions(), example: testFlightExample()),
            actionSchema(
                name: SnapshotAction.name, description: SnapshotAction.description,
                options: snapshotOptions(), example: snapshotExample()),
            actionSchema(
                name: FrameAction.name, description: FrameAction.description, options: frameOptions(),
                example: frameExample()),
            actionSchema(
                name: MetadataAction.name, description: MetadataAction.description,
                options: metadataOptions(), example: metadataExample()),
            actionSchema(
                name: PrecheckAction.name, description: PrecheckAction.description,
                options: precheckOptions(), example: precheckExample()),
            actionSchema(
                name: ValidateArchiveAction.name, description: ValidateArchiveAction.description,
                options: validateArchiveOptions(), example: validateArchiveExample()),
            actionSchema(
                name: ProvisionAction.name, description: ProvisionAction.description,
                options: provisionOptions(), example: provisionExample()),
            actionSchema(
                name: DsymAction.name, description: DsymAction.description, options: dsymOptions(),
                example: dsymExample()),
            actionSchema(
                name: GenerateProjectAction.name, description: GenerateProjectAction.description,
                options: generateProjectOptions(), example: generateProjectExample()),
        ])
        #endif
        return schemas.sorted { $0.name < $1.name }
    }

    /// Returns schemas for every built-in action name, including actions that are
    /// unavailable on the current host OS.
    public static func validationActionSchemas() -> [ActionSchema] {
        allValidationActionSchemas().sorted { $0.name < $1.name }
    }

    /// Returns the option schema fields for a named built-in action.
    ///
    /// - Parameter actionName: The registered action name (e.g. `"archive"`, `"build"`).
    /// - Returns: The action's declared option fields, or an empty array if the name is unknown.
    public static func optionSchema(for actionName: String) -> [SchemaField] {
        actionSchemas().first(where: { $0.name == actionName })?.options ?? []
    }

    public static func validationOptionSchema(for actionName: String) -> [SchemaField] {
        validationActionSchemas().first(where: { $0.name == actionName })?.options ?? []
    }

    private static func allValidationActionSchemas() -> [ActionSchema] {
        var schemas = [
            actionSchema(
                name: SwiftTestAction.name, description: SwiftTestAction.description, options: swiftTestOptions(),
                example: .object(["package_path": .string(".")])),
            actionSchema(
                name: SwiftFormatAction.name, description: SwiftFormatAction.description, options: swiftFormatOptions(),
                example: .object(["paths": .array([.string("Sources")])])),
            actionSchema(
                name: SwiftLintAction.name, description: SwiftLintAction.description, options: swiftLintOptions(),
                example: .object(["paths": .array([.string("AppUITests")]), "only_paths": .bool(true)])),
            actionSchema(name: "archive", description: ArchiveAction.description, options: archiveOptions(), example: archiveExample()),
            actionSchema(name: "build", description: BuildAction.description, options: buildOptions(), example: buildExample()),
            actionSchema(name: "coverage", description: CoverageAction.description, options: coverageOptions(), example: coverageExample()),
            actionSchema(
                name: "test-results", description: TestResultsAction.description, options: testResultsOptions(),
                example: testResultsExample()),
            actionSchema(
                name: "dsym", description: "Download or upload dSYM symbol files.", options: dsymOptions(),
                example: dsymExample()),
            actionSchema(
                name: "export", description: "Export an IPA from an xcarchive.", options: exportOptions(),
                example: exportExample()),
            actionSchema(
                name: "firebase-app-distribution", description: FirebaseAppDistributionAction.description,
                options: firebaseAppDistributionOptions(), example: firebaseAppDistributionExample()),
            actionSchema(
                name: "frame", description: "Frame screenshots with device bezels.", options: frameOptions(),
                example: frameExample()),
            actionSchema(
                name: "generate_project", description: "Generate an Xcode project from a project spec.", options: generateProjectOptions(),
                example: generateProjectExample()),
            actionSchema(name: "git", description: GitAction.description, options: gitOptions(), example: gitExample()),
            actionSchema(name: "lint", description: LintAction.description, options: lintOptions(), example: lintExample()),
            actionSchema(name: "metadata", description: "Sync App Store metadata.", options: metadataOptions(), example: metadataExample()),
            actionSchema(name: "notify", description: NotifyAction.description, options: notifyOptions(), example: notifyExample()),
            actionSchema(
                name: "play-store", description: PlayStoreAction.description, options: playStoreOptions(),
                example: playStoreExample()),
            actionSchema(
                name: "precheck", description: "Validate App Store metadata before submission.",
                options: precheckOptions(), example: precheckExample()),
            actionSchema(
                name: "provision", description: "Manage Apple provisioning assets.", options: provisionOptions(),
                example: provisionExample()),
            actionSchema(name: "sign", description: "Manage iOS code signing assets.", options: signOptions(), example: signExample()),
            actionSchema(
                name: "snapshot", description: "Capture localized app screenshots.", options: snapshotOptions(),
                example: snapshotExample()),
            actionSchema(name: "test", description: TestAction.description, options: testOptions(), example: testExample()),
            actionSchema(
                name: "testflight", description: "Upload and distribute a build through TestFlight.",
                options: testFlightOptions(), example: testFlightExample()),
            actionSchema(
                name: "upload", description: "Upload an IPA to App Store Connect.", options: uploadOptions(),
                example: uploadExample()),
            actionSchema(
                name: "validate_archive", description: "Validate an xcarchive or IPA for App Store upload readiness.",
                options: validateArchiveOptions(), example: validateArchiveExample()),
            actionSchema(
                name: "validate_bundle", description: ValidateBundleAction.description, options: validateBundleOptions(),
                example: validateBundleExample()),
            actionSchema(
                name: "version", description: "Bump iOS app version values.", options: versionOptions(),
                example: versionExample()),
        ]
        schemas.append(contentsOf: androidCLIActionSchemas())
        return schemas
    }

    private static func androidCLIActionSchemas() -> [ActionSchema] {
        let operations: [(String, String, [String])] = [
            (AndroidCreateAction.name, AndroidCreateAction.description, ["create", "list"]),
            (AndroidDescribeAction.name, AndroidDescribeAction.description, ["describe"]),
            (AndroidDocsAction.name, AndroidDocsAction.description, ["search", "fetch"]),
            (AndroidEmulatorAction.name, AndroidEmulatorAction.description, ["create", "start", "stop", "list", "remove"]),
            (AndroidHelpAction.name, AndroidHelpAction.description, ["help"]),
            (AndroidInfoAction.name, AndroidInfoAction.description, ["info"]),
            (AndroidInitAction.name, AndroidInitAction.description, ["init"]),
            (AndroidInstallAction.name, AndroidInstallAction.description, ["install"]),
            (AndroidLayoutAction.name, AndroidLayoutAction.description, ["layout"]),
            (AndroidRunAction.name, AndroidRunAction.description, ["run"]),
            (AndroidScreenAction.name, AndroidScreenAction.description, ["capture", "resolve"]),
            (AndroidSDKAction.name, AndroidSDKAction.description, ["install", "update", "remove", "list"]),
            (AndroidSkillsAction.name, AndroidSkillsAction.description, ["add", "remove", "list", "find"]),
            (
                AndroidStudioAction.name, AndroidStudioAction.description,
                ["check", "analyze-file", "find-declaration", "find-usages", "open-file", "render-compose-preview", "version-lookup"]
            ),
            (AndroidUpdateAction.name, AndroidUpdateAction.description, ["update"]),
            (AndroidCLIVersionAction.name, AndroidCLIVersionAction.description, ["--version"]),
        ]
        return operations.map { name, description, allowed in
            actionSchema(
                name: name,
                description: description,
                options: [
                    .string("operation", required: true, description: "AndroidCLI operation.", allowedValues: allowed),
                    .array(
                        "arguments", description: "Arguments following the operation.",
                        items: .string("argument", description: "Raw AndroidCLI argument.")),
                    .boolean(
                        "allow_mutation", description: "Explicitly authorize environment- or device-changing operations.",
                        defaultValue: .bool(false)),
                ],
                example: .object(["operation": .string(allowed[0]), "arguments": .array([])])
            )
        }
    }

    private static func actionSchema(
        name: String, description: String, options: [SchemaField], example: JSONValue?
    ) -> ActionSchema {
        ActionSchema(name: name, description: description, options: options, example: example)
    }

    private static func workflowStepField() -> SchemaField {
        .object(
            "step",
            description: "A single workflow step.",
            notes: [
                "Reserved interpolation tokens may be used inside string option values and in `when`: `{{version}}` and `{{build_number}}` resolve from a prior `version` step (or the current versioning source); `{{version_changed}}` is `true`/`false` for whether the marketing version changed. `{{run_id}}` and the test-run tokens (`{{coverage_path}}`, `{{test_result_bundle}}`, `{{test_output_directory}}`, `{{test_report_path}}`) are also reserved.",
                "These workflow tokens are distinct from composite `{{param.NAME}}` references and are resolved at run time for top-level workflow steps only.",
            ],
            properties: [
                .string(
                    "action", required: true, description: "Registered action name.",
                    example: .string("archive")),
                .string("id", description: "Unique identifier for later step output references."),
                .array(
                    "artifacts", description: "Evidence collected after success or failure",
                    items: .object(
                        "artifact", description: "Artifact declaration",
                        properties: [
                            .string("name", required: true, description: "Artifact name (letters, digits, _ or -)"),
                            .array(
                                "paths", required: true, description: "Paths/globs", items: .string("path", description: "Evidence path")),
                            .integer("retention_days", description: "Provider retention, 1...90 days"),
                        ])),
                .string(
                    "when",
                    description:
                        "Optional condition. Reserved tokens (e.g. `{{version_changed}}`) are substituted, then the result is evaluated for truthiness (`true`/`1`/`yes`). When falsy the step is skipped and the workflow continues.",
                    example: .string("{{version_changed}}")),
                .object(
                    "options",
                    description:
                        "Action-specific options. String values may reference reserved tokens such as `{{version}}` and `{{build_number}}`.",
                    allowsAdditionalProperties: true,
                    additionalProperties: .any(
                        "<option>", description: "Action-specific workflow option value.")
                ),
            ]
        )
    }

    private static func buildOptions() -> [SchemaField] {
        [
            // iOS (xcodebuild) fields
            .string(
                "scheme", description: "Xcode scheme to build (iOS). Ignored on Android.",
                example: .string("MyApp")),
            .string(
                "configuration",
                description: "Build configuration (iOS: Debug/Release; Android: maps to build variant).",
                allowedValues: ["Debug", "Release"], example: .string("Release")),
            .string(
                "workspace", description: "Xcode workspace path (iOS only).",
                example: .string("MyApp.xcworkspace")),
            .string(
                "project", description: "Xcode project path (iOS only).",
                example: .string("MyApp.xcodeproj")),
            .string(
                "derived_data_path", description: "DerivedData path override (iOS only).",
                example: .string("./DerivedData")),
            .object(
                "xcargs",
                description: "Additional xcodebuild settings (iOS only).",
                example: .object(["SWIFT_TREAT_WARNINGS_AS_ERRORS": .string("YES")]),
                allowsAdditionalProperties: true,
                additionalProperties: .string("<build-setting>", description: "String build setting value.")
            ),
            .boolean(
                "clean", description: "Run `xcodebuild clean` before build (iOS only).",
                example: .bool(true)),
            // Android (Gradle) fields
            .string(
                "module", description: "Gradle module to assemble (Android) or KMP shared module (iOS KMP).",
                example: .string("app")),
            .string(
                "build_variant",
                description: "Gradle build variant to assemble (Android). Defaults to 'release'.",
                example: .string("release")),
            .string(
                "flavor",
                description:
                    "Product flavor name (e.g. free, paid). Combined with build_variant for task names. Also used by Flutter and React Native builds.",
                example: .string("free")),
            .object(
                "gradle_properties",
                description: "Additional -P key=value properties passed to Gradle (Android).",
                example: .object(["versionCode": .string("42")]),
                allowsAdditionalProperties: true,
                additionalProperties: .string("property", description: "Gradle property value.")
            ),
            .string(
                "scope",
                description:
                    "Android Gradle task scope: 'module' qualifies the task with the module, 'root' runs the task from the Gradle root.",
                defaultValue: .string("module"),
                allowedValues: ["module", "root"],
                example: .string("module")),
        ]
    }

    private static func swiftTestOptions() -> [SchemaField] {
        [
            .string("package_path", description: "Swift package path", defaultValue: .string(".")),
            .string("scratch_path", description: "Isolated SwiftPM build storage"),
            .string("filter", description: "Test selector regex"),
            .string("skip", description: "Excluded test selector regex"),
            .object(
                "environment", description: "Additional test environment", allowsAdditionalProperties: true,
                additionalProperties: .string("value", description: "Environment value")),
            .boolean("enable_code_coverage", description: "Collect initial full-suite coverage"),
            .integer(
                "parallel_workers",
                description: "Maximum XCTest worker processes (swift test --num-workers); 1 runs XCTest cases one at a time"),
            .object(
                "infrastructure_retry", description: "Retry transient SwiftPM execution failures",
                properties: [
                    .integer("max_attempts", description: "Total attempts", defaultValue: .int(3)),
                    .number("initial_delay_seconds", description: "Initial delay", defaultValue: .double(2)),
                    .number("max_delay_seconds", description: "Delay cap", defaultValue: .double(30)),
                ]),
            .string("output_directory", description: "New directory for per-attempt results, logs and attachments"),
            .object(
                "rerun_failed_tests", description: "Selective rerun policy",
                properties: [
                    .boolean("enabled", description: "Enable selective reruns", defaultValue: .bool(false)),
                    .integer("max_attempts", description: "Total attempts including initial run", defaultValue: .int(2)),
                ]),
        ]
    }
    private static func swiftLintOptions() -> [SchemaField] {
        [
            .array(
                "paths",
                description:
                    "Files or directories to lint; with an included list in the configuration, SwiftLint lints only files named here unless only_paths is set",
                items: .string("path", description: "Source path")),
            .boolean(
                "only_paths", description: "Lint exactly the Swift files under paths; the configuration's excluded still applies",
                defaultValue: .bool(false)),
            .array(
                "configurations", description: "SwiftLint configuration files, as a parent-child chain",
                items: .string("path", description: "Configuration path")),
            .boolean("strict", description: "Fail on warnings as well as errors", defaultValue: .bool(true)),
            .string("reporter", description: "Report format, such as xcode, json or github-actions-logging"),
            .string(
                "working_directory", description: "Directory to run SwiftLint in; relative paths and configurations resolve against it"),
            .string("report_path", description: "Save lint stdout/stderr, relative to the directory shipit runs in"),
        ]
    }

    private static func swiftFormatOptions() -> [SchemaField] {
        [
            .array("paths", description: "Paths to lint recursively", items: .string("path", description: "Source path")),
            .string("configuration", description: "swift-format configuration path"),
            .string("report_path", description: "Save lint stdout/stderr"),
        ]
    }

    private static func testOptions() -> [SchemaField] {
        [
            .array(
                "test_plans", description: "Ordered Xcode plans sharing one build; exclusive with test_plan.",
                items: .string("plan", description: "Plan name")),
            .string("test_products_path", description: "New .xctestproducts output path; default is unique per run."),
            .boolean(
                "build_for_testing_only",
                description: "Build once into test_products_path and stop, so other jobs can run the tests without rebuilding (native iOS)"),
            .string(
                "use_test_products",
                description: "Existing .xctestproducts bundle to run with test-without-building, skipping the build (native iOS)"),
            .boolean(
                "legacy_combined_test", description: "Use legacy xcodebuild test instead of a shared build", defaultValue: .bool(false)),
            .boolean("serial", description: "Force serial Xcode test execution"),
            .boolean("skip_macro_validation", description: "Forward -skipMacroValidation while building tests"),
            .boolean("erase_simulator", description: "Erase an explicitly resolved shutdown simulator before testing"),
            .string("scheme", description: "Xcode scheme containing tests.", example: .string("MyApp")),
            .array(
                "destinations",
                description: """
                    One or more xcodebuild destination strings. \
                    Each entry is passed as -destination to a separate xcodebuild test invocation; \
                    results are aggregated across all destinations. \
                    Use `DestinationDiscovery` or `xcodebuild -showdestinations` to enumerate valid \
                    values for your project before setting this field. \
                    When both destinations and the legacy destination field are set, destinations wins. \
                    When omitted or empty, the action auto-discovers a suitable iPhone simulator \
                    (highest OS, Pro models preferred) and fails with an actionable message when none \
                    is available; pin explicit destinations for reproducible CI runs.
                    """,
                example: .array([
                    .string("platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2")
                ]),
                items: .string(
                    "destination",
                    description:
                        "xcodebuild -destination string, e.g. platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2"
                )
            ),
            .string(
                "destination",
                description:
                    "Single xcodebuild destination string. Kept for backward compatibility with existing Shipfiles. Prefer destinations (array) for new configuration.",
                example: .string("platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2")
            ),
            .string(
                "configuration", description: "Build configuration for tests.",
                defaultValue: .string("Debug"), example: .string("Debug")),
            .boolean(
                "enable_code_coverage",
                description:
                    "Collect coverage in each native result bundle. By default ShipIt saves unique bundles under build/test-runs or the workflow evidence root.",
                example: .bool(true)),
            .string(
                "result_bundle_path",
                description:
                    "Path for the .xcresult bundle. Auto-derived when enable_code_coverage is true and this is not set. If a bundle already exists at this path it is removed before xcodebuild runs, making repeated runs safe without manual cleanup.",
                example: .string("./build/TestResults.xcresult")),
            .string("test_plan", description: "Xcode test plan name.", example: .string("Regression")),
            .array(
                "only_testing",
                description:
                    "Restrict the run to specific test targets or test cases. Each entry maps to a separate -only-testing argument.",
                example: .array([.string("MyAppTests/FeatureTests")]),
                items: .string(
                    "target",
                    description:
                        "Test target or test case identifier, e.g. MyAppTests/MyFeatureTests/testSomething.")),
            .array(
                "skip_testing",
                description:
                    "Skip specific test targets or test cases. Each entry maps to a separate -skip-testing argument.",
                example: .array([.string("MyAppTests/SlowTests")]),
                items: .string("target", description: "Test target or test case identifier to skip.")),
            .boolean(
                "retry_on_failure",
                description:
                    "Automatically retry failing tests once before reporting failure (-retry-tests-on-failure).",
                defaultValue: .bool(false), example: .bool(true)),
            .object(
                "rerun_failed_tests",
                description:
                    "Selectively rerun failed tests using saved identities (native iOS plan/destination/configuration, Android JVM, Flutter, React Native Jest, and SwiftPM). Separate from infrastructure_retry and iOS retry_on_failure.",
                properties: [
                    .boolean(
                        "enabled",
                        description: "Enable selective failed-test reruns.",
                        defaultValue: .bool(false),
                        example: .bool(true)
                    ),
                    .integer(
                        "max_attempts",
                        description: "Maximum attempts including the initial run; 1 disables reruns. Stops early after recovery.",
                        defaultValue: .int(2),
                        example: .int(2)
                    ),
                ]
            ),
            .string(
                "report_path",
                description: "Optional path to write the structured JSON test report.",
                example: .string("./artifacts/test-report.json")),
            .object(
                "infrastructure_retry",
                description:
                    "Retry the entire test invocation for transient infrastructure failures (works across all platforms: iOS simulator crashes, Android emulator disconnects, Flutter tool crashes, JS worker failures). Presence of this block enables retries; omit it to disable.",
                properties: [
                    .integer(
                        "max_attempts",
                        description: "Maximum number of full test invocation attempts, including the first.",
                        defaultValue: .int(3),
                        example: .int(3)
                    ),
                    .number(
                        "initial_delay_seconds",
                        description: "Delay before the first infrastructure retry; later retries use exponential backoff with jitter.",
                        defaultValue: .double(2),
                        example: .double(2)
                    ),
                    .number(
                        "max_delay_seconds",
                        description: "Maximum delay cap in seconds. Backoff will not exceed this value.",
                        defaultValue: .double(60),
                        example: .double(60)
                    ),
                ]
            ),
            .string(
                "module", description: "Gradle module to test (Android) or KMP shared module (iOS KMP).",
                example: .string("app")),
            .string(
                "kind",
                description: "Test kind: 'unit' for JVM tests (no device), 'instrumented' for on-device tests, 'e2e' for end-to-end.",
                allowedValues: ["unit", "instrumented", "e2e"],
                example: .string("unit")),
            .string(
                "scope",
                description: """
                    Android Gradle task scope: 'module' qualifies the task with the module path \
                    (e.g. :app:connectedDebugAndroidTest); 'root' runs the unqualified root-level task \
                    which cascades across all modules. When kind is 'instrumented' and scope is not set, \
                    ShipIt defaults to 'root' — instrumented tests typically live in feature modules, \
                    not the app module. Set scope: module explicitly if you want single-module behaviour.
                    """,
                allowedValues: ["module", "root"],
                example: .string("root")),
            .string(
                "build_variant", description: "Gradle build variant to test (Android). Defaults to debug.",
                example: .string("debug")),
            .string(
                "task",
                description: "Explicit Gradle task name (Android). Overrides variant-based task selection.",
                example: .string("testDebugUnitTest")),
            .object(
                "devices",
                description: "Device configuration for instrumented test runs.",
                properties: [
                    .string(
                        "strategy", description: "Device provisioning strategy.",
                        allowedValues: ["none", "connected", "named_emulators", "managed"], example: .string("named_emulators")),
                    .array(
                        "emulators", description: "AVD names to boot (named_emulators strategy).",
                        example: .array([.string("Pixel_9_API_35")]), items: .string("avd", description: "Android emulator AVD name.")),
                    .string(
                        "group", description: "Gradle managed device group name (managed strategy).", example: .string("phoneAndTablet")),
                    .boolean(
                        "prompt_locally",
                        description:
                            "Allow interactive emulator selection when not in CI when no AVDs are configured or the configured AVDs are unavailable locally.",
                        example: .bool(true)),
                ]),
        ]
    }

    private static func archiveOptions() -> [SchemaField] {
        [
            // iOS (xcodebuild) fields
            .string(
                "scheme", description: "Xcode scheme to archive (iOS). Ignored on Android.",
                example: .string("MyApp")),
            .string(
                "configuration",
                description: "Archive build configuration (iOS: Release; Android: maps to bundle variant).",
                example: .string("Release")),
            .string(
                "export_method", description: "Distribution method (iOS only).",
                allowedValues: ["app-store", "ad-hoc", "development", "enterprise"],
                example: .string("app-store")),
            .string(
                "output_path",
                description:
                    "Output .xcarchive path (iOS). On native and KMP Android the produced .aab is copied here and its absolute path is reported as aabPath, which a later play-store or validate_bundle step in the same workflow run uploads or checks.",
                example: .string("./build/MyApp.xcarchive")),
            .boolean("include_symbols", description: "Include dSYMs (iOS only).", example: .bool(true)),
            .boolean(
                "include_bitcode", description: "Include bitcode when supported (iOS only).",
                example: .bool(false)),
            // Android (Gradle bundle) fields
            .string(
                "module", description: "Gradle module to bundle (Android) or KMP shared module (iOS KMP).",
                example: .string("app")),
            .string(
                "build_variant",
                description: "Gradle bundle variant (Android). Defaults to 'release'.",
                example: .string("release")),
            .string(
                "flavor",
                description:
                    "Product flavor name (e.g. free, paid). Combined with build_variant for task names. Also used by Flutter and React Native archives.",
                example: .string("free")),
            .object(
                "gradle_properties",
                description: "Additional -P key=value properties passed to Gradle bundle task (Android).",
                example: .object(["versionCode": .string("42")]),
                allowsAdditionalProperties: true,
                additionalProperties: .string("property", description: "Gradle property value.")
            ),
            .string(
                "scope",
                description:
                    "Android Gradle task scope: 'module' qualifies the task with the module, 'root' runs the task from the Gradle root.",
                defaultValue: .string("module"),
                allowedValues: ["module", "root"],
                example: .string("module")),
            .object(
                "infrastructure_retry",
                description:
                    "Retry the iOS archive for transient Apple provisioning-server or network failures that occur when -allowProvisioningUpdates contacts Apple's servers. Presence of this block enables retries; omit it to disable. Permanent failures (missing certificate, invalid team ID) are never retried.",
                properties: [
                    .integer(
                        "max_attempts",
                        description: "Maximum number of archive attempts, including the first.",
                        defaultValue: .int(3),
                        example: .int(3)
                    ),
                    .number(
                        "initial_delay_seconds",
                        description: "Delay before the first retry; later retries use exponential backoff with jitter.",
                        defaultValue: .double(5),
                        example: .double(5)
                    ),
                    .number(
                        "max_delay_seconds",
                        description: "Maximum delay cap in seconds. Backoff will not exceed this value.",
                        defaultValue: .double(30),
                        example: .double(30)
                    ),
                ]
            ),
        ]
    }

    private static func exportOptions() -> [SchemaField] {
        [
            .string(
                "archive_path", description: "Input .xcarchive path.",
                example: .string("./build/MyApp.xcarchive")),
            .string(
                "output_directory", description: "Directory for exported IPA.",
                example: .string("./build/export")),
            .string(
                "export_method", description: "Distribution method.",
                allowedValues: ["app-store", "ad-hoc", "development", "enterprise"],
                example: .string("app-store")),
        ]
    }

    private static func signOptions() -> [SchemaField] {
        [
            .string(
                "operation", required: true, description: "Signing operation. import is not implemented and fails.",
                allowedValues: ["init", "sync", "import", "cleanup"], example: .string("sync")),
            .string(
                "type", description: "Provisioning profile type.",
                allowedValues: ["development", "adhoc", "appstore", "enterprise"],
                example: .string("appstore")),
            .boolean("ci", description: "Run in CI mode.", example: .bool(true)),
            .string(
                "git_url", description: "Git repository URL for signing assets.",
                example: .string("git@github.com:yourteam/certs.git")),
            .string(
                "p12_path", description: "Path to a .p12 certificate for import, which is not implemented.",
                example: .string("./certs/dist.p12")),
            .string(
                "provisioning_profile_path", description: "Path to a .mobileprovision file for import, which is not implemented.",
                example: .string("./profiles/AppStore.mobileprovision")),
        ]
    }

    private static func uploadOptions() -> [SchemaField] {
        [
            .string(
                "ipa_path",
                description:
                    "Path to the IPA file. Optional when a prior export step writes to the configured export directory.",
                example: .string("./build/export/MyApp.ipa")),
            .boolean(
                "submit_for_review",
                description:
                    "Wait up to 30 minutes for App Store Connect to list the uploaded build and up to 30 more for Apple to process it, then submit exactly that build. The IPA's version must match the version being prepared; that is checked before the upload.",
                example: .bool(true)),
            .boolean(
                "phased_release", description: "Roll the version out in phases once it is released. Does not release it.",
                example: .bool(true)),
        ]
    }

    private static func testFlightOptions() -> [SchemaField] {
        [
            .string(
                "ipa",
                description:
                    "Path to the IPA file. Optional when a prior export step writes to the configured export directory.",
                example: .string("./build/export/MyApp.ipa")),
            .array(
                "groups", description: "Beta groups to distribute to.",
                example: .array([.string("Internal QA")]),
                items: .string("group", description: "Beta group name.")),
            .string(
                "changelog",
                description:
                    "What testers read as \"What to Test\", set in the app's primary language. At most 4000 characters. A ${VAR} that is not set stops the step before the upload.",
                example: .string("Bug fixes and improvements")),
            .boolean(
                "skip_waiting_for_build_processing",
                description: "Skip waiting for Apple's processing state. Cannot be combined with groups.", example: .bool(false)),
            .boolean(
                "distribute_external",
                description:
                    "Submit the build for beta app review, unless Apple approved it or is reviewing it, and distribute it to external testers. Needs an external group in groups, and an external group needs this.",
                example: .bool(true)),
        ]
    }

    private static func snapshotOptions() -> [SchemaField] {
        [
            .array(
                "devices", description: "Simulator device names.", example: .array([.string("iPhone 16")]),
                items: .string("device", description: "Simulator device name.")),
            .array(
                "locales", description: "Locale identifiers.",
                example: .array([.string("en-US"), .string("ja")]),
                items: .string("locale", description: "Locale identifier.")),
            .string(
                "scheme", description: "Screenshot UI test scheme.", example: .string("MyAppScreenshots")),
            .string(
                "output_directory", description: "Screenshot output directory.",
                example: .string("./screenshots")),
            .boolean(
                "clear",
                description:
                    "Remove existing png/jpg/jpeg files directly inside this run's locale/device directories before capture. Other files, locales and devices are kept; unsafe output directories are rejected.",
                example: .bool(true)),
        ]
    }

    private static func frameOptions() -> [SchemaField] {
        [
            .string(
                "screenshots_directory",
                description:
                    "Directory containing raw screenshots, searched recursively for PNG files. Defaults to the screenshot output directory. Runs fastlane's `frame_screenshots` (frameit), which writes `<name>_framed.png` next to each original and overwrites an existing framed file. Needs `fastlane` and ImageMagick on PATH; a `Framefile.json` in the directory adds titles and backgrounds.",
                example: .string("./screenshots")),
            .string(
                "output_directory",
                description:
                    "Directory to copy the framed screenshots into, keeping their locale/device sub-directories. Omit to leave them next to the originals. Originals are never copied or changed.",
                example: .string("./screenshots_framed")),
        ]
    }

    private static func versionOptions() -> [SchemaField] {
        [
            .string(
                "bump", required: true,
                description:
                    "Which version component to increment. `build` increments CFBundleVersion (integer build counter) only — CFBundleShortVersionString is left untouched. `patch`, `minor`, `major` increment the corresponding segment of CFBundleShortVersionString (MAJOR.MINOR.PATCH) and reset CFBundleVersion to 1. `set` writes an explicit marketing version.",
                allowedValues: ["build", "patch", "minor", "major", "set"], example: .string("build")),
            .string(
                "version", description: "Explicit marketing version when `bump` is `set`.",
                example: .string("2.4.0")),
            .string(
                "build_number", description: "Explicit build number override.", example: .string("240")),
            .string(
                "strategy",
                description:
                    "Build number strategy override for this step. Overrides the top-level versioning.strategy setting.",
                allowedValues: ["sequential", "timestamp", "commitCount"], example: .string("sequential")),
            .string(
                "target",
                description:
                    "Where to write the version bump. `source_of_truth` or `project_spec` writes to the spec file (e.g. project.yml). `xcodeproj` writes to the Xcode project. `kmp` writes to gradle.properties. `gradle` writes to build.gradle.kts or build.gradle. `xcconfig` writes the named keys in the configured .xcconfig file. `pubspec` writes the `version:` key in pubspec.yaml (Flutter). When unset, uses the versioning.source from config.",
                allowedValues: ["source_of_truth", "project_spec", "xcodeproj", "kmp", "gradle", "xcconfig", "pubspec"],
                example: .string("source_of_truth")),
        ]
    }

    private static func metadataOptions() -> [SchemaField] {
        [
            .boolean(
                "pull",
                description:
                    "Pull metadata from App Store Connect. The default when neither pull nor push is set. Cannot combine with push: true; pull: false without push: true is an error.",
                example: .bool(true)),
            .boolean(
                "push", description: "Push local metadata to App Store Connect. The only way to write; must be true.", example: .bool(true)),
            .string(
                "directory", description: "Local metadata directory.", example: .string("./metadata")),
            .boolean(
                "submit_for_review",
                description:
                    "Submit the version the push synced for review. After one `upload` or `testflight` step in the same run it submits the build that step uploaded; with no such step, the build already attached to the version. Off unless this step sets it; metadata.submit_for_review is not inherited. An error on a pull, before an `upload` or `testflight` step, and after several of them.",
                example: .bool(true)),
            .boolean(
                "automatic_release",
                description:
                    "Release automatically after approval. When false, someone releases the version by hand, also with phased_release.",
                example: .bool(false)),
            .boolean(
                "phased_release", description: "Roll the version out in phases once it is released. Does not release it.",
                example: .bool(true)),
        ]
    }

    private static func precheckOptions() -> [SchemaField] {
        [
            .string(
                "directory", description: "Metadata directory to validate.", example: .string("./metadata")),
            .boolean(
                "fail_on_warnings",
                description:
                    "Fail on warnings (empty release notes, name wording advisories) as well as violations. Exit code 50 either way.",
                example: .bool(true)),
        ]
    }

    private static func provisionOptions() -> [SchemaField] {
        [
            .string(
                "operation", required: true, description: "Provisioning operation.",
                allowedValues: ["createAppId", "registerDevices", "listDevices", "listBundleIds"],
                example: .string("createAppId")),
            .string(
                "bundle_id", description: "Bundle identifier for `createAppId`.",
                example: .string("com.example.myapp")),
            .string(
                "app_name", description: "Display name for the new bundle identifier.",
                example: .string("MyApp")),
            .array(
                "device_udids", description: "Device UDIDs for registration.",
                example: .array([.string("00008110-0012345600AA001E")]),
                items: .string("udid", description: "Device UDID.")),
            .array(
                "device_names", description: "Friendly names paired with `device_udids`.",
                example: .array([.string("QA iPhone")]), items: .string("name", description: "Device name.")
            ),
        ]
    }

    private static func notifyOptions() -> [SchemaField] {
        [
            .object(
                "slack",
                description: "Slack notification settings.",
                properties: [
                    .string(
                        "message", required: true, description: "Slack message text.",
                        example: .string("Beta uploaded")),
                    .string("channel", description: "Slack channel override.", example: .string("#releases")),
                    .string(
                        "webhook_url", description: "Slack webhook URL override.",
                        example: .string("${SLACK_WEBHOOK_URL}"), isSecret: true),
                ]
            ),
            .string(
                "webhook_url", description: "Custom webhook URL.",
                example: .string("https://example.test/webhook"), isSecret: true),
            .any(
                "webhook_payload", description: "Arbitrary JSON payload posted to the custom webhook.",
                example: .object(["build": .string("123")])),
        ]
    }

    private static func gitOptions() -> [SchemaField] {
        [
            .string(
                "operation", required: true, description: "Git operation.",
                allowedValues: ["ensureClean", "tag", "commit", "push", "log", "hash"],
                example: .string("tag")),
            .string(
                "tag_name", description: "Annotated tag name. For push with `push_tags`, the one tag to push.", example: .string("v1.2.3")),
            .string(
                "tag_message", description: "Annotated tag message.", example: .string("Release 1.2.3")),
            .string(
                "commit_message", description: "Git commit message.", example: .string("Bump build number")),
            .array(
                "paths",
                description:
                    "Files to commit. Defaults to the files that earlier `version` steps in the workflow wrote. Changes to other files, staged or not, are never committed.",
                example: .array([.string("project.yml")]),
                items: .string("path", description: "File or directory path.")),
            .string("remote", description: "Remote name for push.", example: .string("origin")),
            .string(
                "branch",
                description:
                    "Remote branch to push HEAD to. Defaults to the current branch. Required on a detached HEAD, as in most CI checkouts.",
                example: .string("main")),
            .boolean(
                "push_tags",
                description:
                    "Also push the tags created by earlier `git` tag steps in this workflow, or `tag_name`. Other local tags are not pushed.",
                example: .bool(true)),
        ]
    }

    private static func coverageOptions() -> [SchemaField] {
        [
            .string("input_format", description: "Portable coverage encoding", allowedValues: ["swift", "lcov", "jacoco", "kover"]),
            .string(
                "runner", description: "Tool that wrote an lcov input; LCOV does not say. Ignored for other formats.",
                allowedValues: ["flutter-test", "jest"]),
            .array("source_roots", description: "Included source directories", items: .string("path", description: "Source root")),
            .boolean("exclude_previews", description: "Exclude Swift preview regions"),
            .number("minimum_coverage", description: "Required line coverage percentage (0...100)"),
            // Shared options
            .string(
                "format", description: "Output format.", defaultValue: .string("text"),
                allowedValues: ["text", "json", "markdown"], example: .string("json")),
            .boolean(
                "first_party_only",
                description:
                    "Suppress test bundles, SPM dependencies, and vendor frameworks. Recommended default.",
                defaultValue: .bool(true), example: .bool(true)),
            .boolean(
                "summary",
                description: "Print a single overall coverage line and exit. No per-target/module detail.",
                example: .bool(true)),
            .boolean(
                "show_targets", description: "Include per-target (iOS) or per-module (Android) breakdown.",
                example: .bool(true)),
            .boolean(
                "show_files", description: "Include per-file breakdown within each target/module.",
                example: .bool(true)),
            .boolean(
                "show_functions", description: "Include per-function breakdown when available (iOS only).",
                example: .bool(false)),
            .array(
                "include_targets",
                description: "Explicitly include these target/module names. Overrides first-party filter.",
                example: .array([.string("MyFeatureKit")]),
                items: .string("name", description: "Target or module name.")),
            .array(
                "exclude_targets", description: "Explicitly exclude these target/module names.",
                example: .array([.string("GoogleSignIn")]),
                items: .string("name", description: "Target or module name.")),
            .string(
                "sort", description: "Sort order for output entries.", defaultValue: .string("coverage"),
                allowedValues: ["coverage", "name"], example: .string("coverage")),
            .integer(
                "limit", description: "Limit the number of targets/modules shown.", example: .int(20)),
            // iOS-specific options
            .string(
                "xcresult_path",
                description:
                    "Path to the .xcresult bundle (iOS). Required unless an earlier test step in the same workflow run wrote one; bundles from earlier runs are never picked.",
                example: .string("./build/MyApp-tests.xcresult")),
            // Android-specific options
            .string(
                "report_path",
                description:
                    "Explicit path to the JaCoCo XML report (Android). Auto-discovered from common Gradle output paths when omitted.",
                example: .string("./app/build/reports/jacoco/test/jacocoTestReport.xml")),
        ]
    }

    private static func testResultsOptions() -> [SchemaField] {
        [
            .array("inputs", description: "Native result artifacts (repeatable)", items: .string("path", description: "Result path")),
            .string(
                "input_format", description: "Result encoding independent of platform",
                allowedValues: ["xcresult", "junit", "flutter", "jest", "swift", "shipit", "manifest"]),
            .string(
                "runner",
                description:
                    "Tool that produced the results: xcodebuild, gradle, swift-test, flutter-test or jest. Needed for JUnit XML, which Gradle and `swift test` both write; other artifacts say so themselves."
            ),
            .string(
                "build_system",
                description:
                    "Project build system for results read outside a Shipfile, since a bare result file does not say.",
                allowedValues: ["native", "kmp", "flutter", "react_native"]),
            .string(
                "repeated_cases",
                description:
                    "What several JUnit XML entries with one name are: attempts of a retried test, or separate (parameterized) tests. automatic looks for retries in the Gradle project around the file; without that project the entries count as separate, with a warning when one failed.",
                defaultValue: .string("automatic"), allowedValues: ["automatic", "attempts", "separate"]),
            .array(
                "coverage_inputs", description: "Coverage artifacts retained independently",
                items: .string("path", description: "Coverage path")),
            .string("coverage_format", description: "Coverage encoding", allowedValues: ["swift", "lcov", "jacoco", "kover"]),
            .array(
                "evidence_paths", description: "Additional screenshots, logs, or attachments",
                items: .string("path", description: "Evidence path")),
            .string("export_directory", description: "New directory for a portable report and original evidence"),
            .string(
                "format", description: "Output format hint.", defaultValue: .string("text"),
                allowedValues: ["text", "json", "markdown"], example: .string("json")),
            .string(
                "platform", description: "Explicit platform override when parsing outside a Shipfile-backed context.",
                allowedValues: ["ios", "android"], example: .string("ios")),
            .string(
                "xcresult_path",
                description:
                    "Path to the .xcresult bundle (iOS). Required unless an earlier test step in the same workflow run wrote one; bundles from earlier runs are never picked.",
                example: .string("./build/MyApp-tests.xcresult")),
            .string(
                "report_path",
                description:
                    "Explicit path to a JUnit XML report directory (Android). Auto-discovered from common Gradle build/test-results locations when omitted.",
                example: .string("./app/build/test-results/testDebugUnitTest")),
            .boolean(
                "failed_only", description: "Only include failed and errored tests in the parsed output.",
                example: .bool(true)),
            .boolean(
                "include_passed", description: "Include passed tests in the parsed output.", defaultValue: .bool(true),
                example: .bool(true)),
            .string(
                "report_output_path", description: "Optional path to write the structured JSON report.",
                example: .string("./artifacts/test-results.json")),
        ]
    }

    private static func dsymOptions() -> [SchemaField] {
        [
            .string(
                "operation", required: true, description: "dSYM operation.",
                allowedValues: ["download", "upload"], example: .string("upload")),
            .string(
                "app_id", description: "App Store Connect app identifier for downloads.",
                example: .string("1234567890")),
            .string(
                "build_version", description: "Build version filter for downloads.", example: .string("240")
            ),
            .string(
                "output_directory", description: "Directory for downloaded dSYMs.",
                example: .string("./dsyms")),
            .string(
                "dsym_path", description: "Path to a dSYM file or zip for upload.",
                example: .string("./build/MyApp.app.dSYM.zip")),
            .string(
                "upload_url", description: "Crash service upload endpoint.",
                example: .string("https://example.com/dsym-upload")),
        ]
    }

    private static func buildExample() -> JSONValue? {
        workflowExample(action: "build", options: ["configuration": .string("Release")])
    }

    private static func coverageExample() -> JSONValue? {
        workflowExample(
            action: "coverage",
            options: [
                "first_party_only": .bool(true),
                "show_targets": .bool(true),
            ])
    }

    private static func testResultsExample() -> JSONValue? {
        workflowExample(
            action: "test-results",
            options: [
                "failed_only": .bool(true),
                "report_output_path": .string("./artifacts/test-results.json"),
            ])
    }

    private static func testExample() -> JSONValue? {
        workflowExample(
            action: "test",
            options: [
                "destinations": .array([.string("platform=iOS Simulator,name=iPhone 16 Pro,OS=18.2")])
            ])
    }

    private static func archiveExample() -> JSONValue? {
        workflowExample(action: "archive", options: ["export_method": .string("app-store")])
    }

    private static func exportExample() -> JSONValue? {
        workflowExample(action: "export", options: ["output_directory": .string("./build/export")])
    }

    private static func signExample() -> JSONValue? {
        workflowExample(
            action: "sign", options: ["operation": .string("sync"), "type": .string("appstore")])
    }

    private static func uploadExample() -> JSONValue? {
        workflowExample(action: "upload", options: ["submit_for_review": .bool(true)])
    }

    private static func testFlightExample() -> JSONValue? {
        workflowExample(action: "testflight", options: ["groups": .array([.string("Internal QA")])])
    }

    private static func snapshotExample() -> JSONValue? {
        workflowExample(action: "snapshot", options: ["devices": .array([.string("iPhone 16")])])
    }

    private static func frameExample() -> JSONValue? {
        workflowExample(action: "frame", options: ["screenshots_directory": .string("./screenshots")])
    }

    private static func versionExample() -> JSONValue? {
        workflowExample(action: "version", options: ["bump": .string("build")])
    }

    private static func metadataExample() -> JSONValue? {
        workflowExample(action: "metadata", options: ["push": .bool(true)])
    }

    private static func precheckExample() -> JSONValue? {
        workflowExample(action: "precheck", options: ["directory": .string("./metadata")])
    }

    private static func provisionExample() -> JSONValue? {
        workflowExample(
            action: "provision",
            options: ["operation": .string("createAppId"), "bundle_id": .string("com.example.myapp")])
    }

    private static func notifyExample() -> JSONValue? {
        workflowExample(
            action: "notify", options: ["slack": .object(["message": .string("Release submitted")])])
    }

    private static func gitExample() -> JSONValue? {
        workflowExample(
            action: "git", options: ["operation": .string("tag"), "tag_name": .string("v1.2.3")])
    }

    private static func dsymExample() -> JSONValue? {
        workflowExample(
            action: "dsym",
            options: ["operation": .string("upload"), "dsym_path": .string("./build/App.dSYM.zip")])
    }

    private static func generateProjectOptions() -> [SchemaField] {
        [
            .string(
                "command",
                description: "Override the generation command (e.g. 'xcodegen generate --spec alt.yml').",
                example: .string("xcodegen generate")),
            .string(
                "spec_path",
                description:
                    "Path to the project spec file. Falls back to config project_generation.spec_path.",
                example: .string("./project.yml")),
            .string(
                "output_project", description: "Path to the expected output project.",
                example: .string("./MyApp.xcodeproj")),
            .boolean(
                "force", description: "Force regeneration even if the output project already exists.",
                example: .bool(true)),
        ]
    }

    private static func generateProjectExample() -> JSONValue? {
        workflowExample(action: "generate_project", options: ["force": .bool(true)])
    }

    private static func validateArchiveOptions() -> [SchemaField] {
        [
            .string(
                "archive_path", description: "Path to the .xcarchive directory to validate.",
                example: .string("./build/MyApp.xcarchive")),
            .string(
                "ipa_path", description: "Path to the .ipa file to validate.",
                example: .string("./build/export/MyApp.ipa")),
            .boolean(
                "fail_on_warnings", description: "Treat warnings as failures.", example: .bool(false)),
        ]
    }

    private static func validateArchiveExample() -> JSONValue? {
        workflowExample(
            action: "validate_archive", options: ["archive_path": .string("./build/MyApp.xcarchive")])
    }

    // MARK: - Android action schemas

    private static func lintOptions() -> [SchemaField] {
        [
            .string(
                "scheme", description: "Xcode scheme to analyze. (iOS only)", example: .string("MyApp")),
            .string(
                "configuration", description: "Build configuration for iOS analysis. Default: Debug.",
                example: .string("Debug")),
            .string(
                "module", description: "Gradle module to lint. Default: app. (Android only)",
                example: .string("app")),
            .string(
                "build_variant", description: "Build variant to lint, e.g. release. (Android only)",
                example: .string("release")),
            .string(
                "report_path", description: "Path to write the lint HTML report. (Android only)",
                example: .string("./build/reports/lint-results.html")),
            .boolean(
                "fail_on_error", description: "Fail the build on lint errors. Default: true.",
                defaultValue: .bool(true), example: .bool(true)),
            .string(
                "scope",
                description: "Android Gradle task scope: 'module' qualifies the task with the module, 'root' runs lint across all modules.",
                defaultValue: .string("module"),
                allowedValues: ["module", "root"],
                example: .string("module")),
        ]
    }

    private static func lintExample() -> JSONValue? {
        workflowExample(
            action: "lint", options: ["module": .string("app"), "build_variant": .string("release")])
    }

    private static func playStoreOptions() -> [SchemaField] {
        [
            .string(
                "aab_path",
                description:
                    "Path to the .aab file to upload. Mutually exclusive with apk_path. Relative paths resolve against the working directory.",
                example: .string("./app/build/outputs/bundle/release/app-release.aab"),
                notes: [
                    "When neither aab_path nor apk_path is set inside a workflow run, the artifact an earlier archive or build step reported is uploaded: the single AAB, else the single APK. Several candidates are an error asking for aab_path or apk_path, and an archive or build step that failed, was skipped or reported nothing blocks the fallback below.",
                    "Outside a workflow, or when no archive or build step ran, the conventional output path is used: native and KMP paths include the flavor and resolve against android.gradle_project_dir; Flutter and React Native paths resolve against the working directory.",
                ]),
            .string(
                "apk_path",
                description:
                    "Path to the .apk file to upload. Mutually exclusive with aab_path. Relative paths resolve against the working directory.",
                example: .string("./app/build/outputs/apk/release/app-release.apk")),
            .string(
                "track", required: true, description: "Google Play distribution track.",
                allowedValues: ["internal", "alpha", "beta", "production"], example: .string("beta")),
            .object(
                "release_notes",
                description:
                    "Per-language release notes. Keys are BCP-47 language tags. A ${VAR} that is not set stops the step before the upload.",
                example: .object(["en-US": .string("Bug fixes and improvements")]),
                allowsAdditionalProperties: true,
                additionalProperties: .string(
                    "<lang>", description: "Release note text for the given language tag.")
            ),
            .number(
                "rollout_fraction",
                description:
                    "Staged rollout fraction, greater than 0 and less than 1 (for example 0.1). Omit for a full rollout.",
                example: .double(0.1)),
            .string(
                "release_name",
                description:
                    "Release name shown in the Play Console. Google Play shows the version code when omitted. A ${VAR} that is not set stops the step before the upload.",
                example: .string("2.4.0")),
            .string(
                "package_name",
                description: "Android package name. Overrides android.package_name in Shipfile.",
                example: .string("com.example.myapp")),
            .string(
                "build_variant",
                description:
                    "Gradle build type for conventional artifact path discovery. Overrides android.build_variant in Shipfile.",
                example: .string("prodRelease")),
            .string(
                "flavor",
                description:
                    "Product flavor for conventional artifact path discovery (native, KMP and Flutter). Overrides android.gradle_properties.flavor.",
                example: .string("prod")),
            .boolean(
                "replace_unfinished_release",
                description:
                    "Upload even when the track has a draft, staged or halted release. A full rollout replaces every release on the track; a staged one replaces every unfinished release and keeps the completed one. Off by default: such a track stops the upload.",
                defaultValue: .bool(false)),
        ]
    }

    private static func playStoreExample() -> JSONValue? {
        workflowExample(
            action: "play-store",
            options: [
                "aab_path": .string("./app/build/outputs/bundle/release/app-release.aab"),
                "track": .string("beta"),
            ])
    }

    private static func firebaseAppDistributionOptions() -> [SchemaField] {
        [
            .string(
                "app_id", required: true,
                description:
                    "Firebase app ID. The project number and platform are read from it, so no separate project setting is needed.",
                example: .string("${FIREBASE_IOS_QA_APP_ID}"),
                notes: [
                    "Must be explicit — ShipIt will not derive it from a local GoogleService-Info.plist or google-services.json, because a stale file could silently redirect the release to another Firebase project."
                ]),
            .string(
                "artifact_path", required: true,
                description: "Path to the signed .ipa (iOS) or .apk/.aab (Android) to upload.",
                example: .string("./build/staging-export/App.ipa"),
                notes: ["Must match the platform encoded in app_id, or the step fails before uploading."]),
            .array(
                "groups",
                description: "Firebase App Distribution tester group aliases to release to.",
                example: .array([.string("qa-testers")]),
                items: .string("<alias>", description: "A tester group alias.")),
            .array(
                "testers",
                description: "Individual tester email addresses to release to.",
                items: .string("<email>", description: "A tester email address.")),
            .string(
                "release_notes",
                description: "Release notes shown to testers. A ${VAR} that is not set stops the step before the upload.",
                example: .string("Staging candidate")),
            .string(
                "service_account_path",
                description: "Path to a Google service-account JSON key. Overrides environment credentials.",
                notes: [
                    "Falls back to FIREBASE_SERVICE_ACCOUNT_JSON, then GOOGLE_APPLICATION_CREDENTIALS.",
                    "Must be a path. Inline credential JSON is rejected during validation.",
                ]),
            .string(
                "workload_identity_provider",
                description: "Full Google Workload Identity provider resource name for keyless GitHub Actions authentication.",
                example: .string("projects/123456789/locations/global/workloadIdentityPools/github-actions/providers/github"),
                notes: [
                    "Must be paired with service_account_email.",
                    "Falls back to GOOGLE_WORKLOAD_IDENTITY_PROVIDER. The GitHub Actions job needs id-token: write permission.",
                ]),
            .string(
                "service_account_email",
                description: "Google service account to impersonate through Workload Identity Federation.",
                example: .string("firebase-distribution-ci@example.iam.gserviceaccount.com"),
                notes: [
                    "Must be paired with workload_identity_provider.",
                    "Falls back to GOOGLE_SERVICE_ACCOUNT_EMAIL.",
                ]),
            .boolean(
                "dry_run", description: "Validate options and the artifact, then report without uploading.",
                defaultValue: .bool(false)),
            .integer(
                "timeout_seconds",
                description: "How long to wait for the upload to finish processing.",
                defaultValue: .int(300)),
        ]
    }

    private static func firebaseAppDistributionExample() -> JSONValue? {
        workflowExample(
            action: "firebase-app-distribution",
            options: [
                "app_id": .string("${FIREBASE_IOS_QA_APP_ID}"),
                "artifact_path": .string("./build/staging-export/App.ipa"),
                "groups": .array([.string("qa-testers")]),
            ])
    }

    private static func validateBundleOptions() -> [SchemaField] {
        [
            .string(
                "aab_path", description: "Path to the .aab file to validate.",
                example: .string("./app/build/outputs/bundle/release/app-release.aab"),
                notes: [
                    "Optional. Inside a workflow run without aab_path or apk_path, the artifact an earlier archive or build step reported is validated; otherwise the conventional native Gradle, Flutter or React Native output path.",
                    "Wins over apk_path when both are set.",
                ]),
            .string(
                "apk_path", description: "Path to the .apk file to validate.",
                example: .string("./app/build/outputs/apk/release/app-release.apk")),
            .boolean(
                "fail_on_warnings", description: "Treat warnings as failures.", example: .bool(false)),
        ]
    }

    private static func validateBundleExample() -> JSONValue? {
        workflowExample(
            action: "validate_bundle",
            options: ["aab_path": .string("./app/build/outputs/bundle/release/app-release.aab")])
    }

    private static func workflowExample(action: String, options: [String: JSONValue]) -> JSONValue {
        .object([
            "action": .string(action),
            "options": .object(options),
        ])
    }
}
