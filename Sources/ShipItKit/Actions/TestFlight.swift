#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging

/// Uploads a build to TestFlight and manages beta distribution.
///
/// Uploads an IPA, optionally waits for Apple's processing, sets the "What to Test" text, then distributes
/// to the specified beta groups. For external groups it submits the build for beta app review.
///
/// ## Usage
/// ```swift
/// let result = try await TestFlightAction().run(
///     with: .init(ipa: "./build/MyApp.ipa", groups: ["Internal QA"]),
///     context: context
/// )
/// print("Distributed to \(result.distributedGroups.count) groups")
/// ```
public struct TestFlightAction: Action {
    public static let name = "testflight"
    public static let description = "Upload to TestFlight and manage beta distribution"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", TestFlightAction.self)

    private let processingWait: BuildProcessingWait
    private let listingWait: BuildListingWait

    /// The most characters App Store Connect takes for "What to Test".
    static let changelogLimit = 4000

    static let skippedProcessingWithGroups =
        "TestFlight cannot distribute to groups while skipping build processing: Apple only accepts a processed build. Remove groups, or skip_waiting_for_build_processing."

    /// Creates a `TestFlightAction` that waits up to 30 minutes for Apple's build processing.
    public init() {
        self.init(processingWait: .standard)
    }

    init(processingWait: BuildProcessingWait, listingWait: BuildListingWait = .standard) {
        self.processingWait = processingWait
        self.listingWait = listingWait
    }

    /// Configuration for the TestFlight action.
    public struct Options: Codable, Sendable {
        /// Path to the `.ipa` file to upload.
        public var ipa: String?

        /// Beta group names to distribute to after processing.
        public var groups: [String]?

        /// What testers read as "What to Test", in the app's primary language. At most 4000 characters.
        public var changelog: String?

        /// Whether to skip waiting for Apple's build processing.
        public var skipWaitingForBuildProcessing: Bool?

        /// Whether to distribute to external testers. Needs an external group in `groups`, which in turn needs this.
        ///
        /// Submits the build for beta app review, unless Apple has approved it or is reviewing it already. External testers
        /// get it once Apple approves.
        public var distributeExternal: Bool?

        /// Creates `Options` for the TestFlight action.
        ///
        /// All parameters are optional; unset values fall back to `ResolvedConfig`.
        public init(
            ipa: String? = nil,
            groups: [String]? = nil,
            changelog: String? = nil,
            skipWaitingForBuildProcessing: Bool? = nil,
            distributeExternal: Bool? = nil
        ) {
            self.ipa = ipa
            self.groups = groups
            self.changelog = changelog
            self.skipWaitingForBuildProcessing = skipWaitingForBuildProcessing
            self.distributeExternal = distributeExternal
        }
    }

    /// Result of a TestFlight upload.
    public struct Result: Codable, Sendable {
        /// The App Store Connect build ID.
        public let buildID: String?

        /// The version string for the uploaded build.
        public let version: String?

        /// Names of groups the build was distributed to.
        public let distributedGroups: [String]

        /// Whether build processing was completed.
        public let processingComplete: Bool

        /// The locale the changelog was set for. `nil` without a changelog.
        public let changelogLocale: String?

        /// The beta app review submission this step created. `nil` when none was needed.
        public let betaReviewSubmissionID: String?

        /// Creates a `Result`.
        public init(
            buildID: String? = nil,
            version: String? = nil,
            distributedGroups: [String] = [],
            processingComplete: Bool = false,
            changelogLocale: String? = nil,
            betaReviewSubmissionID: String? = nil
        ) {
            self.buildID = buildID
            self.version = version
            self.distributedGroups = distributedGroups
            self.processingComplete = processingComplete
            self.changelogLocale = changelogLocale
            self.betaReviewSubmissionID = betaReviewSubmissionID
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        guard context.platform == .ios else {
            throw ShipItError.invalidConfiguration(reason: "TestFlightAction requires iOS platform")
        }
        let ipaPath = try options.ipa ?? CrossPlatformArtifactPaths.locateExportedIPA(context: context)
        guard let ipaPath else {
            throw ShipItError.invalidConfiguration(reason: "TestFlight requires an IPA path. Pass --ipa /path/to/App.ipa.")
        }
        guard let bundleID = context.config.bundleID else {
            throw ShipItError.invalidConfiguration(reason: Self.missingBundleID)
        }

        let ipaURL = URL(fileURLWithPath: ipaPath)
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            throw ShipItError.uploadFailed(asset: ipaPath, reason: "IPA not found: \(ipaPath)")
        }

        let settings = try Settings(options: options, config: context.config)
        let (skipWaiting, groups) = (settings.skipWaiting, settings.groups)
        let (changelog, external) = (settings.changelog, settings.external)

        guard let credentials = context.ascCredentials else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "TestFlight upload requires App Store Connect credentials. Set ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY (or ASC_PRIVATE_KEY_PATH)."
            )
        }

        let upload = IPAUpload(
            url: ipaURL, bundleID: bundleID, credentials: credentials, listingWait: listingWait, context: context, logger: logger)
        let version = try await upload.readVersion()

        // A build number can be uploaded only once, so what cannot work must surface before the upload.
        let betaGroups = groups.isEmpty ? [] : try await resolveGroups(groups, external: external, bundleID: bundleID, context: context)
        var notes: (locale: String, text: String)?
        if let changelog { notes = (try await primaryLocale(bundleID: bundleID, context: context), changelog) }

        let uploadResult = try await upload(resolveBuildID: !skipWaiting || notes != nil)
        let buildID = uploadResult.buildID

        var processingComplete = false
        if !skipWaiting, let buildID {
            do {
                processingComplete = try await processingWait(buildID: buildID, client: context.appStoreConnect, logger: logger)
            } catch ShipItError.uploadFailed(let asset, let reason) {
                // Apple rejected the build, which the error already says.
                throw ShipItError.uploadFailed(asset: asset, reason: reason)
            } catch let error as ShipItError {
                let pending = groups.isEmpty ? "" : " It was not distributed to: \(groups.joined(separator: ", "))."
                throw unfinished(
                    buildID, "its processing state could not be read: \(error.localizedDescription)\(pending) Check it in App Store Connect"
                )
            }
        }

        if let notes {
            guard let buildID else {
                throw unfinished(
                    ipaPath, "App Store Connect returned no build ID, so the changelog was not set. Set it in App Store Connect")
            }
            try await setWhatToTest(notes.text, locale: notes.locale, buildID: buildID, context: context)
        }

        var betaReviewSubmissionID: String?
        if !betaGroups.isEmpty {
            guard processingComplete, let buildID else {
                throw ShipItError.uploadFailed(
                    asset: buildID ?? ipaPath,
                    reason:
                        "the build was uploaded, but Apple had not finished processing it after \(processingWait.limit), so it was not distributed to: \(groups.joined(separator: ", ")). Distribute it in App Store Connect; do not upload it again."
                )
            }
            if external {
                betaReviewSubmissionID = try await submitForBetaReview(buildID: buildID, groups: betaGroups, context: context)
            }
            try await distribute(buildID: buildID, to: betaGroups, context: context)
        }
        let distributedGroups = betaGroups.map(\.name)

        logger.info("TestFlight upload complete. Build: \(buildID ?? "unknown"), Groups: \(distributedGroups.joined(separator: ", "))")
        return Result(
            buildID: buildID,
            version: version,
            distributedGroups: distributedGroups,
            processingComplete: processingComplete,
            changelogLocale: notes?.locale,
            betaReviewSubmissionID: betaReviewSubmissionID
        )
    }

    // MARK: - Plan

    /// What a run would do, as far as that is known without App Store Connect.
    public struct Plan: Codable, Sendable {
        /// The IPA to upload. `nil` when none is set and none was exported yet.
        public let ipa: String?
        /// Whether that IPA exists.
        public let ipaExists: Bool
        /// The IPA's version, when it exists and says so.
        public let version: String?
        /// The beta groups that get the build.
        public let groups: [String]
        /// The text set as What to Test.
        public let changelog: String?
        /// Whether the build is submitted for beta app review.
        public let distributeExternal: Bool
    }

    /// Runs the pre-upload checks that need no store: the settings, and an existing IPA's bundle ID.
    ///
    /// Whether the groups exist, and which are external, is known only to App Store Connect.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` for what a run would refuse.
    public static func plan(options: Options, context: ActionContext) async throws -> Plan {
        guard context.platform == .ios else {
            throw ShipItError.invalidConfiguration(reason: "TestFlightAction requires iOS platform")
        }
        guard let bundleID = context.config.bundleID else { throw ShipItError.invalidConfiguration(reason: missingBundleID) }
        let settings = try Settings(options: options, config: context.config)
        let ipa = try options.ipa ?? CrossPlatformArtifactPaths.locateExportedIPA(context: context)
        let exists = ipa.map { FileManager.default.fileExists(atPath: $0) } ?? false
        var version: String?
        if let ipa, exists {
            version = try await IPAInfo(
                url: URL(fileURLWithPath: ipa), context: context, logger: Logger.forType(subsystem: "ShipItSwifty", TestFlightAction.self)
            ).version(ofApp: bundleID)
        }
        return Plan(
            ipa: ipa, ipaExists: exists, version: version, groups: settings.groups, changelog: settings.changelog,
            distributeExternal: settings.external)
    }

    /// The step's options with the Shipfile's defaults, checked for what App Store Connect would refuse.
    private struct Settings {
        let skipWaiting: Bool
        let groups: [String]
        let changelog: String?
        let external: Bool

        init(options: Options, config: ResolvedConfig) throws {
            skipWaiting = options.skipWaitingForBuildProcessing ?? config.skipWaitingForBuildProcessing
            groups = options.groups ?? config.testFlightGroups
            changelog = options.changelog ?? config.testFlightChangelog
            external = options.distributeExternal ?? config.distributeExternal
            guard groups.isEmpty || !skipWaiting else {
                throw ShipItError.invalidConfiguration(reason: TestFlightAction.skippedProcessingWithGroups)
            }
            if let reason = TestFlightAction.unsetVariables(in: changelog) ?? TestFlightAction.changelogError(changelog) {
                throw ShipItError.invalidConfiguration(reason: reason)
            }
            guard !external || !groups.isEmpty else {
                throw ShipItError.invalidConfiguration(reason: TestFlightAction.externalWithoutGroups)
            }
        }
    }

    // MARK: - Private Helpers

    private static let missingBundleID =
        "TestFlight requires app.bundle_id. Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID."

    /// Says which `${VAR}` references the changelog still holds. Testers would read them as they are.
    static func unsetVariables(in changelog: String?) -> String? {
        guard let changelog else { return nil }
        var unset: Set<String> = []
        _ = Environment(env: [:]).expanding(changelog, undefined: &unset)
        guard !unset.isEmpty else { return nil }
        return
            "The TestFlight changelog refers to environment variables that are not set: \(unset.sorted().joined(separator: ", ")). Testers would read the reference itself. Set them, or remove the changelog."
    }

    static let externalWithoutGroups =
        "TestFlight distribute_external needs at least one external group in groups: external testers get builds only through one."

    /// Why App Store Connect would refuse the changelog, or `nil` when there is none or it is fine.
    static func changelogError(_ changelog: String?) -> String? {
        guard let changelog else { return nil }
        if changelog.allSatisfy(\.isWhitespace) { return "The TestFlight changelog is empty. Write one, or remove it." }
        guard changelog.count > changelogLimit else { return nil }
        return "The TestFlight changelog has \(changelog.count) characters, and App Store Connect takes at most \(changelogLimit)."
    }

    private struct BetaGroup: Sendable {
        let id: String
        let name: String
    }

    /// Looks up the requested beta groups.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` naming every group the app does not have, or when `external`
    ///   does not fit the groups.
    private func resolveGroups(_ names: [String], external: Bool, bundleID: String, context: ActionContext) async throws -> [BetaGroup] {
        let existing: ASCListResponse<ASCBetaGroup> = try await mappingASCErrors {
            let appID = try await context.appStoreConnect.appID(bundleID: bundleID)
            return try await context.appStoreConnect.getAll("/v1/betaGroups", query: ["filter[app]": appID], limit: 1000)
        }
        var resolved: [BetaGroup] = []
        var missing: [String] = []
        for name in names {
            if let group = existing.data.first(where: { $0.attributes?.name == name }) {
                resolved.append(.init(id: group.id, name: name))
            } else {
                missing.append(name)
            }
        }
        guard missing.isEmpty else {
            let known = existing.data.compactMap { $0.attributes?.name }.sorted().joined(separator: ", ")
            throw ShipItError.invalidConfiguration(
                reason:
                    "TestFlight beta groups not found: \(missing.joined(separator: ", ")). Nothing was uploaded. Existing groups: \(known)")
        }
        let externalNames = existing.data.filter { group in
            group.attributes?.isInternalGroup == false && resolved.contains { $0.id == group.id }
        }.compactMap { $0.attributes?.name }
        if external, externalNames.isEmpty {
            throw ShipItError.invalidConfiguration(
                reason: "\(Self.externalWithoutGroups) All of these are internal: \(names.joined(separator: ", ")). Nothing was uploaded.")
        }
        if !external, !externalNames.isEmpty {
            throw ShipItError.invalidConfiguration(
                reason:
                    "These TestFlight groups are external: \(externalNames.joined(separator: ", ")). Their testers get a build only after beta app review. Set distribute_external: true to submit it, or remove them. Nothing was uploaded."
            )
        }
        return resolved
    }

    /// The app's primary language, which every build has its "What to Test" text in.
    private func primaryLocale(bundleID: String, context: ActionContext) async throws -> String {
        let app = try await mappingASCErrors {
            try await context.appStoreConnect.app(id: context.appStoreConnect.appID(bundleID: bundleID)).data
        }
        guard let locale = app.attributes?.primaryLocale else {
            throw ShipItError.invalidConfiguration(
                reason: "App Store Connect names no primary language for \(bundleID), so the changelog has no locale. Nothing was uploaded."
            )
        }
        return locale
    }

    private func setWhatToTest(_ text: String, locale: String, buildID: String, context: ActionContext) async throws {
        logger.info("Setting What to Test for build \(buildID) (\(locale))")
        let client = context.appStoreConnect
        do {
            try await mappingASCErrors {
                let existing = try await client.betaBuildLocalizations(buildID: buildID).data.first { $0.attributes?.locale == locale }
                if let existing {
                    let _: ASCResponse<ASCBetaBuildLocalization> = try await client.patch(
                        "/v1/betaBuildLocalizations/\(existing.id)",
                        body: BetaBuildLocalizationRequest(id: existing.id, locale: nil, whatsNew: text, buildID: nil))
                } else {
                    let _: ASCResponse<ASCBetaBuildLocalization> = try await client.post(
                        "/v1/betaBuildLocalizations",
                        body: BetaBuildLocalizationRequest(id: nil, locale: locale, whatsNew: text, buildID: buildID))
                }
            }
        } catch let error as ShipItError {
            throw unfinished(
                buildID,
                "setting the changelog failed, and nobody got the build: \(error.localizedDescription) Set it in App Store Connect")
        }
    }

    /// Submits the build for beta app review if Apple still needs that for external testers.
    ///
    /// - Returns: The submission's ID, or `nil` when the build is approved or in review already.
    private func submitForBetaReview(buildID: String, groups: [BetaGroup], context: ActionContext) async throws -> String? {
        let pending = "It was not distributed to: \(groups.map(\.name).joined(separator: ", "))"
        do {
            let state = try await externalBuildState(buildID: buildID, client: context.appStoreConnect)
            switch state {
            case "PROCESSING":
                throw unfinished(
                    buildID,
                    "TestFlight had not finished preparing it for external testing after \(processingWait.limit). \(pending). Submit it for beta app review in App Store Connect once it is ready"
                )
            case "READY_FOR_BETA_SUBMISSION":
                logger.info("Submitting build \(buildID) for beta app review")
                let submission: ASCResponse<BetaReviewSubmission> = try await mappingASCErrors {
                    try await context.appStoreConnect.post(
                        "/v1/betaAppReviewSubmissions", body: BetaReviewSubmissionRequest(buildID: buildID))
                }
                return submission.data.id
            case "WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING":
                logger.info("Build \(buildID) needs no beta app review submission (\(state ?? ""))")
                return nil
            case "MISSING_EXPORT_COMPLIANCE":
                throw unfinished(
                    buildID,
                    "it needs an answer about export compliance before external testing. \(pending). Answer it in App Store Connect, and set ITSAppUsesNonExemptEncryption in Info.plist for the next build"
                )
            default:
                throw unfinished(
                    buildID,
                    "Apple does not take it for external testing (state \(state ?? "unknown")). \(pending). Check it in App Store Connect")
            }
        } catch ShipItError.uploadFailed(let asset, let reason) {
            throw ShipItError.uploadFailed(asset: asset, reason: reason)
        } catch let error as ShipItError {
            throw unfinished(
                buildID,
                "submitting it for beta app review failed: \(error.localizedDescription) \(pending). Finish it in App Store Connect")
        }
    }

    /// The build's TestFlight state for external testers, once it is no longer `PROCESSING` or the wait is over.
    ///
    /// Right after processing, this state can trail the build's own.
    private func externalBuildState(buildID: String, client: AppStoreConnectClient) async throws -> String? {
        let wait = processingWait
        logger.info("Waiting up to \(wait.limit) for TestFlight to prepare build \(buildID) for external testing")
        return try await withProgressLog("waiting for TestFlight to prepare build \(buildID) for external testing", logger: logger) {
            for _ in 1...wait.attempts {
                let state = try await mappingASCErrors {
                    try await client.buildBetaDetail(buildID: buildID).data.attributes?.externalBuildState
                }
                guard state == "PROCESSING" else { return state }
                try await Task.sleep(for: wait.delay)
            }
            return "PROCESSING"
        }
    }

    private func distribute(buildID: String, to groups: [BetaGroup], context: ActionContext) async throws {
        for (index, group) in groups.enumerated() {
            logger.info("Distributing build \(buildID) to group '\(group.name)'")
            let body = BetaGroupDistributionRequest(data: [.init(type: "builds", id: buildID)])
            do {
                let _: NoContentResponse = try await mappingASCErrors {
                    try await context.appStoreConnect.post("/v1/betaGroups/\(group.id)/relationships/builds", body: body)
                }
            } catch let error as ShipItError {
                let remaining = groups[index...].map(\.name).joined(separator: ", ")
                throw unfinished(
                    buildID,
                    "distributing it failed: \(error.localizedDescription) Groups left: \(remaining). Distribute it in App Store Connect")
            }
        }
    }

    /// The error for a step that failed after the upload. The build number is used up by then, so running the step again
    /// cannot help, whatever the cause.
    private func unfinished(_ buildID: String, _ reason: String) -> ShipItError {
        logger.error("Build \(buildID) was uploaded, but \(reason)")
        return .uploadFailed(asset: buildID, reason: "the build was uploaded, but \(reason); do not upload it again.")
    }
}

private struct BetaReviewSubmission: Codable, Sendable {
    let id: String
}

/// A to-one relationship to a build.
private struct BuildRelationship: Encodable, Sendable {
    struct Linkage: Encodable, Sendable {
        struct Identifier: Encodable, Sendable {
            let type = "builds"
            let id: String
        }
        let data: Identifier
    }
    let build: Linkage

    init(_ id: String) { build = .init(data: .init(id: id)) }
}

private struct BetaReviewSubmissionRequest: Encodable, Sendable {
    struct DataItem: Encodable, Sendable {
        let type = "betaAppReviewSubmissions"
        let relationships: BuildRelationship
    }
    let data: DataItem

    init(buildID: String) { data = .init(relationships: .init(buildID)) }
}

/// Creates a localization (`locale` and `buildID`) or changes one (`id`).
private struct BetaBuildLocalizationRequest: Encodable, Sendable {
    struct DataItem: Encodable, Sendable {
        struct Attributes: Encodable, Sendable {
            let locale: String?
            let whatsNew: String
        }
        let type = "betaBuildLocalizations"
        let id: String?
        let attributes: Attributes
        let relationships: BuildRelationship?
    }
    let data: DataItem

    init(id: String?, locale: String?, whatsNew: String, buildID: String?) {
        data = .init(
            id: id, attributes: .init(locale: locale, whatsNew: whatsNew), relationships: buildID.map(BuildRelationship.init))
    }
}

private struct BetaGroupDistributionRequest: Encodable, Sendable {
    let data: [DataItem]

    struct DataItem: Encodable, Sendable {
        let type: String
        let id: String
    }
}
#endif
