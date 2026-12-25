import Foundation
import MobileCore

// MARK: - Built-in semantic validation rules
//
// Each action declares its validation rules as a static property so they can be
// passed to `descriptor(for:validationRules:)` at registration time.
//
// Rules are evaluated by `ShipfileValidator` for every workflow step that
// references the action.  Platform-scoped rules are skipped automatically when
// the resolved platform does not match.
//
// Helpers at the bottom of this file are shared across multiple rule sets.

// MARK: BuildAction

extension BuildAction {
    public static var validationRules: [ActionValidationRule] {
        [
            .requiresScheme(for: [.ios])
        ]
    }
}

// MARK: TestAction

extension TestAction {
    public static var validationRules: [ActionValidationRule] {
        [
            .requiresScheme(for: [.ios])
        ]
    }
}

// MARK: CoverageAction and TestResultsAction

extension CoverageAction {
    public static var validationRules: [ActionValidationRule] { [.requiresResultBundle] }
}

extension TestResultsAction {
    public static var validationRules: [ActionValidationRule] { [.requiresResultBundle] }
}

// MARK: SwiftLintAction

extension SwiftLintAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule { ctx in
                guard case .bool(true) = ctx.options["only_paths"],
                    ctx.options["paths"]?.arrayValue?.isEmpty ?? true
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.paths",
                    message: "swiftlint with only_paths needs at least one path to lint.")
            }
        ]
    }
}

// MARK: ArchiveAction

extension ArchiveAction {
    public static var validationRules: [ActionValidationRule] {
        [
            .requiresScheme(for: [.ios])
        ]
    }
}

// MARK: ExportAction

#if os(macOS)
extension ExportAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.config.iosBuildSystem != .flutter else {
                    return ValidationIssue(severity: .error, path: "$", message: ExportAction.flutterNeedsNoExport)
                }
                guard ctx.options["archive_path"]?.stringValue == nil, ctx.config.exportArchivePath == nil else { return nil }
                func defaultPath(_ scheme: String) -> String { "./build/\(scheme).xcarchive" }
                guard let expected = ctx.config.archiveOutputPath ?? ctx.config.appScheme.map(defaultPath) else {
                    return ValidationIssue(
                        severity: .error,
                        path: ".options.archive_path",
                        message:
                            "Export requires an archive path: archive_path on the step, export.archive_path, archive.output_path or app.scheme."
                    )
                }
                // The archive step can write somewhere else, and an archive of an earlier run may be at the expected path.
                let archive = ctx.precedingSteps.last { $0.action == "archive" }?.options?.objectValue ?? [:]
                let written =
                    archive["output_path"]?.stringValue ?? ctx.config.archiveOutputPath
                    ?? archive["scheme"]?.stringValue.map(defaultPath) ?? expected
                guard !isSamePath(written, expected) else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.archive_path",
                    message:
                        "The archive step writes \(written), but export would read \(expected). Set archive_path: \(written) on the export step."
                )
            }
        ]
    }
}

// MARK: UploadAction

extension UploadAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.config.bundleID == nil else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: "$",
                    message: "This action requires app.bundle_id or SHIPIT_APP__BUNDLE_ID.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard
                    ctx.options["ipa_path"]?.stringValue == nil,
                    !ctx.hasExportContext
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.ipa_path",
                    message: ctx.hasUnexportedArchive
                        ? unexportedArchiveMessage
                        : "Upload needs `ipa_path`, a previous export step, or an IPA already present in the export output directory.")
            },
            .submissionFollowsUpload,
            .phasedReleaseNeedsRelease(inheritsSubmission: true),
        ]
    }
}

// MARK: TestFlightAction

extension TestFlightAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.config.bundleID == nil else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: "$",
                    message: "This action requires app.bundle_id or SHIPIT_APP__BUNDLE_ID.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard
                    ctx.options["ipa"]?.stringValue == nil,
                    !ctx.hasExportContext
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.ipa",
                    message: ctx.hasUnexportedArchive
                        ? unexportedArchiveMessage
                        : "TestFlight needs `ipa`, a previous export step, or an IPA already present in the export output directory.")
            },
            .submissionFollowsUpload,
            ActionValidationRule(platforms: [.ios]) { ctx in
                let changelog: String?
                switch ctx.options["changelog"] {
                case nil, .null?: changelog = ctx.config.testFlightChangelog
                case .string(let text)?: changelog = text
                default: return nil
                }
                // CI may set the variable, so this is an error only when the step runs.
                if let reason = TestFlightAction.unsetVariables(in: changelog) {
                    return ValidationIssue(severity: .warning, path: ".options.changelog", message: reason)
                }
                guard let changelog, !isUnresolvedPlaceholder(changelog),
                    let reason = TestFlightAction.changelogError(changelog)
                else { return nil }
                return ValidationIssue(severity: .error, path: ".options.changelog", message: reason)
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                let external: Bool
                switch ctx.options["distribute_external"] {
                case nil, .null?: external = ctx.config.distributeExternal
                case .bool(let value)?: external = value
                default: return nil
                }
                let hasGroups: Bool
                switch ctx.options["groups"] {
                case nil, .null?: hasGroups = !ctx.config.testFlightGroups.isEmpty
                case .array(let groups)?: hasGroups = !groups.isEmpty
                default: return nil
                }
                guard external, !hasGroups else { return nil }
                return ValidationIssue(severity: .error, path: ".options", message: TestFlightAction.externalWithoutGroups)
            },
            // Apple only distributes a processed build, so the two settings contradict each other.
            ActionValidationRule(platforms: [.ios]) { ctx in
                let skips: Bool
                switch ctx.options["skip_waiting_for_build_processing"] {
                case nil, .null?: skips = ctx.config.skipWaitingForBuildProcessing
                case .bool(let value)?: skips = value
                default: return nil
                }
                let hasGroups: Bool
                switch ctx.options["groups"] {
                case nil, .null?: hasGroups = !ctx.config.testFlightGroups.isEmpty
                case .array(let groups)?: hasGroups = !groups.isEmpty
                default: return nil
                }
                guard skips, hasGroups else { return nil }
                return ValidationIssue(severity: .error, path: ".options", message: TestFlightAction.skippedProcessingWithGroups)
            },
        ]
    }
}

// MARK: MetadataAction

extension MetadataAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.config.bundleID == nil else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: "$",
                    message: "This action requires app.bundle_id or SHIPIT_APP__BUNDLE_ID.")
            },
            ActionValidationRule { ctx in
                func flag(_ key: String) -> Bool?? {
                    switch ctx.options[key] {
                    case nil: return .some(nil)
                    case .bool(let value)?: return .some(value)
                    default: return nil
                    }
                }
                guard let pull = flag("pull"), let push = flag("push"), let submit = flag("submit_for_review")
                else { return nil }
                guard
                    let reason = MetadataPlan.directionError(pull: pull, push: push, submitForReview: submit)
                else { return nil }
                return ValidationIssue(severity: .error, path: ".options", message: reason)
            },
            .submissionHasOneBuild,
            .phasedReleaseNeedsRelease(inheritsSubmission: false),
        ]
    }
}

// MARK: SignAction

extension SignAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                let operation = ctx.options["operation"]?.stringValue ?? ""
                guard ["sync", "import", "init"].contains(operation) else { return nil }
                guard
                    ctx.options["git_url"]?.stringValue == nil,
                    ctx.config.codeSigningGitUrl == nil
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.git_url",
                    message: "This sign operation requires git_url or code_signing.git_url.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.options["operation"]?.stringValue == "import" else { return nil }
                guard ctx.options["p12_path"]?.stringValue == nil else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.p12_path",
                    message: "sign import requires p12_path.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.options["operation"]?.stringValue == "import" else { return nil }
                guard ctx.options["provisioning_profile_path"]?.stringValue == nil else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.provisioning_profile_path",
                    message: "sign import requires provisioning_profile_path.")
            },
        ]
    }
}

// MARK: SnapshotAction

extension SnapshotAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard
                    ctx.options["scheme"]?.stringValue == nil,
                    ctx.config.screenshotScheme == nil,
                    ctx.config.appScheme == nil
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.scheme",
                    message: "Snapshot requires screenshots.scheme, app.scheme, or a step-level scheme.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                let devices = ctx.options["devices"]?.arrayValue ?? []
                guard devices.isEmpty && ctx.config.screenshotDevices.isEmpty else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.devices",
                    message: "Snapshot requires at least one device.")
            },
        ]
    }
}

// MARK: ProvisionAction

extension ProvisionAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.options["operation"]?.stringValue == "createAppId" else { return nil }
                guard ctx.options["bundle_id"]?.stringValue == nil, ctx.config.bundleID == nil else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.bundle_id",
                    message: "createAppId requires bundle_id or app.bundle_id.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.options["operation"]?.stringValue == "registerDevices" else { return nil }
                let udids = ctx.options["device_udids"]?.arrayValue ?? []
                guard udids.isEmpty else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.device_udids",
                    message: "registerDevices requires at least one device UDID.")
            },
        ]
    }
}

// MARK: DsymAction

extension DsymAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.options["operation"]?.stringValue == "upload" else { return nil }
                guard ctx.options["dsym_path"]?.stringValue == nil else { return nil }
                return ValidationIssue(severity: .error, path: ".options.dsym_path", message: "dSYM upload requires dsym_path.")
            },
            ActionValidationRule(platforms: [.ios]) { ctx in
                guard ctx.options["operation"]?.stringValue == "upload" else { return nil }
                guard ctx.options["upload_url"]?.stringValue == nil else { return nil }
                return ValidationIssue(severity: .error, path: ".options.upload_url", message: "dSYM upload requires upload_url.")
            },
        ]
    }
}
#endif

// MARK: GitAction

extension GitAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule { ctx in
                guard ctx.options["operation"]?.stringValue == "tag" else { return nil }
                guard ctx.options["tag_name"]?.stringValue == nil else { return nil }
                return ValidationIssue(severity: .error, path: ".options.tag_name", message: "git tag requires tag_name.")
            },
            ActionValidationRule { ctx in
                guard ctx.options["operation"]?.stringValue == "commit" else { return nil }
                guard ctx.options["commit_message"]?.stringValue == nil else { return nil }
                return ValidationIssue(severity: .error, path: ".options.commit_message", message: "git commit requires commit_message.")
            },
        ]
    }
}

// MARK: VersionAction

extension VersionAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule { ctx in
                guard
                    ctx.options["bump"]?.stringValue == "set",
                    ctx.options["version"]?.stringValue == nil
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.version",
                    message: "version bump `set` requires an explicit version value.")
            }
        ]
    }
}

// MARK: NotifyAction

extension NotifyAction {
    public static var validationRules: [ActionValidationRule] {
        [
            ActionValidationRule { ctx in
                guard ctx.options["slack"] == nil, ctx.options["webhook_url"]?.stringValue == nil else { return nil }
                return ValidationIssue(
                    severity: .warning,
                    path: ".options",
                    message: "notify has no configured destination and will be a no-op.")
            }
        ]
    }
}

// MARK: FirebaseAppDistributionAction

extension FirebaseAppDistributionAction {
    public static var validationRules: [ActionValidationRule] {
        [
            // `app_id` is required, but an unexpanded `${VAR}` reference is legitimate at
            // validation time — CI supplies it at run time — so only a literal absence fails.
            ActionValidationRule { ctx in
                guard ctx.options["app_id"]?.stringValue?.isEmpty ?? true else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.app_id",
                    message:
                        "firebase-app-distribution requires an explicit `app_id` (e.g. ${FIREBASE_IOS_QA_APP_ID}).")
            },
            ActionValidationRule { ctx in
                guard ctx.options["artifact_path"]?.stringValue?.isEmpty ?? true else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.artifact_path",
                    message: "firebase-app-distribution requires an `artifact_path` to the signed .ipa or .apk.")
            },
            // A release with no audience uploads successfully but reaches nobody.
            ActionValidationRule { ctx in
                let hasGroups = !(ctx.options["groups"]?.arrayValue?.isEmpty ?? true)
                let hasTesters = !(ctx.options["testers"]?.arrayValue?.isEmpty ?? true)
                guard !hasGroups, !hasTesters else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options",
                    message:
                        "firebase-app-distribution needs at least one `groups` alias or `testers` email, otherwise the release reaches no one."
                )
            },
            // Catches a production .aab or a swapped-platform artifact wired into the step.
            ActionValidationRule { ctx in
                guard let path = ctx.options["artifact_path"]?.stringValue,
                    !path.isEmpty,
                    !path.contains("${")
                else { return nil }
                let ext = (path as NSString).pathExtension.lowercased()
                guard !["ipa", "apk", "aab"].contains(ext) else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.artifact_path",
                    message:
                        "firebase-app-distribution can only distribute .ipa, .apk, or .aab artifacts — '\(path)' is not one.")
            },
            // CI may set the variable, so this is an error only when the step runs.
            ActionValidationRule { ctx in
                FirebaseAppDistributionAction.unsetVariables(in: ctx.options["release_notes"]?.stringValue).map {
                    ValidationIssue(severity: .warning, path: ".options.release_notes", message: $0)
                }
            },
            // Credentials must come from CI, never from the committed Shipfile.
            ActionValidationRule { ctx in
                guard let path = ctx.options["service_account_path"]?.stringValue,
                    path.trimmingCharacters(in: .whitespaces).hasPrefix("{")
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.service_account_path",
                    message:
                        "firebase-app-distribution: `service_account_path` must be a path, not inline credential JSON. Store the key in CI secret storage."
                )
            },
        ]
    }
}

// MARK: PlayStoreAction

extension PlayStoreAction {
    public static var validationRules: [ActionValidationRule] {
        [
            // An unexpanded `${VAR}` or `{{token}}` is resolved at run time, so only a literal
            // absence or blank value fails here.
            ActionValidationRule { ctx in
                switch ctx.options["track"] {
                case .none, .some(.null):
                    break
                case .some(.string(let value)):
                    guard
                        !isUnresolvedPlaceholder(value),
                        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { return nil }
                default:
                    return nil
                }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.track",
                    message:
                        "play-store requires a `track` (internal, alpha, beta or production) in the step options.")
            },
            ActionValidationRule { ctx in
                let value: JSONValue?
                let source: String
                if let option = ctx.options["rollout_fraction"], option != .null {
                    value = option
                    source = "`rollout_fraction`"
                } else if let configured = ctx.config.androidRolloutFraction {
                    value = .double(configured)
                    source = "`android.rollout_fraction`"
                } else {
                    return nil
                }
                let fraction: Double
                switch value {
                case .int(let integer):
                    fraction = Double(integer)
                case .double(let double):
                    fraction = double
                case .string(let text):
                    guard !isUnresolvedPlaceholder(text), let parsed = Double(text) else { return nil }
                    fraction = parsed
                default:
                    return nil
                }
                guard !PlayStoreAction.isValidRolloutFraction(fraction) else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options.rollout_fraction",
                    message:
                        "play-store \(source) is \(fraction), but Google Play needs a value greater than 0 and less than 1 (for example 0.1). Omit it for a full rollout."
                )
            },
            ActionValidationRule { ctx in
                guard
                    let aab = ctx.options["aab_path"], aab != .null,
                    let apk = ctx.options["apk_path"], apk != .null
                else { return nil }
                return ValidationIssue(
                    severity: .error,
                    path: ".options",
                    message: "play-store `aab_path` and `apk_path` are mutually exclusive. Set only one.")
            },
            // CI may set the variables, so these are errors only when the step runs.
            ActionValidationRule { ctx in
                let notes = (ctx.options["release_notes"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
                return PlayStoreAction.unsetVariables(inNotes: notes).map {
                    ValidationIssue(severity: .warning, path: ".options.release_notes", message: $0)
                }
            },
            ActionValidationRule { ctx in
                PlayStoreAction.unsetVariables(inName: ctx.options["release_name"]?.stringValue).map {
                    ValidationIssue(severity: .warning, path: ".options.release_name", message: $0)
                }
            },
        ]
    }
}

// MARK: - Built-in rule lookup

/// Maps built-in action names to their semantic validation rules.
///
/// `shipit validate yml` builds its action descriptors from ``BuiltInSchemaCatalog`` rather
/// than from the run-time registry, so it has no action *types* to read `validationRules`
/// from. This table is the bridge: without it, every rule in this file would be evaluated
/// only on the `shipit run` path and silently skipped during validation.
public enum BuiltInValidationRules {
    /// Returns the validation rules registered for a built-in action name.
    ///
    /// - Parameter actionName: The registered action name (e.g. `"archive"`, `"version"`).
    /// - Returns: The action's rules, or an empty array when the name has none.
    public static func rules(for actionName: String) -> [ActionValidationRule] {
        byActionName[actionName] ?? []
    }

    /// All built-in rules, keyed by action name.
    ///
    /// The Apple-only actions above are declared inside `#if os(macOS)`, so their rules can only
    /// be referenced there. On Linux those action names simply carry no semantic rules, which
    /// matches the fact that the actions themselves are unavailable.
    public static let byActionName: [String: [ActionValidationRule]] = {
        var rules: [String: [ActionValidationRule]] = [
            ArchiveAction.name: ArchiveAction.validationRules,
            BuildAction.name: BuildAction.validationRules,
            CoverageAction.name: CoverageAction.validationRules,
            FirebaseAppDistributionAction.name: FirebaseAppDistributionAction.validationRules,
            GitAction.name: GitAction.validationRules,
            NotifyAction.name: NotifyAction.validationRules,
            PlayStoreAction.name: PlayStoreAction.validationRules,
            SwiftLintAction.name: SwiftLintAction.validationRules,
            TestAction.name: TestAction.validationRules,
            TestResultsAction.name: TestResultsAction.validationRules,
            VersionAction.name: VersionAction.validationRules,
        ]
        #if os(macOS)
        rules[DsymAction.name] = DsymAction.validationRules
        rules[ExportAction.name] = ExportAction.validationRules
        rules[MetadataAction.name] = MetadataAction.validationRules
        rules[ProvisionAction.name] = ProvisionAction.validationRules
        rules[SignAction.name] = SignAction.validationRules
        rules[SnapshotAction.name] = SnapshotAction.validationRules
        rules[TestFlightAction.name] = TestFlightAction.validationRules
        rules[UploadAction.name] = UploadAction.validationRules
        #endif
        return rules
    }()
}

// MARK: - Shared helpers

extension ActionValidationRule {
    /// Returns a rule that requires `app.scheme` or a step-level `scheme` option,
    /// scoped to the given platforms. A Flutter iOS project needs none: the Flutter tool picks it.
    static func requiresScheme(for platforms: Set<Platform>) -> ActionValidationRule {
        ActionValidationRule(platforms: platforms) { ctx in
            guard
                ctx.config.iosBuildSystem != .flutter,
                ctx.options["scheme"]?.stringValue == nil,
                ctx.config.appScheme == nil
            else { return nil }
            return ValidationIssue(
                severity: .error,
                path: ".options.scheme",
                message: "This action requires a scheme or app.scheme in config.")
        }
    }
}

extension ActionValidationRule {
    /// Rejects an upload that follows a `metadata` step which already submitted the version for review.
    static let submissionFollowsUpload = ActionValidationRule(platforms: [.ios]) { ctx in
        let submits = ctx.precedingSteps.contains {
            $0.action == "metadata" && $0.options?.objectValue?["submit_for_review"] == .bool(true)
        }
        guard submits else { return nil }
        return ValidationIssue(
            severity: .error,
            path: "$",
            message:
                "An earlier metadata step submits for App Review before this step uploads the build. Set submit_for_review on an upload step instead: it submits the build it uploads."
        )
    }

    /// Rejects a `metadata` step that submits after earlier steps of the workflow left it unclear which build is meant, or
    /// submitted it already. With one uploaded build it submits that one.
    static let submissionHasOneBuild = ActionValidationRule(platforms: [.ios]) { ctx in
        guard ctx.options["submit_for_review"] == .bool(true) else { return nil }
        func error(_ message: String) -> ValidationIssue {
            ValidationIssue(severity: .error, path: ".options.submit_for_review", message: message)
        }
        // Whether a step with a condition runs is known only at run time, where the action checks again.
        let uploads = ctx.precedingSteps.filter { ["upload", "testflight"].contains($0.action) && $0.when == nil }
        guard uploads.count < 2 else {
            return error(
                "Earlier steps upload \(uploads.count) builds, so it is not clear which one to submit. Set submit_for_review on the upload step whose build App Review should get, and remove it here."
            )
        }
        guard let upload = uploads.first else { return nil }
        let options = upload.options?.objectValue ?? [:]
        func isOn(_ key: String, default fallback: Bool) -> Bool {
            switch options[key] {
            case nil, .null?: fallback
            case .bool(let value)?: value
            default: false
            }
        }
        if upload.action == "upload", isOn("submit_for_review", default: ctx.config.submitForReview) {
            return error(
                "The earlier upload step submits the version for App Review already. Push the metadata before it, and remove submit_for_review here."
            )
        }
        let changelog = options["changelog"]?.stringValue ?? ctx.config.testFlightChangelog
        if upload.action == "testflight", changelog == nil,
            isOn("skip_waiting_for_build_processing", default: ctx.config.skipWaitingForBuildProcessing)
        {
            return error(
                "The earlier testflight step skips waiting for the build, so its ID is not known and it cannot be submitted. Remove skip_waiting_for_build_processing there, or upload with an upload step that sets submit_for_review."
            )
        }
        return nil
    }

    /// Warns about a phased release that starts only once someone releases the approved version.
    ///
    /// - Parameter inheritsSubmission: Whether `metadata.submit_for_review` applies to the step.
    static func phasedReleaseNeedsRelease(inheritsSubmission: Bool) -> ActionValidationRule {
        ActionValidationRule(platforms: [.ios]) { ctx in
            func isOn(_ key: String, default fallback: Bool) -> Bool {
                switch ctx.options[key] {
                case nil, .null?: fallback
                case .bool(let value)?: value
                default: false
                }
            }
            guard
                isOn("submit_for_review", default: inheritsSubmission && ctx.config.submitForReview),
                isOn("phased_release", default: ctx.config.phasedRelease),
                !isOn("automatic_release", default: ctx.config.automaticRelease)
            else { return nil }
            return ValidationIssue(
                severity: .warning,
                path: ".options",
                message:
                    "phased_release does not release the version. After approval someone has to release it by hand, and the phased rollout starts then. To release it after approval, set metadata.automatic_release: true."
            )
        }
    }

    /// Requires an explicit `.xcresult`, or an earlier `test` step whose bundle the action can read.
    static let requiresResultBundle = ActionValidationRule(platforms: [.ios]) { ctx in
        let explicit = ["xcresult_path", "report_path", "input_format", "inputs", "platform"]
        guard
            ctx.config.iosBuildSystem == .native,
            !explicit.contains(where: { ctx.options[$0] != nil }),
            !ctx.precedingSteps.contains(where: { $0.action == "test" })
        else { return nil }
        return ValidationIssue(
            severity: .error,
            path: ".options.xcresult_path",
            message: "Set xcresult_path, or add a test step before this one. Bundles from earlier runs are not used.")
    }
}

private let unexportedArchiveMessage =
    "The archive step before this one produces an .xcarchive, not an IPA. Add an export step between them; an IPA from an earlier run is not used."

/// Returns `true` when a string still holds an environment or workflow-token reference
/// that is only resolved at run time.
private func isUnresolvedPlaceholder(_ value: String) -> Bool {
    value.contains("${") || value.contains("{{")
}

/// Whether two spellings name one file. Shipfile paths are absolute by now, while a step's option is as written.
private func isSamePath(_ first: String, _ second: String) -> Bool {
    let (first, second) = ((first as NSString).standardizingPath, (second as NSString).standardizingPath)
    if first == second { return true }
    if first.hasPrefix("/") == second.hasPrefix("/") { return false }
    let (absolute, relative) = first.hasPrefix("/") ? (first, second) : (second, first)
    return absolute.hasSuffix("/" + (relative.hasPrefix("./") ? String(relative.dropFirst(2)) : relative))
}

extension ActionValidationContext {
    /// The steps that run before this one, with custom actions replaced by the steps they run.
    var precedingSteps: [WorkflowStepConfig] {
        func expand(_ step: WorkflowStepConfig, visited: Set<String>) -> [WorkflowStepConfig] {
            guard let custom = config.customActions[step.action], !visited.contains(step.action) else { return [step] }
            let parameters =
                (try? CompositeAction.resolveParameters(
                    compositeName: step.action, declared: custom.parameters ?? [:], provided: step.options?.objectValue ?? [:])) ?? [:]
            return custom.steps.enumerated().flatMap { index, child in
                let options = child.options.map {
                    CompositeAction.substitute(value: $0, params: parameters, compositeName: step.action, stepIndex: index)
                }
                return expand(.init(action: child.action, options: options), visited: visited.union([step.action]))
            }
        }
        return allSteps[..<stepIndex].flatMap { expand($0, visited: []) }
    }

    /// Whether an earlier step creates an `.xcarchive` that no later one exports, so this run has no IPA to upload.
    var hasUnexportedArchive: Bool {
        guard config.iosBuildSystem != .flutter else { return false }
        return precedingSteps.last { ["archive", "export"].contains($0.action) }?.action == "archive"
    }

    /// Returns `true` if a previous step produces an IPA (`export`, or a Flutter `archive`, directly or inside a custom
    /// action), or if nothing was archived and an IPA already exists in the directory those steps write to.
    var hasExportContext: Bool {
        guard !hasUnexportedArchive else { return false }
        let isFlutter = config.iosBuildSystem == .flutter
        let producers: Set<String> = isFlutter ? ["archive", "export"] : ["export"]
        if precedingSteps.contains(where: { producers.contains($0.action) }) { return true }
        let outputDirectory = isFlutter ? "build/ios/ipa" : config.exportOutputDirectory ?? "./build/export"
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: outputDirectory) else {
            return false
        }
        return contents.contains(where: { $0.hasSuffix(".ipa") })
    }
}
