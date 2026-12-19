import Foundation
import GoogleAuthKit
import GooglePlayKit
import Logging

/// Uploads a release artifact to Google Play and assigns it to a distribution track.
///
/// Wraps the `GooglePlayUploadService` transactional edit→upload→track→commit workflow.
/// Supports AAB and APK artifacts; set only one of the two paths.
///
/// ## Usage
/// ```swift
/// let result = try await PlayStoreAction().run(
///     with: .init(
///         aabPath: "./build/app-release.aab",
///         track: "beta",
///         releaseNotes: ["en-US": "Bug fixes and improvements"]
///     ),
///     context: androidContext
/// )
/// print("Uploaded versionCode: \(result.versionCode)")
/// ```
///
/// ## Topics
/// ### Configuration
/// - ``Options``
/// ### Results
/// - ``Result``
public struct PlayStoreAction: Action {
    /// The registered name used in Shipfile workflows.
    public static let name = "play-store"

    /// Human-readable description for `--help` output.
    public static let description =
        "Upload Android release artifact to Google Play and assign to a track"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", PlayStoreAction.self)

    /// Creates a `PlayStoreAction`.
    public init() {}

    /// Configuration options for the Play Store upload action.
    public struct Options: Codable, Sendable {
        /// Path to the `.aab` file to upload. Mutually exclusive with `apkPath`.
        public var aabPath: String?

        /// Path to the `.apk` file to upload. Mutually exclusive with `aabPath`.
        public var apkPath: String?

        /// Google Play distribution track (e.g. `"internal"`, `"alpha"`, `"beta"`, `"production"`).
        /// Required — specify in workflow step options (e.g. `options: { track: internal }`).
        public var track: String?

        /// Per-language release notes. Keys are BCP-47 language tags (e.g. `"en-US"`).
        public var releaseNotes: [String: String]?

        /// Staged rollout fraction. Google Play requires `0 < fraction < 1` (exclusive);
        /// `nil` means a full rollout, which is the correct way to reach every user.
        /// Overrides `config.androidRolloutFraction`.
        public var rolloutFraction: Double?

        /// Android package name (e.g. `com.example.myapp`).
        /// Defaults to `config.androidPackageName`.
        public var packageName: String?

        /// Gradle build variant (e.g. `"prodRelease"`).
        /// Used for auto-discovering the artifact path when `aabPath`/`apkPath` are not set.
        /// Defaults to `config.androidBuildVariant`.
        public var buildVariant: String?

        /// Product flavor (e.g. `"prod"`). Used for Flutter artifact path auto-discovery.
        /// Defaults to `config.androidGradleProperties["flavor"]`.
        public var flavor: String?

        /// Human-readable release name shown in the Play Console (e.g. `"1.2.0 (42)"`).
        /// If nil, Google Play defaults to showing the versionCode.
        public var releaseName: String?

        /// Creates `Options` for the Play Store action.
        public init(
            aabPath: String? = nil,
            apkPath: String? = nil,
            track: String? = nil,
            releaseNotes: [String: String]? = nil,
            rolloutFraction: Double? = nil,
            packageName: String? = nil,
            buildVariant: String? = nil,
            flavor: String? = nil,
            releaseName: String? = nil
        ) {
            self.aabPath = aabPath
            self.apkPath = apkPath
            self.track = track
            self.releaseNotes = releaseNotes
            self.rolloutFraction = rolloutFraction
            self.packageName = packageName
            self.buildVariant = buildVariant
            self.flavor = flavor
            self.releaseName = releaseName
        }
    }

    /// Result of a successful Play Store upload.
    public struct Result: Codable, Sendable {
        /// The Android version code that was uploaded.
        public let versionCode: Int

        /// The track the release was assigned to.
        public let track: String

        /// The package name that was targeted.
        public let packageName: String

        /// Creates a `Result`.
        public init(versionCode: Int, track: String, packageName: String) {
            self.versionCode = versionCode
            self.track = track
            self.packageName = packageName
        }
    }

    /// How the release reaches users.
    public enum ReleaseStatus: String, Codable, Sendable, Equatable {
        /// The release goes to every user on the track.
        case completed
        /// The release is a staged rollout to a fraction of users.
        case inProgress
    }

    /// The kind of artifact an upload sends.
    public enum ArtifactKind: String, Codable, Sendable, Equatable {
        case aab
        case apk
    }

    /// How the artifact path was chosen.
    public enum ArtifactSource: String, Codable, Sendable, Equatable {
        /// The path came from the `aab_path` or `apk_path` option.
        case explicit
        /// The path was derived from the build system, module and variant.
        case conventional
    }

    /// A validated, fully resolved description of one Play upload.
    ///
    /// Building a plan needs no credentials and makes no network call, so previews, validation and
    /// execution all agree on what would be uploaded.
    public struct Plan: Codable, Sendable, Equatable {
        /// The Android package name that is targeted.
        public let packageName: String
        /// The track the release is assigned to.
        public let track: String
        /// The staged rollout fraction, or `nil` for a full rollout.
        public let rolloutFraction: Double?
        /// `inProgress` when `rolloutFraction` is set, otherwise `completed`.
        public let releaseStatus: ReleaseStatus
        /// Absolute path of the artifact that would be uploaded.
        public let artifactPath: String
        /// Whether the artifact is an AAB or an APK.
        public let artifactKind: ArtifactKind
        /// Whether the artifact path was given or derived.
        public let artifactSource: ArtifactSource
        /// Whether the artifact file exists right now.
        public let artifactExists: Bool
        /// Languages that have release notes, sorted.
        public let releaseNotesLocales: [String]
        /// The release name shown in the Play Console, if any.
        public let releaseName: String?

        /// Creates a `Plan`.
        public init(
            packageName: String,
            track: String,
            rolloutFraction: Double?,
            releaseStatus: ReleaseStatus,
            artifactPath: String,
            artifactKind: ArtifactKind,
            artifactSource: ArtifactSource,
            artifactExists: Bool,
            releaseNotesLocales: [String],
            releaseName: String?
        ) {
            self.packageName = packageName
            self.track = track
            self.rolloutFraction = rolloutFraction
            self.releaseStatus = releaseStatus
            self.artifactPath = artifactPath
            self.artifactKind = artifactKind
            self.artifactSource = artifactSource
            self.artifactExists = artifactExists
            self.releaseNotesLocales = releaseNotesLocales
            self.releaseName = releaseName
        }
    }

    /// Returns whether `fraction` is a rollout Google Play accepts: finite and strictly between 0 and 1.
    public static func isValidRolloutFraction(_ fraction: Double) -> Bool {
        fraction.isFinite && fraction > 0 && fraction < 1
    }

    /// Validates the options and resolves what a run would upload, without credentials or network.
    ///
    /// The artifact file does not have to exist: ``Plan/artifactExists`` records whether it does, so a
    /// preview works before the build.
    ///
    /// - Parameters:
    ///   - options: Play Store upload options.
    ///   - context: Shared execution context.
    /// - Returns: The resolved plan.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` for a non-Android platform, a missing
    ///   package name or track, an out-of-range rollout, both artifact options, or a blank note language.
    public static func plan(options: Options, context: ActionContext) throws -> Plan {
        guard context.platform == .android else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "PlayStoreAction is only supported on Android. Current platform: \(context.platform.rawValue)"
            )
        }

        let packageName = (options.packageName ?? context.config.androidPackageName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let packageName, !packageName.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Play Store upload requires an Android package name. Set android.package_name in Shipfile.yml or pass --package-name."
            )
        }

        let track = options.track?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let track, !track.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "play-store: 'track' is required. Specify it in the workflow step options (e.g. options: { track: internal })."
            )
        }

        let rolloutFraction = options.rolloutFraction ?? context.config.androidRolloutFraction
        if let rolloutFraction, !isValidRolloutFraction(rolloutFraction) {
            throw ShipItError.invalidConfiguration(
                reason:
                    "play-store: rollout fraction \(rolloutFraction) is invalid. It must be greater than 0 and less than 1 (for example 0.1); omit it for a full rollout."
            )
        }

        if options.aabPath != nil, options.apkPath != nil {
            throw ShipItError.invalidConfiguration(
                reason: "play-store: 'aab_path' and 'apk_path' are mutually exclusive. Set only one."
            )
        }

        let languages = (options.releaseNotes ?? [:]).keys
        if languages.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw ShipItError.invalidConfiguration(
                reason: "play-store: release note language keys must not be blank."
            )
        }

        let rawPath: String
        let kind: ArtifactKind
        let source: ArtifactSource
        if let aabPath = options.aabPath {
            rawPath = aabPath
            kind = .aab
            source = .explicit
        } else if let apkPath = options.apkPath {
            rawPath = apkPath
            kind = .apk
            source = .explicit
        } else {
            let variant = options.buildVariant ?? context.config.androidBuildVariant
            let flavor = options.flavor ?? context.config.androidGradleProperties["flavor"]
            switch context.config.androidBuildSystem {
            case .flutter:
                rawPath = CrossPlatformArtifactPaths.flutterAAB(flavor: flavor, variant: variant)
            case .reactNative:
                rawPath = CrossPlatformArtifactPaths.reactNativeAAB(variant: variant)
            default:
                rawPath = CrossPlatformArtifactPaths.nativeAAB(
                    module: context.config.androidModule, variant: variant)
            }
            kind = .aab
            source = .conventional
        }

        // Anchor relative paths against the shell's working directory so that
        // shipit can be invoked from any directory and still locate the artifact.
        let artifactPath: String
        if (rawPath as NSString).isAbsolutePath {
            artifactPath = rawPath
        } else {
            let workingDirectory = context.shell.workingDirectory ?? FileManager.default.currentDirectoryPath
            artifactPath = (workingDirectory as NSString).appendingPathComponent(rawPath)
        }

        var isDirectory: ObjCBool = false
        let artifactExists =
            FileManager.default.fileExists(atPath: artifactPath, isDirectory: &isDirectory)
            && !isDirectory.boolValue

        return Plan(
            packageName: packageName,
            track: track,
            rolloutFraction: rolloutFraction,
            releaseStatus: rolloutFraction == nil ? .completed : .inProgress,
            artifactPath: artifactPath,
            artifactKind: kind,
            artifactSource: source,
            artifactExists: artifactExists,
            releaseNotesLocales: languages.sorted(),
            releaseName: options.releaseName
        )
    }

    /// Execute the Play Store upload action.
    ///
    /// - Parameters:
    ///   - options: Play Store upload options.
    ///   - context: Shared execution context (must have `googlePlay` client configured).
    /// - Returns: Upload result with versionCode, track, and package name.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` if the options are invalid, credentials are
    ///   missing, or the artifact does not exist.
    ///   ``ShipItError/uploadFailed(asset:reason:)`` if the Play API returns an error.
    public func run(with options: Options, context: ActionContext) async throws -> Result {
        let plan = try Self.plan(options: options, context: context)

        guard let googlePlay = context.googlePlay else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Google Play credentials are not configured. Set GOOGLE_PLAY_SERVICE_ACCOUNT_JSON or GOOGLE_PLAY_SERVICE_ACCOUNT_JSON_PATH."
            )
        }

        guard plan.artifactExists else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "play-store: the \(plan.artifactKind.rawValue.uppercased()) artifact was not found at '\(plan.artifactPath)' (\(plan.artifactSource.rawValue) path). Build it first or pass --aab / --apk."
            )
        }

        let notes = buildReleaseNotes(from: options.releaseNotes)
        let releaseStatus: GooglePlayReleaseStatus = plan.releaseStatus == .inProgress ? .inProgress : .completed

        logger.info(
            "Uploading to Google Play — package: '\(plan.packageName)', track: '\(plan.track)', artifact source: \(plan.artifactSource.rawValue)"
        )

        let uploader = GooglePlayUploadService(client: googlePlay, packageName: plan.packageName)
        let versionCode = try await mappingGoogleErrors {
            try await uploader.uploadAndRelease(
                aabPath: plan.artifactKind == .aab ? plan.artifactPath : nil,
                apkPath: plan.artifactKind == .apk ? plan.artifactPath : nil,
                track: plan.track,
                releaseName: plan.releaseName,
                releaseNotes: notes,
                status: releaseStatus,
                userFraction: plan.rolloutFraction
            )
        }

        logger.info("Play Store upload succeeded — versionCode=\(versionCode) on track '\(plan.track)'")

        return Result(
            versionCode: versionCode,
            track: plan.track,
            packageName: plan.packageName
        )
    }

    // MARK: - Private

    private func buildReleaseNotes(from map: [String: String]?) -> [GooglePlayReleaseNote] {
        guard let map, !map.isEmpty else { return [] }
        return map.sorted { $0.key < $1.key }.map { language, text in
            GooglePlayReleaseNote(language: language, text: text)
        }
    }
}
