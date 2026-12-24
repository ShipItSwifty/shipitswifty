import Foundation
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

@Suite("TestAction — React Native native test bypass")
struct TestActionRNNativeTests {

    // MARK: - iOS bypass

    #if os(macOS)
    @Test("RN iOS: explicit scheme bypasses Jest and dispatches to xcodebuild")
    func rnIOSWithSchemeDispatchesToXcodebuild() async throws {
        let scratch = try TemporaryDirectory(prefix: "RNNativeIOSTest")
        defer { try? scratch.remove() }
        let tempDir = scratch.url

        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            appScheme: "MyApp",
            platform: .ios,
            iosBuildSystem: .reactNative,
            projectRoot: tempDir.path
        )
        let context = makeTestActionContext(executor: executor, config: config, platform: .ios)

        _ = try? await TestAction().run(
            with: TestAction.Options(scheme: "MyApp"),
            context: context
        )

        let captured = commands()
        // xcodebuild must be invoked — not the JS package manager
        #expect(captured.contains { $0.contains("xcodebuild") })
        #expect(!captured.contains { $0.contains("npm") || $0.contains("yarn") })
    }

    @Test("RN iOS: explicit destinations bypasses Jest and dispatches to xcodebuild")
    func rnIOSWithDestinationsBypassesJest() async throws {
        let scratch = try TemporaryDirectory(prefix: "RNNativeIOSDestTest")
        defer { try? scratch.remove() }
        let tempDir = scratch.url

        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            appScheme: "MyApp",
            platform: .ios,
            iosBuildSystem: .reactNative,
            projectRoot: tempDir.path
        )
        let context = makeTestActionContext(executor: executor, config: config, platform: .ios)

        _ = try? await TestAction().run(
            with: TestAction.Options(destinations: ["platform=iOS Simulator,name=iPhone 15"]),
            context: context
        )

        let captured = commands()
        #expect(captured.contains { $0.contains("xcodebuild") })
    }

    @Test("RN iOS: no native options runs Jest")
    func rnIOSWithoutNativeOptionsRunsJest() async throws {
        let scratch = try TemporaryDirectory(prefix: "RNJestFallback")
        defer { try? scratch.remove() }
        let tempDir = scratch.url
        let packageJSON = """
            {"name": "my-app", "scripts": {"test": "jest"}}
            """
        try packageJSON.write(
            to: tempDir.appendingPathComponent("package.json"),
            atomically: true, encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: tempDir.appendingPathComponent("node_modules"),
            withIntermediateDirectories: false
        )

        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .ios,
            iosBuildSystem: .reactNative,
            projectRoot: tempDir.path
        )
        let context = makeTestActionContext(executor: executor, config: config, platform: .ios)

        _ = try? await TestAction().run(with: TestAction.Options(), context: context)

        let captured = commands()
        let testCommands = captured.filter { $0.contains("run") && $0.contains("test") }
        #expect(testCommands.count == 1)
        #expect(testCommands[0].contains("--json"))
        #expect(testCommands[0].contains("--outputFile="))
        #expect(!captured.contains { $0.contains("xcodebuild") })
    }
    #endif

    // MARK: - Android bypass

    @Test("RN Android: explicit kind bypasses Jest and dispatches to Gradle")
    func rnAndroidWithKindDispatchesToGradle() async throws {
        let scratch = try TemporaryDirectory(prefix: "RNNativeAndroidTest")
        defer { try? scratch.remove() }
        let tempDir = scratch.url
        // Create android/gradlew so reactNativeAndroidContext patches the dir
        let androidDir = tempDir.appendingPathComponent("android")
        try FileManager.default.createDirectory(at: androidDir, withIntermediateDirectories: true)
        let gradlewPath = androidDir.appendingPathComponent("gradlew")
        try "#!/bin/sh\nexec gradle \"$@\"\n".write(to: gradlewPath, atomically: true, encoding: .utf8)

        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "1 test completed\n", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidBuildSystem: .reactNative,
            projectRoot: tempDir.path
        )
        let context = makeTestActionContext(executor: executor, config: config, platform: .android)

        _ = try? await TestAction().run(
            with: TestAction.Options(kind: .unit),
            context: context
        )

        let captured = commands()
        // Gradle (gradlew) must be invoked — not the JS package manager
        #expect(captured.contains { $0.contains("gradlew") || $0.contains("gradle") })
        #expect(!captured.contains { $0.contains("npm") || $0.contains("yarn") })
    }

    @Test("RN Android: no kind runs Jest")
    func rnAndroidWithoutKindRunsJest() async throws {
        let scratch = try TemporaryDirectory(prefix: "RNAndroidJestFallback")
        defer { try? scratch.remove() }
        let tempDir = scratch.url
        let packageJSON = """
            {"name": "my-app", "scripts": {"test": "jest"}}
            """
        try packageJSON.write(
            to: tempDir.appendingPathComponent("package.json"),
            atomically: true, encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: tempDir.appendingPathComponent("node_modules"),
            withIntermediateDirectories: false
        )

        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidBuildSystem: .reactNative,
            projectRoot: tempDir.path
        )
        let context = makeTestActionContext(executor: executor, config: config, platform: .android)

        _ = try? await TestAction().run(with: TestAction.Options(), context: context)

        let captured = commands()
        let testCommands = captured.filter { $0.contains("run") && $0.contains("test") }
        #expect(testCommands.count == 1)
        #expect(testCommands[0].contains("--json"))
        #expect(testCommands[0].contains("--outputFile="))
        #expect(!captured.contains { $0.contains("gradlew") })
    }

    @Test("RN custom test script runs once without Jest-only flags")
    func rnCustomTestScriptOmitsJestFlags() async throws {
        let scratch = try TemporaryDirectory(prefix: "RNCustomTest")
        defer { try? scratch.remove() }
        let tempDir = scratch.url
        let packageJSON = """
            {"name": "my-app", "scripts": {"test": "node -e \"console.log('Tests: 5 passed, 5 total')\""}}
            """
        try packageJSON.write(
            to: tempDir.appendingPathComponent("package.json"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(
            at: tempDir.appendingPathComponent("node_modules"),
            withIntermediateDirectories: false
        )

        let (executor, commands) = makeCaptureExecutor { _, _ in
            ShellOutput(stdout: "Tests: 5 passed, 5 total", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(
            platform: .android,
            androidBuildSystem: .reactNative,
            projectRoot: tempDir.path
        )
        let context = makeTestActionContext(executor: executor, config: config, platform: .android)

        let result = try await TestAction().run(with: TestAction.Options(), context: context)

        let testCommands = commands().filter { $0.contains("run") && $0.contains("test") }
        #expect(testCommands.count == 1)
        #expect(!testCommands[0].contains("--json"))
        #expect(!testCommands[0].contains("--outputFile"))
        #expect(result.passCount == 5)
    }

    @Test(
        "Jest's results are read and the recorded command is the one that ran, for every package manager",
        arguments: [("package-lock.json", true), ("yarn.lock", false), ("pnpm-lock.yaml", false), ("bun.lock", false)])
    func jestEvidence(lockfile: String, separated: Bool) async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try #"{"scripts":{"test":"jest"}}"#.write(
            to: scratch.url.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: scratch.url.appendingPathComponent(lockfile), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: scratch.url.appendingPathComponent("node_modules"), withIntermediateDirectories: false)
        let results = """
            {"numPassedTests":1,"numFailedTests":0,"numPendingTests":0,"numRuntimeErrorTestSuites":0,"testResults":[{"name":"/a.test.js","status":"passed","assertionResults":[\
            {"ancestorTitles":[],"fullName":"one","title":"one","status":"passed","failureMessages":[]}]}]}
            """
        let executor = MockExecutor { command, _ in
            if let path = command.optionValue("--outputFile") { try results.write(toFile: path, atomically: true, encoding: .utf8) }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        var context = makeTestActionContext(
            executor: executor, config: ResolvedConfig(platform: .android, androidBuildSystem: .reactNative, projectRoot: scratch.url.path),
            platform: .android)
        context.evidenceRoot = scratch.url.appendingPathComponent("evidence").path

        let result = try await TestAction().run(with: TestAction.Options(), context: context)

        #expect(result.passCount == 1)
        let ran = try #require(executor.recordedCommands.first { $0.arguments.contains("--json") }).arguments
        #expect(ran.contains("--") == separated)
        let files = FileManager.default.enumerator(at: scratch.url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(files.contains { $0.lastPathComponent == "jest.json" })
        let recorded = try #require(files.first { $0.lastPathComponent == "command.json" })
        let command = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: recorded)) as? [String: Any])
        #expect(command["arguments"] as? [String] == ran)
    }

    // MARK: - ActionContext.withGradleProjectDir

    @Test("withGradleProjectDir returns context with updated gradleProjectDir")
    func withGradleProjectDirUpdatesConfig() async throws {
        let (executor, _) = makeCaptureExecutor { _, _ in ShellOutput(stdout: "", stderr: "", exitCode: 0) }
        let config = ResolvedConfig(platform: .android, projectRoot: "/project")
        let context = makeTestActionContext(executor: executor, config: config, platform: .android)

        let updated = context.withGradleProjectDir("/project/android")

        #expect(updated.config.gradleProjectDir == "/project/android")
        #expect(context.config.gradleProjectDir == "/project")  // original unchanged
    }
}
