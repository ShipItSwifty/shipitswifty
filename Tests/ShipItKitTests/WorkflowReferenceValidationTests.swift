import Foundation
import Testing

@testable import ShipItKit

@Suite("Workflow references and artifact handoff validation")
struct WorkflowReferenceValidationTests {
    private func errors(_ yaml: String) async throws -> [String] {
        let config = try await ConfigResolver(environment: Environment(env: [:])).resolve(
            shipfileContents: yaml, shipfilePath: "/tmp/ExampleApp/Shipfile.yml", cliOptions: CLIOptions())
        return ShipfileValidator().validationIssues(for: config, actionDescriptors: builtInActionDescriptors())
            .filter { $0.severity == .error }
            .map { "\($0.path): \($0.message)" }
    }

    @Test("A step reference is not judged by rules about the value it will hold")
    func referencesPassContentRules() async throws {
        let found = try await errors(
            """
            app:
              platform: android
              scheme: ExampleApp
            workflows:
              beta:
                steps:
                  - action: build
                    id: compiled
                  - action: firebase-app-distribution
                    options:
                      app_id: "1:123:android:abc"
                      artifact_path: "{{ steps.compiled.apkPath }}"
                      testers: ["user@example.com"]
            """)
        #expect(found.isEmpty, "\(found)")
    }

    @Test("An export inside or ahead of a custom action satisfies a later upload")
    func customActionHandoff() async throws {
        let found = try await errors(
            """
            app:
              platform: ios
              scheme: ExampleApp
            custom_actions:
              package:
                steps:
                  - action: export
              deliver:
                steps:
                  - action: testflight
            workflows:
              first:
                steps:
                  - action: package
                  - action: testflight
              second:
                steps:
                  - action: export
                  - action: deliver
            """)
        #expect(!found.contains(where: { $0.contains("TestFlight needs") }), "\(found)")
    }

    @Test("A custom action no workflow runs still has its option names checked")
    func unusedCustomAction() async throws {
        let found = try await errors(
            """
            app:
              platform: ios
            custom_actions:
              unused:
                steps:
                  - action: notify
                    options:
                      typo: 1
            """)
        #expect(found.contains(where: { $0.contains("custom_actions.unused") }), "\(found)")
    }
}
