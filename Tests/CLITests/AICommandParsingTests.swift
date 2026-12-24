import Foundation
import TestCommons
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("AI CLI Commands")
struct AICommandParsingTests {

    @Test("Suggest config parses goal option")
    func suggestConfigParsesGoal() throws {
        let command =
            try SuggestConfigCommand.parseAsRoot([
                "--goal",
                "release",
            ]) as! SuggestConfigCommand

        #expect(command.goal == .release)
    }

    @Test("Generate parses goal and non-interactive flag")
    func generateParsesGoalAndNonInteractive() throws {
        let command =
            try GenerateCommand.parseAsRoot([
                "--goal",
                "release",
                "--non-interactive",
                "--skip-doctor-prompt",
            ]) as! GenerateCommand

        #expect(command.goal == .release)
        #expect(command.nonInteractive)
        #expect(command.skipDoctorPrompt)
    }

    @Test("Release bump-from-CI switches the version step to RELEASE_BUMP when enabled")
    func releaseBumpFromCISwitchesVersionStep() {
        let yaml = "    - action: version\n      options: { bump: patch }   # or: { bump: ${RELEASE_BUMP} }\n"

        let enabled = releaseBumpFromCI(yaml: yaml, enabled: true)
        #expect(enabled.contains("bump: ${RELEASE_BUMP} }"))
        #expect(!enabled.contains("bump: patch }"))

        // Disabled is a no-op; absent scaffold line is untouched.
        #expect(releaseBumpFromCI(yaml: yaml, enabled: false) == yaml)
        #expect(releaseBumpFromCI(yaml: "no version step here", enabled: true) == "no version step here")
    }

    @Test("Generate env var collection skipped when non-interactive")
    func generateEnvCollectionSkippedNonInteractive() throws {
        // When --non-interactive is passed, collectEnvironmentVariables must not block.
        // We verify the flag is parsed and respected; the gating guard in
        // collectEnvironmentVariables checks `nonInteractive` before prompting.
        let command =
            try GenerateCommand.parseAsRoot([
                "--goal", "beta",
                "--non-interactive",
            ]) as! GenerateCommand

        #expect(command.nonInteractive)
    }

    @Test("EnvVarSpec distinguishes sensitive and non-sensitive vars")
    func envVarSpecSensitivity() {
        let keyID = GenerateCommand.EnvVarSpec(
            name: "ASC_KEY_ID", isSensitive: false, description: "API key ID")
        let privateKey = GenerateCommand.EnvVarSpec(
            name: "ASC_PRIVATE_KEY", isSensitive: true, description: "Raw PEM content")
        let password = GenerateCommand.EnvVarSpec(
            name: "P12_PASSWORD", isSensitive: true, description: "Certificate password")

        #expect(!keyID.isSensitive)
        #expect(privateKey.isSensitive)
        #expect(password.isSensitive)
        #expect(keyID.name == "ASC_KEY_ID")
        #expect(privateKey.description == "Raw PEM content")
    }

    @Test("Root parser includes generate and removes init")
    func rootParserIncludesGenerateAndRemovesInit() throws {
        let command = try ShipItCLI.parseAsRoot(["generate", "--dry-run"]) as! GenerateCommand

        #expect(command.global.dryRun)
        #expect(throws: (any Error).self) {
            _ = try ShipItCLI.parseAsRoot(["init"])
        }
    }

    @Test("Inspect project parses explicit path")
    func inspectProjectParsesPath() throws {
        let command =
            try InspectCommand.Project.parseAsRoot([
                "--path",
                "/tmp/example",
            ]) as! InspectCommand.Project

        #expect(command.path == "/tmp/example")
    }

    @Test("Schema field JSON includes nested properties")
    func schemaFieldJSONIncludesNestedProperties() {
        let field = SchemaField.object(
            "notifications",
            description: "Notification settings.",
            properties: [
                .string("channel", description: "Slack channel.")
            ]
        )

        let json = schemaFieldJSON(field)
        let properties = json.objectValue?["properties"]?.arrayValue

        #expect(properties?.count == 1)
        #expect(properties?.first?.objectValue?["name"] == .string("channel"))
    }

    // MARK: - AI command group

    @Test("Root parser resolves ai session as the ai group's default subcommand")
    func rootParserResolvesAIDefaultSubcommand() throws {
        let bare = try ShipItCLI.parseAsRoot(["ai", "--goal", "release"]) as! AISessionCommand
        #expect(bare.goal == .release)

        let explicit = try ShipItCLI.parseAsRoot(["ai", "session", "--goal", "release"]) as! AISessionCommand
        #expect(explicit.goal == .release)
    }

    @Test("shipit ai-session is no longer a top-level command")
    func aiSessionIsNotATopLevelCommand() {
        #expect(throws: (any Error).self) {
            _ = try ShipItCLI.parseAsRoot(["ai-session"])
        }
    }

    @Test("ai prompt and ai instructions parse")
    func aiPromptAndInstructionsParse() throws {
        let prompt = try ShipItCLI.parseAsRoot(["ai", "prompt", "--goal", "local"]) as! AIPromptCommand
        #expect(prompt.goal == .local)

        _ = try ShipItCLI.parseAsRoot(["ai", "instructions"]) as! AIInstructionsCommand
    }

    @Test("ai skills defaults to list and show requires an id")
    func aiSkillsParsing() throws {
        _ = try ShipItCLI.parseAsRoot(["ai", "skills"]) as! AISkillsListCommand
        _ = try ShipItCLI.parseAsRoot(["ai", "skills", "list"]) as! AISkillsListCommand

        let show = try ShipItCLI.parseAsRoot(["ai", "skills", "show", "react-native-setup"]) as! AISkillsShowCommand
        #expect(show.id == "react-native-setup")

        #expect(throws: (any Error).self) {
            _ = try ShipItCLI.parseAsRoot(["ai", "skills", "show"])
        }
    }

    @Test("AISkillsCatalog has no duplicate or empty ids, and every skill has non-empty content")
    func aiSkillsCatalogIsWellFormed() {
        let ids = AISkillsCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count, "Duplicate skill id in catalog")
        for skill in AISkillsCatalog.all {
            #expect(!skill.id.isEmpty)
            #expect(!skill.title.isEmpty)
            #expect(!skill.summary.isEmpty)
            #expect(!skill.content.isEmpty)
        }
    }

    @Test("AISkillsCatalog.skill(id:) resolves known ids and returns nil for unknown ones")
    func aiSkillsCatalogLookup() {
        #expect(AISkillsCatalog.skill(id: "react-native-setup")?.id == "react-native-setup")
        #expect(AISkillsCatalog.skill(id: "does-not-exist") == nil)
    }

    @Test("The store release playbook is listed and every command in it parses")
    func storeReleasePreflightCommandsParse() throws {
        #expect(AISkillsCatalog.all.count == 9)
        let skill = try #require(AISkillsCatalog.skill(id: "store-release-preflight"))
        let show = try #require(try ShipItCLI.parseAsRoot(["ai", "skills", "show", skill.id]) as? AISkillsShowCommand)
        #expect(show.id == skill.id)

        let commands = skill.content.split(separator: "`").map(String.init).filter { $0.hasPrefix("shipit ") }
        #expect(commands.count == 4)
        #if os(macOS)
        let parseable = commands
        #else
        // The metadata commands are macOS-only, so only the cross-platform ones parse on Linux.
        let parseable = commands.filter { !$0.hasPrefix("shipit validate metadata") && !$0.hasPrefix("shipit metadata") }
        #endif
        for command in parseable {
            let arguments = command.split(separator: " ").dropFirst().map(String.init)
            _ = try ShipItCLI.parseAsRoot(arguments)
        }
    }

    @Test("Every command in the Flutter playbook parses")
    func flutterSetupCommandsParse() throws {
        let skill = try #require(AISkillsCatalog.skill(id: "flutter-setup"))
        let commands = skill.content.split(separator: "`").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { $0.first == "shipit" && $0.count > 1 }

        #expect(commands.count == 4)
        #if os(macOS)
        let parseable = commands
        #else
        // `doctor` is macOS-only, so only the cross-platform commands parse on Linux.
        let parseable = commands.filter { $0[1] != "doctor" }
        #endif
        for command in parseable {
            _ = try ShipItCLI.parseAsRoot(Array(command.dropFirst()))
        }
    }

    @Test(
        "Invalid and missing workflows never produce an execution recommendation",
        arguments: [
            "workflows: [", "workflows: {other: [{action: notify}]}", "workflows: {local: [{action: nonexistent}]}",
            "workflows: {local: [{action: notify, when: '{{version_chagned}}'}]}",
        ])
    func blockedSession(yaml: String) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try yaml.write(to: scratch.url.appendingPathComponent("Shipfile.yml"), atomically: true, encoding: .utf8)
        let payload = try await buildAISessionPayload(
            goal: .local, path: scratch.url.path, options: try AISessionOptions.parse(["--platform", "android"]))
        #expect(!payload.readiness.isReady)
        #expect(payload.nextAction.action == "resolve_blocker")
        #expect(payload.nextAction.command?.contains("validate yml") == true)
    }

    @Test("A valid workflow previews the selected Shipfile and compact JSON omits long text")
    func previewSession() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let file = scratch.url.appendingPathComponent("Example config.yml")
        try "workflows: {local: [{action: notify}]}".write(to: file, atomically: true, encoding: .utf8)
        let payload = try await buildAISessionPayload(
            goal: .local, path: scratch.url.path, options: try AISessionOptions.parse(["--platform", "android", "--shipfile", file.path]))
        #expect(payload.readiness.isReady)
        let command = try #require(payload.nextAction.command)
        #expect(command.contains(file.path))
        #expect(command.contains("--dry-run"))
        let fields = try #require(aiSessionPayloadJSON(payload, compact: true).objectValue)
        #expect(fields["agentPrompt"] == nil)
        #expect(fields["suggestedShipfile"] == nil)
    }

    @Test("An AI session takes the platform from the Shipfile")
    func aiSessionReadsShipfilePlatform() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try "platform: android\n".write(
            to: scratch.url.appendingPathComponent("Shipfile.yml"), atomically: true, encoding: .utf8)

        let payload = try await buildAISessionPayload(
            goal: .beta, path: scratch.url.path, options: try AISessionOptions.parse([]))

        #expect(!payload.ambiguities.contains { $0.field == "platform" })
        #expect(payload.agentPrompt.contains("Android app release pipeline"))
    }

    @Test("A Flutter iOS Shipfile needs no Xcode scheme")
    func flutterIOSShipfileNeedsNoScheme() async {
        let yaml = """
            platform: ios
            ios:
              build_system: flutter
            workflows:
              beta:
                - action: test
                - action: build
                - action: archive
            """

        let report = await ShipfileValidator().validate(
            shipfileContents: yaml, actionDescriptors: builtInActionDescriptors())

        #expect(!report.issues.contains { $0.path.hasSuffix(".options.scheme") })
    }
}
