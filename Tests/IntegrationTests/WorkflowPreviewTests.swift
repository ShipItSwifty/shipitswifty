import Foundation
import TestCommons
import Testing

@Suite("Workflow preview contract")
struct WorkflowPreviewTests {
    @Test("Expanded webhook credentials stay out of previews")
    func previewIsRedacted() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let text = """
            platform: android
            workflows:
              example:
                - action: notify
                  options:
                    webhook_url: "${EXAMPLE_SECRET}"
            """
        try text.write(to: scratch.url.appendingPathComponent("Shipfile.yml"), atomically: true, encoding: .utf8)
        let result = try await CLI.run(
            "run", "example", "--dry-run", "--output", "json",
            workingDirectory: scratch.url, environment: ["EXAMPLE_SECRET": "https://example.test/preview-canary"])
        #expect(result.succeeded)
        #expect(!result.output.contains("preview-canary"))
        #expect(result.stdout.contains("[REDACTED]"))
    }

    @Test(
        "Invalid workflow previews fail with a JSON envelope",
        arguments: [
            "action: nonexistent", "action: notify, when: '{{version_chagned}}'", "action: notify, options: {typo: invalid}",
        ])
    func invalidPreview(step: String) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try "platform: android\nworkflows: {example: [{\(step)}]}".write(
            to: scratch.url.appendingPathComponent("Shipfile.yml"), atomically: true, encoding: .utf8)
        let result = try await CLI.run("run", "example", "--dry-run", "--output", "json", workingDirectory: scratch.url)
        #expect(!result.succeeded)
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(json["status"] as? String == "failure")
    }

    @Test("Argument errors respect JSON output")
    func missingArgument() async throws {
        let result = try await CLI.run("run", "--output", "json")
        #expect(result.exitCode == 2)
        let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(json["status"] as? String == "failure")
    }
}
