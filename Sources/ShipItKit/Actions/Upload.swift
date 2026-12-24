#if os(macOS)
import AppStoreConnectKit
import AppStoreConnectUploadKit
import Foundation
import Logging

/// Uploads an IPA and metadata to App Store Connect.
///
/// Uses the App Store Connect API to create a new app version,
/// upload the IPA binary, and optionally submit for review. Submitting waits until Apple has
/// processed the build, then submits exactly that build.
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

    /// Creates an `UploadAction` that waits up to 30 minutes for Apple's build processing before submitting.
    public init() {
        self.init(processingWait: .standard)
    }

    init(processingWait: BuildProcessingWait) {
        self.processingWait = processingWait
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

        /// The App Store Connect review submission ID, if one was created.
        public let reviewSubmissionID: String?

        /// Human-readable status message.
        public let message: String

        /// Creates a `Result`.
        public init(buildID: String? = nil, reviewSubmissionID: String? = nil, message: String) {
            self.buildID = buildID
            self.reviewSubmissionID = reviewSubmissionID
            self.message = message
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        guard context.platform == .ios else {
            throw ShipItError.invalidConfiguration(reason: "UploadAction requires iOS platform")
        }
        guard let ipaPath = try options.ipaPath ?? CrossPlatformArtifactPaths.locateExportedIPA(context: context) else {
            throw ShipItError.invalidConfiguration(reason: "Upload requires an IPA path. Pass --ipa /path/to/App.ipa.")
        }
        guard let bundleID = context.config.bundleID else {
            throw ShipItError.invalidConfiguration(
                reason: "Upload requires app.bundle_id. Set app.bundle_id in Shipfile.yml or export SHIPIT_APP__BUNDLE_ID.")
        }

        guard let credentials = context.ascCredentials else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Upload requires App Store Connect credentials. Set ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY (or ASC_PRIVATE_KEY_PATH)."
            )
        }

        logger.info("Uploading IPA: \(ipaPath)")
        let uploadResult = try await mappingASCErrors {
            try await IPAUploadService(client: context.appStoreConnect).uploadIPA(
                at: URL(fileURLWithPath: ipaPath),
                bundleID: bundleID,
                credentials: credentials,
                shell: context.shell
            )
        }

        var reviewSubmissionID: String?
        let shouldSubmit = options.submitForReview ?? context.config.submitForReview
        if shouldSubmit {
            reviewSubmissionID = try await submit(
                buildID: uploadResult.buildID, asset: ipaPath, bundleID: bundleID,
                phasedRelease: options.phasedRelease ?? context.config.phasedRelease, context: context)
        }

        logger.info("Upload complete for build \(uploadResult.buildID ?? "unknown")")
        return Result(
            buildID: uploadResult.buildID,
            reviewSubmissionID: reviewSubmissionID,
            message: reviewSubmissionID == nil
                ? "Successfully uploaded IPA to App Store Connect"
                : "Successfully uploaded IPA and created App Review submission"
        )
    }

    /// Submits the uploaded build for App Review once Apple has processed it.
    ///
    /// The build number is used up by now, so a failure is an upload failure that says not to upload the build again,
    /// whatever its cause. Cancellation passes through.
    private func submit(
        buildID: String?, asset: String, bundleID: String, phasedRelease: Bool, context: ActionContext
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
            return try await mappingASCErrors {
                try await AppStoreReleaseService(client: context.appStoreConnect).submitForReview(
                    bundleID: bundleID,
                    automaticRelease: context.config.automaticRelease,
                    phasedRelease: phasedRelease,
                    build: .attach(buildID: buildID),
                    resolveVersionString: { try await VersionBumper(context: context).readVersion() }
                ).reviewSubmissionID
            }
        } catch ShipItError.uploadFailed(let asset, let reason) {
            // Already says what became of the build, such as that Apple rejected it.
            throw ShipItError.uploadFailed(asset: asset, reason: reason)
        } catch let error as ShipItError {
            throw notSubmitted(error.localizedDescription)
        }
    }
}
#endif
