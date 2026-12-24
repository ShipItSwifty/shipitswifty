#if os(macOS)
import AppStoreConnectKit
import AppStoreConnectUploadKit
import Foundation
import Logging

/// Uploads a build to TestFlight and manages beta distribution.
///
/// Uploads an IPA, optionally waits for Apple's processing, then distributes
/// to the specified beta groups.
///
/// ## Usage
/// ```swift
/// let result = try await TestFlightAction().run(
///     with: .init(ipaPath: "./build/MyApp.ipa", groups: ["Internal QA"]),
///     context: context
/// )
/// print("Distributed to \(result.distributedGroups.count) groups")
/// ```
public struct TestFlightAction: Action {
    public static let name = "testflight"
    public static let description = "Upload to TestFlight and manage beta distribution"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", TestFlightAction.self)

    private let processingWait: BuildProcessingWait

    static let skippedProcessingWithGroups =
        "TestFlight cannot distribute to groups while skipping build processing: Apple only accepts a processed build. Remove groups, or skip_waiting_for_build_processing."

    /// Creates a `TestFlightAction` that waits up to 30 minutes for Apple's build processing.
    public init() {
        self.init(processingWait: .standard)
    }

    init(processingWait: BuildProcessingWait) {
        self.processingWait = processingWait
    }

    /// Configuration for the TestFlight action.
    public struct Options: Codable, Sendable {
        /// Path to the `.ipa` file to upload.
        public var ipa: String?

        /// Beta group names to distribute to after processing.
        public var groups: [String]?

        /// Release notes / changelog for testers.
        public var changelog: String?

        /// Whether to skip waiting for Apple's build processing.
        public var skipWaitingForBuildProcessing: Bool?

        /// Whether to distribute to external testers.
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

        /// Creates a `Result`.
        public init(
            buildID: String? = nil,
            version: String? = nil,
            distributedGroups: [String] = [],
            processingComplete: Bool = false
        ) {
            self.buildID = buildID
            self.version = version
            self.distributedGroups = distributedGroups
            self.processingComplete = processingComplete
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
            throw ShipItError.invalidConfiguration(
                reason: "TestFlight requires app.bundle_id. Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID.")
        }

        let ipaURL = URL(fileURLWithPath: ipaPath)
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            throw ShipItError.uploadFailed(asset: ipaPath, reason: "IPA not found: \(ipaPath)")
        }

        let skipWaiting =
            options.skipWaitingForBuildProcessing
            ?? context.config.skipWaitingForBuildProcessing
        let groups = options.groups ?? context.config.testFlightGroups
        guard groups.isEmpty || !skipWaiting else {
            throw ShipItError.invalidConfiguration(reason: Self.skippedProcessingWithGroups)
        }

        guard let credentials = context.ascCredentials else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "TestFlight upload requires App Store Connect credentials. Set ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY (or ASC_PRIVATE_KEY_PATH)."
            )
        }

        // A build number can be uploaded only once, so a wrong group name must surface before the upload.
        let betaGroups = groups.isEmpty ? [] : try await resolveGroups(groups, bundleID: bundleID, context: context)

        logger.info("Uploading to TestFlight: \(ipaPath)")
        let uploadResult = try await mappingASCErrors {
            try await IPAUploadService(client: context.appStoreConnect).uploadIPA(
                at: ipaURL,
                bundleID: bundleID,
                credentials: credentials,
                shell: context.shell,
                resolveBuildID: !skipWaiting
            )
        }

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

        if !betaGroups.isEmpty {
            guard processingComplete, let buildID else {
                throw ShipItError.uploadFailed(
                    asset: buildID ?? ipaPath,
                    reason:
                        "the build was uploaded, but Apple had not finished processing it after \(processingWait.limit), so it was not distributed to: \(groups.joined(separator: ", ")). Distribute it in App Store Connect; do not upload it again."
                )
            }
            try await distribute(buildID: buildID, to: betaGroups, context: context)
        }
        let distributedGroups = betaGroups.map(\.name)

        logger.info("TestFlight upload complete. Build: \(buildID ?? "unknown"), Groups: \(distributedGroups.joined(separator: ", "))")
        return Result(
            buildID: buildID,
            version: nil,
            distributedGroups: distributedGroups,
            processingComplete: processingComplete
        )
    }

    // MARK: - Private Helpers

    private struct BetaGroup: Sendable {
        let id: String
        let name: String
    }

    /// Looks up the requested beta groups.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` naming every group the app does not have.
    private func resolveGroups(_ names: [String], bundleID: String, context: ActionContext) async throws -> [BetaGroup] {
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
        return resolved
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

private struct BetaGroupDistributionRequest: Encodable, Sendable {
    let data: [DataItem]

    struct DataItem: Encodable, Sendable {
        let type: String
        let id: String
    }
}
#endif
