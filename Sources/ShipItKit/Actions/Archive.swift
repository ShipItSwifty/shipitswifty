import FlutterKit
import Foundation
import GradleKit
import Logging
import MobileBuild
import MobileCore
import ReactNativeKit
import SwiftyShell
import XcodeBuildKit

/// Archives the app for distribution.
///
/// - **iOS**: Uses `xcodebuild archive`, producing a `.xcarchive`.
///   The resulting archive is consumed by `ExportAction` to produce an IPA.
/// - **Android**: Uses `./gradlew bundle<Variant>`, producing a signed `.aab` (Android App Bundle).
///   For APK-only builds use `BuildAction` instead. Gradle output is streamed live to the parent
///   process (so a 15-minute build shows progress in CI), and a concise build summary
///   (`BUILD SUCCESSFUL …`, the `actionable tasks: … from cache …` line, and any build-scan URL)
///   is always printed at info level — even without `--verbose`. When `outputPath` is set, the
///   produced `.aab` is copied to that deterministic path.
///
/// ## Usage
/// ```swift
/// // iOS
/// let result = try await ArchiveAction().run(
///     with: .init(scheme: "MyApp", exportMethod: "app-store"),
///     context: context
/// )
/// print("Archive: \(result.archivePath)")
///
/// // Android
/// let result = try await ArchiveAction().run(
///     with: .init(buildVariant: "release"),
///     context: androidContext
/// )
/// print("AAB: \(result.aabPath ?? "N/A")")
/// ```
public struct ArchiveAction: Action {
    public static let name = "archive"
    public static let description = "Archive the app (iOS: xcodebuild archive, Android: gradlew bundle)"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", ArchiveAction.self)

    /// Creates an `ArchiveAction`.
    public init() {}

    /// Configuration for the archive action.
    public struct Options: Codable, Sendable {
        // MARK: iOS options

        /// Xcode scheme to archive. (iOS only)
        public var scheme: String?

        /// Build configuration. Default: `Release`.
        public var configuration: String?

        /// Export method: `app-store`, `ad-hoc`, `development`, or `enterprise`. (iOS only)
        public var exportMethod: String?

        /// Output path for the produced artifact.
        ///
        /// - iOS: path for the `.xcarchive`. Default: `./build/<scheme>.xcarchive`.
        /// - Android: when set, the produced `.aab` is copied to this path (intermediate
        ///   directories are created, existing files overwritten) and the copied path is
        ///   returned as `aabPath`. Enables clean build-in-one-job / upload-in-another-job
        ///   splits (mirrors `play-store --aab`). When unset, the Gradle output location is used.
        public var outputPath: String?

        /// Whether to include debug symbols. (iOS only)
        public var includeSymbols: Bool?

        /// Whether to include bitcode. (iOS only)
        public var includeBitcode: Bool?

        // MARK: Android options

        /// Gradle module name (e.g. `"app"`). Defaults to `config.androidModule`. (Android only)
        public var module: String?

        /// Build variant (e.g. `"release"`, `"debug"`). Defaults to `config.androidBuildVariant`. (Android only)
        public var buildVariant: String?

        /// Product flavor (e.g. `"free"`, `"paid"`). Combined with `buildVariant`. (Android only)
        public var flavor: String?

        /// Additional Gradle `-P` properties. (Android only)
        public var gradleProperties: [String: String]?

        /// Gradle task scope — `module` (default) or `root`. (Android only)
        public var scope: GradleTaskScope?

        /// Retry policy for transient infrastructure failures. (iOS only)
        ///
        /// Covers transient Apple provisioning-server and network failures that occur
        /// when `-allowProvisioningUpdates` contacts Apple's servers during archive.
        /// Permanent failures (missing certificate, invalid team ID) are never retried.
        public var infrastructureRetry: InfrastructureRetryScheduler.Options?

        /// Creates `Options` for the archive action.
        ///
        /// All parameters are optional; unset values fall back to `ResolvedConfig`.
        public init(
            scheme: String? = nil,
            configuration: String? = nil,
            exportMethod: String? = nil,
            outputPath: String? = nil,
            includeSymbols: Bool? = nil,
            includeBitcode: Bool? = nil,
            module: String? = nil,
            buildVariant: String? = nil,
            flavor: String? = nil,
            gradleProperties: [String: String]? = nil,
            scope: GradleTaskScope? = nil,
            infrastructureRetry: InfrastructureRetryScheduler.Options? = nil
        ) {
            self.scheme = scheme
            self.configuration = configuration
            self.exportMethod = exportMethod
            self.outputPath = outputPath
            self.includeSymbols = includeSymbols
            self.includeBitcode = includeBitcode
            self.module = module
            self.buildVariant = buildVariant
            self.flavor = flavor
            self.gradleProperties = gradleProperties
            self.scope = scope
            self.infrastructureRetry = infrastructureRetry
        }
    }

    /// Result of a successful archive.
    public struct Result: Codable, Sendable {
        /// Path to the created `.xcarchive`. (iOS native/KMP/RN)
        /// For Flutter iOS, this contains the IPA path instead (Flutter skips xcarchive).
        public let archivePath: String?

        /// Absolute path of the generated `.aab` file, or of its copy at `outputPath`. (Android)
        ///
        /// Native and KMP paths are the bundle Gradle reported, under the Gradle project directory;
        /// Flutter and React Native paths are anchored on the shell working directory (the project root).
        public let aabPath: String?

        /// Path to the generated `.ipa` file. Set for Flutter iOS where no xcarchive is created.
        public let ipaPath: String?

        /// Exit code from the underlying tool.
        public let exitCode: Int

        /// Creates an iOS xcarchive `Result`.
        public init(archivePath: String, exitCode: Int = 0) {
            self.archivePath = archivePath
            self.aabPath = nil
            self.ipaPath = nil
            self.exitCode = exitCode
        }

        /// Creates an Android `Result`.
        public init(aabPath: String?, exitCode: Int = 0) {
            self.archivePath = nil
            self.aabPath = aabPath
            self.ipaPath = nil
            self.exitCode = exitCode
        }

        /// Creates a Flutter iOS `Result` where the IPA is produced directly (no xcarchive).
        public init(ipaPath: String?, exitCode: Int = 0) {
            self.archivePath = nil
            self.aabPath = nil
            self.ipaPath = ipaPath
            self.exitCode = exitCode
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        let buildSystem: AppFramework =
            context.platform == .ios
            ? context.config.iosBuildSystem
            : context.config.androidBuildSystem

        switch (context.platform, buildSystem) {
        case (.ios, .native):
            #if os(macOS)
            return try await runIOS(options: options, context: context)
            #else
            throw ShipItError.invalidConfiguration(reason: "iOS archives require macOS.")
            #endif
        case (.ios, .kmp):
            #if os(macOS)
            return try await runKMPIOSArchive(options: options, context: context)
            #else
            throw ShipItError.invalidConfiguration(reason: "KMP iOS archives require macOS.")
            #endif
        case (.android, .native), (.android, .kmp):
            return try await runAndroid(options: options, context: context)
        case (_, .flutter):
            return try await runFlutterArchive(options: options, context: context)
        case (.ios, .reactNative):
            #if os(macOS)
            return try await runReactNativeIOSArchive(options: options, context: context)
            #else
            throw ShipItError.invalidConfiguration(reason: "React Native iOS archives require macOS.")
            #endif
        case (.android, .reactNative):
            return try await runReactNativeAndroidArchive(options: options, context: context)
        }
    }

    // MARK: - Flutter Archive

    /// Flutter iOS: `flutter build ipa` → IPA at `build/ios/ipa/*.ipa` (no xcarchive).
    /// Flutter Android: `flutter build appbundle` → AAB at `build/app/outputs/bundle/release/app-release.aab`.
    private func runFlutterArchive(options: Options, context: ActionContext) async throws -> Result {
        let flavor = options.flavor
        switch context.platform {
        case .ios:
            #if os(macOS)
            logger.info("Archiving Flutter iOS app (flutter build ipa\(flavor.map { " --flavor \($0)" } ?? ""))")
            let snapshot = IPASnapshot(directory: "build/ios/ipa", context: context)
            let outcome = try await context.buildFlutter(.ipa(mode: .release, flavor: flavor)) { .archiveFailed(exitCode: $0, log: $1) }
            let ipaPath = try snapshot.producedIPA()
            logger.info("Flutter iOS archive succeeded. IPA: \(ipaPath)")
            return Result(ipaPath: ipaPath, exitCode: Int(outcome.output.exitCode))
            #else
            throw ShipItError.invalidConfiguration(reason: "Flutter iOS archives require macOS.")
            #endif
        case .android:
            logger.info("Archiving Flutter Android app (flutter build appbundle\(flavor.map { " --flavor \($0)" } ?? ""))")
            let outcome = try await context.buildFlutter(.appbundle(mode: .release, flavor: flavor)) {
                .archiveFailed(exitCode: $0, log: $1)
            }
            let aabPath =
                outcome.artifacts(.aab).first
                ?? CrossPlatformArtifactPaths.absolute(
                    CrossPlatformArtifactPaths.flutterAAB(flavor: flavor),
                    relativeTo: CrossPlatformArtifactPaths.shellDirectory(context))
            try requireBundle(at: aabPath)
            logger.info("Flutter Android archive succeeded. AAB: \(aabPath)")
            return Result(aabPath: aabPath, exitCode: Int(outcome.output.exitCode))
        }
    }

    // MARK: - React Native iOS Archive (xcodebuild archive)

    #if os(macOS)
    /// React Native iOS archive runs standard `xcodebuild archive` on the generated Xcode project.
    ///
    /// Unlike Flutter, the RN CLI does not produce an App Store-ready IPA — `xcodebuild archive`
    /// and `xcodebuild -exportArchive` (via `ExportAction`) are required.
    private func runReactNativeIOSArchive(
        options: Options, context: ActionContext
    ) async throws -> Result {
        logger.info("Archiving React Native iOS app via xcodebuild archive")
        return try await runIOS(options: options, context: context)
    }
    #endif

    // MARK: - React Native Android Archive (npx react-native build-android)

    /// React Native Android archive uses the RN CLI which wraps Gradle.
    ///
    /// The RN CLI correctly bundles the JS layer before invoking Gradle, producing
    /// `android/app/build/outputs/bundle/release/app-release.aab`.
    private func runReactNativeAndroidArchive(
        options: Options, context: ActionContext
    ) async throws -> Result {
        let variant = options.buildVariant ?? context.config.androidBuildVariant
        let task = GradleTask.bundle(variant: variant).name
        logger.info("Archiving React Native Android app (npx react-native build-android --mode=\(variant) --tasks \(task))")

        let rn = ReactNative(context: context.shell).buildAndroid(mode: .other(variant), tasks: [task])

        let started = Date()
        do {
            let output = try await rn.run()
            guard output.exitCode == 0 else {
                let log = ShellRunHelpers.combinedLog(output)
                if shouldFallbackFromReactNativeBuildCommand(log: log) {
                    logger.warning("React Native build-android archive command unavailable; falling back to Gradle bundle")
                    return try await runReactNativeAndroidGradleArchive(options: options, context: context)
                }
                logger.error("React Native Android archive failed with exit code \(output.exitCode)")
                throw ShipItError.archiveFailed(exitCode: Int(output.exitCode), log: log)
            }

            let aabPath = try reactNativeBundle(variant: variant, startedAt: started, context: context)
            logger.info("React Native Android archive succeeded. AAB: \(aabPath)")
            return Result(aabPath: aabPath, exitCode: Int(output.exitCode))
        } catch let ShellError.exitFailure(_, shellOutput) {
            let log = ShellRunHelpers.combinedLog(shellOutput)
            if shouldFallbackFromReactNativeBuildCommand(log: log) {
                logger.warning("React Native build-android archive command unavailable; falling back to Gradle bundle")
                return try await runReactNativeAndroidGradleArchive(options: options, context: context)
            }
            logger.error("React Native Android archive failed with exit code \(shellOutput.exitCode)")
            throw ShipItError.archiveFailed(exitCode: Int(shellOutput.exitCode), log: log)
        }
    }

    private func runReactNativeAndroidGradleArchive(
        options: Options,
        context: ActionContext
    ) async throws -> Result {
        let module = context.reactNativeAndroidModule
        let variant = options.buildVariant ?? context.config.androidBuildVariant
        let task: GradleTask = variant.lowercased() == "debug" ? .bundleDebug : .bundleRelease

        let started = Date()
        let outcome = try await context.runReactNativeGradleTask(
            task.qualified(module: module),
            extraProperties: options.gradleProperties,
            failed: { exitCode, log in .archiveFailed(exitCode: exitCode, log: log) }
        )

        let aabPath = try reactNativeBundle(variant: variant, startedAt: started, context: context)
        return Result(aabPath: aabPath, exitCode: Int(outcome.output.exitCode))
    }

    /// The bundle a React Native build wrote for `variant`. The path is relative to the project root, where the shell
    /// runs, not to the Gradle directory.
    private func reactNativeBundle(variant: String, startedAt: Date, context: ActionContext) throws -> String {
        let outputs = CrossPlatformArtifactPaths.absolute(
            "android/\(context.reactNativeAndroidModule)/build/outputs/bundle",
            relativeTo: CrossPlatformArtifactPaths.shellDirectory(context))
        let manager = FileManager.default
        let bundles = ((try? manager.contentsOfDirectory(atPath: outputs)) ?? [])
            .filter { $0.lowercased() == variant.lowercased() }
            .flatMap { directory in
                ((try? manager.contentsOfDirectory(atPath: "\(outputs)/\(directory)")) ?? [])
                    .filter { $0.hasSuffix(".aab") }
                    .map { "\(outputs)/\(directory)/\($0)" }
            }
        return try singleBundle(bundles, startedAt: startedAt, variant: variant, choosesFlavor: false)
    }

    /// Picks the one bundle a build produced.
    ///
    /// The output directory keeps bundles of earlier builds when their names differ, for example with a versioned
    /// `archivesBaseName`. Files written since the build started win; when Gradle reused an up-to-date bundle, there
    /// must be exactly one.
    ///
    /// Without a flavor, bundles in several variant directories are different apps. Which one Gradle happened to
    /// rewrite says nothing about which one is wanted, so that is an error whatever their age.
    private func singleBundle(_ bundles: [String], startedAt: Date, variant: String, choosesFlavor: Bool) throws -> String {
        let variants = Set(bundles.map { URL(fileURLWithPath: $0).deletingLastPathComponent().lastPathComponent })
        if !choosesFlavor, variants.count > 1 {
            let reason =
                "The build output holds AABs of \(variants.count) variants (\(variants.sorted().joined(separator: ", "))): \(bundles.joined(separator: ", ")). To choose one, set flavor. If a variant no longer exists, delete its output or run a clean build."
            logger.error("\(reason)")
            throw ShipItError.archiveFailed(exitCode: 0, log: reason)
        }
        let fresh = bundles.filter { path in
            let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            return modified.map { $0 >= startedAt.addingTimeInterval(-1) } ?? false
        }
        let candidates = fresh.isEmpty ? bundles : fresh
        if candidates.count == 1 { return candidates[0] }
        let reason =
            candidates.isEmpty
            ? "The build reported success but left no AAB for variant '\(variant)'. Check build_variant and module, and set flavor if the project has product flavors."
            : "The build output holds \(candidates.count) AABs for variant '\(variant)' and none can be singled out: \(candidates.joined(separator: ", ")). If they are different flavors, set flavor. Otherwise delete the old ones or run a clean build."
        logger.error("\(reason)")
        throw ShipItError.archiveFailed(exitCode: 0, log: reason)
    }

    private func requireBundle(at path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else {
            throw ShipItError.archiveFailed(exitCode: 0, log: "The build reported success but no AAB exists at '\(path)'.")
        }
    }

    #if os(macOS)
    private func runKMPIOSArchive(options: Options, context: ActionContext) async throws -> Result {
        let configuration = options.configuration ?? context.config.buildConfiguration
        try await context.ensureProjectGenerated()
        try await context.linkKMPFramework(
            buildConfiguration: configuration,
            target: context.config.kmpArchiveTarget,
            module: options.module
        )
        return try await runIOS(options: options, context: context)
    }
    #endif

    // MARK: - iOS Archive

    #if os(macOS)
    private func runIOS(options: Options, context: ActionContext) async throws -> Result {
        let scheme = options.scheme ?? context.config.appScheme
        guard let scheme else {
            throw ShipItError.invalidConfiguration(reason: "Archive requires a scheme. Set app.scheme in Shipfile.yml or pass --scheme.")
        }

        let configuration = options.configuration ?? context.config.buildConfiguration
        let archivePath =
            options.outputPath
            ?? context.config.archiveOutputPath
            ?? "./build/\(scheme).xcarchive"

        logger.info("Archiving scheme '\(scheme)' (\(configuration)) -> \(archivePath)")

        // Materialize ASC API key flags so `-allowProvisioningUpdates` can authenticate
        // to Apple in headless CI. Resolved only for automatic signing; cleaned up after
        // all retry attempts complete.
        let ascAuth =
            context.config.automaticCodeSigning
            ? try ASCAuthenticationKey.resolve(config: context.config)
            : nil
        defer { ascAuth?.cleanup() }

        var buildSettings: [String: String] = [:]
        var additionalOptions: [XcodeBuildOption] = []
        if context.config.automaticCodeSigning {
            additionalOptions = [.allowProvisioningUpdates] + (ascAuth?.options ?? [])
            if let teamID = context.config.teamID { buildSettings["DEVELOPMENT_TEAM"] = teamID }
        }
        // Explicit xcargs win over the team ID.
        buildSettings.merge(context.config.xcargs) { _, explicit in explicit }

        let container: XcodeContainer?
        if let workspace = context.config.appWorkspace {
            container = .workspace(workspace)
        } else if let project = context.config.appProject {
            container = .project(project)
        } else {
            container = nil
        }

        let request = XcodeBuildRequest(
            container: container,
            scheme: scheme,
            configuration: configuration,
            derivedDataPath: context.config.derivedDataPath,
            buildSettings: buildSettings,
            additionalOptions: additionalOptions
        )

        let attempt = makeArchiveAttempt(request: request, archivePath: archivePath, context: context)
        return try await InfrastructureRetryScheduler.executeIfConfigured(
            options: options.infrastructureRetry,
            classifier: IOSArchiveInfrastructureClassifier(),
            label: "\(scheme) archive",
            operation: attempt
        ) { error in
            if let shipItError = error as? ShipItError,
                case .archiveFailed(_, let log) = shipItError
            {
                return .init(log: log)
            }
            return nil
        }
    }

    private func makeArchiveAttempt(
        request: XcodeBuildRequest,
        archivePath: String,
        context: ActionContext
    ) -> @Sendable () async throws -> Result {
        { [logger] in
            let outcome = try await mappingBuildFailures(
                { exitCode, log in
                    logger.error("Archive failed with exit code \(exitCode)")
                    return .archiveFailed(exitCode: exitCode, log: log)
                },
                {
                    try await XcodeBuilder(shell: context.shell, output: context.buildOutput)
                        .archive(request, archivePath: archivePath)
                })
            logger.info("Archive succeeded: \(archivePath)")
            if let line = outcome.resultLine { logger.info("\(line)") }
            if outcome.warnings > 0 || outcome.errors > 0 {
                logger.info("\(outcome.warnings) warning(s), \(outcome.errors) error(s)")
            }
            return Result(archivePath: archivePath, exitCode: Int(outcome.output.exitCode))
        }
    }

    #endif

    // MARK: - Android Archive (gradlew bundle)

    private func runAndroid(options: Options, context: ActionContext) async throws -> Result {
        let module = options.module ?? context.config.androidModule
        let variant = options.buildVariant ?? context.config.androidBuildVariant
        let flavor = options.flavor ?? context.config.androidGradleProperties["flavor"]
        let scope = options.scope ?? context.config.androidScope

        // Determine task: bundleFreeRelease or bundleRelease
        let task = GradleTask.variantTask(prefix: "bundle", flavor: flavor, variant: variant)

        // Qualify based on scope
        let scopedTask: GradleTask
        switch scope {
        case .root:
            scopedTask = task
        case .module:
            scopedTask = task.qualified(module: module)
        }

        logger.info("Bundling Android module '\(module)' with task '\(scopedTask.name)'")
        let started = Date()

        let outcome = try await mappingBuildFailures(
            { exitCode, log in
                logger.error("Android bundle failed with exit code \(exitCode)")
                return .archiveFailed(exitCode: exitCode, log: log)
            },
            {
                try await context.gradleBuilder().run(
                    [scopedTask],
                    in: context.gradleProject(extraProperties: options.gradleProperties),
                    modules: scope == .module ? [module] : [])
            })

        logger.info("Android bundle succeeded for module '\(module)'")
        // Output already streamed live via the build output policy — no debug re-dump.

        // Always surface the build summary at info level (not gated on --verbose) so the
        // cache-effectiveness signal is visible in CI. Best-effort: missing lines are skipped.
        logBuildSummary(from: outcome.output.stdout)
        for note in outcome.diagnostics { logger.warning("\(note)") }

        var aabPath = try singleBundle(
            recordedBundles(from: outcome, module: module), startedAt: started,
            variant: CrossPlatformArtifactPaths.combinedVariant(flavor: flavor, variant: variant), choosesFlavor: flavor != nil)
        logger.info("Android AAB path: \(aabPath)")

        // Copy the AAB to a deterministic path when --output is set, so a build job can
        // hand a stable artifact path to a separate upload job (mirrors `play-store --aab`).
        if let outputPath = options.outputPath {
            aabPath = try copyAAB(from: aabPath, to: outputPath, baseDir: CrossPlatformArtifactPaths.shellDirectory(context))
        }

        return Result(aabPath: aabPath, exitCode: Int(outcome.output.exitCode))
    }

    private func copyAAB(from sourcePath: String, to outputPath: String, baseDir: String) throws -> String {
        let destination: String =
            (outputPath as NSString).isAbsolutePath
            ? outputPath
            : (baseDir as NSString).appendingPathComponent(outputPath)

        let destURL = URL(fileURLWithPath: destination)
        let fm = FileManager.default
        try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination) {
            try fm.removeItem(atPath: destination)
        }
        try fm.copyItem(atPath: sourcePath, toPath: destination)
        logger.info("Copied AAB to output path: \(destination)")
        return destination
    }

    /// Logs the highest-signal lines of a Gradle build at info level. Never throws.
    private func logBuildSummary(from stdout: String) {
        let summary = GradleBuildSummary.parse(stdout)
        if let line = summary.buildResultLine { logger.info("\(line)") }
        if let line = summary.actionableTasksLine { logger.info("\(line)") }
        if let url = summary.buildScanURL { logger.info("Build scan: \(url)") }
    }

    // MARK: - Private Helpers

    /// The bundles Gradle's output holds for `module`, including a task's cached outputs. All modules' when it has none.
    private func recordedBundles(from outcome: BuildOutcome, module: String) -> [String] {
        let bundles = outcome.artifacts(.aab)
        let moduleDirectory = "/" + module.replacingOccurrences(of: ":", with: "/") + "/build/outputs/"
        let own = bundles.filter { $0.contains(moduleDirectory) }
        return own.isEmpty ? bundles : own
    }
}
