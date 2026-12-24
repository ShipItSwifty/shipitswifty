import Foundation
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

/// Pins the exact `git` argv that each ShipItKit call site issues.
@Suite("git argv at ShipItKit call sites")
struct GitArgvTests {
    /// Records every command as `[executable] + arguments`; `failing` subcommands throw.
    private func makeExecutor(
        failing: Set<String> = []
    ) -> (executor: MockExecutor, commands: @Sendable () -> [[String]]) {
        let storage = TestValueBox<[[String]]>([])
        let executor = MockExecutor { command, _ in
            storage.withValue { $0.append([command.executableName] + command.arguments) }
            if command.arguments.contains(where: failing.contains) {
                throw ShellError.exitFailure(
                    command: command.description, output: ShellOutput(stdout: "", stderr: "failed", exitCode: 128))
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        return (executor, { storage.get() })
    }

    private func gitCommands(_ options: GitAction.Options) async throws -> [[String]] {
        let (executor, commands) = makeExecutor()
        _ = try await GitAction().run(with: options, context: .mock(executor: executor))
        return commands()
    }

    @Test("Each git action operation issues the expected argv")
    func gitActionOperations() async throws {
        #expect(try await gitCommands(.init(operation: .ensureClean)) == [["git", "status", "--porcelain"]])
        #expect(
            try await gitCommands(.init(operation: .tag, tagName: "1.2.3"))
                == [["git", "tag", "-a", "1.2.3", "-m", "1.2.3"]])
        #expect(
            try await gitCommands(.init(operation: .tag, tagName: "1.2.3", tagMessage: "Release 1.2.3"))
                == [["git", "tag", "-a", "1.2.3", "-m", "Release 1.2.3"]])
        #expect(
            try await gitCommands(.init(operation: .commit, commitMessage: "Bump version", paths: ["project.yml"]))
                == [["git", "add", "--", "project.yml"], ["git", "commit", "-m", "Bump version", "--", "project.yml"]])
        #expect(
            try await gitCommands(.init(operation: .push))
                == [["git", "rev-parse", "--abbrev-ref", "HEAD"], ["git", "push", "origin"]])
        #expect(
            try await gitCommands(.init(operation: .push, tagName: "1.2.3", remote: "upstream", branch: "main", pushTags: true))
                == [["git", "push", "upstream", "HEAD:refs/heads/main"], ["git", "push", "upstream", "refs/tags/1.2.3"]])
        #expect(try await gitCommands(.init(operation: .log)) == [["git", "log", "--oneline", "-20"]])
        #expect(try await gitCommands(.init(operation: .hash)) == [["git", "rev-parse", "HEAD"]])
    }

    @Test("The commit-count build number strategy counts commits on HEAD")
    func commitCountStrategy() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let pubspec = scratch.url.appendingPathComponent("pubspec.yaml")
        try "name: demo_app\nversion: 1.2.3+4\n".write(to: pubspec, atomically: true, encoding: .utf8)

        let (executor, commands) = makeCaptureExecutor { _, _ in ShellOutput(stdout: "128\n", stderr: "", exitCode: 0) }
        let config = ResolvedConfig(versioningSource: "pubspec", versioningSpecPath: pubspec.path)
        let bumper = VersionBumper(context: .mock(executor: executor, config: config))
        _ = try await bumper.preview(options: .init(bump: .build, strategy: .commitCount))

        #expect(commands() == ["git rev-list --count HEAD"])
    }

    @Test("A remote or tag name that starts with a dash stays an operand")
    func leadingDashOperands() async throws {
        #expect(
            try await gitCommands(.init(operation: .push, tagName: "-d", remote: "--mirror", branch: "main", pushTags: true))
                == [["git", "push", "--", "--mirror", "HEAD:refs/heads/main"], ["git", "push", "--", "--mirror", "refs/tags/-d"]])
        #expect(
            try await gitCommands(.init(operation: .tag, tagName: "-d", tagMessage: "Release"))
                == [["git", "tag", "-a", "-m", "Release", "--", "-d"]])
    }

    #if os(macOS)
    @Test("Certificate repository setup clones, then stages, commits and sets the upstream")
    func certVaultInitialize() async throws {
        let url = "git@example.test:team/certs.git"
        let (executor, commands) = makeExecutor()
        try await CertVault(gitUrl: url).initialize(context: .mock(executor: executor))

        let issued = commands()
        let directory = try #require(issued.first?.last)
        #expect(
            issued == [
                ["git", "clone", url, directory],
                ["git", "-C", directory, "add", "-A"],
                ["git", "-C", directory, "commit", "-m", "chore: initialize ShipItSwifty certificate repository"],
                ["git", "-C", directory, "push", "-u", "origin", "HEAD"],
            ])
    }

    @Test("Certificate initialization stops at the failed Git operation", arguments: ["clone", "add", "commit", "push"])
    func initializationFailure(operation: String) async {
        let (executor, commands) = makeExecutor(failing: [operation])
        await #expect(throws: ShipItError.self) {
            try await CertVault(gitUrl: "git@example.test:team/certs.git").initialize(context: .mock(executor: executor))
        }
        #expect(commands().last?.contains(operation) == true)
    }

    @Test("Certificate sync without a remote fails before running Git")
    func missingRemote() async {
        let (executor, commands) = makeExecutor()
        await #expect {
            _ = try await SignAction().run(with: .init(operation: .sync), context: .mock(executor: executor))
        } throws: { error in
            guard case ShipItError.invalidConfiguration(let reason) = error else { return false }
            return reason.contains("git_url")
        }
        #expect(commands().isEmpty)
    }

    @Test("Certificate sync makes a shallow clone")
    func certVaultSync() async throws {
        let url = "git@example.test:team/certs.git"
        let (executor, commands) = makeExecutor()
        try await CertVault(gitUrl: url).sync(profileType: "appstore", ciMode: false, context: .mock(executor: executor))

        let issued = commands()
        let directory = try #require(issued.first?.last)
        #expect(issued == [["git", "clone", "--depth", "1", url, directory]])
    }
    #endif
}
