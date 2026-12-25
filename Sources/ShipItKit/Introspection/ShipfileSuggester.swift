import Foundation

public struct ShipfileSuggester: Sendable {
    public init() {}

    public func suggest(goal: SuggestionGoal, from inspection: ProjectInspection) -> SuggestedShipfile {
        let suggestion = suggest(goal: goal, platform: inspection.detectedPlatform, from: inspection)
        return suggestion.addingPlatformWarning(
            PlatformDetection.warning(for: inspection.platformFinding, assuming: inspection.detectedPlatform))
    }

    public func suggest(
        goal: SuggestionGoal, platform: Platform, from inspection: ProjectInspection
    )
        -> SuggestedShipfile
    {
        if goal == .local, inspection.detectedBuildSystem == nil || inspection.detectedBuildSystem == .native,
            let package = inspection.swiftPackage
        {
            return suggestSwiftPackage(goal: goal, package: package, from: inspection)
        }
        switch platform {
        case .ios:
            switch inspection.detectedBuildSystem {
            case .flutter:
                return suggestFlutter(goal: goal, platform: .ios, from: inspection)
            case .reactNative:
                return suggestReactNative(goal: goal, platform: .ios, from: inspection)
            default:
                return suggestIOS(goal: goal, from: inspection)
            }
        case .android:
            switch inspection.detectedBuildSystem {
            case .flutter:
                return suggestFlutter(goal: goal, platform: .android, from: inspection)
            case .reactNative:
                return suggestReactNative(goal: goal, platform: .android, from: inspection)
            default:
                return suggestAndroid(goal: goal, from: inspection)
            }
        }
    }

    private func suggestIOS(
        goal: SuggestionGoal, from inspection: ProjectInspection
    )
        -> SuggestedShipfile
    {
        let app = inspection.suggestedAppConfig
        var missingValues: [SuggestedShipfile.MissingValue] = []
        var warnings = inspection.warnings

        if app.workspace == nil, app.project == nil {
            missingValues.append(
                .init(
                    keyPath: "app.workspace or app.project",
                    reason:
                        "No Xcode workspace or project was detected. Provide one if xcodebuild cannot resolve the app from the working directory.",
                    envVar: "SHIPIT_APP__WORKSPACE or SHIPIT_APP__PROJECT"))
        }
        if app.scheme == nil {
            missingValues.append(
                .init(
                    keyPath: "app.scheme", reason: "No shared runnable scheme was detected.",
                    envVar: "SHIPIT_APP__SCHEME"))
        }
        if app.bundleID == nil {
            missingValues.append(
                .init(
                    keyPath: "app.bundle_id",
                    reason: "Bundle identifier could not be inferred from Xcode build settings.",
                    envVar: "SHIPIT_APP__BUNDLE_ID"))
        }
        if app.teamID == nil {
            missingValues.append(
                .init(
                    keyPath: "app.team_id",
                    reason: "Development team could not be inferred from Xcode build settings.",
                    envVar: "SHIPIT_APP__TEAM_ID"))
        }

        // ASC credentials are only required for release, or for beta when a testflight/upload
        // step is present. The beta template generates a local-only workflow by default so
        // the user is not blocked before they confirm they want to upload.
        if goal == .release {
            missingValues.append(
                .init(
                    keyPath: "app_store_connect.key_id",
                    reason: "App Store Connect automation needs an API key.", envVar: "ASC_KEY_ID"))
            missingValues.append(
                .init(
                    keyPath: "app_store_connect.issuer_id",
                    reason: "App Store Connect automation needs an issuer ID.", envVar: "ASC_ISSUER_ID"))
            missingValues.append(
                .init(
                    keyPath: "app_store_connect.private_key or app_store_connect.key_path",
                    reason: "Provide exactly one private key source for App Store Connect.",
                    envVar: "ASC_PRIVATE_KEY or ASC_PRIVATE_KEY_PATH"))
        }

        // For the local goal, the test step is included but destinations are required.
        // Surface this as a missing value so the user knows they must fill it in before
        // running the workflow.
        if goal == .local {
            missingValues.append(
                .init(
                    keyPath: "workflows.local[test].options.destinations",
                    reason:
                        "Test destinations must be set to the simulators or devices available on your machine. Run `xcodebuild -showdestinations -scheme <scheme>` or `shipit ai session --goal local` to discover valid values. Remove the test step to skip testing.",
                    envVar: nil
                ))
        }

        if !inspection.existingShipfiles.isEmpty {
            warnings.append(
                "Existing Shipfile-like configs were found: \(inspection.existingShipfiles.joined(separator: ", "))."
            )
        }
        if !inspection.fastlaneFiles.isEmpty {
            warnings.append(
                "Fastlane files were detected. Review migrated lanes before replacing them with generated workflows."
            )
        }

        let yaml = renderIOSYAML(goal: goal, app: app, testPlan: suggestedTestPlan(from: inspection))
        return SuggestedShipfile(
            goal: goal, inspection: inspection, missingValues: missingValues, warnings: warnings,
            yaml: yaml)
    }

    private func suggestAndroid(
        goal: SuggestionGoal, from inspection: ProjectInspection
    )
        -> SuggestedShipfile
    {
        var missingValues: [SuggestedShipfile.MissingValue] = []
        var warnings = inspection.warnings

        if inspection.gradleFiles.isEmpty {
            missingValues.append(
                .init(
                    keyPath: "android.gradlew_path",
                    reason: "No Gradle wrapper or Gradle build files were detected.",
                    envVar: "SHIPIT_ANDROID__GRADLEW_PATH"
                ))
        }

        if inspection.suggestedAndroidPackageName == nil {
            missingValues.append(
                .init(
                    keyPath: "android.package_name",
                    reason: "Android package name could not be inferred from Gradle or AndroidManifest.xml.",
                    envVar: "SHIPIT_ANDROID__PACKAGE_NAME"
                ))
        }

        if goal == .beta || goal == .release {
            missingValues.append(
                .init(
                    keyPath: "android.keystore_path",
                    reason: "Signed release artifacts need a keystore path.",
                    envVar: "SHIPIT_ANDROID__KEYSTORE_PATH"
                ))
            missingValues.append(
                .init(
                    keyPath: "android.keystore_alias",
                    reason: "Signed release artifacts need a key alias.",
                    envVar: "SHIPIT_ANDROID__KEY_ALIAS"
                ))
            missingValues.append(
                .init(
                    keyPath: "android.keystore_password",
                    reason: "Keystore password should be supplied from the environment.",
                    envVar: "SHIPIT_ANDROID__KEYSTORE_PASSWORD"
                ))
            missingValues.append(
                .init(
                    keyPath: "android.key_password",
                    reason: "Signing key password should be supplied from the environment.",
                    envVar: "SHIPIT_ANDROID__KEY_PASSWORD"
                ))
        }

        if goal == .release {
            missingValues.append(
                .init(
                    keyPath: "environment.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON",
                    reason: "Google Play upload needs a service account JSON source.",
                    envVar: "GOOGLE_PLAY_SERVICE_ACCOUNT_JSON or GOOGLE_PLAY_SERVICE_ACCOUNT_JSON_PATH"
                ))
        }

        if !inspection.existingShipfiles.isEmpty {
            warnings.append(
                "Existing Shipfile-like configs were found: \(inspection.existingShipfiles.joined(separator: ", "))."
            )
        }

        let yaml = renderAndroidYAML(goal: goal, packageName: inspection.suggestedAndroidPackageName)
        return SuggestedShipfile(
            goal: goal, inspection: inspection, missingValues: missingValues, warnings: warnings,
            yaml: yaml)
    }

    private func suggestFlutter(
        goal: SuggestionGoal, platform: Platform, from inspection: ProjectInspection
    ) -> SuggestedShipfile {
        let missingValues: [SuggestedShipfile.MissingValue] = []
        var warnings = inspection.warnings

        if platform == .ios, goal == .beta || goal == .release {
            warnings.append(
                "Flutter iOS distribution requires a valid Apple Developer account and code signing configuration."
            )
        }

        let yaml = renderFlutterYAML(goal: goal, platform: platform)
        return SuggestedShipfile(
            goal: goal, inspection: inspection, missingValues: missingValues, warnings: warnings,
            yaml: yaml)
    }

    private func suggestReactNative(
        goal: SuggestionGoal, platform: Platform, from inspection: ProjectInspection
    ) -> SuggestedShipfile {
        var missingValues: [SuggestedShipfile.MissingValue] = []
        let warnings = inspection.warnings

        if goal == .beta || goal == .release {
            switch platform {
            case .ios:
                missingValues.append(
                    .init(
                        keyPath: "app.scheme",
                        reason: "React Native iOS archive requires an Xcode scheme for the generated project.",
                        envVar: "SHIPIT_APP__SCHEME"
                    ))
            case .android:
                missingValues.append(
                    .init(
                        keyPath: "android.keystore_path",
                        reason: "Signed release artifacts need a keystore path.",
                        envVar: "SHIPIT_ANDROID__KEYSTORE_PATH"
                    ))
            }
        }

        let yaml = renderReactNativeYAML(
            goal: goal, platform: platform, packageName: inspection.suggestedAndroidPackageName)
        return SuggestedShipfile(
            goal: goal, inspection: inspection, missingValues: missingValues, warnings: warnings,
            yaml: yaml)
    }

    private func renderFlutterYAML(goal: SuggestionGoal, platform: Platform) -> String {
        var lines: [String] = [
            "# Shipfile.yml — generated by `shipit generate`",
            "# Flutter project detected. Review before committing.",
            "# Generated for a single platform (`--platform \(platform.rawValue)`); run `shipit generate",
            "# --platform \(platform == .ios ? "android" : "ios")` from the same directory into a differently-named",
            "# Shipfile (e.g. `Shipfile.\(platform == .ios ? "android" : "ios").yml`) to cover the other platform.",
            "platform: \(platform.rawValue)",
            "",
            "\(platform.rawValue):",
            "  build_system: flutter",
        ]
        if platform == .android {
            lines.append("  # cli: { enabled: true, executable_path: android }")
        }
        lines.append(contentsOf: [
            "",
            "versioning:",
            "  strategy: sequential",
            "  # pubspec.yaml `version: X.Y.Z+B` is Flutter's source of truth; `flutter build`",
            "  # stamps the native projects from it.",
            "  source: pubspec",
            "",
            "workflows:",
        ])

        switch (goal, platform) {
        case (.local, _):
            lines.append(contentsOf: [
                "  local:",
                "    - action: lint",
                "    - action: test",
                "      # Optional: retry whole test runs for transient simulator/tool failures.",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: build",
            ])
        case (.beta, .ios):
            lines.append(contentsOf: [
                "  beta:",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    # Flutter iOS: archive produces build/ios/ipa/*.ipa directly (no export step needed).",
                "    # Uncomment testflight when App Store Connect credentials are configured:",
                "    # - action: testflight",
            ])
        case (.beta, .android):
            lines.append(contentsOf: [
                "  beta:",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    # - action: play-store",
                "    #   options: { track: internal }",
            ])
        case (.release, .ios):
            lines.append(contentsOf: [
                "  release:",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    - action: testflight",
            ])
        case (.release, .android):
            lines.append(contentsOf: [
                "  release:",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    - action: play-store",
                "      options: { track: production }",
            ])
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func renderReactNativeYAML(goal: SuggestionGoal, platform: Platform, packageName: String?) -> String {
        var lines: [String] = [
            "# Shipfile.yml — generated by `shipit generate`",
            "# React Native project detected. Place this file at the React Native project root",
            "# (the directory holding package.json) — not inside android/ or ios/.",
            "# Generated for a single platform (`--platform \(platform.rawValue)`); run `shipit generate",
            "# --platform \(platform == .ios ? "android" : "ios")` into a differently-named Shipfile",
            "# (e.g. `Shipfile.\(platform == .ios ? "android" : "ios").yml`) to cover the other platform.",
            "platform: \(platform.rawValue)",
            "",
        ]

        switch platform {
        case .ios:
            lines.append(contentsOf: [
                "app:",
                "  scheme: ${SHIPIT_APP__SCHEME}",
                "  bundle_id: ${SHIPIT_APP__BUNDLE_ID}",
                "  team_id: ${SHIPIT_APP__TEAM_ID}",
                "",
                "ios:",
                "  build_system: react_native",
                "",
                "code_signing:",
                "  type: automatic",
                "",
                "archive:",
                "  export_method: app-store",
                "  output_path: ./build/App.xcarchive",
                "",
                "export:",
                "  archive_path: ./build/App.xcarchive",
                "  output_directory: ./build/export",
                "",
                "versioning:",
                "  strategy: sequential",
                "  source: xcodeproj",
                "",
            ])
        case .android:
            lines.append(contentsOf: [
                "android:",
                "  build_system: react_native",
                "  # cli: { enabled: true, executable_path: android }",
                "  package_name: \(packageName ?? "${SHIPIT_ANDROID__PACKAGE_NAME}")",
                "  # gradlew_path / gradle_project_dir are left at their RN-aware defaults, which",
                "  # resolve to ./android from this Shipfile's directory. Do not set gradle_project_dir",
                "  # here — it only selects which gradlew script runs, not where Gradle looks for",
                "  # settings.gradle, so pointing it elsewhere will not relocate the build.",
                "  keystore_path: ${SHIPIT_ANDROID__KEYSTORE_PATH}",
                "  keystore_alias: ${SHIPIT_ANDROID__KEY_ALIAS}",
                "",
                "versioning:",
                "  strategy: sequential",
                "  source: gradle",
                "",
            ])
        }

        lines.append("workflows:")

        switch goal {
        case .local:
            lines.append(contentsOf: [
                "  local:",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: build",
            ])
        case .beta where platform == .ios:
            lines.append(contentsOf: [
                "  beta:",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    # RN iOS: build validates the bundle; archive + export produces the IPA.",
                "    - action: archive",
                "    - action: export",
                "    # - action: testflight",
            ])
        case .beta:
            lines.append(contentsOf: [
                "  beta:",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    # - action: play-store",
                "    #   options: { track: internal }",
            ])
        case .release where platform == .ios:
            lines.append(contentsOf: [
                "  release:",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    - action: export",
                "    - action: testflight",
            ])
        case .release:
            lines.append(contentsOf: [
                "  release:",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: archive",
                "    - action: play-store",
                "      options: { track: production }",
            ])
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// A test workflow for a Swift package. A package the host can build runs through `swift-test`; one that imports
    /// device-only frameworks (UIKit) runs through `test`, which drives `xcodebuild` on a simulator from the package
    /// directory. Test evidence is staged under the workflow's artifact root automatically, so no `artifacts:`
    /// declaration is needed for it.
    private func suggestSwiftPackage(
        goal: SuggestionGoal, package: SwiftPackageSummary, from inspection: ProjectInspection
    ) -> SuggestedShipfile {
        let retry = "infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }"
        var missing: [SuggestedShipfile.MissingValue] = []
        var warnings = inspection.warnings
        guard package.isHostTestable else {
            if package.testScheme == nil {
                missing.append(
                    .init(
                        keyPath: "workflows.tests[test].options.scheme",
                        reason: "Choose the package's test scheme (`xcodebuild -list` in the package directory lists them)."))
            }
            if let container = inspection.preferredContainer {
                warnings.append(
                    "\(container.path) is not used: app.project/app.workspace would apply to the package test step too. Test it from a separate workflow with its own Shipfile."
                )
            }
            let yaml = """
                platform: ios
                test_workflow: tests
                workflows:
                  tests:
                    - action: test
                      options:
                        scheme: \(package.testScheme ?? "${SHIPIT_APP__SCHEME}")
                        enable_code_coverage: true
                        rerun_failed_tests: { enabled: true, max_attempts: 2 }
                        \(retry)
                """
            return SuggestedShipfile(
                goal: goal, kind: .swiftPackage, inspection: inspection, missingValues: missing, warnings: warnings, yaml: yaml)
        }
        var yaml = """
            test_workflow: tests
            workflows:
              tests:
                - action: swift-test
                  options:
                    enable_code_coverage: true
                    rerun_failed_tests: { enabled: true, max_attempts: 2 }
                    \(retry)
            """
        let app = inspection.suggestedAppConfig
        if let container = app.workspace ?? app.project {
            let key = app.workspace == nil ? "project" : "workspace"
            yaml = "platform: ios\napp:\n  \(key): \(container)\n  scheme: \(app.scheme ?? "${SHIPIT_APP__SCHEME}")\n" + yaml
            yaml += "\n    - action: test\n      options:\n        \(retry)\n"
            if let plan = suggestedTestPlan(from: inspection) { yaml += "        test_plan: \(plan)\n" }
            if inspection.testPlans.count > 1 {
                missing.append(
                    .init(
                        keyPath: "workflows.tests[test].options.test_plan",
                        reason: "Choose a detected test plan or explicitly select compatible plans with test_plans."))
            }
            if app.scheme == nil { missing.append(.init(keyPath: "app.scheme", reason: "Choose the sample's test scheme.")) }
        }
        return SuggestedShipfile(
            goal: goal, kind: .swiftPackage, inspection: inspection, missingValues: missing, warnings: warnings, yaml: yaml)
    }

    private func suggestedTestPlan(from inspection: ProjectInspection) -> String? {
        guard inspection.testPlans.count == 1, let path = inspection.testPlans.first else { return nil }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private func renderIOSYAML(
        goal: SuggestionGoal, app: ProjectInspection.SuggestedAppConfig, testPlan: String?
    )
        -> String
    {
        let scheme = app.scheme ?? "MyApp"
        let archivePath = "./build/\(scheme).xcarchive"

        var lines: [String] = [
            "# Shipfile.yml — generated by `shipit generate`",
            "# Review detected values before committing this file.",
            "platform: ios",
            "",
            "app:",
        ]

        if let workspace = app.workspace {
            lines.append("  workspace: \(workspace)")
        } else if let project = app.project {
            lines.append("  project: \(project)")
        } else {
            lines.append("  # workspace: MyApp.xcworkspace")
            lines.append("  # project: MyApp.xcodeproj")
        }

        if let scheme = app.scheme {
            lines.append("  scheme: \(scheme)")
        } else {
            lines.append("  scheme: ${SHIPIT_APP__SCHEME}")
        }

        if let bundleID = app.bundleID {
            lines.append("  bundle_id: \(bundleID)")
        } else {
            lines.append("  bundle_id: ${SHIPIT_APP__BUNDLE_ID}")
        }

        if let teamID = app.teamID {
            lines.append("  team_id: \(teamID)")
        } else {
            lines.append("  team_id: ${SHIPIT_APP__TEAM_ID}")
        }

        if goal == .beta {
            lines.append(contentsOf: [
                "",
                "# App Store Connect credentials are only needed when you want to upload to TestFlight.",
                "# Uncomment this section and add a `testflight` step to the beta workflow when ready.",
                "# app_store_connect:",
                "#   key_id: ${ASC_KEY_ID}",
                "#   issuer_id: ${ASC_ISSUER_ID}",
                "#   key_path: ${ASC_PRIVATE_KEY_PATH}",
            ])
        } else if goal == .release {
            lines.append(contentsOf: [
                "",
                "app_store_connect:",
                "  key_id: ${ASC_KEY_ID}",
                "  issuer_id: ${ASC_ISSUER_ID}",
                "  key_path: ${ASC_PRIVATE_KEY_PATH}",
            ])
        }

        lines.append(contentsOf: [
            "",
            "code_signing:",
            "  type: automatic",
            "",
            "build:",
            "  configuration: Release",
            "  derived_data_path: ./DerivedData",
            "",
            "archive:",
            "  export_method: app-store",
            "  include_symbols: true",
            "  output_path: \(archivePath)",
            "",
            "export:",
            "  archive_path: \(archivePath)",
            "  output_directory: ./build/export",
        ])

        if goal == .release {
            lines.append(contentsOf: [
                "",
                "metadata:",
                "  directory: ./metadata",
                "  # After approval someone releases the version by hand. Set automatic_release to true to release it then.",
                "  automatic_release: false",
                "  # Set phased_release to true to roll the version out in phases once it is released.",
                "  phased_release: false",
            ])
        }

        lines.append(contentsOf: [
            "",
            "versioning:",
            "  strategy: sequential",
            "  source: xcodeproj",
            "",
            "workflows:",
        ])

        switch goal {
        case .local:
            lines.append(
                contentsOf: [
                    "  local:",
                    "    - action: build",
                    "    # Test step: set destinations to the simulators/devices you want to run on.",
                    "    # Run `xcodebuild -showdestinations -scheme <scheme>` to list valid values,",
                    "    # or use `shipit ai session --goal local` which discovers them automatically.",
                    "    # Remove this step to skip tests. With no explicit destination ShipIt discovers an available simulator.",
                    "    - action: test",
                    "      options:",
                    testPlan.map { "        test_plan: \"\($0)\"" },
                    "        destinations:",
                    "          # - \"platform=iOS Simulator,name=<SimulatorName>,OS=<Version>\"",
                    "        infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }",
                    "    - action: archive",
                    "    - action: export",
                ].compactMap { $0 })
        case .beta:
            lines.append(
                contentsOf: [
                    "  beta:",
                    "    # 1. Bump CFBundleVersion (integer build number) only — marketing version unchanged.",
                    "    - action: version",
                    "      options: { bump: build }",
                    "    - action: test",
                    "      options:",
                    testPlan.map { "        test_plan: \"\($0)\"" },
                    "        infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }",
                    "    - action: archive",
                    "    # 2. Export .ipa locally. No App Store Connect credentials required.",
                    "    - action: export",
                    "    # To upload to TestFlight, uncomment the app_store_connect section above and add:",
                    "    # - action: testflight",
                    "    #   options:",
                    "    #     groups: [\"Internal QA\"]",
                ].compactMap { $0 })
        case .release:
            lines.append(
                contentsOf: [
                    "  release:",
                    "    # Bump the marketing version (patch by default). Use ${RELEASE_BUMP} to",
                    "    # drive the component from CI (major|minor|patch|build).",
                    "    - action: version",
                    "      options: { bump: patch }   # or: { bump: ${RELEASE_BUMP} }",
                    "    - action: test",
                    "      options:",
                    testPlan.map { "        test_plan: \"\($0)\"" },
                    "        infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 }",
                    "    - action: archive",
                    "    - action: export",
                    "    - action: precheck",
                    "      options: { directory: ./metadata }",
                    "    - action: metadata",
                    "      options: { push: true }",
                    "    - action: upload",
                    "      # Waits for Apple to list and process the build (up to 60 minutes), then submits it.",
                    "      options: { submit_for_review: true }",
                    "    # Commit the version bump, then tag the released marketing version and push.",
                    "    # The tag step is skipped on build-only bumps (when version_changed is false).",
                    "    - action: git",
                    "      options: { operation: commit, commit_message: \"chore: release v{{version}} (build {{build_number}})\" }",
                    "    - action: git",
                    "      when: \"{{version_changed}}\"",
                    "      options: { operation: tag, tag_name: \"v{{version}}\" }",
                    "    - action: git",
                    "      options: { operation: push, push_tags: true }   # add `branch: main` when CI checks out a detached HEAD",
                ].compactMap { $0 })
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func renderAndroidYAML(goal: SuggestionGoal, packageName: String?) -> String {
        var lines: [String] = [
            "# Shipfile.yml — generated by `shipit generate`",
            "# Review detected values before committing this file.",
            "platform: android",
            "",
            "android:",
            "  # Optional preview tooling; Gradle/ADB remain the default when disabled.",
            "  # cli: { enabled: true, executable_path: android }",
            "  module: ${SHIPIT_ANDROID__MODULE}",
            "  build_variant: release",
            "  build_type: aab",
            "  package_name: \(packageName ?? "${SHIPIT_ANDROID__PACKAGE_NAME}")",
            "  gradlew_path: ./gradlew",
            "  keystore_path: ${SHIPIT_ANDROID__KEYSTORE_PATH}",
            "  keystore_alias: ${SHIPIT_ANDROID__KEY_ALIAS}",
            "  # Keep passwords in environment variables:",
            "  #   SHIPIT_ANDROID__KEYSTORE_PASSWORD",
            "  #   SHIPIT_ANDROID__KEY_PASSWORD",
            "  # Google Play credentials are only needed when uploading:",
            "  #   GOOGLE_PLAY_SERVICE_ACCOUNT_JSON or GOOGLE_PLAY_SERVICE_ACCOUNT_JSON_PATH",
            "",
            "versioning:",
            "  strategy: sequential",
            "  source: gradle",
            "",
            "workflows:",
        ]

        switch goal {
        case .local:
            lines.append(contentsOf: [
                "  local:",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    - action: build",
            ])
        case .beta:
            lines.append(contentsOf: [
                "  beta:",
                "    # Bump versionCode only — versionName unchanged.",
                "    - action: version",
                "      options: { bump: build }",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    # For instrumented Android tests, prefer explicit devices so ShipIt can boot the right AVD locally.",
                "    # - action: test",
                "    #   options:",
                "    #     kind: instrumented",
                "    #     scope: root",
                "    #     devices:",
                "    #       strategy: named_emulators",
                "    #       emulators: [\"Pixel_9_API_35\"]",
                "    #       prompt_locally: true",
                "    - action: archive",
                "    # Add this when you are ready to upload to Google Play:",
                "    # - action: play-store",
                "    #   options: { track: internal }",
            ])
        case .release:
            lines.append(contentsOf: [
                "  release:",
                "    # Bump the marketing version (patch by default). Use ${RELEASE_BUMP} to",
                "    # drive the component from CI (major|minor|patch|build).",
                "    - action: version",
                "      options: { bump: patch }   # or: { bump: ${RELEASE_BUMP} }",
                "    - action: lint",
                "    - action: test",
                "      options: { infrastructure_retry: { max_attempts: 3, initial_delay_seconds: 2, max_delay_seconds: 30 } }",
                "    # Add a second test step with `kind: instrumented` + explicit `devices` when this workflow should run emulator-backed Android tests.",
                "    - action: archive",
                "    - action: play-store",
                "      options: { track: production }",
                "    # Commit the version bump, then tag the released marketing version and push.",
                "    # The tag step is skipped on build-only bumps (when version_changed is false).",
                "    - action: git",
                "      options: { operation: commit, commit_message: \"chore: release v{{version}} (build {{build_number}})\" }",
                "    - action: git",
                "      when: \"{{version_changed}}\"",
                "      options: { operation: tag, tag_name: \"v{{version}}\" }",
                "    - action: git",
                "      options: { operation: push, push_tags: true }   # add `branch: main` when CI checks out a detached HEAD",
            ])
        }

        return lines.joined(separator: "\n") + "\n"
    }
}

extension SuggestedShipfile {
    /// Appends the warning that the platform was guessed. A package test workflow has no platform to guess.
    public func addingPlatformWarning(_ warning: String?) -> SuggestedShipfile {
        guard kind != .swiftPackage, let warning else { return self }
        return SuggestedShipfile(
            goal: goal, kind: kind, inspection: inspection, missingValues: missingValues,
            warnings: warnings + [warning], yaml: yaml)
    }
}
