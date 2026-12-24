import Foundation
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("CLI Error Suggestions")
struct CLIErrorSuggestionTests {

    @Test("Missing Shipfile suggests checking path and --shipfile")
    func missingShipfileSuggestions() {
        let suggestions = errorSuggestions(
            for: .invalidConfiguration(reason: "Shipfile not found at /tmp/MissingShipfile.yml")
        )

        #expect(suggestions.contains { $0.contains("filepath is correct") })
        #expect(suggestions.contains { $0.contains("--shipfile") })
    }

    @Test("A test failure points at report.json and offline inspection")
    func testFailureSuggestions() {
        let suggestions = errorSuggestions(for: .testFailed(exitCode: 1, failureCount: 2, log: "See build/test-runs/x/report.json"))
        #expect(suggestions.contains { $0.contains("report.json") })
        #expect(suggestions.contains { $0.contains("shipit test-results --input") })
    }

    @Test("A formatting failure points at swift format --in-place")
    func lintFailureSuggestions() {
        let suggestions = errorSuggestions(for: .lintFailed(exitCode: 1, log: "Sources/A.swift:1:1: warning"))
        #expect(suggestions.contains { $0.contains("swift format --in-place") })
    }

    @Test("Missing scheme suggests CLI flag or Shipfile config")
    func missingSchemeSuggestions() {
        let suggestions = errorSuggestions(
            for: .invalidConfiguration(reason: "Build requires a scheme.")
        )

        #expect(suggestions.contains { $0.contains("--scheme") })
        #expect(suggestions.contains { $0.contains("app.scheme") })
    }

    @Test("Missing bundle ID suggests config or env")
    func missingBundleIDSuggestions() {
        let suggestions = errorSuggestions(
            for: .invalidConfiguration(reason: "Upload requires app.bundle_id")
        )

        #expect(suggestions.contains { $0.contains("app.bundle_id") })
        #expect(suggestions.contains { $0.contains("SHIPIT_APP__BUNDLE_ID") })
    }

    @Test("Missing upload file suggests checking path")
    func missingUploadFileSuggestions() {
        let suggestions = errorSuggestions(
            for: .uploadFailed(asset: "App.ipa", reason: "IPA not found: /tmp/App.ipa")
        )

        #expect(suggestions.contains { $0.contains("filepath exists") })
        #expect(suggestions.contains { $0.contains("absolute path") })
    }

    @Test("A build that is already uploaded is not suggested for another upload")
    func uploadedBuildSuggestions() {
        let suggestions = errorSuggestions(
            for: .uploadFailed(
                asset: "build 1.2 (34)", reason: "Do not upload it again; check App Store Connect for it. The app was not found."))

        #expect(suggestions.contains { $0.contains("already in App Store Connect") })
        #expect(!suggestions.contains { $0.contains("filepath") })
    }

    @Test("An unfinished Play release suggests finishing it or replacing it")
    func unfinishedPlayReleaseSuggestions() {
        let suggestions = errorSuggestions(for: .unfinishedPlayRelease(track: "internal", reason: "halted release"))

        #expect(suggestions.contains { $0.contains("Play Console") })
        #expect(suggestions.contains { $0.contains("--replace-unfinished-release") })
    }

    @Test("JWT generation failure suggests ASC credential checks")
    func jwtGenerationSuggestions() {
        let suggestions = errorSuggestions(
            for: .jwtGenerationFailed(underlying: NSError(domain: "Test", code: 1))
        )

        #expect(suggestions.contains { $0.contains("ASC_KEY_ID") })
        #expect(suggestions.contains { $0.contains("ASC_PRIVATE_KEY_PATH") })
    }
}
