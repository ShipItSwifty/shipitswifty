import Foundation
import TestCommons
import Testing

@testable import ShipItKit

@Suite("Platform detection")
struct PlatformDetectionTests {

    private static let flutterPubspec = "name: example\nflutter:\n  uses-material-design: true\n"
    private static let reactNativePackage = #"{"dependencies":{"react-native":"0.80.0"}}"#

    struct Layout: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let files: [String: String]
        let finding: PlatformDetection.Finding
        let assumed: Platform
    }

    @Test(
        "Reads the platforms a project targets",
        arguments: [
            Layout(testDescription: "empty", files: [:], finding: .unknown, assumed: .ios),
            Layout(testDescription: "root Gradle", files: ["settings.gradle": ""], finding: .android, assumed: .android),
            Layout(
                testDescription: "root Xcode", files: ["App.xcodeproj/project.pbxproj": ""], finding: .ios, assumed: .ios),
            Layout(
                testDescription: "root Gradle and Xcode", files: ["gradlew": "", "App.xcodeproj/project.pbxproj": ""],
                finding: .both, assumed: .android),
            Layout(testDescription: "nested Gradle", files: ["android/build.gradle": ""], finding: .android, assumed: .android),
            Layout(
                testDescription: "nested Xcode", files: ["App/App.xcodeproj/project.pbxproj": ""], finding: .ios,
                assumed: .ios),
            Layout(
                testDescription: "Flutter with both directories",
                files: ["pubspec.yaml": flutterPubspec, "ios/Podfile": "", "android/build.gradle": ""], finding: .both,
                assumed: .ios),
            Layout(
                testDescription: "Flutter with only android",
                files: ["pubspec.yaml": flutterPubspec, "android/build.gradle": ""], finding: .android, assumed: .android),
            Layout(
                testDescription: "React Native before prebuild", files: ["package.json": reactNativePackage], finding: .both,
                assumed: .ios),
        ])
    func readsProjectPlatforms(layout: Layout) throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write(layout.files, to: scratch.url)

        let detection = PlatformDetection.detect(in: scratch.url.path)

        #expect(detection.finding == layout.finding)
        #expect(detection.assumedPlatform == layout.assumed)
    }

    @Test(
        "Config resolution keeps its platform except where only nested Gradle files exist",
        arguments: [
            Layout(testDescription: "empty", files: [:], finding: .unknown, assumed: .ios),
            Layout(
                testDescription: "root Gradle and Xcode", files: ["build.gradle": "", "App.xcodeproj/project.pbxproj": ""],
                finding: .both, assumed: .android),
            Layout(testDescription: "root Xcode", files: ["App.xcworkspace/data": ""], finding: .ios, assumed: .ios),
            Layout(
                testDescription: "Flutter with both directories",
                files: ["pubspec.yaml": flutterPubspec, "ios/Podfile": "", "android/build.gradle": ""], finding: .both,
                assumed: .ios),
            Layout(
                testDescription: "nested Gradle and Xcode",
                files: ["android/build.gradle": "", "ios/App.xcodeproj/project.pbxproj": ""], finding: .both, assumed: .ios),
            Layout(testDescription: "nested Gradle only", files: ["android/build.gradle": ""], finding: .android, assumed: .android),
            Layout(
                testDescription: "nested Gradle and a deeper Xcode project",
                files: ["android/build.gradle": "", "apps/ios/App/App.xcodeproj/project.pbxproj": ""], finding: .both,
                assumed: .ios),
            Layout(
                testDescription: "package with a nested example",
                files: ["Package.swift": "", "Examples/android/build.gradle": ""], finding: .unknown, assumed: .ios),
        ])
    func resolvesPlatform(layout: Layout) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write(layout.files.merging(["Shipfile.yml": "workflows: {}\n"]) { current, _ in current }, to: scratch.url)

        let config = try await ConfigResolver(environment: Environment(env: [:])).resolve(
            shipfilePath: scratch.url.appendingPathComponent("Shipfile.yml").path)

        #expect(config.platform == layout.assumed)
    }

    @Test("Only a package that identifies no platform counts as a plain package")
    func recognizesPlainPackage() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write(["Package.swift": ""], to: scratch.url)
        let resolver = ConfigResolver(environment: Environment(env: [:]))
        let shipfile = scratch.url.appendingPathComponent("Shipfile.yml").path

        let package = await resolver.platformSelection(cliPlatform: nil, shipfilePath: shipfile, projectRoot: scratch.url.path)
        try write(["App.xcodeproj/project.pbxproj": ""], to: scratch.url)
        let app = await resolver.platformSelection(cliPlatform: nil, shipfilePath: shipfile, projectRoot: scratch.url.path)

        #expect(package.isPlainSwiftPackage)
        #expect(!app.isPlainSwiftPackage)
    }

    @Test("A declared platform wins over detection and carries no warning")
    func declaredPlatformWins() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write(["Shipfile.yml": "platform: android\n"], to: scratch.url)
        let shipfile = scratch.url.appendingPathComponent("Shipfile.yml").path
        let resolver = ConfigResolver(environment: Environment(env: ["SHIPIT_PLATFORM": "ios"]))

        let fromShipfile = await resolver.platformSelection(
            cliPlatform: nil, shipfilePath: shipfile, projectRoot: scratch.url.path)
        let fromFlag = await resolver.platformSelection(cliPlatform: .ios, shipfilePath: shipfile, projectRoot: scratch.url.path)
        let fromEnvironment = await resolver.platformSelection(
            cliPlatform: nil, shipfilePath: shipfile + ".missing", projectRoot: scratch.url.path)

        #expect(fromShipfile == PlatformSelection(platform: .android, source: .shipfile))
        #expect(fromFlag == PlatformSelection(platform: .ios, source: .flag))
        #expect(fromEnvironment == PlatformSelection(platform: .ios, source: .environment))
        #expect([fromShipfile, fromFlag, fromEnvironment].allSatisfy { $0.warning == nil })
    }

    @Test("An undetectable project is reported by inspection and suggestions")
    func undetectableProjectIsReported() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }

        let inspection = try await ProjectInspector(rootPath: scratch.url.path).inspect()
        let suggestion = ShipfileSuggester().suggest(goal: .beta, from: inspection)

        #expect(inspection.platformFinding == .unknown)
        #expect(suggestion.warnings.contains { $0.hasPrefix("Could not detect the target platform; assuming ios.") })
    }

    @Test("An AI session asks for an undecided platform first", arguments: [PlatformDetection.Finding.both, .unknown])
    func sessionAsksForUndecidedPlatform(finding: PlatformDetection.Finding) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let inspection = try await ProjectInspector(rootPath: scratch.url.path).inspect()

        let payload = AISessionBuilder().build(
            goal: .beta, inspection: inspection, hasExistingShipfile: false, undecidedPlatform: finding)

        #expect(payload.ambiguities.first?.field == "platform")
        #expect(payload.nextAction.action == "resolve_ambiguity")
        #expect(payload.nextQuestion?.contains("Options: ios, android") == true)
        #expect(payload.agentPrompt.contains("shipit ai session --goal beta --platform <ios|android>"))
    }

    @Test("An AI session with a settled platform does not ask for one")
    func sessionKeepsSettledPlatform() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let inspection = try await ProjectInspector(rootPath: scratch.url.path).inspect()

        let payload = AISessionBuilder().build(goal: .beta, inspection: inspection, hasExistingShipfile: false)

        #expect(!payload.ambiguities.contains { $0.field == "platform" })
    }

    private func write(_ files: [String: String], to root: URL) throws {
        for (path, contents) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
