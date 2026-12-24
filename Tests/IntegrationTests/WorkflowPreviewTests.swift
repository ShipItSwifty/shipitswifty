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

extension WorkflowPreviewTests {
    @Test func inspectAndStream() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let text = """
            platform: android
            workflows:
              local:
                - id: first
                  action: notify
                - action: notify
                  options:
                    webhook_payload: "{{steps.first.sent}}"
            """
        try text.write(to: scratch.url.appendingPathComponent("Shipfile.yml"), atomically: true, encoding: .utf8)
        let preview = try await CLI.run("plan", "local", "--output", "json", workingDirectory: scratch.url)
        #expect(preview.succeeded)
        #expect(preview.stdout.contains("external_write"))
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appendingPathComponent("build").path))
        let run = try await CLI.run("run", "local", "--output", "ndjson", workingDirectory: scratch.url)
        #expect(run.succeeded)
        let events = try run.stdout.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        #expect(
            events.compactMap { $0?["event"] as? String } == [
                "workflow_started", "step_started", "step_finished", "step_started", "step_finished", "workflow_finished",
            ])
        let id = try #require(events.first??["runID"] as? String)
        let show = try await CLI.run("runs", "show", id, "--output", "json", workingDirectory: scratch.url)
        #expect(show.succeeded)
        #expect(!show.stdout.contains("payload"))
        let resume = try await CLI.run("runs", "resume", id, "--workflow", "local", "--output", "json", workingDirectory: scratch.url)
        #expect(!resume.succeeded)
        #expect(resume.stdout.contains("failure"))
    }
}
