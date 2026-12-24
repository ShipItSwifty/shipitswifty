#if os(macOS)
import Foundation
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItKit

/// Pins the exact command lines ShipIt issues for Apple tooling.
///
/// A wrapper upgrade can compile unchanged yet render different arguments. These expectations are the
/// reviewed record of what is issued today, so any rendering change appears as a diff here.
@Suite("Golden argv — Apple tooling")
struct GoldenArgvAppleToolingTests {
    private static let success = ShellOutput(stdout: "BUILD SUCCEEDED\n", stderr: "", exitCode: 0)

    // MARK: - Flutter iOS

    @Test("Flutter iOS build emits --release, then the flavor, then --no-codesign")
    func flutterIOSBuild() async throws {
        let config = ResolvedConfig(appScheme: "Runner", platform: .ios, iosBuildSystem: .flutter)

        let plain = GoldenArgvRecorder { _ in Self.success }
        _ = try await BuildAction().run(
            with: .init(), context: makeTestActionContext(executor: plain.executor, config: config, platform: .ios))
        #expect(plain.commands == [["flutter", "build", "ios", "--release", "--no-codesign"]])

        let flavor = GoldenArgvRecorder { _ in Self.success }
        _ = try await BuildAction().run(
            with: .init(flavor: "free"),
            context: makeTestActionContext(executor: flavor.executor, config: config, platform: .ios))
        #expect(flavor.commands == [["flutter", "build", "ios", "--release", "--flavor", "free", "--no-codesign"]])
    }

    @Test("Flutter iOS archive emits --release and no --no-codesign")
    func flutterIOSArchive() async throws {
        let config = ResolvedConfig(appScheme: "Runner", platform: .ios, iosBuildSystem: .flutter)

        let plain = GoldenArgvRecorder { _ in Self.success }
        await #expect(throws: ShipItError.self) {
            _ = try await ArchiveAction().run(
                with: .init(), context: makeTestActionContext(executor: plain.executor, config: config, platform: .ios))
        }
        #expect(plain.commands == [["flutter", "build", "ipa", "--release"]])

        let flavor = GoldenArgvRecorder { _ in Self.success }
        await #expect(throws: ShipItError.self) {
            _ = try await ArchiveAction().run(
                with: .init(flavor: "free"),
                context: makeTestActionContext(executor: flavor.executor, config: config, platform: .ios))
        }
        #expect(flavor.commands == [["flutter", "build", "ipa", "--release", "--flavor", "free"]])
    }

    // MARK: - React Native iOS

    @Test("React Native iOS build separates --mode and --scheme from their values")
    func reactNativeIOSBuild() async throws {
        let recorder = GoldenArgvRecorder { _ in Self.success }
        let config = ResolvedConfig(appScheme: "ExampleApp", platform: .ios, iosBuildSystem: .reactNative)

        _ = try await BuildAction().run(
            with: .init(), context: makeTestActionContext(executor: recorder.executor, config: config, platform: .ios))

        #expect(recorder.commands == [["npx", "react-native", "build-ios", "--mode", "Release", "--scheme", "ExampleApp"]])
    }

    @Test("React Native iOS archive runs a plain xcodebuild archive")
    func reactNativeIOSArchive() async throws {
        let recorder = GoldenArgvRecorder { _ in Self.success }
        let config = ResolvedConfig(appScheme: "ExampleApp", platform: .ios, iosBuildSystem: .reactNative)

        _ = try? await ArchiveAction().run(
            with: .init(), context: makeTestActionContext(executor: recorder.executor, config: config, platform: .ios))

        #expect(
            recorder.commands == [
                [
                    "xcodebuild", "-scheme", "ExampleApp", "-configuration", "Release",
                    "-archivePath", "./build/ExampleApp.xcarchive", "archive",
                ]
            ])
    }

    // MARK: - Keychain

    @Test("Temporary keychain creation issues create, settings, search list and unlock in order")
    func keychainCreation() async throws {
        let recorder = GoldenArgvRecorder()

        try await KeychainHelper().createTemporaryKeychain(
            name: "example.keychain", password: "example-keychain-password", context: .mock(executor: recorder.executor))

        #expect(
            recorder.commands == [
                ["security", "create-keychain", "-p", "example-keychain-password", "--", "example.keychain"],
                ["security", "set-keychain-settings", "-l", "-u", "-t", "21600", "--", "example.keychain"],
                ["security", "list-keychains", "-d", "user"],
                ["security", "list-keychains", "-d", "user", "-s", "--", "example.keychain", "login.keychain-db"],
                ["security", "unlock-keychain", "-p", "example-keychain-password", "--", "example.keychain"],
            ])
    }

    @Test("Certificate installation imports with trusted tools, then sets the key partition list")
    func certificateInstallation() async throws {
        let recorder = GoldenArgvRecorder()

        try await KeychainHelper().installCertificate(
            p12Path: "/tmp/example.p12", password: "example-p12-password", keychainName: "example.keychain",
            keychainPassword: "example-keychain-password", context: .mock(executor: recorder.executor))

        #expect(
            recorder.commands == [
                [
                    "security", "import", "/tmp/example.p12", "-k", "example.keychain", "-P", "example-p12-password",
                    "-T", "/usr/bin/codesign", "-T", "/usr/bin/security",
                ],
                [
                    "security", "set-key-partition-list", "-S", "apple-tool:,apple:", "-k", "example-keychain-password", "-s",
                    "--", "example.keychain",
                ],
            ])
    }

    @Test("Keychain cleanup deletes the temporary keychain and restores the default search list")
    func keychainCleanup() async throws {
        let recorder = GoldenArgvRecorder()

        try await KeychainHelper().cleanupTemporaryKeychain(context: .mock(executor: recorder.executor))

        #expect(
            recorder.commands == [
                ["security", "delete-keychain", "--", "shipit-ci.keychain"],
                ["security", "list-keychains", "-d", "user"],
                ["security", "list-keychains", "-d", "user", "-s", "--", "login.keychain-db"],
            ])
    }

    @Test("A failed keychain create exits 1 and stops before the settings command")
    func keychainCreateFailureStopsEarly() async throws {
        let recorder = GoldenArgvRecorder { command in
            guard command.arguments.first == "create-keychain" else {
                return ShellOutput(stdout: "", stderr: "", exitCode: 0)
            }
            throw ShellError.exitFailure(
                command: "security create-keychain",
                output: ShellOutput(stdout: "", stderr: "security: keychain already exists", exitCode: 48))
        }

        await #expect {
            try await KeychainHelper().createTemporaryKeychain(
                name: "example.keychain", password: "example-keychain-password", context: .mock(executor: recorder.executor))
        } throws: { error in
            guard case ShipItError.keychainError = error else { return false }
            return true
        }
        #expect(
            recorder.commands == [["security", "create-keychain", "-p", "example-keychain-password", "--", "example.keychain"]])
    }

    // MARK: - Versioning

    private func versionRecorder(_ handler: @escaping @Sendable (Command) throws -> ShellOutput) -> GoldenArgvRecorder {
        let state = VersionToolState()
        return GoldenArgvRecorder { command in state.apply(command, to: try handler(command)) }
    }

    /// Every bump ends by reading both versions back.
    private static let agvtoolReads = [
        ["xcrun", "agvtool", "what-marketing-version", "-terse"],
        ["xcrun", "agvtool", "what-version", "-terse"],
    ]

    private static let versionOutputs: @Sendable (Command) -> ShellOutput = { command in
        let arguments = command.arguments
        if arguments.contains("what-marketing-version") {
            return ShellOutput(stdout: "1.2.3\n", stderr: "", exitCode: 0)
        }
        if arguments.contains("what-version") {
            return ShellOutput(stdout: "42\n", stderr: "", exitCode: 0)
        }
        return ShellOutput(stdout: "", stderr: "", exitCode: 0)
    }

    @Test("A patch bump reads both versions with agvtool -terse, then writes the marketing version")
    func agvtoolPatchBump() async throws {
        let recorder = versionRecorder(Self.versionOutputs)

        _ = try await VersionAction().run(
            with: .init(bump: .patch), context: .mock(executor: recorder.executor, versioningSource: "agvtool"))

        #expect(
            recorder.commands
                == Self.agvtoolReads + [["xcrun", "agvtool", "new-marketing-version", "1.2.4"]] + Self.agvtoolReads)
    }

    @Test("A build bump writes the build number with agvtool new-version -all")
    func agvtoolBuildBump() async throws {
        let recorder = versionRecorder(Self.versionOutputs)

        _ = try await VersionAction().run(
            with: .init(bump: .build), context: .mock(executor: recorder.executor, versioningSource: "agvtool"))

        #expect(
            recorder.commands
                == Self.agvtoolReads + [["xcrun", "agvtool", "new-version", "-all", "43"]] + Self.agvtoolReads)
    }

    @Test("The xcodeproj source reads build settings with -showBuildSettings, per workspace or project")
    func xcodeprojBuildSettings() async throws {
        let outputs: @Sendable (Command) -> ShellOutput = { command in
            if command.arguments.contains("-showBuildSettings") {
                return ShellOutput(
                    stdout: "    MARKETING_VERSION = 1.0.0\n    CURRENT_PROJECT_VERSION = 5\n", stderr: "", exitCode: 0)
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }

        let workspace = versionRecorder(outputs)
        _ = try await VersionAction().run(
            with: .init(bump: .build),
            context: .mock(
                executor: workspace.executor,
                config: ResolvedConfig(
                    appWorkspace: "ExampleApp.xcworkspace", appScheme: "ExampleApp", versioningSource: "xcodeproj", platform: .ios)))
        let workspaceReads = [
            "xcodebuild", "-workspace", "ExampleApp.xcworkspace", "-scheme", "ExampleApp", "-configuration", "Release",
            "-showBuildSettings",
        ]
        #expect(
            workspace.commands == [
                workspaceReads,
                ["xcrun", "agvtool", "new-version", "-all", "6"],
                workspaceReads,
            ])

        let project = versionRecorder(outputs)
        _ = try await VersionAction().run(
            with: .init(bump: .set, version: "2.0.0", buildNumber: "9"),
            context: .mock(
                executor: project.executor,
                config: ResolvedConfig(
                    appProject: "ExampleApp.xcodeproj", appScheme: "ExampleApp", versioningSource: "xcodeproj", platform: .ios)))
        let projectReads = [
            "xcodebuild", "-project", "ExampleApp.xcodeproj", "-scheme", "ExampleApp", "-configuration", "Release", "-showBuildSettings",
        ]
        #expect(
            project.commands == [
                projectReads,
                ["xcrun", "agvtool", "new-marketing-version", "2.0.0"],
                ["xcrun", "agvtool", "new-version", "-all", "9"],
                projectReads,
            ])
    }

    @Test("When agvtool exits 1 the bump falls back to plutil extract and replace with -- before the path")
    func plutilFallback() async throws {
        let scheme = "GoldenArgvScheme-\(UUID().uuidString)"
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(scheme)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "placeholder".write(to: directory.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let recorder = versionRecorder { command in
            if command.executableName == "plutil", command.arguments.contains("-extract") {
                let isBuild = command.arguments.contains("CFBundleVersion")
                return ShellOutput(stdout: isBuild ? "42\n" : "1.2.3\n", stderr: "", exitCode: 0)
            }
            if command.executableName == "xcrun" {
                throw ShellError.exitFailure(
                    command: "xcrun agvtool",
                    output: ShellOutput(stdout: "", stderr: "agvtool: no versioning system", exitCode: 1))
            }
            return ShellOutput(stdout: "", stderr: "", exitCode: 0)
        }
        let config = ResolvedConfig(appScheme: scheme, versioningSource: "agvtool", platform: .ios)

        _ = try await VersionAction().run(with: .init(bump: .patch), context: .mock(executor: recorder.executor, config: config))

        let plist = "./\(scheme)/Info.plist"
        let reads = [
            ["xcrun", "agvtool", "what-marketing-version", "-terse"],
            ["plutil", "-extract", "CFBundleShortVersionString", "raw", "-expect", "string", "--", plist],
            ["xcrun", "agvtool", "what-version", "-terse"],
            ["plutil", "-extract", "CFBundleVersion", "raw", "-expect", "string", "--", plist],
        ]
        let writes = [
            ["xcrun", "agvtool", "new-marketing-version", "1.2.4"],
            ["plutil", "-replace", "CFBundleShortVersionString", "-string", "1.2.4", "--", plist],
        ]
        #expect(recorder.commands == reads + writes + reads)
    }
}
#endif
