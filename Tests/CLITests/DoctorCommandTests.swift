#if os(macOS)
import Foundation
import SwiftyShell
import TestCommons
import Testing

@testable import ShipItCLI
@testable import ShipItKit

@Suite("DoctorCommand")
struct DoctorCommandTests {
    private static func command(_ check: DoctorCommand.ToolCheck) -> Command? {
        guard case .command(let command) = check.probe else { return nil }
        return command
    }

    /// `[executable] + arguments` for a command probe, `["executable file", path]` for a file probe.
    private static func rendered(_ check: DoctorCommand.ToolCheck) -> [String] {
        switch check.probe {
        case .command(let command): [command.executableName] + command.arguments
        case .executableFile(let path): ["executable file", path]
        }
    }

    @Test("ASC diagnostics are optional for local-only workflows")
    func ascDiagnosticsOptionalForLocalOnlyWorkflows() {
        let config = ResolvedConfig(
            workflows: [
                "local": WorkflowConfig(steps: [
                    WorkflowStepConfig(action: "build"),
                    WorkflowStepConfig(action: "test"),
                    WorkflowStepConfig(action: "archive"),
                    WorkflowStepConfig(action: "export"),
                ])
            ]
        )

        #expect(DoctorCommand.ascDiagnosticsMode(for: config) == .optionalForLocalOnlyWorkflows)
    }

    @Test("ASC diagnostics are required for ASC-backed workflows")
    func ascDiagnosticsRequiredForASCBackedWorkflows() {
        let config = ResolvedConfig(
            workflows: [
                "beta": WorkflowConfig(steps: [
                    WorkflowStepConfig(action: "archive"),
                    WorkflowStepConfig(action: "testflight"),
                ])
            ]
        )

        #expect(DoctorCommand.ascDiagnosticsMode(for: config) == .required)
    }

    @Test("ASC diagnostics stay unknown when no workflows are defined")
    func ascDiagnosticsUnknownWithoutWorkflows() {
        #expect(DoctorCommand.ascDiagnosticsMode(for: ResolvedConfig()) == .unknown)
    }

    @Test("doctor iOS tool checks include Xcode toolchain")
    func doctorIOSToolChecksIncludeXcodeToolchain() {
        let commands = DoctorCommand.toolCheckCommands(shell: ShellContext(), platform: .ios)

        #expect(
            commands.map(\.name) == [
                "git on PATH",
                "Xcode installed",
                "xcodebuild available",
                "security CLI available",
                "xcrun simctl available",
            ])

        #expect(
            commands.compactMap { Self.command($0)?.executableName } == [
                "git",
                "xcode-select",
                "xcrun",
                "security",
                "xcrun",
            ])

        #expect(
            commands.compactMap { Self.command($0)?.arguments } == [
                ["--version"],
                ["-p"],
                ["xcodebuild", "-version"],
                ["help"],
                ["simctl", "list", "--json"],
            ])
    }

    @Test("doctor Android tool checks omit Xcode toolchain")
    func doctorAndroidToolChecksOmitXcodeToolchain() {
        let commands = DoctorCommand.toolCheckCommands(shell: ShellContext(), platform: .android)

        #expect(
            commands.map(\.name) == [
                "git on PATH",
                "java on PATH (for Gradle)",
            ])

        #expect(
            commands.compactMap { Self.command($0)?.executableName } == [
                "git",
                "java",
            ])
    }

    @Test("doctor Android tool checks ask java for its version")
    func doctorAndroidJavaArguments() {
        let commands = DoctorCommand.toolCheckCommands(shell: ShellContext(), platform: .android)

        #expect(commands.compactMap { Self.command($0)?.arguments } == [["--version"], ["-version"]])
    }

    @Test("doctor build system checks issue the version probes")
    func doctorBuildSystemVersionProbes() {
        func probes(_ config: ResolvedConfig) -> [[String]] {
            DoctorCommand.buildSystemToolCheckCommands(shell: ShellContext(), config: config).map(Self.rendered)
        }

        #expect(probes(ResolvedConfig(platform: .ios, iosBuildSystem: .flutter)) == [["flutter", "--version"]])
        #expect(
            probes(ResolvedConfig(platform: .ios, iosBuildSystem: .reactNative))
                == [["node", "--version"], ["npx", "--version"]])
        #expect(
            probes(ResolvedConfig(platform: .android, androidBuildSystem: .kmp, gradlewPath: "/repo/gradlew"))
                == [["java", "-version"], ["executable file", "/repo/gradlew"]])
    }

    @Test("the gradlew probe passes only for an executable file")
    func doctorExecutableFileProbe() async throws {
        let scratch = try TemporaryDirectory()
        defer { try? scratch.remove() }
        let gradlew = scratch.url.appendingPathComponent("gradlew").path
        let probe = DoctorCommand.ToolCheck.Probe.executableFile(path: gradlew)

        #expect(try await DoctorCommand.passes(probe, shell: ShellContext()) == false)
        try "#!/bin/sh\n".write(toFile: gradlew, atomically: true, encoding: .utf8)
        #expect(try await DoctorCommand.passes(probe, shell: ShellContext()) == false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gradlew)
        #expect(try await DoctorCommand.passes(probe, shell: ShellContext()))
    }
}
#endif
