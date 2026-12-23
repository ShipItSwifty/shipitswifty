import Foundation
import TestCommons
import Testing

@testable import ShipItKit

@Suite("Shipfile validation reads the project beside the Shipfile")
struct ShipfileValidatorProjectRootTests {

    private static let flutterProject = [
        "pubspec.yaml": "name: example\nflutter:\n  uses-material-design: true\n",
        "ios/Podfile": "",
        "android/build.gradle": "",
    ]

    private static let descriptors = [
        BuildAction.descriptor(
            for: BuildAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: BuildAction.name),
            validationRules: BuildAction.validationRules),
        TestAction.descriptor(
            for: TestAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: TestAction.name),
            validationRules: TestAction.validationRules),
        ArchiveAction.descriptor(
            for: ArchiveAction(), optionSchema: BuiltInSchemaCatalog.optionSchema(for: ArchiveAction.name),
            validationRules: ArchiveAction.validationRules),
    ]

    @Test("A Flutter iOS project needs no scheme even without build_system")
    func detectsFlutterWithoutBuildSystem() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let shipfile = """
            platform: ios
            workflows:
              beta:
                - action: test
                - action: build
                - action: archive
            """
        try write(Self.flutterProject.merging(["Shipfile.yml": shipfile]) { current, _ in current }, to: scratch.url)
        let before = try contents(of: scratch.url)

        let report = await ShipfileValidator(environment: [:]).validate(
            shipfilePath: scratch.url.appendingPathComponent("Shipfile.yml").path,
            actionDescriptors: Self.descriptors)

        #expect(report.issues.isEmpty)
        #expect(try contents(of: scratch.url) == before)
    }

    @Test(
        "The undeclared platform comes from the files beside the Shipfile",
        arguments: [
            (marker: "settings.gradle", needsScheme: false),
            (marker: "android/build.gradle", needsScheme: false),
            (marker: "App.xcodeproj/project.pbxproj", needsScheme: true),
        ])
    func detectsPlatformBesideShipfile(marker: String, needsScheme: Bool) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try write([marker: "", "Shipfile.yml": "workflows:\n  local:\n    - action: build\n"], to: scratch.url)

        let report = await ShipfileValidator(environment: [:]).validate(
            shipfilePath: scratch.url.appendingPathComponent("Shipfile.yml").path,
            actionDescriptors: Self.descriptors)

        #expect(report.issues.contains { $0.path.hasSuffix(".options.scheme") } == needsScheme)
    }

    @Test("A relative key path resolves against the Shipfile's directory")
    func resolvesRelativePaths() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let shipfile = """
            platform: ios
            app_store_connect:
              key_id: EXAMPLEKEY
              issuer_id: example-issuer
              key_path: AuthKey.p8
            workflows:
              beta:
                - action: testflight
            """
        try write(["AuthKey.p8": "placeholder", "Shipfile.yml": shipfile], to: scratch.url)

        let report = await ShipfileValidator(environment: [:]).validate(
            shipfilePath: scratch.url.appendingPathComponent("Shipfile.yml").path,
            actionDescriptors: Self.descriptors)

        #expect(!report.issues.contains { $0.severity == .warning })
    }

    private func write(_ files: [String: String], to root: URL) throws {
        for (path, contents) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func contents(of root: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
    }
}
