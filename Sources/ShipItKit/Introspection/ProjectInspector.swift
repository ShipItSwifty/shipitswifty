import Foundation
import MobileCore
import MobileProject
import SwiftyShell
import XcodeBuildKit

public struct ProjectInspector: Sendable {
    private let rootPath: String
    private let shell: ShellContext

    public init(rootPath: String = FileManager.default.currentDirectoryPath, shell: ShellContext = ShellContext()) {
        self.rootPath = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
        self.shell = shell
    }

    public func inspect(includeXcode: Bool = true) async throws -> ProjectInspection {
        let fileManager = FileManager.default
        let containers = discoverXcodeContainers(fileManager: fileManager)
        let testPlans = discoverTestPlans(fileManager: fileManager)
        let preferredContainer = preferredContainer(from: containers)
        #if os(macOS)
        let schemes = try await inspectSchemes(in: includeXcode ? preferredContainer : nil)
        #else
        let schemes: [ProjectInspection.SchemeSummary] = []
        #endif
        let suggestedAppConfig = suggestedAppConfig(from: preferredContainer, schemes: schemes)
        let gradleFiles = discoverGradleFiles(fileManager: fileManager)
        let suggestedAndroidPackageName = suggestedAndroidPackageName(fileManager: fileManager)
        let platformDetection = PlatformDetection.detect(in: rootPath, fileManager: fileManager)
        let detectedPlatform = platformDetection.assumedPlatform
        let detectedBuildSystem = FrameworkDetector.detect(in: rootPath, fileManager: fileManager)
        let buildSystemFiles = discoverBuildSystemFiles(
            for: detectedBuildSystem, fileManager: fileManager)
        let swiftPackage = inspectSwiftPackage(fileManager: fileManager)

        var warnings: [String] = []
        if containers.isEmpty && gradleFiles.isEmpty && detectedBuildSystem == nil && swiftPackage == nil {
            warnings.append("No .xcworkspace, .xcodeproj, Gradle, or cross-platform project files were found under the selected path.")
        } else if containers.isEmpty && detectedPlatform == .ios && detectedBuildSystem == nil && swiftPackage == nil {
            warnings.append("No .xcworkspace or .xcodeproj files were found under the selected path.")
        }
        if includeXcode && !containers.isEmpty && schemes.isEmpty {
            warnings.append("No shared schemes were discovered for the preferred Xcode container.")
        }
        if containers.count > 1 {
            warnings.append("Multiple Xcode containers were found. Review the suggested workspace/project before using generated config.")
        }
        if testPlans.count > 1 {
            warnings.append("Multiple .xctestplan files were found. Confirm which plan the generated test workflow should use.")
        }
        if let swiftPackage, !swiftPackage.isHostTestable {
            warnings.append(
                "Package sources import frameworks this machine cannot build (\(swiftPackage.hostIncompatibleSources.prefix(3).joined(separator: ", "))), so `swift test` cannot run them; test the package with xcodebuild on a simulator."
            )
        }
        if let detectedBuildSystem {
            warnings.append(
                "Detected \(detectedBuildSystem.rawValue) project. Set `ios.build_system: \(detectedBuildSystem.rawValue)` and `android.build_system: \(detectedBuildSystem.rawValue)` in Shipfile.yml to opt into framework-aware builds."
            )
        }

        return ProjectInspection(
            rootPath: rootPath,
            xcodeContainers: containers,
            preferredContainer: preferredContainer,
            schemes: schemes,
            testPlans: testPlans,
            suggestedAppConfig: suggestedAppConfig,
            existingShipfiles: discoverFiles(
                named: ["Shipfile.yml", "Shipfile.example.yml"], suffixes: ["yml", "yaml"],
                matcher: { $0.lastPathComponent.hasPrefix("Shipfile") }, fileManager: fileManager),
            fastlaneFiles: discoverKnownFiles(["fastlane/Fastfile", "fastlane/Appfile"], fileManager: fileManager),
            ciFiles: discoverKnownFiles([".github/workflows", "bitrise.yml", ".gitlab-ci.yml"], fileManager: fileManager),
            warnings: warnings,
            suggestedAndroidPackageName: suggestedAndroidPackageName,
            detectedPlatform: detectedPlatform,
            platformFinding: platformDetection.finding,
            gradleFiles: gradleFiles,
            detectedBuildSystem: detectedBuildSystem,
            buildSystemFiles: buildSystemFiles,
            swiftPackage: swiftPackage
        )
    }

    /// Frameworks a package can import that the host machine does not have, so `swift test` cannot build them.
    private static let deviceOnlyFrameworks = ["UIKit", "WatchKit", "ARKit", "CarPlay"]

    /// Reads a root `Package.swift` and the package's Swift sources without building or resolving anything.
    ///
    /// A source counts as host-incompatible when it imports a device-only framework and has no `canImport` or
    /// `os(...)` guard; a guarded import builds on the host too.
    private func inspectSwiftPackage(fileManager: FileManager) -> SwiftPackageSummary? {
        let root = URL(fileURLWithPath: rootPath)
        guard let manifest = try? String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8) else { return nil }
        let name = Self.firstCapture(of: #"Package\s*\(\s*name:\s*"([^"]+)""#, in: manifest)
        let productCount =
            (try? NSRegularExpression(pattern: #"\.(?:library|executable)\(\s*name:"#))
            .map { $0.numberOfMatches(in: manifest, range: NSRange(manifest.startIndex..., in: manifest)) } ?? 0
        let imports = try? NSRegularExpression(
            pattern: #"^\s*(?:@[A-Za-z_]+\s+)*import\s+(?:"# + Self.deviceOnlyFrameworks.joined(separator: "|") + #")\b"#,
            options: .anchorsMatchLines)
        var incompatible: [String] = []
        for directory in ["Sources", "Tests"] {
            let enumerator = fileManager.enumerator(
                at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            while let url = enumerator?.nextObject() as? URL {
                if shouldSkip(url: url) {
                    enumerator?.skipDescendants()
                    continue
                }
                guard url.pathExtension == "swift", let source = try? String(contentsOf: url, encoding: .utf8),
                    let imports, imports.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil,
                    !source.contains("canImport("), !source.contains("#if os(")
                else { continue }
                incompatible.append(relativePath(for: url.path))
            }
        }
        return SwiftPackageSummary(name: name, productCount: productCount, hostIncompatibleSources: incompatible.sorted())
    }

    private static func firstCapture(of pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    /// Returns the marker files that drove the detection of `buildSystem`.
    /// Empty when `buildSystem` is `nil` (i.e. the project is native).
    private func discoverBuildSystemFiles(
        for buildSystem: AppFramework?,
        fileManager: FileManager
    ) -> [String] {
        guard let buildSystem else { return [] }
        let candidates: [String]
        switch buildSystem {
        case .flutter:
            candidates = ["pubspec.yaml", "pubspec.lock"]
        case .reactNative:
            candidates = ["package.json", "yarn.lock", "package-lock.json", "pnpm-lock.yaml"]
        case .kmp:
            candidates = ["build.gradle.kts", "build.gradle", "settings.gradle.kts", "settings.gradle"]
        case .native:
            candidates = []
        }
        return candidates.compactMap { name in
            let absolute = URL(fileURLWithPath: rootPath).appendingPathComponent(name).path
            return fileManager.fileExists(atPath: absolute) ? name : nil
        }
    }

    private func discoverXcodeContainers(fileManager: FileManager) -> [ProjectInspection.XcodeContainer] {
        let enumerator = fileManager.enumerator(
            at: URL(fileURLWithPath: rootPath), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var containers: [ProjectInspection.XcodeContainer] = []

        while let url = enumerator?.nextObject() as? URL {
            if shouldSkip(url: url) {
                enumerator?.skipDescendants()
                continue
            }

            if url.pathExtension == "xcworkspace" {
                containers.append(.init(kind: "workspace", path: relativePath(for: url.path)))
                enumerator?.skipDescendants()
            } else if url.pathExtension == "xcodeproj" {
                containers.append(.init(kind: "project", path: relativePath(for: url.path)))
                enumerator?.skipDescendants()
            }
        }

        return containers.sorted {
            if $0.kind != $1.kind {
                return $0.kind == "workspace"
            }
            return $0.path < $1.path
        }
    }

    /// Finds test plans even when they live inside an `.xcodeproj` bundle.
    /// `discoverXcodeContainers` deliberately skips those bundles after recording them,
    /// so this is a separate pass.
    private func discoverTestPlans(fileManager: FileManager) -> [String] {
        let enumerator = fileManager.enumerator(
            at: URL(fileURLWithPath: rootPath), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var plans: [String] = []

        while let url = enumerator?.nextObject() as? URL {
            if shouldSkip(url: url) {
                enumerator?.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "xctestplan" {
                plans.append(relativePath(for: url.path))
            }
        }
        return plans.sorted()
    }

    private func preferredContainer(from containers: [ProjectInspection.XcodeContainer]) -> ProjectInspection.XcodeContainer? {
        containers.first(where: { $0.kind == "workspace" }) ?? containers.first
    }

    #if os(macOS)
    private func inspectSchemes(in container: ProjectInspection.XcodeContainer?) async throws -> [ProjectInspection.SchemeSummary] {
        guard let container else { return [] }

        let output: ShellOutput
        do {
            output = try await xcodebuild(for: container)
                .list()
                .run()
        } catch {
            // Inspection is best-effort. A project can still have useful on-disk
            // signals (including test plans) when xcodebuild cannot load it yet.
            return []
        }

        guard output.exitCode == 0 else { return [] }
        let schemes = parseSchemes(from: output.stdout)

        return try await withThrowingTaskGroup(of: ProjectInspection.SchemeSummary.self) { group in
            var summaries: [ProjectInspection.SchemeSummary] = []
            for (index, scheme) in schemes.enumerated() {
                try Task.checkCancellation()
                if index >= 3, let completed = try await group.next() { summaries.append(completed) }
                group.addTask {
                    let buildSettings = await buildSettings(for: scheme, in: container)
                    return ProjectInspection.SchemeSummary(
                        name: scheme,
                        containerPath: container.path,
                        bundleID: buildSettings["PRODUCT_BUNDLE_IDENTIFIER"],
                        teamID: buildSettings["DEVELOPMENT_TEAM"],
                        likelyRunnable: isLikelyRunnableScheme(scheme)
                    )
                }
            }

            for try await summary in group {
                summaries.append(summary)
            }
            return summaries.sorted { $0.name < $1.name }
        }
    }

    private func buildSettings(for scheme: String, in container: ProjectInspection.XcodeContainer) async -> [String: String] {
        let output: ShellOutput
        do {
            output = try await xcodebuild(for: container)
                .option(.scheme(scheme))
                .showBuildSettings()
                .run()
        } catch {
            return [:]
        }

        // Note: SubprocessExecutor already throws ShellError.exitFailure before returning a
        // non-zero exit code in production, so this guard is only reachable via mock executors
        // in tests that return a non-zero exit code without throwing.
        guard output.exitCode == 0 else { return [:] }
        return output.stdout.split(separator: "\n").reduce(into: [String: String]()) { result, line in
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !value.isEmpty else { return }
            result[key] = value
        }
    }

    private func xcodebuild(for container: ProjectInspection.XcodeContainer) -> XcodeBuild {
        let absoluteContainerPath = URL(fileURLWithPath: rootPath).appendingPathComponent(container.path).path
        let selectedContainer: XcodeBuildContainer =
            container.kind == "workspace"
            ? .workspace(absoluteContainerPath)
            : .project(absoluteContainerPath)
        return XcodeBuild(context: shell).container(selectedContainer)
    }
    #endif

    private func parseSchemes(from output: String) -> [String] {
        let lines = output.components(separatedBy: .newlines)
        var inSchemesSection = false
        var schemes: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "Schemes:" {
                inSchemesSection = true
                continue
            }

            if inSchemesSection {
                if trimmed.isEmpty {
                    if !schemes.isEmpty {
                        break
                    }
                    continue
                }

                if line.hasPrefix("        ") || line.hasPrefix("    ") {
                    schemes.append(trimmed)
                    continue
                }

                break
            }
        }

        return schemes
    }

    private func suggestedAppConfig(
        from container: ProjectInspection.XcodeContainer?,
        schemes: [ProjectInspection.SchemeSummary]
    ) -> ProjectInspection.SuggestedAppConfig {
        guard let container else {
            return .init()
        }

        let baseName = URL(fileURLWithPath: container.path).deletingPathExtension().lastPathComponent
        let preferredScheme =
            schemes.first(where: { $0.name == baseName && $0.likelyRunnable })
            ?? schemes.first(where: { $0.likelyRunnable })
            ?? schemes.first

        return .init(
            workspace: container.kind == "workspace" ? container.path : nil,
            project: container.kind == "project" ? container.path : nil,
            scheme: preferredScheme?.name,
            bundleID: preferredScheme?.bundleID,
            teamID: preferredScheme?.teamID
        )
    }

    private func discoverKnownFiles(_ relativePaths: [String], fileManager: FileManager) -> [String] {
        relativePaths.compactMap { relativePath in
            let absolute = URL(fileURLWithPath: rootPath).appendingPathComponent(relativePath).path
            return fileManager.fileExists(atPath: absolute) ? relativePath : nil
        }
    }

    /// Discovers Gradle-related files (`gradlew`, `gradlew.bat`, `build.gradle`, `build.gradle.kts`,
    /// `settings.gradle`, `settings.gradle.kts`) at the root level of the project.
    private func discoverGradleFiles(fileManager: FileManager) -> [String] {
        let knownGradleFiles = [
            "gradlew",
            "gradlew.bat",
            "build.gradle",
            "build.gradle.kts",
            "settings.gradle",
            "settings.gradle.kts",
        ]
        return knownGradleFiles.compactMap { name in
            let absolute = URL(fileURLWithPath: rootPath).appendingPathComponent(name).path
            return fileManager.fileExists(atPath: absolute) ? name : nil
        }
    }

    private func suggestedAndroidPackageName(fileManager: FileManager) -> String? {
        if let packageName = inferredAndroidPackageName(
            fromBuildFilesAt: [
                "app/build.gradle.kts",
                "app/build.gradle",
                "build.gradle.kts",
                "build.gradle",
            ],
            fileManager: fileManager
        ) {
            return packageName
        }

        return inferredAndroidPackageName(
            fromManifestFilesAt: [
                "app/src/main/AndroidManifest.xml",
                "src/main/AndroidManifest.xml",
                "android/app/src/main/AndroidManifest.xml",
            ],
            fileManager: fileManager
        )
    }

    private func inferredAndroidPackageName(
        fromBuildFilesAt relativePaths: [String],
        fileManager: FileManager
    ) -> String? {
        for relativePath in relativePaths {
            let absolute = URL(fileURLWithPath: rootPath).appendingPathComponent(relativePath).path
            guard fileManager.fileExists(atPath: absolute),
                let contents = try? String(contentsOfFile: absolute, encoding: .utf8)
            else {
                continue
            }

            if let applicationID = firstRegexMatch(
                in: contents,
                pattern: #"(?m)^\s*applicationId\s*(?:=\s*)?["']([A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+)["']"#
            ) {
                return applicationID
            }

            if let namespace = firstRegexMatch(
                in: contents,
                pattern: #"(?m)^\s*namespace\s*(?:=\s*)?["']([A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+)["']"#
            ) {
                return namespace
            }
        }

        return nil
    }

    private func inferredAndroidPackageName(
        fromManifestFilesAt relativePaths: [String],
        fileManager: FileManager
    ) -> String? {
        for relativePath in relativePaths {
            let absolute = URL(fileURLWithPath: rootPath).appendingPathComponent(relativePath).path
            guard fileManager.fileExists(atPath: absolute),
                let contents = try? String(contentsOfFile: absolute, encoding: .utf8)
            else {
                continue
            }

            if let packageName = firstRegexMatch(
                in: contents,
                pattern: #"package\s*=\s*["']([A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+)["']"#
            ) {
                return packageName
            }
        }

        return nil
    }

    private func firstRegexMatch(in contents: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(contents.startIndex..<contents.endIndex, in: contents)
        guard let match = regex.firstMatch(in: contents, options: [], range: range),
            let valueRange = Range(match.range(at: 1), in: contents)
        else {
            return nil
        }
        return String(contents[valueRange])
    }

    private func discoverFiles(
        named names: [String],
        suffixes: [String],
        matcher: (URL) -> Bool,
        fileManager: FileManager
    ) -> [String] {
        let enumerator = fileManager.enumerator(
            at: URL(fileURLWithPath: rootPath), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var matches: [String] = []

        while let url = enumerator?.nextObject() as? URL {
            if shouldSkip(url: url) {
                enumerator?.skipDescendants()
                continue
            }
            if names.contains(url.lastPathComponent) || suffixes.contains(url.pathExtension.lowercased()) && matcher(url) {
                matches.append(relativePath(for: url.path))
            }
        }

        return matches.sorted()
    }

    private func relativePath(for absolutePath: String) -> String {
        let normalizedRootPath = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL.path
        let normalizedFilePath = URL(fileURLWithPath: absolutePath).resolvingSymlinksInPath().standardizedFileURL.path

        guard normalizedFilePath.hasPrefix(normalizedRootPath + "/") else {
            return URL(fileURLWithPath: normalizedFilePath).lastPathComponent
        }

        return String(normalizedFilePath.dropFirst(normalizedRootPath.count + 1))
    }

    private func shouldSkip(url: URL) -> Bool {
        let skippedNames: Set<String> = [".git", ".build", "DerivedData", "node_modules"]
        return skippedNames.contains(url.lastPathComponent)
    }

    private func isLikelyRunnableScheme(_ scheme: String) -> Bool {
        let lowered = scheme.lowercased()
        return !lowered.contains("test")
            && !lowered.contains("uitest")
            && !lowered.contains("package")
            && !lowered.contains("watch")
            && !lowered.contains("clip")
    }
}
