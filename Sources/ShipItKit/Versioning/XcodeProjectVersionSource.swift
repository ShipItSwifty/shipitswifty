#if os(macOS)
import Foundation
import Logging
import PlutilKit
import SwiftyShell
import XcodeBuildKit
import XcrunKit

/// Reads the versions an Xcode project builds with, and writes them where the project keeps them.
///
/// Reads come from `xcodebuild -showBuildSettings` for the configured scheme and configuration. Writes go to:
/// - `project.pbxproj`, when the version is a literal `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`. `agvtool` can't do
///   this for a project with a generated Info.plist: `new-marketing-version` exits 0 and changes nothing.
/// - the Info.plist files, through `agvtool`, when the target's Info.plist holds a literal version, or when the project
///   can't be read with `xcodebuild`. `plutil` is the last resort.
///
/// A project whose version comes from an `.xcconfig` file or another setting is not writable here and throws.
struct XcodeProjectVersionSource: Sendable {
    /// What the versions are, and where they came from.
    struct Snapshot: Sendable {
        var version: String
        var buildNumber: String
        fileprivate var settings: Settings?
    }

    /// The build settings of the app target that matter for versioning.
    fileprivate struct Settings: Sendable {
        var values: [String: String] = [:]

        /// The target's Info.plist, when it has one of its own.
        var infoPlist: String? {
            guard let file = values["INFOPLIST_FILE"], !file.isEmpty else { return nil }
            if file.hasPrefix("/") { return file }
            guard let directory = values["PROJECT_DIR"] else { return nil }
            return directory + "/" + file
        }

        /// The value `key` holds in the Info.plist, unless it refers to a build setting.
        func plistLiteral(_ key: String) -> String? {
            guard let infoPlist, let data = FileManager.default.contents(atPath: infoPlist),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let value = plist[key] as? String, !value.isEmpty, !value.contains("$")
            else { return nil }
            return value
        }
    }

    private enum Field {
        case marketing, build

        var setting: String { self == .marketing ? "MARKETING_VERSION" : "CURRENT_PROJECT_VERSION" }
        var plistKey: String { self == .marketing ? "CFBundleShortVersionString" : "CFBundleVersion" }
    }

    private let context: ActionContext
    /// Whether to ask `xcodebuild` first. `false` goes straight to `agvtool`.
    private let usesBuildSettings: Bool
    private let logger = Logger.forType(subsystem: "ShipItSwifty", XcodeProjectVersionSource.self)

    init(context: ActionContext, usesBuildSettings: Bool) {
        self.context = context
        self.usesBuildSettings = usesBuildSettings
    }

    // MARK: - Read

    func read() async throws -> Snapshot {
        let settings = usesBuildSettings ? await buildSettings() : nil
        return Snapshot(
            version: try await read(.marketing, settings: settings),
            buildNumber: try await read(.build, settings: settings),
            settings: settings)
    }

    private func read(_ field: Field, settings: Settings?) async throws -> String {
        if let value = settings?.plistLiteral(field.plistKey) { return value }
        if let value = settings?.values[field.setting], !value.isEmpty { return value }

        do {
            let agvtool = Agvtool(context: context.shell)
            let command = field == .marketing ? agvtool.whatMarketingVersion(terse: .terse) : agvtool.whatVersion(terse: true)
            let output = try await inProjectDirectory(command, settings: settings).run()
            let value = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        } catch {
            logger.debug("agvtool could not read \(field.plistKey), falling back to plutil: \(error.localizedDescription)")
        }
        return try await readPlistValue(key: field.plistKey, settings: settings)
    }

    private func buildSettings() async -> Settings? {
        var xcodeBuild = XcodeBuild(context: context.shell)
        if let workspace = context.config.appWorkspace {
            xcodeBuild = xcodeBuild.workspace(workspace)
        } else if let project = context.config.appProject {
            xcodeBuild = xcodeBuild.project(project)
        }
        if let scheme = context.config.appScheme {
            xcodeBuild = xcodeBuild.option(.scheme(scheme))
        }
        // The versions of the configuration that is archived; Debug can hold others.
        xcodeBuild = xcodeBuild.option(.configuration(context.config.buildConfiguration))

        do {
            let output = try await xcodeBuild.showBuildSettings().run()
            return Self.appSettings(in: output.stdout, bundleID: context.config.bundleID)
        } catch let ShellError.exitFailure(command, output) {
            // xcodebuild can exit non-zero (e.g. 74) when packages haven't been resolved yet or a custom
            // TOOLCHAINS variable interferes. That is not fatal for reading a version.
            let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            logger.warning(
                "xcodebuild -showBuildSettings exited with status \(output.exitCode) for '\(command)'; falling back to agvtool/plutil: \(stderr.isEmpty ? "(no stderr)" : stderr)"
            )
        } catch {
            logger.warning("xcodebuild -showBuildSettings failed; falling back to agvtool/plutil: \(error.localizedDescription)")
        }
        return nil
    }

    /// The settings of the app target: the one with the configured bundle ID, else the first application, else the first
    /// target that has a marketing version.
    fileprivate static func appSettings(in output: String, bundleID: String?) -> Settings {
        var targets = [Settings()]
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Build settings for action") {
                targets.append(Settings())
                continue
            }
            guard let separator = line.range(of: " = ") else { continue }
            let key = line[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
            targets[targets.count - 1].values[key] = line[separator.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        return targets.first { bundleID != nil && $0.values["PRODUCT_BUNDLE_IDENTIFIER"] == bundleID }
            ?? targets.first { $0.values["PRODUCT_TYPE"] == "com.apple.product-type.application" }
            ?? targets.first { $0.values["MARKETING_VERSION"] != nil }
            ?? targets.last ?? Settings()
    }

    // MARK: - Write

    /// Writes the values that are not nil and returns the files that changed.
    func write(version: String?, buildNumber: String?, replacing current: Snapshot) async throws -> [String] {
        var files: [String] = []
        if let version { files += try await write(.marketing, value: version, settings: current.settings) }
        if let buildNumber { files += try await write(.build, value: buildNumber, settings: current.settings) }
        return files
    }

    private func write(_ field: Field, value: String, settings: Settings?) async throws -> [String] {
        guard let settings, let project = settings.values["PROJECT_FILE_PATH"],
            let current = settings.values[field.setting], !current.isEmpty
        else {
            return try await writeWithAgvtool(field, value: value, settings: settings)
        }

        let pbxproj = project + "/project.pbxproj"
        // Build numbers move together in every target, as agvtool does. A target with a marketing version of
        // its own keeps it.
        let replaced = try replaceSetting(field.setting, with: value, matching: field == .marketing ? current : nil, in: pbxproj)
        let files = replaced ? [pbxproj] : []
        if settings.plistLiteral(field.plistKey) != nil {
            return files + (try await writeWithAgvtool(field, value: value, settings: settings))
        }
        guard replaced else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "\(field.setting) is '\(current)', but '\(pbxproj)' has no such literal value to change. "
                    + "It probably comes from an .xcconfig file: set versioning.source to xcconfig and versioning.spec_path to that file."
            )
        }
        return files
    }

    /// Replaces literal `setting = value;` lines in a `project.pbxproj`. Returns whether any line was replaced.
    private func replaceSetting(_ setting: String, with value: String, matching current: String?, in path: String) throws -> Bool {
        var text = try VersionFileText(contentsOfFile: path)
        let expression = try NSRegularExpression(pattern: #"^(\s*"# + setting + #"\s*=\s*)("?)([^";$]*)\2(;.*)$"#)
        let isPlain = value.range(of: #"^[A-Za-z0-9_./]+$"#, options: .regularExpression) != nil
        guard isPlain || value.range(of: #"["\\\r\n]"#, options: .regularExpression) == nil else {
            throw ShipItError.invalidConfiguration(reason: "'\(value)' is not a valid \(setting).")
        }
        let literal = isPlain ? value : "\"\(value)\""
        var replaced = false
        for (index, line) in text.lines.enumerated() {
            guard let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                let before = Range(match.range(at: 1), in: line), let old = Range(match.range(at: 3), in: line),
                let after = Range(match.range(at: 4), in: line), current == nil || line[old] == current ?? ""
            else { continue }
            text.lines[index] = line[before] + literal + line[after]
            replaced = true
        }
        if replaced { try text.write(toFile: path) }
        return replaced
    }

    private func writeWithAgvtool(_ field: Field, value: String, settings: Settings?) async throws -> [String] {
        do {
            let agvtool = Agvtool(context: context.shell)
            let command = field == .marketing ? agvtool.newMarketingVersion(value) : agvtool.newVersion(value, all: true)
            let output = try await inProjectDirectory(command, settings: settings).run()
            return Self.updatedFiles(in: output.stdout, directory: settings?.values["PROJECT_DIR"])
        } catch let error as ShellError {
            logger.warning("agvtool failed, falling back to plutil: \(error.localizedDescription)")
            let path = try infoPlistPath(settings: settings)
            _ = try await Plutil(context: context.shell).replace(.string(value), at: field.plistKey, path: path).run()
            return [path]
        }
    }

    /// The files agvtool names in lines such as `Updated CFBundleVersion in "App.xcodeproj/../App/Info.plist" to 2`.
    private static func updatedFiles(in output: String, directory: String?) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("Updated "), let start = line.range(of: "in \""),
                let end = line.range(of: "\" to", range: start.upperBound..<line.endIndex)
            else { return nil }
            let base = URL(fileURLWithPath: directory ?? FileManager.default.currentDirectoryPath, isDirectory: true)
            return URL(fileURLWithPath: String(line[start.upperBound..<end.lowerBound]), relativeTo: base).standardizedFileURL.path
        }
    }

    private func inProjectDirectory(_ command: Agvtool, settings: Settings?) -> Agvtool {
        settings?.values["PROJECT_DIR"].map { command.workingDirectory($0) } ?? command
    }

    // MARK: - Info.plist

    private func readPlistValue(key: String, settings: Settings?) async throws -> String {
        let path = try infoPlistPath(settings: settings)
        do {
            let output = try await Plutil(context: context.shell).extractRaw(key, expectedType: .string, path: path).run()
            return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            logger.debug("plutil -extract failed, falling back to NSDictionary: \(error.localizedDescription)")
        }
        guard let value = NSDictionary(contentsOfFile: path)?[key] as? String else {
            throw ShipItError.invalidConfiguration(reason: "Key '\(key)' not found in Info.plist")
        }
        return value
    }

    private func infoPlistPath(settings: Settings?) throws -> String {
        let fileManager = FileManager.default
        let candidates =
            [settings?.infoPlist].compactMap { $0 } + [
                "./\(context.config.appScheme ?? "App")/Info.plist",
                "./Sources/Info.plist",
                "./Info.plist",
            ]
        if let found = candidates.first(where: fileManager.fileExists(atPath:)) { return found }

        if let enumerator = fileManager.enumerator(atPath: ".") {
            while let path = enumerator.nextObject() as? String {
                if path.hasSuffix("Info.plist"), !path.contains("DerivedData") { return path }
            }
        }
        throw ShipItError.invalidConfiguration(reason: "Could not find Info.plist")
    }
}
#endif
