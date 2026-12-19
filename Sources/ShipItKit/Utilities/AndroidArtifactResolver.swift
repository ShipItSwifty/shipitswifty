import Foundation
import Logging

/// The kind of Android release artifact.
public enum AndroidArtifactKind: String, Codable, Sendable, Equatable {
    /// An Android App Bundle (`.aab`).
    case aab
    /// An APK (`.apk`).
    case apk
}

/// How an Android artifact path was chosen.
public enum AndroidArtifactSource: String, Codable, Sendable, Equatable {
    /// The path came from the `aab_path` or `apk_path` option.
    case explicit
    /// The path is the artifact an earlier `archive` or `build` step of this workflow run reported.
    case workflowStep = "workflow_step"
    /// The path was derived from the build system, Gradle project directory, module, flavor and variant.
    case conventional
}

/// The workflow step that produced an Android artifact.
public struct AndroidArtifactProducer: Codable, Sendable, Equatable {
    /// The action that ran, `archive` or `build`.
    public let action: String
    /// The step's 1-based position in the workflow, dotted for steps inside a custom action (`3.1`).
    public let step: String

    /// Creates an `AndroidArtifactProducer`.
    public init(action: String, step: String) {
        self.action = action
        self.step = step
    }

    /// A short label such as `step 2 (archive)`.
    public var label: String { "step \(step) (\(action))" }
}

/// An Android artifact path resolved for an upload or a validation.
public struct AndroidArtifactResolution: Sendable, Equatable {
    /// Absolute path of the artifact. The file may not exist yet.
    public let path: String
    /// Whether the artifact is an AAB or an APK.
    public let kind: AndroidArtifactKind
    /// How the path was chosen.
    public let source: AndroidArtifactSource
    /// The workflow step that produced the artifact, when ``source`` is ``AndroidArtifactSource/workflowStep``.
    public let producer: AndroidArtifactProducer?

    /// Creates an `AndroidArtifactResolution`.
    public init(
        path: String,
        kind: AndroidArtifactKind,
        source: AndroidArtifactSource,
        producer: AndroidArtifactProducer? = nil
    ) {
        self.path = path
        self.kind = kind
        self.source = source
        self.producer = producer
    }
}

/// Chooses the Android artifact an action uploads or validates.
///
/// The order is:
/// 1. An explicit `aab_path` (else `apk_path`), anchored on the shell working directory when relative.
/// 2. Inside a workflow run, the artifact an earlier `archive` or `build` step reported (see
///    ``WorkflowArtifactLedger/selection(actionName:)``).
/// 3. The conventional output path of the configured build system. Native and KMP paths include the
///    flavor and anchor on the Gradle project directory; Flutter and React Native paths anchor on the
///    shell working directory.
enum AndroidArtifactResolver {
    private static let logger = Logger.forType(subsystem: "ShipItSwifty", AndroidArtifactResolver.self)

    /// Resolves the artifact path without touching the network.
    ///
    /// - Parameters:
    ///   - aabPath: Explicit AAB path. Wins over `apkPath`.
    ///   - apkPath: Explicit APK path.
    ///   - buildVariant: Variant for conventional discovery; defaults to `config.androidBuildVariant`.
    ///   - flavor: Flavor for conventional discovery; defaults to `config.androidGradleProperties["flavor"]`.
    ///   - actionName: The calling action's name, used in error messages.
    ///   - context: Shared execution context.
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when the workflow run produced several
    ///   candidates, or when a producer step ended without an artifact.
    static func resolve(
        aabPath: String?,
        apkPath: String?,
        buildVariant: String? = nil,
        flavor: String? = nil,
        actionName: String,
        context: ActionContext
    ) throws -> AndroidArtifactResolution {
        let shellDirectory = CrossPlatformArtifactPaths.shellDirectory(context)
        if let aabPath {
            return AndroidArtifactResolution(
                path: CrossPlatformArtifactPaths.absolute(aabPath, relativeTo: shellDirectory),
                kind: .aab,
                source: .explicit
            )
        }
        if let apkPath {
            return AndroidArtifactResolution(
                path: CrossPlatformArtifactPaths.absolute(apkPath, relativeTo: shellDirectory),
                kind: .apk,
                source: .explicit
            )
        }

        if let ledger = context.artifactLedger, let entry = try ledger.selection(actionName: actionName) {
            logger.info("\(actionName): using the \(entry.kind.rawValue.uppercased()) from \(entry.producer.label): \(entry.path)")
            return AndroidArtifactResolution(
                path: entry.path,
                kind: entry.kind,
                source: .workflowStep,
                producer: entry.producer
            )
        }

        let path = conventionalAAB(buildVariant: buildVariant, flavor: flavor, context: context)
        logger.debug("\(actionName): conventional AAB path \(path)")
        return AndroidArtifactResolution(path: path, kind: .aab, source: .conventional)
    }

    /// The absolute conventional AAB path for the configured Android build system.
    static func conventionalAAB(buildVariant: String?, flavor: String?, context: ActionContext) -> String {
        let variant = buildVariant ?? context.config.androidBuildVariant
        let flavor = flavor ?? context.config.androidGradleProperties["flavor"]
        let shellDirectory = CrossPlatformArtifactPaths.shellDirectory(context)
        switch context.config.androidBuildSystem {
        case .flutter:
            return CrossPlatformArtifactPaths.absolute(
                CrossPlatformArtifactPaths.flutterAAB(flavor: flavor, variant: variant),
                relativeTo: shellDirectory
            )
        case .reactNative:
            return CrossPlatformArtifactPaths.absolute(
                CrossPlatformArtifactPaths.reactNativeAAB(variant: variant),
                relativeTo: shellDirectory
            )
        case .native, .kmp:
            return CrossPlatformArtifactPaths.absolute(
                CrossPlatformArtifactPaths.nativeAAB(
                    module: context.config.androidModule, flavor: flavor, variant: variant),
                relativeTo: CrossPlatformArtifactPaths.gradleProjectDirectory(context)
            )
        }
    }
}
