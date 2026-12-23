import Foundation
import MobileCore
import MobileProject

/// What the files under a project root say about the platforms it targets.
///
/// Every command that has to pick a platform (`ai`, `generate`, `suggest-config`, `inspect`, `doctor` and config
/// resolution) reads this one detection, so they agree with each other.
public struct PlatformDetection: Sendable, Equatable {
    /// The conclusion drawn from the project files.
    public enum Finding: String, Sendable, Codable {
        case ios
        case android
        /// The project targets both platforms, so a command that needs one has to be told which.
        case both
        /// Nothing under the root identifies a platform.
        case unknown
    }

    public let finding: Finding
    /// The platform to proceed with when nothing declares one. It is only a guess when `finding` is `.both` or
    /// `.unknown`.
    public let assumedPlatform: Platform
    /// Whether `Package.swift` sits at the root. A package's example apps say nothing about the package itself, so
    /// nested directories are not searched.
    public let isSwiftPackage: Bool
    /// Whether the guess came from Gradle files or an Xcode container at the root.
    let rootMarker: Platform?

    /// Detects the platforms of the project at `rootPath` without running any tool.
    ///
    /// Gradle files and Xcode containers at the root count first. Flutter and React Native projects are read from
    /// their `ios/` and `android/` directories, and can target both when neither has been generated yet. Other
    /// projects with no root marker are searched a few directories deep. When that search finds only Gradle files, an
    /// Xcode project is looked for at any depth before the project is called Android.
    public static func detect(in rootPath: String, fileManager: FileManager = .default) -> PlatformDetection {
        let root = URL(fileURLWithPath: rootPath)
        let rootItems = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        let rootGradle = rootItems.contains(where: isGradleFile)
        let rootXcode = rootItems.contains(where: isXcodeContainer)

        let isSwiftPackage = rootItems.contains("Package.swift")
        var hasIOS = rootXcode
        var hasAndroid = rootGradle
        var targetsBothByFramework = false
        switch FrameworkDetector.detect(in: rootPath, fileManager: fileManager) {
        case .flutter, .reactNative:
            hasIOS = hasIOS || isDirectory(root.appendingPathComponent("ios"), fileManager: fileManager)
            hasAndroid = hasAndroid || isDirectory(root.appendingPathComponent("android"), fileManager: fileManager)
            targetsBothByFramework = !hasIOS && !hasAndroid
        case .kmp:
            hasIOS = hasIOS || containsNested(isXcodeContainer, under: root, fileManager: fileManager)
        case .native, nil:
            if !rootGradle && !rootXcode && !isSwiftPackage {
                hasIOS = containsNested(isXcodeContainer, under: root, fileManager: fileManager)
                hasAndroid = containsNested(isGradleFile, under: root, fileManager: fileManager)
                // An Android-only answer moves the project off the iOS default, so a deeper Xcode project must not be missed.
                if hasAndroid && !hasIOS {
                    hasIOS = containsNested(isXcodeContainer, under: root, maxDepth: .max, fileManager: fileManager)
                }
            }
        }

        let finding: Finding =
            switch (hasIOS, hasAndroid) {
            case (true, true): .both
            case (true, false): .ios
            case (false, true): .android
            case (false, false): targetsBothByFramework ? .both : .unknown
            }
        let rootMarker: Platform? = rootGradle ? .android : (rootXcode ? .ios : nil)
        let assumed = rootMarker ?? (finding == .android ? .android : .ios)
        return PlatformDetection(
            finding: finding, assumedPlatform: assumed, isSwiftPackage: isSwiftPackage, rootMarker: rootMarker)
    }

    /// Tells the user that the platform is a guess, or `nil` when `finding` settles it.
    public static func warning(for finding: Finding, assuming platform: Platform) -> String? {
        let remedy = "Pass --platform ios|android or set `platform:` in Shipfile.yml."
        return switch finding {
        case .both: "This project targets both iOS and Android; using \(platform.rawValue). \(remedy)"
        case .unknown: "Could not detect the target platform; assuming \(platform.rawValue). \(remedy)"
        case .ios, .android: nil
        }
    }

    private static func isGradleFile(_ name: String) -> Bool {
        ["gradlew", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"].contains(name)
    }

    private static func isXcodeContainer(_ name: String) -> Bool {
        name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
    }

    private static func isDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func containsNested(
        _ matches: (String) -> Bool, under root: URL, maxDepth: Int = 3, fileManager: FileManager
    ) -> Bool {
        let skipped: Set<String> = ["node_modules", "Pods", "DerivedData", "build"]
        let enumerator = fileManager.enumerator(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            if matches(url.lastPathComponent) { return true }
            if skipped.contains(url.lastPathComponent) || (enumerator?.level ?? 0) >= maxDepth {
                enumerator?.skipDescendants()
            }
        }
        return false
    }
}

/// The platform a command should use and where that answer came from.
public struct PlatformSelection: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case flag
        case shipfile
        case environment
        case detection(PlatformDetection)
    }

    public let platform: Platform
    public let source: Source

    public init(platform: Platform, source: Source) {
        self.platform = platform
        self.source = source
    }

    /// The finding that leaves the platform open, or `nil` when it was declared or detected.
    public var undecidedFinding: PlatformDetection.Finding? {
        guard case .detection(let detection) = source else { return nil }
        return detection.finding == .both || detection.finding == .unknown ? detection.finding : nil
    }

    /// Tells the user that the platform is a guess, or `nil` when it is not.
    public var warning: String? {
        undecidedFinding.flatMap { PlatformDetection.warning(for: $0, assuming: platform) }
    }

    /// Whether nothing could be detected because the project is a plain Swift package, which needs no platform.
    public var isPlainSwiftPackage: Bool {
        guard case .detection(let detection) = source else { return false }
        return detection.isSwiftPackage && detection.finding == .unknown
    }

    /// A short description of the source for logs.
    var sourceDescription: String {
        switch source {
        case .flag: "--platform"
        case .shipfile: "Shipfile"
        case .environment: "SHIPIT_PLATFORM"
        case .detection(let detection):
            switch detection.rootMarker {
            case .android: "detected Gradle project"
            case .ios: "detected Xcode project"
            case nil: detection.finding == .android ? "detected Gradle project" : "default"
            }
        }
    }
}
