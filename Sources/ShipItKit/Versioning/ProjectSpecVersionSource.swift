#if os(macOS)
import Foundation
import Logging
import SwiftyShell

/// Reads and writes version values directly in a project spec YAML file
/// (e.g. XcodeGen's `project.yml`).
///
/// This is the versioning backend used when `versioning.source` is `project_spec`.
/// Instead of mutating the generated `.xcodeproj` (which would be overwritten on
/// next generation), it updates the source-of-truth spec file so that subsequent
/// project generation picks up the new values.
///
/// ## Supported keys
/// The build settings are expected to appear under `settings:` in the YAML file,
/// typically as:
/// ```yaml
/// settings:
///   CURRENT_PROJECT_VERSION: "42"
///   MARKETING_VERSION: "1.2.0"
/// ```
///
/// A key may appear in several `settings:` blocks. A write updates all of them, so an app and its
/// extensions stay in step. Blocks that hold different values throw, because the spec does not say
/// which one the app uses. Values that refer to another setting, such as `$(APP_VERSION)`, are skipped.
///
/// The key names are configurable via `versioning.build_key` and
/// `versioning.marketing_key` in the Shipfile.
struct ProjectSpecVersionSource: VersionFileSource {
    private let context: ActionContext
    private let logger = Logger.forType(subsystem: "ShipItSwifty", ProjectSpecVersionSource.self)

    init(context: ActionContext) {
        self.context = context
    }

    /// The path to the project spec file.
    private var specPath: String {
        context.config.versioningSpecPath
            ?? context.config.projectGenerationSpecPath
            ?? "project.yml"
    }

    /// The YAML key used for the build number.
    private var buildKey: String {
        context.config.versioningBuildKey
    }

    /// The YAML key used for the marketing version.
    private var marketingKey: String {
        context.config.versioningMarketingKey
    }

    // MARK: - Read

    /// Read the current marketing version from the project spec.
    func readVersion() throws -> String {
        guard let value = try settings(marketingKey, in: loadSpec()).first?.value else {
            throw ShipItError.invalidConfiguration(
                reason: "Could not find '\(marketingKey)' in project spec at '\(specPath)'. "
                    + "Ensure the setting exists under a `settings:` block."
            )
        }
        return value
    }

    /// Read the current build number from the project spec.
    func readBuildNumber() throws -> String {
        guard let value = try settings(buildKey, in: loadSpec()).first?.value else {
            throw ShipItError.invalidConfiguration(
                reason: "Could not find '\(buildKey)' in project spec at '\(specPath)'. "
                    + "Ensure the setting exists under a `settings:` block."
            )
        }
        return value
    }

    // MARK: - Write

    /// Write a new marketing version to the project spec.
    func writeVersion(_ version: String) throws {
        try updateSetting(key: marketingKey, value: version)
        logger.info("Set \(marketingKey) to '\(version)' in '\(specPath)'")
    }

    /// Write a new build number to the project spec.
    func writeBuildNumber(_ build: String) throws {
        try updateSetting(key: buildKey, value: build)
        logger.info("Set \(buildKey) to '\(build)' in '\(specPath)'")
    }

    // MARK: - Private Helpers

    func filePath() throws -> String {
        guard FileManager.default.fileExists(atPath: specPath) else {
            throw ShipItError.invalidConfiguration(
                reason: "Project spec file not found at '\(specPath)'. "
                    + "Set versioning.spec_path or project_generation.spec_path in Shipfile.yml."
            )
        }
        return specPath
    }

    private func loadSpec() throws -> VersionFileText {
        try VersionFileText(contentsOfFile: try filePath())
    }

    private struct Setting {
        let index: Int
        let before: String
        let quote: String
        let value: String
        let after: String
    }

    /// Every line that sets `key` to a literal, quoted or not, with an optional trailing comment.
    ///
    /// Throws when the lines disagree on the value.
    private func settings(_ key: String, in text: VersionFileText) throws -> [Setting] {
        let pattern =
            #"^(\s*"# + NSRegularExpression.escapedPattern(for: key) + #":\s+)(["']?)([^"'#]*[^"'#\s])\2(\s*(?:\s#.*)?)$"#
        let expression = try NSRegularExpression(pattern: pattern)
        let found = text.lines.enumerated().compactMap { index, line -> Setting? in
            guard let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            let groups = (1...4).map { group in
                Range(match.range(at: group), in: line).map { String(line[$0]) } ?? ""
            }
            guard !groups[2].contains("$") else { return nil }
            return Setting(index: index, before: groups[0], quote: groups[1], value: groups[2], after: groups[3])
        }
        let values = Set(found.map(\.value))
        guard values.count <= 1 else {
            throw ShipItError.invalidConfiguration(
                reason: "'\(key)' has different values in '\(specPath)': \(values.sorted().joined(separator: ", ")). "
                    + "ShipIt cannot tell which one the app uses. Give them the same value, set the key once, "
                    + "or name a key that only the app uses in versioning.marketing_key or versioning.build_key."
            )
        }
        return found
    }

    /// Updates every line that sets `key`, keeping formatting, comments and quoting.
    private func updateSetting(key: String, value: String) throws {
        var text = try loadSpec()
        let targets = try settings(key, in: text)
        guard !targets.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason: "Could not find '\(key)' in project spec at '\(specPath)' to update. "
                    + "Ensure the setting exists in your spec file."
            )
        }
        // YAML reads an unquoted 1.10 as the number 1.1.
        let readsAsNumber = value.range(of: #"^\d+\.\d+$"#, options: .regularExpression) != nil
        for target in targets {
            let quote = target.quote.isEmpty && readsAsNumber ? "\"" : target.quote
            text.lines[target.index] = target.before + quote + value + quote + target.after
        }
        try text.write(toFile: specPath)
    }
}
#endif
