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

    static func locateExportedIPA(context: ActionContext, fileManager: FileManager = .default) -> String? {
        let workingDirectory = context.shell.workingDirectory ?? fileManager.currentDirectoryPath
        let outputDirectory = context.config.exportOutputDirectory ?? "./build/export"
        if let ipa = firstIPA(in: outputDirectory, relativeTo: workingDirectory, fileManager: fileManager) {
            return ipa
        }

        guard context.config.iosBuildSystem == .flutter else { return nil }
        return firstIPA(in: "build/ios/ipa", relativeTo: workingDirectory, fileManager: fileManager)
    }

    private static func firstIPA(in directory: String, relativeTo workingDirectory: String, fileManager: FileManager) -> String? {
        let resolvedDirectory: String
        if (directory as NSString).isAbsolutePath {
            resolvedDirectory = directory
        } else {
            resolvedDirectory = (workingDirectory as NSString).appendingPathComponent(directory)
        }

        guard let contents = try? fileManager.contentsOfDirectory(atPath: resolvedDirectory) else {
            return nil
        }
        guard let ipaName = contents.sorted().first(where: { $0.hasSuffix(".ipa") }) else {
            return nil
        }
        return (resolvedDirectory as NSString).appendingPathComponent(ipaName)
    }
}
