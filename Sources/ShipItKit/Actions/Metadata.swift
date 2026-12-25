#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging

/// Manages App Store metadata — pull from or push to App Store Connect.
///
/// Supports pulling current metadata into local files and pushing local
/// metadata files to App Store Connect per locale.
///
/// ## Usage
/// ```swift
/// // Pull metadata from ASC
/// let result = try await MetadataAction().run(
///     with: .init(pull: true),
///     context: context
/// )
///
/// // Push local metadata to ASC
/// let result = try await MetadataAction().run(
///     with: .init(push: true),
///     context: context
/// )
/// ```
public struct MetadataAction: Action {
    public static let name = "metadata"
    public static let description = "Pull/push App Store metadata from/to App Store Connect"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", MetadataAction.self)

    private let processingWait: BuildProcessingWait

    /// Creates a `MetadataAction` that waits up to 30 minutes for Apple's processing of a build it submits.
    public init() {
        self.init(processingWait: .standard)
    }

    init(processingWait: BuildProcessingWait) {
        self.processingWait = processingWait
    }

    /// Configuration for the metadata action.
    public struct Options: Codable, Sendable {
        /// Pull current metadata from App Store Connect.
        public var pull: Bool?

        /// Push local metadata to App Store Connect.
        public var push: Bool?

        /// Local directory containing metadata files.
        public var directory: String?

        /// Submit the version the push synced for App Review.
        ///
        /// The build is the one an earlier `upload` or `testflight` step of the same workflow run uploaded. Without such a
        /// step it is the one attached to the version in App Store Connect already.
        public var submitForReview: Bool?

        /// Whether to release automatically after approval. Otherwise someone releases the version by hand.
        public var automaticRelease: Bool?

        /// Whether to use phased release. It starts when the version is released, and does not release it.
        public var phasedRelease: Bool?

        /// Creates `Options` for the metadata action.
        ///
        /// Set `pull: true` to download metadata from ASC, `push: true` to upload.
        /// Defaults to pull if neither is set. `pull: false` alone, or both set, is an error.
        public init(
            pull: Bool? = nil,
            push: Bool? = nil,
            directory: String? = nil,
            submitForReview: Bool? = nil,
            automaticRelease: Bool? = nil,
            phasedRelease: Bool? = nil
        ) {
            self.pull = pull
            self.push = push
            self.directory = directory
            self.submitForReview = submitForReview
            self.automaticRelease = automaticRelease
            self.phasedRelease = phasedRelease
        }
    }

    /// Result of a metadata operation.
    public struct Result: Codable, Sendable {
        /// Number of locales processed.
        public let localesProcessed: Int

        /// Whether the operation was a pull or push.
        public let operation: String

        /// Path to the metadata directory.
        public let directory: String

        /// The App Store version the push synced to. `nil` for a pull.
        public let appStoreVersionID: String?

        /// Whether the synced version was submitted for App Review. Always `false` for a pull.
        public let submittedForReview: Bool

        /// The review submission App Store Connect created. `nil` unless submitted.
        public let reviewSubmissionID: String?

        /// Creates a `Result`.
        public init(
            localesProcessed: Int,
            operation: String,
            directory: String,
            appStoreVersionID: String? = nil,
            submittedForReview: Bool = false,
            reviewSubmissionID: String? = nil
        ) {
            self.localesProcessed = localesProcessed
            self.operation = operation
            self.directory = directory
            self.appStoreVersionID = appStoreVersionID
            self.submittedForReview = submittedForReview
            self.reviewSubmissionID = reviewSubmissionID
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        let plan = try MetadataPlan.resolve(options: options, config: context.config)

        switch plan.operation {
        case .pull:
            return try await pullMetadata(to: plan.directory, context: context)
        case .push:
            return try await pushMetadata(plan: plan, context: context)
        }
    }

    // MARK: - Private Helpers

    private func pullMetadata(to directory: String, context: ActionContext) async throws -> Result {
        logger.info("Pulling metadata to '\(directory)'")

        guard let bundleID = context.config.bundleID else {
            throw ShipItError.invalidConfiguration(
                reason: "Metadata pull requires app.bundle_id. Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID.")
        }

        let syncResult = try await mappingASCErrors {
            try await AppStoreReleaseService(client: context.appStoreConnect).pullMetadata(
                bundleID: bundleID,
                directory: directory
            )
        }

        logger.info("Pulled metadata for \(syncResult.localesProcessed) locale(s)")
        return Result(localesProcessed: syncResult.localesProcessed, operation: "pull", directory: directory)
    }

    private func pushMetadata(plan: MetadataPlan, context: ActionContext) async throws -> Result {
        let directory = plan.directory
        logger.info("Pushing metadata from '\(directory)'")

        try Self.preflightPush(directory: directory)

        guard let bundleID = context.config.bundleID else {
            throw ShipItError.invalidConfiguration(
                reason: "Metadata push requires app.bundle_id. Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID.")
        }

        let uploaded = plan.submitForReview ? try context.artifactLedger?.uploadedBuild() : nil
        var target: SubmissionTarget?
        if let uploaded {
            target = try await prepare(buildID: uploaded.id, version: uploaded.version, bundleID: bundleID, context: context)
        }

        let releaseService = AppStoreReleaseService(client: context.appStoreConnect)
        let syncResult = try await mappingASCErrors {
            try await releaseService.pushMetadata(
                bundleID: bundleID,
                directory: directory,
                resolveVersionString: {
                    if let uploaded { return uploaded.version }
                    return try await VersionBumper(context: context).readVersion()
                }
            )
        }

        var reviewSubmissionID: String?
        if plan.submitForReview {
            do {
                guard let syncedVersionID = syncResult.appStoreVersionID else {
                    throw ShipItError.apiError(
                        statusCode: 0,
                        body: "Metadata was pushed, but no App Store version id came back, so nothing was submitted for review.")
                }
                if case .existing(let id) = target, id != syncedVersionID {
                    throw ShipItError.apiError(
                        statusCode: 0,
                        body:
                            "The metadata went to App Store version \(syncedVersionID), but the uploaded build was checked against \(id). Nothing was submitted for review."
                    )
                }
                let submission = try await mappingASCErrors {
                    try await releaseService.submitForReview(
                        bundleID: bundleID,
                        appStoreVersionID: syncedVersionID,
                        automaticRelease: plan.automaticRelease,
                        phasedRelease: plan.phasedRelease,
                        build: uploaded.map { .attach(buildID: $0.id) } ?? .alreadyAttached
                    )
                }
                reviewSubmissionID = submission.reviewSubmissionID
            } catch {
                let versionID = syncResult.appStoreVersionID ?? "unknown"
                logger.error(
                    "Metadata sync completed for \(syncResult.localesProcessed) locale(s) on version '\(versionID)'; submission for review failed: \(error.localizedDescription)"
                )
                throw error
            }
        }

        logger.info("Pushed metadata for \(syncResult.localesProcessed) locale(s)")
        return Result(
            localesProcessed: syncResult.localesProcessed,
            operation: "push",
            directory: directory,
            appStoreVersionID: syncResult.appStoreVersionID,
            submittedForReview: reviewSubmissionID != nil,
            reviewSubmissionID: reviewSubmissionID
        )
    }

    /// Makes sure that the build this run uploaded can be submitted, before the push changes anything.
    ///
    /// The build number is used up, so every failure is an upload failure that says not to upload the build again.
    private func prepare(buildID: String, version: String, bundleID: String, context: ActionContext) async throws -> SubmissionTarget {
        func notSubmitted(_ reason: String) -> ShipItError {
            logger.error("Build \(buildID) was uploaded, but not submitted for review: \(reason)")
            return .uploadFailed(
                asset: buildID,
                reason:
                    "the build was uploaded, but no metadata was pushed and nothing was submitted for App Review: \(reason) Do not upload the build again."
            )
        }
        do {
            let target = try await SubmissionTarget.find(forBuildOf: version, bundleID: bundleID, client: context.appStoreConnect)
            guard try await processingWait(buildID: buildID, client: context.appStoreConnect, logger: logger) else {
                throw notSubmitted("Apple had not finished processing it after \(processingWait.limit).")
            }
            return target
        } catch ShipItError.uploadFailed(let asset, let reason) {
            throw ShipItError.uploadFailed(asset: asset, reason: reason)
        } catch let error as ShipItError {
            throw notSubmitted(error.localizedDescription)
        }
    }

    /// Says which `${VAR}` references a metadata file holds. Files are sent as written, so the store page would show them.
    static func unfilledVariables(in text: String) -> String? {
        let names = Environment.references(in: text)
        guard !names.isEmpty else { return nil }
        return
            "contains ${\(names.joined(separator: "}, ${"))}. Metadata files are sent as written, so the store page would show it. Write the value into the file."
    }

    /// Rejects a push that would send nothing, would publish an unfilled `${VAR}`, or cannot read its input, before any remote call.
    ///
    /// Errors name the locale and file, never file contents.
    static func preflightPush(directory: String) throws {
        let snapshot = try MetadataDirectorySnapshot.read(directory: directory)
        guard !snapshot.locales.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason: "Metadata directory has no locale directories: \(directory)")
        }

        var hasValue = false
        for locale in snapshot.locales {
            for field in MetadataField.allCases {
                switch locale.state(of: field) {
                case .unreadable:
                    throw ShipItError.invalidConfiguration(
                        reason: "Metadata file cannot be read: \(locale.locale)/\(field.fileName)")
                case .value(let text):
                    if let reason = Self.unfilledVariables(in: text) {
                        throw ShipItError.invalidConfiguration(reason: "\(locale.locale)/\(field.fileName) \(reason)")
                    }
                    hasValue = true
                case .absent, .empty:
                    break
                }
            }
        }
        guard hasValue else {
            throw ShipItError.invalidConfiguration(
                reason: "Metadata directory has no non-empty fields in any locale: \(directory)")
        }
    }
}
#endif
