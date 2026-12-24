import Foundation
import GitCLIKit
import MobileCore
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

/// A bump that cannot be done correctly must fail and leave the file alone, never report success.
@Suite("Version bumps are written, or fail")
struct ReleaseVersionSafetyTests {
    private func context(
        source: String, file: URL, executor: MockExecutor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
    ) -> ActionContext {
        .mock(executor: executor, config: ResolvedConfig(versioningSource: source, versioningSpecPath: file.path))
    }

    private func withFile(
        _ name: String, _ content: String, _ body: (URL) async throws -> Void
    ) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let file = scratch.url.appendingPathComponent(name)
        try Data(content.utf8).write(to: file)
        try await body(file)
    }

    private func text(_ file: URL) -> String {
        (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // MARK: - Gradle

    @Test(
        "A Gradle version that is not a literal fails and leaves the file unchanged",
        arguments: [
            "versionCode = libs.versions.versionCode.get().toInt()\nversionName = \"1.2.3\"\n",
            "versionCode 41 + offset\nversionName \"1.2.3\"\n",
            "versionCode = 41\nversionName = \"1.2.$patch\"\n",
            "versionCode = 41\nversionName = \"1.2.3\" + suffix\n",
        ])
    func gradleNonLiteral(content: String) async throws {
        try await withFile("build.gradle.kts", content) { file in
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(with: .init(bump: .build), context: context(source: "gradle", file: file))
            }
            #expect(text(file) == content)
        }
    }

    @Test("Gradle keys match whole names, and comments and quoting survive the write")
    func gradleTokenBoundary() async throws {
        let content = """
            versionNameSuffix = "-debug"
            versionCodeOverride = 7
                versionCode = 41 // internal
                versionName = "1.2.3" /* public */
            """
        try await withFile("build.gradle.kts", content) { file in
            let result = try await VersionAction().run(with: .init(bump: .patch), context: context(source: "gradle", file: file))
            #expect(result.version == "1.2.4")
            #expect(text(file) == content.replacingOccurrences(of: "\"1.2.3\"", with: "\"1.2.4\""))
        }
        try await withFile("build.gradle", "  versionCode 41 // internal\n  versionName '1.2.3'\n") { file in
            let result = try await VersionAction().run(
                with: .init(bump: .set, version: "2.0.0", buildNumber: "50"), context: context(source: "gradle", file: file))
            #expect(result.buildNumber == "50")
            #expect(text(file) == "  versionCode 50 // internal\n  versionName '2.0.0'\n")
        }
    }

    // MARK: - Line endings

    @Test(
        "Files with CRLF line endings bump from their current values and keep their line endings",
        arguments: [
            ("pubspec", "name: demo\r\nversion: 1.2.3+45\r\n", "name: demo\r\nversion: 1.2.3+46\r\n"),
            (
                "gradle", "versionCode = 45\r\nversionName = \"1.2.3\"\r\n",
                "versionCode = 46\r\nversionName = \"1.2.3\"\r\n"
            ),
            ("kmp", "versionName=1.2.3\r\nversionCode=45\r\n", "versionName=1.2.3\r\nversionCode=46\r\n"),
            (
                "xcconfig", "MARKETING_VERSION = 1.2.3\r\nCURRENT_PROJECT_VERSION = 45\r\n",
                "MARKETING_VERSION = 1.2.3\r\nCURRENT_PROJECT_VERSION = 46\r\n"
            ),
        ])
    func crlf(source: String, before: String, after: String) async throws {
        try await withFile("versions.txt", before) { file in
            let result = try await VersionAction().run(with: .init(bump: .build), context: context(source: source, file: file))
            #expect(result.version == "1.2.3")
            #expect(result.buildNumber == "46")
            #expect(text(file) == after)
        }
    }

    // MARK: - Unparseable values

    @Test(
        "A version that is not MAJOR.MINOR.PATCH cannot be bumped",
        arguments: ["1.2.3-rc.1", "1.x", "1.2.3.4", "$(BASE)", "1..2"])
    func unparseableVersion(version: String) async throws {
        let content = "MARKETING_VERSION = \(version)\nCURRENT_PROJECT_VERSION = 5\n"
        try await withFile("Version.xcconfig", content) { file in
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(with: .init(bump: .patch), context: context(source: "xcconfig", file: file))
            }
            #expect(text(file) == content)
        }
    }

    @Test("A build number that is not an integer cannot be incremented", arguments: ["1.2.3", "abc", "-4"])
    func unparseableBuild(build: String) async throws {
        let content = "MARKETING_VERSION = 1.0\nCURRENT_PROJECT_VERSION = \(build)\n"
        try await withFile("Version.xcconfig", content) { file in
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(with: .init(bump: .build), context: context(source: "xcconfig", file: file))
            }
            #expect(text(file) == content)
        }
    }

    @Test("A commit count that Git cannot provide fails instead of keeping the old build number")
    func commitCountFailure() async throws {
        try await withFile("Version.xcconfig", "MARKETING_VERSION = 1.0\nCURRENT_PROJECT_VERSION = 5\n") { file in
            let executor = MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "not a git repository", exitCode: 128) }
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(
                    with: .init(bump: .build, strategy: .commitCount),
                    context: context(source: "xcconfig", file: file, executor: executor))
            }
        }
    }

    #if os(macOS)
    // MARK: - Xcode project

    private static let iosFixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("IntegrationTests/Fixtures/ios-sample")

    private func withIOSFixture(_ body: (URL, ActionContext) async throws -> Void) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let copy = scratch.url.appendingPathComponent("ios-sample")
        try FileManager.default.copyItem(at: Self.iosFixture, to: copy)
        let project = copy.appendingPathComponent("ios-sample.xcodeproj")
        let base = ActionContext.mock(executor: MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) })
        let context = ActionContext(
            shell: ShellContext(), logger: base.logger,
            config: ResolvedConfig(appProject: project.path, appScheme: "ios-sample", versioningSource: "xcodeproj"),
            appStoreConnect: base.appStoreConnect)
        try await body(project.appendingPathComponent("project.pbxproj"), context)
    }

    @Test("A bump of a real Xcode project with a generated Info.plist changes the project's build settings")
    func realXcodeProject() async throws {
        try await withIOSFixture { pbxproj, context in
            let result = try await VersionAction().run(with: .init(bump: .patch), context: context)
            #expect(result.version == "1.0.1")
            let preview = try await VersionBumper(context: context).preview(options: .init(bump: .build))
            #expect(preview.currentVersion == "1.0.1")
            #expect(preview.newBuildNumber == "2")
            #expect(text(pbxproj).components(separatedBy: "MARKETING_VERSION = 1.0.1;").count == 3)

            let build = try await VersionAction().run(with: .init(bump: .build), context: context)
            #expect(build.buildNumber == "2")
            let reread = try await VersionBumper(context: context).readBuildNumber()
            #expect(reread == "2")
        }
    }

    @Test("A marketing version that the project does not hold as a literal fails and changes nothing")
    func versionFromAnotherSetting() async throws {
        try await withIOSFixture { pbxproj, context in
            let content = text(pbxproj).replacingOccurrences(
                of: "MARKETING_VERSION = 1.0;", with: "MARKETING_VERSION = \"$(APP_VERSION)\";\nAPP_VERSION = 1.0;")
            try Data(content.utf8).write(to: pbxproj)
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(with: .init(bump: .patch), context: context)
            }
            #expect(text(pbxproj) == content)
        }
    }

    // MARK: - App Store Connect

    @Test("A highest store build that is not a whole number fails")
    func ascDottedBuild() async throws {
        try await withFile("Version.xcconfig", "MARKETING_VERSION = 1.2.0\nCURRENT_PROJECT_VERSION = 1\n") { file in
            let (context, stub) = try ascContext(source: file, builds: ["41", "100.2"])
            defer { stub.invalidate() }
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(with: .init(bump: .build), context: context)
            }
        }
    }

    private func ascContext(
        source file: URL, builds: [String]
    ) throws -> (context: ActionContext, stub: StubbedURLSession) {
        let links = ["self": "https://api.example.test"]
        let (client, stub) = try makeClient(responses: [
            .json(["data": [["type": "apps", "id": "app-1", "attributes": ["bundleId": "com.example.app"]]], "links": links]),
            .json([
                "data": builds.enumerated().map {
                    ["type": "builds", "id": "b\($0.offset)", "attributes": ["version": $0.element]] as [String: Any]
                },
                "links": links,
            ]),
        ])
        let base = ActionContext.mock(executor: MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) })
        return (
            ActionContext(
                shell: base.shell, logger: base.logger,
                config: ResolvedConfig(
                    bundleID: "com.example.app", ascKeyID: "KEY", ascIssuerID: "ISSUER", ascPrivateKeyData: Data("placeholder".utf8),
                    versioningSource: "asc", versioningSpecPath: file.path),
                appStoreConnect: client), stub
        )
    }

    @Test("The asc source sets the build number to the highest uploaded build plus one")
    func ascLatestBuild() async throws {
        try await withFile("Version.xcconfig", "MARKETING_VERSION = 1.2.0\nCURRENT_PROJECT_VERSION = 1\n") { file in
            let (context, stub) = try ascContext(source: file, builds: ["9", "41", "40"])
            defer { stub.invalidate() }
            let result = try await VersionAction().run(with: .init(bump: .build), context: context)
            #expect(result.version == "1.2.0")
            #expect(result.buildNumber == "42")
            #expect(text(file) == "MARKETING_VERSION = 1.2.0\nCURRENT_PROJECT_VERSION = 42\n")
        }
    }

    // MARK: - Project spec

    @Test("Targets with different versions in a project spec fail instead of updating only one")
    func ambiguousProjectSpec() async throws {
        let spec = "a:\n  MARKETING_VERSION: 1.4.0\n  CURRENT_PROJECT_VERSION: 7\nb:\n  MARKETING_VERSION: 2.0.0\n"
        try await withFile("project.yml", spec) { file in
            await #expect(throws: ShipItError.self) {
                _ = try await VersionAction().run(with: .init(bump: .patch), context: context(source: "project_spec", file: file))
            }
            #expect(text(file) == spec)
        }
    }

    @Test("A project spec bump updates every target and regenerates the project")
    func projectSpecRegenerates() async throws {
        let spec = """
            targets:
              App:
                settings:
                  MARKETING_VERSION: 1.4.0 # public
                  CURRENT_PROJECT_VERSION: 7
              Widget:
                settings:
                  MARKETING_VERSION: 1.4.0
                  CURRENT_PROJECT_VERSION: 7
            """
        try await withFile("project.yml", spec) { file in
            let project = file.deletingLastPathComponent().appendingPathComponent("App.xcodeproj")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let specAtGeneration = TestValueBox<[String]>([])
            let executor = MockExecutor { _, _ in
                specAtGeneration.withValue { $0.append((try? String(contentsOf: file, encoding: .utf8)) ?? "") }
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            let config = ResolvedConfig(
                versioningSource: "project_spec", versioningSpecPath: file.path,
                projectGenerationTool: "xcodegen", projectGenerationCommand: "xcodegen generate",
                projectGenerationSpecPath: file.path, projectGenerationOutputProject: project.path)
            _ = try await VersionAction().run(with: .init(bump: .minor), context: .mock(executor: executor, config: config))

            let updated = spec.replacingOccurrences(of: "1.4.0", with: "1.5.0")
            #expect(text(file) == updated)
            #expect(specAtGeneration.get() == [updated])
        }
    }
    #endif
}

@Suite("Workflow tokens never reach a step unresolved")
struct WorkflowTokenSafetyTests {
    private func context() -> ActionContext {
        .mock(
            executor: MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) },
            config: ResolvedConfig(versioningSource: "xcconfig", versioningSpecPath: "/nonexistent/Version.xcconfig"))
    }

    private func versionStub(changed: @escaping @Sendable (JSONValue?) -> Bool = { _ in true }) -> ActionDescriptor {
        ActionDescriptor(
            name: "version", description: "stub",
            runJSON: { options, _ in
                ActionResultEnvelope(
                    action: "version", status: "success",
                    payload: .object([
                        "version": .string("1.2.4"), "buildNumber": .string("43"), "versionChanged": .bool(changed(options)),
                    ]))
            })
    }

    private func capture(_ box: TestValueBox<[JSONValue?]>) -> ActionDescriptor {
        ActionDescriptor(
            name: "git", description: "capture",
            runJSON: { options, _ in
                box.withValue { $0.append(options) }
                return ActionResultEnvelope(action: "git", status: "success", payload: nil)
            })
    }

    private let tagStep = WorkflowStep(
        action: "git", options: .object(["tag_name": .string("v{{version}}")]), when: "{{version_changed}}")

    @Test("A step whose options still hold a token fails instead of using the literal text")
    func unresolvedTokenFails() async throws {
        let received = TestValueBox<[JSONValue?]>([])
        let registry = ActionRegistry()
        try await registry.register(capture(received))
        let workflow = Workflow(
            "release", steps: [WorkflowStep(action: "git", options: .object(["tag_name": .string("v{{version}}")]))])
        await #expect(throws: ShipItError.self) { _ = try await workflow.run(context: context(), registry: registry) }
        #expect(received.get().isEmpty)
    }

    @Test("A version bump inside a custom action updates the tokens")
    func nestedVersion() async throws {
        let received = TestValueBox<[JSONValue?]>([])
        let registry = ActionRegistry()
        try await registry.register(versionStub())
        try await registry.register(capture(received))
        try await registry.registerCustomActions(["prepare": .init(steps: [.init(action: "version")])])
        _ = try await Workflow("release", steps: [WorkflowStep(action: "prepare"), tagStep]).run(
            context: context(), registry: registry)
        #expect(received.get() == [.object(["tag_name": .string("v1.2.4")])])
    }

    @Test("A build bump after a marketing bump keeps version_changed true")
    func buildBumpAfterPatch() async throws {
        let received = TestValueBox<[JSONValue?]>([])
        let registry = ActionRegistry()
        try await registry.register(versionStub { $0?.objectValue?["bump"] == .string("patch") })
        try await registry.register(capture(received))
        _ = try await Workflow(
            "release",
            steps: [
                WorkflowStep(action: "version", options: .object(["bump": .string("patch")])),
                WorkflowStep(action: "version", options: .object(["bump": .string("build")])), tagStep,
            ]
        ).run(context: context(), registry: registry)
        #expect(received.get().count == 1)
    }

    @Test("Validation rejects workflow tokens inside a custom action", arguments: ["{{version}}", "x {{ run_id }}"])
    func substepTokens(text: String) {
        let config = ResolvedConfig(
            customActions: ["tag": .init(steps: [.init(action: "git", options: .object(["tag_message": .string(text)]))])])
        let issues = ShipfileValidator().validationIssues(for: config, actionDescriptors: builtInActionDescriptors())
        #expect(issues.contains { $0.severity == .error && $0.path == "$.custom_actions.tag.steps[0].options" })
    }
}

@Suite("Git steps publish only what the workflow made")
struct GitReleaseSafetyTests {
    /// A real repository with one commit, a bare `origin`, and a stray tag that must never be pushed.
    private struct Repository {
        let root: URL
        let shell: ShellContext

        init(in scratch: URL) async throws {
            root = scratch.appendingPathComponent("work")
            let origin = scratch.appendingPathComponent("origin.git")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            shell = ShellContext(workingDirectory: root.path)
            try await git("init", "-q", "--bare", "-b", "main", origin.path)
            try await git("init", "-q", "-b", "main")
            for (key, value) in [
                ("user.name", "Example"), ("user.email", "user@example.com"), ("commit.gpgsign", "false"),
                ("tag.gpgsign", "false"), ("push.autoSetupRemote", "true"),
            ] {
                try await git("config", key, value)
            }
            try await git("remote", "add", "origin", origin.path)
            try write("MARKETING_VERSION = 1.0.0\nCURRENT_PROJECT_VERSION = 1\n", to: "Version.xcconfig")
            try await git("add", "Version.xcconfig")
            try await git("commit", "-q", "-m", "Initial")
            try await git("push", "-q", "-u", "origin", "main")
            try await git("tag", "stray")
        }

        func write(_ text: String, to name: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }

        @discardableResult
        func git(_ arguments: String...) async throws -> String {
            try await GitCLI(context: shell).custom(arguments).run().stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var context: ActionContext {
            let base = ActionContext.mock(executor: MockExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) })
            return makeTestActionContext(
                shell: shell,
                config: ResolvedConfig(
                    versioningSource: "xcconfig", versioningSpecPath: root.appendingPathComponent("Version.xcconfig").path),
                platform: base.platform)
        }
    }

    private func withRepository(_ body: (Repository) async throws -> Void) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try await body(try await Repository(in: scratch.url))
    }

    private func run(_ steps: [WorkflowStep], in repository: Repository) async throws {
        let registry = ActionRegistry()
        for descriptor in builtInActionDescriptors() where ["version", "git"].contains(descriptor.name) {
            try await registry.register(descriptor)
        }
        _ = try await Workflow("release", steps: steps).run(context: repository.context, registry: registry)
    }

    private func gitStep(_ options: [String: JSONValue], when: String? = nil) -> WorkflowStep {
        WorkflowStep(action: "git", options: .object(options), when: when)
    }

    private func releaseSteps(push: [String: JSONValue] = [:]) -> [WorkflowStep] {
        [
            WorkflowStep(action: "version", options: .object(["bump": .string("patch")])),
            gitStep(["operation": .string("commit"), "commit_message": .string("Release {{version}}")]),
            gitStep(["operation": .string("tag"), "tag_name": .string("{{version}}")], when: "{{version_changed}}"),
            gitStep(["operation": .string("push"), "push_tags": .bool(true)].merging(push) { $1 }),
        ]
    }

    @Test("A release commits only the version file and pushes only its own tag")
    func releaseTail() async throws {
        try await withRepository { repository in
            try repository.write("secret", to: "local.properties")
            try repository.write("draft", to: "staged-notes.md")
            try await repository.git("add", "staged-notes.md")

            try await run(releaseSteps(), in: repository)

            let committed = try await repository.git("show", "--name-only", "--format=%s", "HEAD")
            #expect(committed == "Release 1.0.1\n\nVersion.xcconfig")
            let remote = try await repository.git("ls-remote", "origin")
            #expect(remote.contains("refs/tags/1.0.1"))
            #expect(!remote.contains("stray"))
            let head = try await repository.git("rev-parse", "HEAD")
            #expect(remote.contains("\(head)\trefs/heads/main"))
        }
    }

    @Test("A push from a detached HEAD fails with the option to set, and works once branch is set")
    func detachedHead() async throws {
        try await withRepository { repository in
            try await repository.git("checkout", "-q", "--detach")
            await #expect {
                _ = try await GitAction().run(with: .init(operation: .push), context: repository.context)
            } throws: { error in
                guard case ShipItError.invalidConfiguration(let reason) = error else { return false }
                return reason.contains("detached HEAD") && reason.contains("branch")
            }

            try await run(releaseSteps(push: ["branch": .string("main")]), in: repository)
            let head = try await repository.git("rev-parse", "HEAD")
            let remote = try await repository.git("ls-remote", "origin")
            #expect(remote.contains("\(head)\trefs/heads/main"))
            #expect(remote.contains("refs/tags/1.0.1"))
        }
    }

    @Test("A commit or tag push with nothing to publish fails")
    func nothingToPublish() async throws {
        let context = ActionContext.mock(executor: MockExecutor { _, _ in ShellOutput(stdout: "main", stderr: "", exitCode: 0) })
        await #expect(throws: ShipItError.self) {
            _ = try await GitAction().run(with: .init(operation: .commit, commitMessage: "Release"), context: context)
        }
        await #expect(throws: ShipItError.self) {
            _ = try await GitAction().run(with: .init(operation: .push, pushTags: true), context: context)
        }
    }

    @Test("ShipIt's own run records do not make the working tree dirty")
    func runRecordsAreIgnored() async throws {
        try await withRepository { repository in
            let records = repository.root.appendingPathComponent("build/workflow-artifacts")
            try WorkflowRun.prepareRoot(records.path)
            try Data("{}".utf8).write(to: records.appendingPathComponent("run.json"))
            let result = try await GitAction().run(with: .init(operation: .ensureClean), context: repository.context)
            #expect(result.isClean == true)
        }
    }
}

#if os(macOS)
@Suite("Project generation uses the configured spec")
struct ProjectGenerationSpecTests {
    private func context(_ scratch: URL, command: String, shell: ShellContext? = nil) throws -> (ActionContext, @Sendable () -> [String]) {
        let spec = scratch.appendingPathComponent("config/app.yml")
        try FileManager.default.createDirectory(at: spec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("name: Example\ntargets:\n  Example:\n    type: application\n    platform: iOS\n".utf8).write(to: spec)
        let (executor, commands) = makeCaptureExecutor()
        let config = ResolvedConfig(
            projectGenerationTool: "xcodegen", projectGenerationCommand: command, projectGenerationSpecPath: spec.path)
        return (makeTestActionContext(shell: shell ?? ShellContext(executor: executor), config: config, platform: .ios), commands)
    }

    @Test("The default XcodeGen command gets spec_path; a custom command runs as written")
    func specPath() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let (context, commands) = try context(scratch.url, command: "xcodegen generate")
        _ = try await GenerateProjectAction().run(with: .init(), context: context)
        #expect(commands().count == 1)
        #expect(commands().first?.contains("--spec") == true)
        #expect(commands().first?.contains("config/app.yml") == true)

        let (custom, customCommands) = try self.context(scratch.url, command: "make project")
        _ = try await GenerateProjectAction().run(with: .init(), context: custom)
        #expect(customCommands().first?.contains("--spec") == false)
    }
}
#endif
