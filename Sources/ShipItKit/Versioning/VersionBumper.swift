import AppStoreConnectKit
import Foundation
import GitCLIKit
import Logging
import SwiftyShell

/// Reads and writes the marketing version and build number in the configured version source.
///
/// Every write is read back. A value that did not stick, or that cannot be parsed, throws; a bump
/// never reports a version the project does not have.
///
/// ## Usage
/// ```swift
/// let bumper = VersionBumper(context: context)
/// let result = try await bumper.bump(options: .init(bump: .build))
/// print("New build: \(result.buildNumber)")
/// ```
public struct VersionBumper: Sendable {
    private let context: ActionContext
    private let logger = Logger.forType(subsystem: "ShipItSwifty", VersionBumper.self)

    /// Creates a `VersionBumper` bound to the given action context.
    ///
    /// - Parameter context: Execution context providing shell and configuration.
    public init(context: ActionContext) {
        self.context = context
    }

    /// Preview what a version bump would produce without writing any files.
    ///
    /// Reads the current values, computes the new values, and returns both — identical
    /// to `bump(options:)` except no files are modified. Use this to implement dry-run
    /// previews or to validate options before committing a change.
    ///
    /// - Parameter options: Which component to bump and how.
    /// - Returns: A `Preview` containing the before and after values.
    public func preview(options: VersionAction.Options) async throws -> Preview {
        try await plan(options: options).preview
    }

    /// A read-only snapshot of what `bump(options:)` would produce.
    public struct Preview: Sendable {
        /// The marketing version before the bump.
        public let currentVersion: String
        /// The build number in the project before the bump.
        public let currentBuildNumber: String
        /// The marketing version that would be written.
        public let newVersion: String
        /// The build number that would be written.
        public let newBuildNumber: String
        /// The versioning source that would be used.
        public let source: String
    }

    /// Bump the version according to the given options.
    ///
    /// - Parameter options: Which component to bump and how.
    /// - Returns: The new version and build number strings, and the files that hold them.
    public func bump(options: VersionAction.Options) async throws -> VersionAction.Result {
        let (preview, store, current) = try await plan(options: options)
        let version = preview.newVersion == preview.currentVersion ? nil : preview.newVersion
        let build = preview.newBuildNumber == preview.currentBuildNumber ? nil : preview.newBuildNumber

        var files: [String] = []
        if version != nil || build != nil {
            files = try await write(version: version, buildNumber: build, to: store, replacing: current)
            #if os(macOS)
            if case .file(let source) = store, source is ProjectSpecVersionSource {
                try await context.regenerateProjectAfterSpecChange()
            }
            #endif
            let written = try await read(store)
            guard written.version == preview.newVersion, written.buildNumber == preview.newBuildNumber else {
                throw ShipItError.invalidConfiguration(
                    reason:
                        "The version bump did not take effect. Expected \(preview.newVersion) (\(preview.newBuildNumber)), "
                        + "but version source '\(preview.source)' still reads \(written.version) (\(written.buildNumber)). "
                        + "Another file or setting probably overrides it; point versioning.source at the place that holds the version."
                )
            }
        }

        logger.info(
            "Version bumped: \(preview.currentVersion) (\(preview.currentBuildNumber)) -> \(preview.newVersion) (\(preview.newBuildNumber))"
        )
        return VersionAction.Result(
            version: preview.newVersion, buildNumber: preview.newBuildNumber, versionChanged: version != nil,
            files: relativePaths(files))
    }

    /// Read the current marketing version (`CFBundleShortVersionString`).
    public func readVersion() async throws -> String {
        try await readCurrent().version
    }

    /// Read the current build number (`CFBundleVersion`) from the project.
    ///
    /// With `versioning.source: asc` this is still the project's own number, not the store's.
    public func readBuildNumber() async throws -> String {
        try await readCurrent().buildNumber
    }

    /// Reads both values from the project, without contacting App Store Connect.
    func readCurrent() async throws -> (version: String, buildNumber: String) {
        let current = try await read(try store(for: context.config.versioningSource))
        return (current.version, current.buildNumber)
    }

    // MARK: - Where the version lives

    /// `asc` takes the build number from App Store Connect; the version itself lives in the project.
    private static let appStoreConnectSource = "asc"

    private enum Store: Sendable {
        case file(any VersionFileSource)
        #if os(macOS)
        case xcode(XcodeProjectVersionSource)
        #endif
    }

    private struct Values: Sendable {
        let version: String
        let buildNumber: String
        #if os(macOS)
        var xcode: XcodeProjectVersionSource.Snapshot? = nil
        #endif
    }

    /// Resolve which versioning source to use based on options and config.
    private func sourceName(options: VersionAction.Options) -> String {
        // Options target override takes highest priority
        guard let target = options.target else { return context.config.versioningSource }
        switch target.lowercased() {
        case "source_of_truth", "project_spec": return "project_spec"
        case "xcodeproj": return "xcodeproj"
        case "kmp", "gradle_properties": return "kmp"
        case "gradle", "build_gradle": return "gradle"
        case "xcconfig", "xcconfig_file": return "xcconfig"
        case "pubspec", "pubspec_yaml": return "pubspec"
        default: return target
        }
    }

    private func store(for source: String) throws -> Store {
        switch source {
        case "kmp": return .file(KMPVersionSource(context: context))
        case "gradle": return .file(GradleVersionSource(context: context))
        case "xcconfig": return .file(XcconfigVersionSource(context: context))
        case "pubspec": return .file(PubspecVersionSource(context: context))
        case Self.appStoreConnectSource:
            guard context.platform == .ios else {
                throw ShipItError.invalidConfiguration(
                    reason: "versioning.source 'asc' reads App Store builds and works only for iOS. Use gradle, kmp or pubspec for Android."
                )
            }
            return try store(for: projectSource)
        default: break
        }
        #if os(macOS)
        if source == "project_spec" { return .file(ProjectSpecVersionSource(context: context)) }
        return .xcode(XcodeProjectVersionSource(context: context, usesBuildSettings: source == "xcodeproj"))
        #else
        throw ShipItError.invalidConfiguration(
            reason: "Version source '\(source)' requires macOS. Use versioning.source: kmp for Linux-compatible versioning."
        )
        #endif
    }

    /// Where the project keeps its version when the source is `asc`: the kind of file `versioning.spec_path` names,
    /// else the framework's default.
    private var projectSource: String {
        let file = context.config.versioningSpecPath.map { URL(fileURLWithPath: $0) }
        switch file?.pathExtension.lowercased() {
        case "xcconfig": return "xcconfig"
        case "properties": return "kmp"
        case "gradle", "kts": return "gradle"
        case "yml", "yaml": return file?.lastPathComponent == "pubspec.yaml" ? "pubspec" : "project_spec"
        default: return context.config.iosBuildSystem == .flutter ? "pubspec" : "xcodeproj"
        }
    }

    private func read(_ store: Store) async throws -> Values {
        switch store {
        case .file(let source):
            do {
                return Values(version: try source.readVersion(), buildNumber: try source.readBuildNumber())
            } catch let error as CocoaError {
                throw ShipItError.invalidConfiguration(
                    reason:
                        "Could not read the version from source '\(context.config.versioningSource)': \(error.localizedDescription)")
            }
        #if os(macOS)
        case .xcode(let source):
            let snapshot = try await source.read()
            return Values(version: snapshot.version, buildNumber: snapshot.buildNumber, xcode: snapshot)
        #endif
        }
    }

    private func write(version: String?, buildNumber: String?, to store: Store, replacing current: Values) async throws -> [String] {
        switch store {
        case .file(let source):
            if let version { try source.writeVersion(version) }
            if let buildNumber { try source.writeBuildNumber(buildNumber) }
            return [try source.filePath()]
        #if os(macOS)
        case .xcode(let source):
            guard let snapshot = current.xcode else { return [] }
            return try await source.write(version: version, buildNumber: buildNumber, replacing: snapshot)
        #endif
        }
    }

    /// Unique paths, relative to the directory shell commands run in when they are inside it.
    private func relativePaths(_ paths: [String]) -> [String] {
        let root = URL(fileURLWithPath: CrossPlatformArtifactPaths.shellDirectory(context)).resolvingSymlinksInPath().path + "/"
        var seen: Set<String> = []
        return paths.compactMap { path in
            let absolute = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            let result = absolute.hasPrefix(root) ? String(absolute.dropFirst(root.count)) : absolute
            return seen.insert(result).inserted ? result : nil
        }
    }

    // MARK: - Compute New Values

    private func plan(options: VersionAction.Options) async throws -> (preview: Preview, store: Store, current: Values) {
        let source = sourceName(options: options)
        let store = try store(for: source)
        let current = try await read(store)
        logger.info("Current version: \(current.version), build: \(current.buildNumber) (source: \(source))")

        var version = current.version
        var build = current.buildNumber
        switch options.bump {
        case .build: build = try await nextBuildNumber(current: build, source: source, options: options)
        case .patch: version = try bumpSemver(version, component: .patch)
        case .minor: version = try bumpSemver(version, component: .minor)
        case .major: version = try bumpSemver(version, component: .major)
        case .set:
            version = options.version ?? version
            build = options.buildNumber ?? build
        }
        let preview = Preview(
            currentVersion: current.version, currentBuildNumber: current.buildNumber,
            newVersion: version, newBuildNumber: build, source: source)
        return (preview, store, current)
    }

    private func nextBuildNumber(current: String, source: String, options: VersionAction.Options) async throws -> String {
        switch options.strategy ?? BuildNumberStrategy(rawValue: context.config.versioningStrategy) ?? .sequential {
        case .sequential:
            if source == Self.appStoreConnectSource { return String(try await latestStoreBuild() + 1) }
            guard let number = Self.wholeNumber(current) else {
                throw ShipItError.invalidConfiguration(
                    reason: "Build number '\(current)' is not a whole number, so it cannot be incremented. "
                        + "Set a whole number, or use a version step with bump: set.")
            }
            return String(number + 1)

        case .timestamp:
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMddHHmm"
            return formatter.string(from: Date())

        case .commitCount:
            let output: ShellOutput
            do {
                output = try await GitCLI(context: context.shell).revList("HEAD", count: true).run()
            } catch let error as ShellError {
                throw ShipItError.invalidConfiguration(
                    reason: "The commitCount strategy could not count Git commits: \(error.localizedDescription)")
            }
            guard let count = Self.wholeNumber(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw ShipItError.invalidConfiguration(reason: "The commitCount strategy got no commit count from Git.")
            }
            return String(count)
        }
    }

    /// The highest build number uploaded to App Store Connect for the app, or 0 when it has no builds.
    private func latestStoreBuild() async throws -> Int {
        #if os(macOS)
        guard let bundleID = context.config.bundleID else {
            throw ShipItError.invalidConfiguration(
                reason: "versioning.source 'asc' needs app.bundle_id to find the app in App Store Connect.")
        }
        guard context.ascCredentials != nil else {
            throw ShipItError.invalidConfiguration(
                reason: "versioning.source 'asc' needs App Store Connect credentials. "
                    + "Set ASC_KEY_ID, ASC_ISSUER_ID, and ASC_PRIVATE_KEY (or ASC_PRIVATE_KEY_PATH).")
        }
        let numbers = try await mappingASCErrors {
            let apps = try await context.appStoreConnect.apps(bundleID: bundleID)
            guard let app = apps.data.first(where: { $0.attributes?.bundleId == bundleID }) else {
                throw ShipItError.apiError(statusCode: 404, body: "App with bundle ID '\(bundleID)' not found in App Store Connect")
            }
            // The newest upload is not always the highest number: an older version can get a late build.
            return try await context.appStoreConnect.builds(appID: app.id, limit: 200).data.compactMap { $0.attributes?.version }
        }
        guard let highest = numbers.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { return 0 }
        guard let latest = Self.wholeNumber(highest) else {
            throw ShipItError.invalidConfiguration(
                reason: "The highest build number in App Store Connect is '\(highest)', which is not a whole number. "
                    + "Upload a higher whole number with bump: set first, or use another versioning.source.")
        }
        logger.info("Highest build in App Store Connect: \(latest)")
        return latest
        #else
        throw ShipItError.invalidConfiguration(reason: "versioning.source 'asc' requires macOS.")
        #endif
    }

    private enum SemverComponent {
        case major, minor, patch
    }

    private func bumpSemver(_ version: String, component: SemverComponent) throws -> String {
        let parts = version.components(separatedBy: ".").map(Self.wholeNumber)
        let numbers = parts.compactMap { $0 }
        guard numbers.count == parts.count, (1...3).contains(numbers.count) else {
            throw ShipItError.invalidConfiguration(
                reason: "Version '\(version)' is not MAJOR.MINOR.PATCH, so it cannot be bumped. "
                    + "Use a version step with bump: set to give the next version.")
        }
        let padded = numbers + Array(repeating: 0, count: 3 - numbers.count)
        switch component {
        case .major: return "\(padded[0] + 1).0.0"
        case .minor: return "\(padded[0]).\(padded[1] + 1).0"
        case .patch: return "\(padded[0]).\(padded[1]).\(padded[2] + 1)"
        }
    }

    private static func wholeNumber(_ text: String) -> Int? {
        guard text.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(text), number < .max else { return nil }
        return number
    }
}
