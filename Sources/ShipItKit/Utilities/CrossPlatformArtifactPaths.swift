import Foundation
import GradleKit

enum CrossPlatformArtifactPaths {

    /// The Android Gradle Plugin variant name for a flavor and build type, e.g. `freeRelease`.
    ///
    /// Only the first character of the build type is upper-cased, so camelCase names such as
    /// `stagingRelease` keep their casing. Without a flavor the build type is returned unchanged.
    static func combinedVariant(flavor: String?, variant: String) -> String {
        guard let flavor, !flavor.isEmpty else { return variant }
        return GradleTask.variantTask(prefix: flavor, variant: variant).name
    }

    /// `path` when it is absolute, otherwise `path` resolved against `directory`.
    static func absolute(_ path: String, relativeTo directory: String) -> String {
        if (path as NSString).isAbsolutePath { return path }
        return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
            .standardizedFileURL.path
    }

    /// The shell's working directory, or the process's when the shell has none.
    static func shellDirectory(_ context: ActionContext) -> String {
        context.shell.workingDirectory ?? FileManager.default.currentDirectoryPath
    }

    /// The Gradle project directory as an absolute path, anchored on the shell directory when relative.
    static func gradleProjectDirectory(_ context: ActionContext) -> String {
        absolute(context.config.gradleProjectDir, relativeTo: shellDirectory(context))
    }

    /// Converts a camelCase variant name (e.g. `"prodRelease"`) to hyphen-separated lowercase
    /// (e.g. `"prod-release"`), matching Gradle's AAB filename convention.
    static func hyphenatedVariant(_ variant: String) -> String {
        var result = ""
        for char in variant {
            if char.isUppercase && !result.isEmpty {
                result += "-"
            }
            result += String(char).lowercased()
        }
        return result
    }

    /// Returns the conventional native Gradle AAB path, relative to the Gradle project directory.
    ///
    /// The directory uses the combined camelCase variant name (e.g. `freeRelease`); the file name
    /// uses its hyphenated lowercase form (e.g. `app-free-release.aab`). A nested module such as
    /// `feature:app` lives in `feature/app` and names its file after the last segment.
    static func nativeAAB(module: String = "app", flavor: String? = nil, variant: String = "release") -> String {
        let combined = combinedVariant(flavor: flavor, variant: variant)
        let directory = module.replacingOccurrences(of: ":", with: "/")
        let name = module.split(separator: ":").last.map(String.init) ?? module
        return "\(directory)/build/outputs/bundle/\(combined)/\(name)-\(hyphenatedVariant(combined)).aab"
    }

    static func flutterAAB(flavor: String? = nil, variant: String = "release") -> String {
        let normalizedVariant = variant.lowercased()
        if let flavor, !flavor.isEmpty {
            let directory = combinedVariant(flavor: flavor, variant: normalizedVariant)
            return "build/app/outputs/bundle/\(directory)/app-\(flavor)-\(normalizedVariant).aab"
        }
        return "build/app/outputs/bundle/\(normalizedVariant)/app-\(normalizedVariant).aab"
    }

    static func flutterAPK(flavor: String? = nil, variant: String = "release") -> String {
        let normalizedVariant = variant.lowercased()
        if let flavor, !flavor.isEmpty {
            return "build/app/outputs/flutter-apk/app-\(flavor)-\(normalizedVariant).apk"
        }
        return "build/app/outputs/flutter-apk/app-\(normalizedVariant).apk"
    }

    static func reactNativeAAB(variant: String = "release") -> String {
        let normalizedVariant = variant.lowercased()
        return "android/app/build/outputs/bundle/\(normalizedVariant)/app-\(normalizedVariant).aab"
    }

    static func reactNativeAPK(variant: String = "release") -> String {
        let normalizedVariant = variant.lowercased()
        return "android/app/build/outputs/apk/\(normalizedVariant)/app-\(normalizedVariant).apk"
    }

    /// The IPA an upload without an explicit path should use, or `nil` when there is none.
    ///
    /// - Throws: ``ShipItError/invalidConfiguration(reason:)`` when this workflow run archived or exported but has no
    ///   single IPA to show for it. An IPA from an earlier run is never used instead.
    static func locateExportedIPA(context: ActionContext) throws -> String? {
        if let ledger = context.artifactLedger, ledger.attemptedIPA {
            if let ipa = ledger.singleIPA { return ipa }
            throw ShipItError.invalidConfiguration(
                reason: "No IPA from this workflow run to upload: \(ledger.missingIPAReason) Or set the IPA path on the upload step.")
        }
        let directory =
            context.config.iosBuildSystem == .flutter ? "build/ios/ipa" : context.config.exportOutputDirectory ?? "./build/export"
        let files = IPASnapshot(directory: directory, context: context).files
        return files.count == 1 ? files.keys.first : nil
    }
}

struct IPASnapshot: Sendable {
    struct Identity: Equatable, Sendable {
        let modified: Date
        let size: Int
        let inode: UInt64
    }

    let directory: String
    let files: [String: Identity]

    init(directory: String, context: ActionContext) {
        self.directory = CrossPlatformArtifactPaths.absolute(directory, relativeTo: CrossPlatformArtifactPaths.shellDirectory(context))
        files = Self.inventory(self.directory)
    }

    private static func inventory(_ directory: String) -> [String: Identity] {
        let manager = FileManager.default
        var files: [String: Identity] = [:]
        for name in (try? manager.contentsOfDirectory(atPath: directory)) ?? [] where name.hasSuffix(".ipa") {
            let path = (directory as NSString).appendingPathComponent(name)
            guard let attrs = try? manager.attributesOfItem(atPath: path),
                attrs[.type] as? FileAttributeType == .typeRegular,
                let date = attrs[.modificationDate] as? Date,
                let size = attrs[.size] as? Int,
                let inode = attrs[.systemFileNumber] as? NSNumber
            else { continue }
            files[path] = Identity(modified: date, size: size, inode: inode.uint64Value)
        }
        return files
    }

    func producedIPA() throws -> String {
        let changed = Self.inventory(directory).filter { files[$0.key] != $0.value }
        guard changed.count == 1, let path = changed.keys.first else {
            throw ShipItError.archiveFailed(
                exitCode: 1, log: "Expected exactly one new or updated IPA in \(directory), found \(changed.count).")
        }
        return path
    }
}
