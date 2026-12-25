import Foundation
import MobileCore
import Testing

@testable import ShipItKit

// Direct, rule-by-rule coverage for the semantic validation rules in
// `ActionValidationRules.swift`. These are otherwise only exercised indirectly
// through `ShipfileValidator`.

private func makeContext(
    options: [String: JSONValue] = [:],
    config: ResolvedConfig = ResolvedConfig(),
    stepIndex: Int = 0,
    allSteps: [WorkflowStepConfig] = []
) -> ActionValidationContext {
    ActionValidationContext(
        options: options,
        stepIndex: stepIndex,
        allSteps: allSteps,
        config: config
    )
}

/// Evaluates a rule set and returns the first issue produced (respecting platform scope).
private func firstIssue(
    _ rules: [ActionValidationRule],
    _ context: ActionValidationContext
) -> ValidationIssue? {
    rules.lazy.compactMap { $0.evaluate(context: context) }.first
}

@Suite("ActionValidationRules — cross-platform")
struct ActionValidationRulesCrossPlatformTests {

    // MARK: requiresScheme (BuildAction / TestAction / ArchiveAction)

    @Test("requiresScheme errors when neither option nor app.scheme is present (iOS)")
    func requiresSchemeErrors() {
        let issue = firstIssue(BuildAction.validationRules, makeContext(config: ResolvedConfig(platform: .ios)))
        #expect(issue?.severity == .error)
        #expect(issue?.path == ".options.scheme")
    }

    @Test("requiresScheme passes when app.scheme is configured")
    func requiresSchemePassesWithConfig() {
        let issue = firstIssue(
            BuildAction.validationRules,
            makeContext(config: ResolvedConfig(appScheme: "App", platform: .ios))
        )
        #expect(issue == nil)
    }

    @Test("requiresScheme passes when scheme is set at the step level")
    func requiresSchemePassesWithOption() {
        let issue = firstIssue(
            BuildAction.validationRules,
            makeContext(options: ["scheme": .string("App")], config: ResolvedConfig(platform: .ios))
        )
        #expect(issue == nil)
    }

    @Test("requiresScheme is skipped on android (platform scope)")
    func requiresSchemeSkippedOnAndroid() {
        let issue = firstIssue(
            BuildAction.validationRules,
            makeContext(config: ResolvedConfig(platform: .android))
        )
        #expect(issue == nil)
    }

    // MARK: VersionAction

    @Test("version bump=set requires an explicit version")
    func versionSetRequiresVersion() {
        let issue = firstIssue(VersionAction.validationRules, makeContext(options: ["bump": .string("set")]))
        #expect(issue?.severity == .error)
        #expect(issue?.path == ".options.version")
    }

    @Test("version bump=set passes when a version is supplied")
    func versionSetPassesWithVersion() {
        let issue = firstIssue(
            VersionAction.validationRules,
            makeContext(options: ["bump": .string("set"), "version": .string("1.2.3")])
        )
        #expect(issue == nil)
    }

    @Test("version bump=patch does not require a version")
    func versionPatchPasses() {
        let issue = firstIssue(VersionAction.validationRules, makeContext(options: ["bump": .string("patch")]))
        #expect(issue == nil)
    }

    // MARK: NotifyAction

    @Test("notify with no destination warns about being a no-op")
    func notifyNoDestinationWarns() {
        let issue = firstIssue(NotifyAction.validationRules, makeContext())
        #expect(issue?.severity == .warning)
    }

    @Test("notify with a webhook_url passes")
    func notifyWithWebhookPasses() {
        let issue = firstIssue(
            NotifyAction.validationRules,
            makeContext(options: ["webhook_url": .string("https://hooks.example.com/x")])
        )
        #expect(issue == nil)
    }

    // MARK: GitAction

    @Test("git tag requires tag_name")
    func gitTagRequiresName() {
        let issue = firstIssue(GitAction.validationRules, makeContext(options: ["operation": .string("tag")]))
        #expect(issue?.path == ".options.tag_name")
    }

    @Test("git commit requires commit_message")
    func gitCommitRequiresMessage() {
        let issue = firstIssue(GitAction.validationRules, makeContext(options: ["operation": .string("commit")]))
        #expect(issue?.path == ".options.commit_message")
    }

    @Test("git tag passes when tag_name is supplied")
    func gitTagPasses() {
        let issue = firstIssue(
            GitAction.validationRules,
            makeContext(options: ["operation": .string("tag"), "tag_name": .string("v1.0.0")])
        )
        #expect(issue == nil)
    }
}

#if os(macOS)
@Suite("ActionValidationRules — metadata direction")
struct MetadataDirectionValidationTests {
    private func issue(_ options: [String: JSONValue]) -> ValidationIssue? {
        firstIssue(
            MetadataAction.validationRules,
            makeContext(options: options, config: ResolvedConfig(bundleID: "com.example.app", platform: .ios))
        )
    }

    @Test("pull and push together is an error at .options")
    func pullAndPush() {
        let found = issue(["pull": .bool(true), "push": .bool(true)])
        #expect(found?.severity == .error)
        #expect(found?.path == ".options")
    }

    @Test("pull false without push is an error at .options")
    func nothingSelected() {
        let found = issue(["pull": .bool(false)])
        #expect(found?.severity == .error)
        #expect(found?.path == ".options")
    }

    @Test("unexpanded string values are skipped")
    func stringsSkipped() {
        #expect(issue(["pull": .string("${PULL}"), "push": .bool(true)]) == nil)
        #expect(issue(["push": .string("{{param.push}}"), "pull": .bool(false)]) == nil)
    }

    @Test("a plain push passes")
    func pushPasses() {
        #expect(issue(["push": .bool(true), "submit_for_review": .bool(true)]) == nil)
    }
}

@Suite("ActionValidationRules — play-store")
struct ActionValidationRulesPlayStoreTests {

    private func issues(
        _ options: [String: JSONValue],
        config: ResolvedConfig = ResolvedConfig(platform: .android)
    ) -> [ValidationIssue] {
        let context = makeContext(options: options, config: config)
        return PlayStoreAction.validationRules.compactMap { $0.evaluate(context: context) }
    }

    @Test("a missing or blank track is an error")
    func trackRequired() {
        #expect(issues([:]).contains { $0.path == ".options.track" && $0.severity == .error })
        #expect(issues(["track": .string("  ")]).contains { $0.path == ".options.track" })
        #expect(issues(["track": .string("internal")]).isEmpty)
    }

    @Test("an unresolved track placeholder is skipped")
    func trackPlaceholderSkipped() {
        #expect(issues(["track": .string("${PLAY_TRACK}")]).isEmpty)
        #expect(issues(["track": .string("{{param.track}}")]).isEmpty)
    }

    @Test("an unset variable in the release notes or name is a warning")
    func unsetVariables() {
        let notes = issues(["track": .string("beta"), "release_notes": .object(["en-US": .string("${NOTES}"), "fr-FR": .string("Bon")])])
        #expect(notes.map(\.severity) == [.warning])
        #expect(notes.first?.path == ".options.release_notes")
        #expect(notes.first?.message.contains("NOTES") == true)
        let name = issues(["track": .string("beta"), "release_name": .string("${NAME}")])
        #expect(name.map(\.path) == [".options.release_name"])
        #expect(issues(["track": .string("beta"), "release_name": .string("{{version}}")]).isEmpty)
    }

    @Test("an unset variable in the Firebase release notes is a warning")
    func unsetFirebaseVariables() {
        let options: [String: JSONValue] = [
            "app_id": .string("${APP_ID}"), "artifact_path": .string("App.ipa"), "groups": .array([.string("qa")]),
            "release_notes": .string("Fixes: ${NOTES}"),
        ]
        let context = makeContext(options: options, config: ResolvedConfig(platform: .ios))
        let found = FirebaseAppDistributionAction.validationRules.compactMap { $0.evaluate(context: context) }
        #expect(found.map(\.severity) == [.warning])
        #expect(found.first?.path == ".options.release_notes")
    }

    @Test("rollout_fraction outside the open interval is an error for ints and doubles")
    func rolloutOutOfRange() {
        for value: JSONValue in [.int(0), .int(1), .double(0), .double(1), .double(1.5), .double(-0.1)] {
            let found = issues(["track": .string("beta"), "rollout_fraction": value])
            #expect(
                found.contains { $0.path == ".options.rollout_fraction" && $0.severity == .error },
                "expected an error for \(value)")
        }
    }

    @Test("rollout_fraction strictly between 0 and 1 passes")
    func rolloutValid() {
        #expect(issues(["track": .string("beta"), "rollout_fraction": .double(0.1)]).isEmpty)
    }

    @Test("an unresolved rollout_fraction placeholder is skipped")
    func rolloutPlaceholderSkipped() {
        #expect(issues(["track": .string("beta"), "rollout_fraction": .string("${ROLLOUT}")]).isEmpty)
    }

    @Test("a configured android.rollout_fraction is checked when the step has none")
    func configuredRolloutChecked() {
        let invalid = ResolvedConfig(platform: .android, androidRolloutFraction: 1.0)
        #expect(
            issues(["track": .string("beta")], config: invalid).contains {
                $0.path == ".options.rollout_fraction"
            })
        let overridden = issues(
            ["track": .string("beta"), "rollout_fraction": .double(0.2)], config: invalid)
        #expect(overridden.isEmpty)
    }

    @Test("aab_path together with apk_path is an error")
    func bothArtifacts() {
        let found = issues([
            "track": .string("beta"), "aab_path": .string("a.aab"), "apk_path": .string("a.apk"),
        ])
        #expect(found.contains { $0.message.contains("mutually exclusive") })
        #expect(issues(["track": .string("beta"), "aab_path": .string("a.aab")]).isEmpty)
    }

    @Test("play-store rules are registered for validate yml")
    func registered() {
        #expect(!BuiltInValidationRules.rules(for: PlayStoreAction.name).isEmpty)
    }
}

@Suite("ActionValidationRules — iOS-only actions")
struct ActionValidationRulesIOSTests {

    private let ios = ResolvedConfig(platform: .ios)

    // MARK: ExportAction

    @Test("export errors when no archive path is resolvable")
    func exportRequiresArchivePath() {
        let issue = firstIssue(ExportAction.validationRules, makeContext(config: ios))
        #expect(issue?.severity == .error)
        #expect(issue?.path == ".options.archive_path")
    }

    @Test("export needs no path when it and the archive step share the scheme's default path")
    func exportUsesSchemeDefault() {
        func issue(archive: [String: JSONValue]?) -> ValidationIssue? {
            let steps = [
                WorkflowStepConfig(action: "archive", options: archive.map(JSONValue.object)), WorkflowStepConfig(action: "export"),
            ]
            return firstIssue(
                ExportAction.validationRules,
                makeContext(config: ResolvedConfig(appScheme: "ExampleApp", platform: .ios), stepIndex: 1, allSteps: steps))
        }
        #expect(issue(archive: nil) == nil)
        #expect(issue(archive: ["export_method": .string("app-store")]) == nil)
        // The archive goes somewhere the export step would not look.
        #expect(issue(archive: ["output_path": .string("./dist/App.xcarchive")])?.path == ".options.archive_path")
        #expect(issue(archive: ["scheme": .string("Other")])?.path == ".options.archive_path")
    }

    @Test("export reads where the archive step wrote, also when a custom action wraps that step")
    func exportFollowsWrappedArchive() {
        func issue(_ options: [String: JSONValue], archiveOutputPath: String? = nil) -> ValidationIssue? {
            let custom = CustomActionConfig(steps: [.init(action: "archive", options: .object(options))])
            let config = ResolvedConfig(
                appScheme: "ExampleApp", archiveOutputPath: archiveOutputPath, customActions: ["pack": custom], platform: .ios)
            return firstIssue(
                ExportAction.validationRules,
                makeContext(config: config, stepIndex: 1, allSteps: [.init(action: "pack"), .init(action: "export")]))
        }
        #expect(issue([:]) == nil)
        #expect(issue(["scheme": .string("ExampleApp")]) == nil)
        #expect(issue(["output_path": .string("dist/App.xcarchive")])?.path == ".options.archive_path")
        #expect(issue(["scheme": .string("Other")])?.message.contains("Other.xcarchive") == true)
        // A configured path is used by both steps, unless the archive step overrides it.
        #expect(issue(["scheme": .string("Other")], archiveOutputPath: "/work/dist/App.xcarchive") == nil)
        #expect(issue(["output_path": .string("./dist/App.xcarchive")], archiveOutputPath: "/work/dist/App.xcarchive") == nil)
        #expect(issue(["output_path": .string("./new/App.xcarchive")], archiveOutputPath: "/work/dist/App.xcarchive") != nil)
    }

    @Test("A Flutter workflow has no export step, whatever paths are set")
    func flutterExport() {
        let config = ResolvedConfig(appScheme: "Runner", platform: .ios, iosBuildSystem: .flutter)
        let issue = firstIssue(
            ExportAction.validationRules, makeContext(options: ["archive_path": .string("a.xcarchive")], config: config))
        #expect(issue?.severity == .error)
        #expect(issue?.message.contains("Remove 'export'") == true)
    }

    @Test("export passes when archive_path option is present")
    func exportPassesWithOption() {
        let issue = firstIssue(
            ExportAction.validationRules,
            makeContext(options: ["archive_path": .string("./build/App.xcarchive")], config: ios)
        )
        #expect(issue == nil)
    }

    // MARK: UploadAction

    @Test("upload errors when bundle_id is missing")
    func uploadRequiresBundleID() {
        let issue = firstIssue(UploadAction.validationRules, makeContext(config: ios))
        #expect(issue?.severity == .error)
    }

    @Test("upload errors when there is no ipa_path and no export context")
    func uploadRequiresIPAOrExport() {
        let config = ResolvedConfig(bundleID: "com.example.app", platform: .ios)
        let issue = firstIssue(UploadAction.validationRules, makeContext(config: config))
        #expect(issue?.path == ".options.ipa_path")
    }

    @Test("upload passes when a previous export step exists")
    func uploadPassesWithPriorExportStep() {
        let config = ResolvedConfig(bundleID: "com.example.app", platform: .ios)
        let steps = [
            WorkflowStepConfig(action: "export"),
            WorkflowStepConfig(action: "upload"),
        ]
        let issue = firstIssue(
            UploadAction.validationRules,
            makeContext(config: config, stepIndex: 1, allSteps: steps)
        )
        #expect(issue == nil)
    }

    // MARK: SignAction

    @Test("sign sync requires git_url")
    func signSyncRequiresGitURL() {
        let issue = firstIssue(
            SignAction.validationRules,
            makeContext(options: ["operation": .string("sync")], config: ios)
        )
        #expect(issue?.path == ".options.git_url")
    }

    @Test("sign import requires p12_path and provisioning_profile_path")
    func signImportRequiresAssets() {
        // With git_url provided so the first rule passes, the import-specific rules fire.
        let issue = firstIssue(
            SignAction.validationRules,
            makeContext(
                options: ["operation": .string("import"), "git_url": .string("git@example.com:certs.git")],
                config: ios
            )
        )
        #expect(issue?.path == ".options.p12_path")
    }

    @Test("sign cleanup needs no git_url")
    func signCleanupPasses() {
        let issue = firstIssue(
            SignAction.validationRules,
            makeContext(options: ["operation": .string("cleanup")], config: ios)
        )
        #expect(issue == nil)
    }

    // MARK: SnapshotAction

    @Test("snapshot requires a scheme")
    func snapshotRequiresScheme() {
        let issue = firstIssue(
            SnapshotAction.validationRules,
            makeContext(options: ["devices": .array([.string("iPhone 16")])], config: ios)
        )
        #expect(issue?.path == ".options.scheme")
    }

    @Test("snapshot requires at least one device")
    func snapshotRequiresDevice() {
        let config = ResolvedConfig(appScheme: "App", platform: .ios)
        let issue = firstIssue(SnapshotAction.validationRules, makeContext(config: config))
        #expect(issue?.path == ".options.devices")
    }

    @Test("snapshot passes with scheme and devices")
    func snapshotPasses() {
        let config = ResolvedConfig(appScheme: "App", platform: .ios)
        let issue = firstIssue(
            SnapshotAction.validationRules,
            makeContext(options: ["devices": .array([.string("iPhone 16")])], config: config)
        )
        #expect(issue == nil)
    }

    // MARK: ProvisionAction

    @Test("provision createAppId requires bundle_id")
    func provisionCreateAppIdRequiresBundleID() {
        let issue = firstIssue(
            ProvisionAction.validationRules,
            makeContext(options: ["operation": .string("createAppId")], config: ios)
        )
        #expect(issue?.path == ".options.bundle_id")
    }

    @Test("provision registerDevices requires at least one UDID")
    func provisionRegisterDevicesRequiresUDID() {
        let issue = firstIssue(
            ProvisionAction.validationRules,
            makeContext(options: ["operation": .string("registerDevices")], config: ios)
        )
        #expect(issue?.path == ".options.device_udids")
    }

    // MARK: DsymAction

    @Test("dsym upload requires dsym_path")
    func dsymUploadRequiresPath() {
        let issue = firstIssue(
            DsymAction.validationRules,
            makeContext(options: ["operation": .string("upload")], config: ios)
        )
        #expect(issue?.path == ".options.dsym_path")
    }

    @Test("dsym upload passes when dsym_path and upload_url are supplied")
    func dsymUploadPasses() {
        let issue = firstIssue(
            DsymAction.validationRules,
            makeContext(
                options: [
                    "operation": .string("upload"),
                    "dsym_path": .string("./App.dSYM"),
                    "upload_url": .string("https://upload.example.com"),
                ],
                config: ios
            )
        )
        #expect(issue == nil)
    }

    // MARK: Review submission order and phased release

    private let reviewConfig = ResolvedConfig(bundleID: "com.example.app", platform: .ios)

    @Test("A metadata submission after uploads needs exactly one build that is not submitted yet")
    func metadataSubmitAfterUploads() {
        func issue(
            after steps: [WorkflowStepConfig], submits: Bool = true, config: ResolvedConfig? = nil
        ) -> ValidationIssue? {
            let options: [String: JSONValue] = ["push": .bool(true), "submit_for_review": .bool(submits)]
            return firstIssue(
                MetadataAction.validationRules,
                makeContext(
                    options: options, config: config ?? reviewConfig, stepIndex: steps.count,
                    allSteps: steps + [.init(action: "metadata", options: .object(options))]))
        }
        let skipping = JSONValue.object(["skip_waiting_for_build_processing": .bool(true)])
        #expect(issue(after: [.init(action: "upload")]) == nil)
        #expect(issue(after: [.init(action: "testflight")]) == nil)
        #expect(issue(after: [.init(action: "archive")]) == nil)
        #expect(issue(after: [.init(action: "upload"), .init(action: "testflight")], submits: false) == nil)

        let two = issue(after: [.init(action: "upload"), .init(action: "testflight")])
        #expect(two?.severity == .error)
        #expect(two?.path == ".options.submit_for_review")
        #expect(issue(after: [.init(action: "testflight", options: skipping)])?.severity == .error)
        let inherits = ResolvedConfig(bundleID: "com.example.app", submitForReview: true, platform: .ios)
        #expect(issue(after: [.init(action: "upload")], config: inherits)?.message.contains("already") == true)
    }

    @Test("TestFlight settings App Store Connect would refuse are errors before a run")
    func testFlightSettings() {
        func issue(_ options: [String: JSONValue], _ config: ResolvedConfig? = nil) -> ValidationIssue? {
            firstIssue(
                TestFlightAction.validationRules,
                makeContext(options: options.merging(["ipa": .string("a.ipa")]) { $1 }, config: config ?? reviewConfig))
        }
        #expect(issue(["changelog": .string(" ")])?.path == ".options.changelog")
        let unset = issue(["changelog": .string("Fixes: ${NOTES}")])
        #expect(unset?.severity == .warning)
        #expect(unset?.message.contains("NOTES") == true)
        #expect(issue(["distribute_external": .bool(true)])?.message.contains("external group") == true)
        #expect(issue(["distribute_external": .bool(true), "groups": .array([.string("Public")])]) == nil)
        let external = ResolvedConfig(bundleID: "com.example.app", distributeExternal: true, platform: .ios)
        #expect(issue([:], external) != nil)
    }

    @Test("An upload after a submission is not told to move the metadata step behind it")
    func submissionBeforeUploadAdvice() {
        let steps: [WorkflowStepConfig] = [
            .init(action: "metadata", options: .object(["push": .bool(true), "submit_for_review": .bool(true)])),
            .init(action: "upload"),
        ]
        let issue = firstIssue(
            UploadAction.validationRules,
            makeContext(options: ["ipa_path": .string("a.ipa")], config: reviewConfig, stepIndex: 1, allSteps: steps))
        #expect(issue?.severity == .error)
        #expect(issue?.message.contains("Set submit_for_review on an upload step") == true)
        #expect(issue?.message.contains("move the metadata step") == false)
    }

    @Test("A phased release that waits for a person warns, on upload and on metadata")
    func phasedReleaseWithoutAutomaticRelease() {
        func upload(_ options: [String: JSONValue], _ config: ResolvedConfig) -> ValidationIssue? {
            firstIssue(
                UploadAction.validationRules,
                makeContext(options: options.merging(["ipa_path": .string("a.ipa")]) { current, _ in current }, config: config))
        }
        func metadata(_ options: [String: JSONValue], _ config: ResolvedConfig) -> ValidationIssue? {
            firstIssue(
                MetadataAction.validationRules,
                makeContext(options: options.merging(["push": .bool(true)]) { current, _ in current }, config: config))
        }
        let submit: [String: JSONValue] = ["submit_for_review": .bool(true)]
        let phased: [String: JSONValue] = ["submit_for_review": .bool(true), "phased_release": .bool(true)]
        let automatic = ResolvedConfig(bundleID: "com.example.app", automaticRelease: true, platform: .ios)
        let inherited = ResolvedConfig(
            bundleID: "com.example.app", submitForReview: true, phasedRelease: true, platform: .ios)

        for warning in [upload(phased, reviewConfig), upload([:], inherited), metadata(phased, reviewConfig), metadata(submit, inherited)] {
            #expect(warning?.severity == .warning)
            #expect(warning?.message.contains("automatic_release") == true)
        }
        #expect(upload(phased, automatic) == nil)
        #expect(metadata(phased, automatic) == nil)
        #expect(metadata(phased.merging(["automatic_release": .bool(true)]) { $1 }, reviewConfig) == nil)
        #expect(upload(submit, reviewConfig) == nil)
        #expect(upload(["phased_release": .bool(true)], reviewConfig) == nil, "nothing is submitted")
        #expect(metadata([:], inherited) == nil, "a push does not inherit the submission")
    }
}
#endif
