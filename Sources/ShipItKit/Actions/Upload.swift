#if os(macOS)
import AppStoreConnectKit
import Foundation
import Logging

/// Uploads an IPA and metadata to App Store Connect.
///
/// Uses the App Store Connect API to create a new app version,
/// upload the IPA binary, and optionally submit for review. Submitting first checks that the IPA is the version
/// App Store Connect would submit, and uploads nothing if not. It then waits until Apple has
/// processed the build, and submits exactly that build.
///
/// ## Usage
/// ```swift
/// let result = try await UploadAction().run(
///     with: .init(ipaPath: "./build/MyApp.ipa"),
///     context: context
/// )
/// print("Uploaded build: \(result.buildID ?? "unknown")")
/// ```
public struct UploadAction: Action {
    public static let name = "upload"
    public static let description = "Upload IPA and metadata to App Store Connect"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", UploadAction.self)

    private let processingWait: BuildProcessingWait
    private let listingWait: BuildListingWait

    /// Creates an `UploadAction` that waits up to 30 minutes for Apple's build processing before submitting.
    public init() {
        self.init(processingWait: .standard)
    }

    init(processingWait: BuildProcessingWait, listingWait: BuildListingWait = .standard) {
        self.processingWait = processingWait
        self.listingWait = listingWait
    }

    /// Configuration for the upload action.
    public struct Options: Codable, Sendable {
        /// Path to the `.ipa` file to upload.
        public var ipaPath: String?

        /// Whether to submit the uploaded build for App Review once Apple has processed it.
        public var submitForReview: Bool?

        /// Whether to use phased release. It starts when the version is released, and does not release it.
        public var phasedRelease: Bool?

        /// Creates `Options` for the upload action.
        ///
        /// All parameters are optional; unset values fall back to `ResolvedConfig`.
        public init(
            ipaPath: String? = nil,
            submitForReview: Bool? = nil,
            phasedRelease: Bool? = nil
        ) {
            self.ipaPath = ipaPath
            self.submitForReview = submitForReview
            self.phasedRelease = phasedRelease
        }
    }

    /// Result of a successful upload.
    public struct Result: Codable, Sendable {
        /// The App Store Connect build ID, if available.
        public let buildID: String?

        /// The version of the uploaded build, as the IPA says it.
        public let version: String?

        /// The App Store Connect review submission ID, if one was created.
        public let reviewSubmissionID: String?

        /// Human-readable status message.
        public let message: String

        /// Creates a `Result`.
        public init(buildID: String? = nil, version: String? = nil, reviewSubmissionID: String? = nil, message: String) {
            self.buildID = buildID
            self.version = version
            self.reviewSubmissionID = reviewSubmissionID
            self.message = message
        }
    }

    /// What a run would do, as far as it can be known without App Store Connect.
    public struct Plan: Codable, Sendable {
        /// The IPA to upload. `nil` when none is set and none was exported yet.
        public let ipa: String?
        /// Whether that IPA exists.
        public let ipaExists: Bool
        /// The IPA's version, when it exists and says so.
        public let version: String?
        /// Whether the build is submitted for App Review.
        public let submitForReview: Bool
        /// Whether the version is released after approval without anyone's action. `false` without a submission.
        public let automaticRelease: Bool
        /// Whether the release is phased. `false` without a submission.
        public let phasedRelease: Bool
    }

    /// Runs the pre-upload checks that need no store: the settings, and an existing IPA's bundle ID.
    ///
    /// Whether the IPA's version can be submitted is known only to App Store Connect.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` for what a run would refuse.
    public static func plan(options: Options, context: ActionContext) async throws -> Plan {
        let bundleID = try requiredBundleID(context)
        let ipa = try options.ipaPath ?? CrossPlatformArtifactPaths.locateExportedIPA(context: context)
        let exists = ipa.map { FileManager.default.fileExists(atPath: $0) } ?? false
        var version: String?
        if let ipa, exists {
            version = try await IPAInfo(
                url: URL(fileURLWithPath: ipa), context: context, logger: Logger.forType(subsystem: "ShipItSwifty", UploadAction.self)
            ).version(ofApp: bundleID)
        }
        let submits = options.submitForReview ?? context.config.submitForReview
        return Plan(
            ipa: ipa, ipaExists: exists, version: version, submitForReview: submits,
            automaticRelease: submits && context.config.automaticRelease,
            phasedRelease: submits && (options.phasedRelease ?? context.config.phasedRelease))
    }

    /// The app's bundle ID, after a check that this is an iOS run.
    private static func requiredBundleID(_ context: ActionContext) throws -> String {
        guard context.platform == .ios else {
            throw ShipItError.invalidConfiguration(reason: "UploadAction requires iOS platform")
        }
        guard let bundleID = context.config.bundleID else {
            throw ShipItError.invalidConfiguration(
                reason: "Upload requires app.bundle_id. Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID.")
        }
        return bundleID
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        let bundleID = try Self.requiredBundleID(context)
        guard let ipaPath = try options.ipaPath ?? CrossPlatformArtifactPaths.locateExportedIPA(context: context) else {
            throw ShipItError.invalidConfiguration(reason: "Upload requires an IPA path. Pass --ipa /path/to/App.ipa.")
        }

        guard let credentials = context.ascCredentials else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Upload requires App Store Connect credentials. Set ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY (or ASC_PRIVATE_KEY_PATH)."
            )
        }

        let upload = IPAUpload(
            url: URL(fileURLWithPath: ipaPath), bundleID: bundleID, credentials: credentials, listingWait: listingWait, context: context,
            logger: logger)
        let version = try await upload.readVersion()
        let shouldSubmit = options.submitForReview ?? context.config.submitForReview
        // A build number can be uploaded only once, so a build that could not be submitted must not be uploaded.
        if shouldSubmit { try await checkSubmittable(version: version, ipaPath: ipaPath, bundleID: bundleID, context: context) }

        let uploadResult = try await upload()

        var reviewSubmissionID: String?
        if shouldSubmit, let version {
            reviewSubmissionID = try await submit(
                buildID: uploadResult.buildID, version: version, asset: ipaPath, bundleID: bundleID,
                phasedRelease: options.phasedRelease ?? context.config.phasedRelease, context: context)
        }

        logger.info("Upload complete for build \(uploadResult.buildID ?? "unknown")")
        return Result(
            buildID: uploadResult.buildID,
            version: version,
            reviewSubmissionID: reviewSubmissionID,
            message: reviewSubmissionID == nil
                ? "Successfully uploaded IPA to App Store Connect"
                : "Successfully uploaded IPA and created App Review submission"
        )
    }

    private func checkSubmittable(version: String?, ipaPath: String, bundleID: String, context: ActionContext) async throws {
        guard let version else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Could not read the version of \(ipaPath), which has to match the App Store version it is submitted with. Nothing was uploaded."
            )
        }
        do {
            _ = try await SubmissionTarget.find(forBuildOf: version, bundleID: bundleID, client: context.appStoreConnect)
        } catch ShipItError.invalidConfiguration(let reason) {
            throw ShipItError.invalidConfiguration(reason: "\(reason) Nothing was uploaded.")
        }
    }

    /// Submits the uploaded build for App Review once Apple has processed it.
    ///
    /// The build number is used up by now, so a failure is an upload failure that says not to upload the build again,
    /// whatever its cause. Cancellation passes through.
    private func submit(
        buildID: String?, version: String, asset: String, bundleID: String, phasedRelease: Bool, context: ActionContext
    ) async throws -> String {
        func notSubmitted(_ reason: String) -> ShipItError {
            logger.error("Build \(buildID ?? "unknown") was uploaded, but not submitted for review: \(reason)")
            return .uploadFailed(
                asset: buildID ?? asset,
                reason:
                    "the build was uploaded, but not submitted for App Review: \(reason) Submit it in App Store Connect; do not upload it again."
            )
        }

        guard let buildID else { throw notSubmitted("App Store Connect returned no build ID.") }
        do {
            guard try await processingWait(buildID: buildID, client: context.appStoreConnect, logger: logger) else {
                throw notSubmitted("Apple had not finished processing it after \(processingWait.limit).")
            }
            logger.info("Submitting build \(buildID) for App Review")
            return try await SubmissionTarget.find(forBuildOf: version, bundleID: bundleID, client: context.appStoreConnect).submit(
                buildID: buildID, version: version, bundleID: bundleID, automaticRelease: context.config.automaticRelease,
                phasedRelease: phasedRelease, client: context.appStoreConnect)
        } catch ShipItError.uploadFailed(let asset, let reason) {
            // Already says what became of the build, such as that Apple rejected it.
            throw ShipItError.uploadFailed(asset: asset, reason: reason)
        } catch let error as ShipItError {
            throw notSubmitted(error.localizedDescription)
        }
    }
}
#endif
