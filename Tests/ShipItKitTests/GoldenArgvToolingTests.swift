import Foundation
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

/// Pins the exact command lines ShipIt issues for cross-platform tooling.
///
/// A wrapper upgrade can compile unchanged yet render different arguments. These expectations are the
/// reviewed record of what is issued today, so any rendering change appears as a diff here.
@Suite("Golden argv — cross-platform tooling")
struct GoldenArgvToolingTests {
    private static let success = ShellOutput(stdout: "BUILD SUCCESSFUL\n", stderr: "", exitCode: 0)

    // MARK: - swift format

    @Test("swift-format lint emits the configuration attached, then --recursive and --strict, then -- and the paths")
    func swiftFormatWithConfiguration() async throws {
        let recorder = GoldenArgvRecorder()

        _ = try await SwiftFormatAction().run(
            with: .init(paths: ["Sources", "Tests"], configuration: ".swift-format"),
            context: .mock(executor: recorder.executor))

        #expect(
            recorder.commands == [
                ["swift", "format", "lint", "--configuration=.swift-format", "--recursive", "--strict", "--", "Sources", "Tests"]
            ])
    }

    @Test("swift-format lint defaults to Sources and Tests with no configuration flag")
    func swiftFormatDefaults() async throws {
        let recorder = GoldenArgvRecorder()

        _ = try await SwiftFormatAction().run(with: .init(), context: .mock(executor: recorder.executor))

        #expect(recorder.commands == [["swift", "format", "lint", "--recursive", "--strict", "--", "Sources", "Tests"]])
    }

    @Test("A swift-format violation exits 1 and surfaces as a lint failure")
    func swiftFormatViolationUsesRealExitCode() async throws {
        let recorder = GoldenArgvRecorder { _ in
            throw ShellError.exitFailure(
                command: "swift format lint",
                output: ShellOutput(stdout: "", stderr: "Sources/File.swift:1:1: warning: [Indentation]", exitCode: 1))
        }

        await #expect {
            _ = try await SwiftFormatAction().run(with: .init(paths: ["Sources"]), context: .mock(executor: recorder.executor))
        } throws: { error in
            guard case ShipItError.lintFailed(let exitCode, _) = error else { return false }
            return exitCode == 1
        }
        #expect(recorder.commands == [["swift", "format", "lint", "--recursive", "--strict", "--", "Sources"]])
    }

    // MARK: - swift test

    private func swiftTestArguments(
        options: SwiftTestAction.Options, runDirectory: URL
    ) async throws -> [[String]] {
        let recorder = GoldenArgvRecorder { command in
            guard let eventsPath = command.optionValue("--event-stream-output-path") else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            try """
            {"kind":"test","payload":{"kind":"function","id":"Tests.Suite/test()","name":"test"}}
            {"kind":"event","payload":{"kind":"testStarted","testID":"Tests.Suite/test()","instant":{"absolute":1}}}
            {"kind":"event","payload":{"kind":"testEnded","testID":"Tests.Suite/test()","instant":{"absolute":2}}}
            """.write(toFile: eventsPath, atomically: true, encoding: .utf8)
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        var options = options
        options.outputDirectory = runDirectory.path

        _ = try? await SwiftTestAction().run(with: options, context: .mock(executor: recorder.executor))

        return recorder.commands(startingWith: ["swift", "test"]).map { command in
            command.map { $0.replacingOccurrences(of: runDirectory.path, with: "<run>") }
        }
    }

    @Test("swift test with coverage unset emits no coverage flag and keeps --parallel")
    func swiftTestCoverageDefault() async throws {
        let scratch = try TemporaryDirectory(prefix: "GoldenSwiftTestDefault")
        defer { try? scratch.remove() }

        let arguments = try await swiftTestArguments(
            options: .init(packagePath: "Package", scratchPath: "scratch", filter: "ExampleTests", skip: "SlowTests"),
            runDirectory: scratch.url.appendingPathComponent("run"))

        #expect(
            arguments == [
                [
                    "swift", "test", "--package-path=Package", "--scratch-path=scratch", "--parallel",
                    "--event-stream-output-path=<run>/attempt-1/events.jsonl",
                    "--xunit-output", "<run>/attempt-1/xctest.xml",
                    "--attachments-path=<run>/attempt-1/attachments",
                    "--filter=ExampleTests", "--skip=SlowTests",
                ]
            ])
    }

    /// `swift test` strips only a separate `--xunit-output <path>` pair before forwarding its command line to Swift
    /// Testing. The joined `--xunit-output=<path>` reaches Swift Testing, which then overwrites XCTest's report.
    @Test("swift test passes --xunit-output and its path as two arguments so XCTest keeps its report")
    func swiftTestXUnitOutputStaysSeparate() async throws {
        let scratch = try TemporaryDirectory(prefix: "GoldenSwiftTestXUnit")
        defer { try? scratch.remove() }

        let arguments = try await swiftTestArguments(options: .init(), runDirectory: scratch.url.appendingPathComponent("run"))

        let command = try #require(arguments.first)
        #expect(!command.contains { $0.hasPrefix("--xunit-output=") })
        let flag = try #require(command.firstIndex(of: "--xunit-output"))
        #expect(command.dropFirst(flag + 1).first == "<run>/attempt-1/xctest.xml")
    }

    @Test("swift test with coverage off emits the same argv as the default")
    func swiftTestCoverageOff() async throws {
        let scratch = try TemporaryDirectory(prefix: "GoldenSwiftTestOff")
        defer { try? scratch.remove() }

        let arguments = try await swiftTestArguments(
            options: .init(enableCodeCoverage: false), runDirectory: scratch.url.appendingPathComponent("run"))

        #expect(
            arguments == [
                [
                    "swift", "test", "--package-path=.", "--parallel",
                    "--event-stream-output-path=<run>/attempt-1/events.jsonl",
                    "--xunit-output", "<run>/attempt-1/xctest.xml",
                    "--attachments-path=<run>/attempt-1/attachments",
                ]
            ])
    }

    @Test("swift test with coverage on adds --enable-code-coverage, then locates the coverage file with --show-codecov-path")
    func swiftTestCoverageOn() async throws {
        let scratch = try TemporaryDirectory(prefix: "GoldenSwiftTestOn")
        defer { try? scratch.remove() }

        let arguments = try await swiftTestArguments(
            options: .init(enableCodeCoverage: true), runDirectory: scratch.url.appendingPathComponent("run"))

        #expect(
            arguments == [
                [
                    "swift", "test", "--package-path=.", "--parallel",
                    "--event-stream-output-path=<run>/attempt-1/events.jsonl",
                    "--xunit-output", "<run>/attempt-1/xctest.xml",
                    "--attachments-path=<run>/attempt-1/attachments",
                    "--enable-code-coverage",
                ],
                ["swift", "test", "--package-path=.", "--show-codecov-path"],
            ])
    }

    @Test("swift test with worker limit adds --num-workers right after --parallel")
    func swiftTestWorkers() async throws {
        let scratch = try TemporaryDirectory(prefix: "GoldenSwiftTestWorkers")
        defer { try? scratch.remove() }

        let arguments = try await swiftTestArguments(
            options: .init(parallelWorkers: 2), runDirectory: scratch.url.appendingPathComponent("run"))

        #expect(
            arguments == [
                [
                    "swift", "test", "--package-path=.", "--parallel", "--num-workers=2",
                    "--event-stream-output-path=<run>/attempt-1/events.jsonl",
                    "--xunit-output", "<run>/attempt-1/xctest.xml",
                    "--attachments-path=<run>/attempt-1/attachments",
                ]
            ])
    }

    // MARK: - Flutter

    @Test("Flutter Android build and archive emit --release, then the flavor")
    func flutterAndroid() async throws {
        let config = ResolvedConfig(platform: .android, androidBuildSystem: .flutter)

        let plainBuild = GoldenArgvRecorder { _ in Self.success }
        _ = try await BuildAction().run(
            with: .init(), context: makeTestActionContext(executor: plainBuild.executor, config: config, platform: .android))
        #expect(plainBuild.commands == [["flutter", "build", "apk", "--release"]])

        let flavorBuild = GoldenArgvRecorder { _ in Self.success }
        _ = try await BuildAction().run(
            with: .init(flavor: "free"),
            context: makeTestActionContext(executor: flavorBuild.executor, config: config, platform: .android))
        #expect(flavorBuild.commands == [["flutter", "build", "apk", "--release", "--flavor", "free"]])

        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let bundles = "build/app/outputs/bundle"
        try writeArtifacts(["\(bundles)/release/app-release.aab", "\(bundles)/freeRelease/app-free-release.aab"], in: scratch.url)
        func archiveContext(_ recorder: GoldenArgvRecorder) -> ActionContext {
            makeTestActionContext(
                shell: ShellContext(executor: recorder.executor, workingDirectory: scratch.url.path), config: config, platform: .android)
        }

        let plainArchive = GoldenArgvRecorder { _ in Self.success }
        _ = try await ArchiveAction().run(
            with: .init(), context: archiveContext(plainArchive))
        #expect(plainArchive.commands == [["flutter", "build", "appbundle", "--release"]])

        let flavorArchive = GoldenArgvRecorder { _ in Self.success }
        _ = try await ArchiveAction().run(
            with: .init(flavor: "free"),
            context: archiveContext(flavorArchive))
        #expect(flavorArchive.commands == [["flutter", "build", "appbundle", "--release", "--flavor", "free"]])
    }

    @Test("A failing Flutter build exits 1 and still issues the same argv")
    func flutterAndroidFailureUsesRealExitCode() async throws {
        let recorder = GoldenArgvRecorder { _ in
            throw ShellError.exitFailure(
                command: "flutter build apk",
                output: ShellOutput(stdout: "", stderr: "Error: Gradle task assembleRelease failed", exitCode: 1))
        }
        let config = ResolvedConfig(platform: .android, androidBuildSystem: .flutter)

        await #expect {
            _ = try await BuildAction().run(
                with: .init(), context: makeTestActionContext(executor: recorder.executor, config: config, platform: .android))
        } throws: { error in
            guard case ShipItError.buildFailed(let exitCode, _) = error else { return false }
            return exitCode == 1
        }
        #expect(recorder.commands == [["flutter", "build", "apk", "--release"]])
    }

    // MARK: - React Native

    @Test("React Native Android build renders --mode and its value as two arguments")
    func reactNativeAndroidBuild() async throws {
        let recorder = GoldenArgvRecorder { _ in Self.success }
        let config = ResolvedConfig(
            platform: .android, androidBuildSystem: .reactNative, androidBuildVariant: "release")

        _ = try await BuildAction().run(
            with: .init(), context: makeTestActionContext(executor: recorder.executor, config: config, platform: .android))

        #expect(recorder.commands == [["npx", "react-native", "build-android", "--mode", "release"]])
    }

    @Test("React Native Android archive adds --tasks with the bundle task as a separate argument")
    func reactNativeAndroidArchive() async throws {
        let recorder = GoldenArgvRecorder { _ in Self.success }
        let config = ResolvedConfig(
            platform: .android, androidBuildSystem: .reactNative, androidBuildVariant: "release")

        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        try writeArtifacts(["android/app/build/outputs/bundle/release/app-release.aab"], in: scratch.url)

        _ = try await ArchiveAction().run(
            with: .init(),
            context: makeTestActionContext(
                shell: ShellContext(executor: recorder.executor, workingDirectory: scratch.url.path), config: config, platform: .android))

        #expect(
            recorder.commands == [["npx", "react-native", "build-android", "--mode", "release", "--tasks", "bundleRelease"]])
    }
}
