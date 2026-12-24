#if os(macOS)
import Foundation
import SwiftyShell
import Testing
import TestCommons

@testable import ShipItKit

@Suite("ValidateBundleAction")
struct ValidateBundleActionTests {
    @Test("auto-discovers native Gradle AAB path when none is provided")
    func autodiscoversNativeAAB() async throws {
        let tempDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ShipItValidateBundle-\(UUID().uuidString)")
        let bundlePath =
            tempDirectory
            .appendingPathComponent("app/build/outputs/bundle/release/app-release.aab")
        try FileManager.default.createDirectory(at: bundlePath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([UInt8](repeating: 0, count: 2048)).enumerated().map { index, value in
            index < 4 ? [0x50, 0x4B, 0x03, 0x04][index] : value
        }.withUnsafeBufferPointer {
            try Data(buffer: $0).write(to: bundlePath)
        }
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let executor = MockExecutor { _, _ in
            ShellOutput(stdout: "bundletool ok\n", stderr: "", exitCode: 0)
        }

        let base = ActionContext.mock(executor: executor, platform: .android)
        let shell = ShellContext(
            executor: executor,
            searchPaths: base.shell.searchPaths,
            environment: base.shell.environment,
            workingDirectory: tempDirectory.path,
            defaultTimeout: base.shell.defaultTimeout,
            defaultOutputLimit: base.shell.defaultOutputLimit
        )
        let context = ActionContext(
            shell: shell,
            logger: base.logger,
            config: ResolvedConfig(
                platform: .android,
                androidModule: "app",
                androidBuildVariant: "release"
            ),
            appStoreConnect: base.appStoreConnect,
            googlePlay: base.googlePlay,
            platform: .android
        )

        let result = try await ValidateBundleAction().run(with: .init(), context: context)

        #expect(result.validatedPath == bundlePath.path)
        #expect(result.isAAB == true)
    }

    /// Validates a well-formed bundle while `bundletool` ends the given way.
    private func validate(_ bundletool: @escaping @Sendable (Command) throws -> ShellOutput) async throws -> ValidateBundleAction.Result {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let bundle = scratch.url.appendingPathComponent("app.aab")
        try (Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 0, count: 2048)).write(to: bundle)
        let executor = MockExecutor { command, _ in try bundletool(command) }
        let context = makeTestActionContext(executor: executor, config: ResolvedConfig(platform: .android), platform: .android)
        return try await ValidateBundleAction().run(with: .init(aabPath: bundle.path), context: context)
    }

    @Test("A bundle bundletool rejects fails validation and says why")
    func bundletoolRejection() async throws {
        let error = await #expect(throws: ShipItError.self) {
            _ = try await validate { command in
                throw ShellError.exitFailure(
                    command: command.description,
                    output: ShellOutput(stdout: "", stderr: "[BT:1.18] Error: Bundle has no base module", exitCode: 1))
            }
        }
        #expect(error?.errorDescription?.contains("no base module") == true)
    }

    @Test("A bundletool timeout is not reported as a missing tool")
    func bundletoolTimeout() async throws {
        let error = await #expect(throws: ShipItError.self) {
            _ = try await validate { command in
                throw ShellError.timeout(
                    command: command.description, duration: .seconds(1), partialOutput: ShellOutput(stdout: "", stderr: "", exitCode: 1))
            }
        }
        #expect(error?.errorDescription?.contains("timed out") == true)
    }

    @Test("Cancellation propagates")
    func bundletoolCancellation() async throws {
        await #expect(throws: CancellationError.self) { _ = try await validate { _ in throw CancellationError() } }
    }

    @Test("Only a missing bundletool is a warning")
    func bundletoolMissing() async throws {
        let result = try await validate { _ in throw ShellError.commandNotFound("bundletool") }
        #expect(result.issues.map(\.code) == ["BUNDLETOOL_NOT_AVAILABLE"])
    }
}
#endif
