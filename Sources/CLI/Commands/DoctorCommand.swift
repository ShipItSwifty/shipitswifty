import AndroidCLIKit
import ArgumentParser
import FlutterKit
import Foundation
import GitCLIKit
import JavaCLIKit
import MobileCore
import NodeCLIKit
import SecurityKit
import ShipItKit
import SwiftyShell
import XcodeBuildKit
import XcrunKit

/// Diagnose common setup issues with the ShipItSwifty environment.
///
/// Runs a series of checks and prints a pass/fail table.
/// Exit code is `0` if all checks pass, `2` if any check fails.
///
/// Checks are scoped to the platform detected from `Shipfile.yml`:
/// - **iOS**: `git`, Xcode toolchain (`xcode-select`, `xcodebuild`, `security`, `xcrun simctl`),
///   App Store Connect credential presence.
/// - **Android**: `git`, `java` (required by Gradle). No Xcode or ASC checks.
struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Diagnose common setup issues for the selected Shipfile"
    )

    enum ASCDiagnosticsMode: Equatable {
        case required
        case optionalForLocalOnlyWorkflows
        case unknown
    }

    static let ascBackedActions: Set<String> = [
        "upload",
        "testflight",
        "metadata",
        "provision",
        "dsym",
    ]

    struct ToolCheck: Sendable {
        /// What has to succeed for the check to pass.
        enum Probe: Sendable {
            /// The command exits with status 0.
            case command(Command)
            /// The file exists and may be executed.
            case executableFile(path: String)
        }

        let name: String
        let probe: Probe

        init(name: String, command: Command) {
            self.name = name
            self.probe = .command(command)
        }

        init(name: String, executableFile path: String) {
            self.name = name
            self.probe = .executableFile(path: path)
        }
    }

    @OptionGroup var global: GlobalOptions

    func run() async throws {
        do {
            let config = try await resolveRequiredConfig(
                global: global,
                cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform)
            )

            let shell = ShellContext()
            let formatter = makeHumanFormatter(global: global)
            let ascDiagnosticsMode = Self.ascDiagnosticsMode(for: config)
            let platform = config.platform

            if global.output == .json {
                let checks =
                    Self.toolCheckCommands(shell: shell, platform: platform)
                    + Self.buildSystemToolCheckCommands(shell: shell, config: config)
                var results: [String: JSONValue] = [:]
                for check in checks {
                    try Task.checkCancellation()
                    results[check.name] = .bool((try? await Self.passes(check.probe, shell: shell)) == true)
                }
                if platform == .ios && ascDiagnosticsMode != .optionalForLocalOnlyWorkflows {
                    results["App Store Connect credentials present"] = .bool(hasCompleteASCCredentials(config: config))
                }
                let passed = !results.values.contains(.bool(false))
                let envelope = ActionResultEnvelope(
                    action: "doctor", status: passed ? "success" : "failure",
                    payload: .object([
                        "checks": .object(results), "platform": .string(platform.rawValue),
                        "sources": .object(config.sources.mapValues(JSONValue.string)),
                    ]))
                print(try JSONReporter().encode(envelope))
                if !passed { throw ExitCode(2) }
                return
            }
            formatter.printHeader("ShipItSwifty Doctor")
            let shipfilePath = configuredShipfilePath(from: global)
            let selection = await selectPlatform(
                explicit: global.platform, shipfilePath: shipfilePath,
                projectRoot: URL(fileURLWithPath: shipfilePath).deletingLastPathComponent().path)
            // A Swift package is checked like any project, but it has no app platform to declare.
            if let warning = selection.warning, !selection.isPlainSwiftPackage {
                formatter.printWarning(warning)
            }

            var allPassed = true

            let toolChecks =
                Self.toolCheckCommands(shell: shell, platform: platform)
                + Self.buildSystemToolCheckCommands(shell: shell, config: config)

            for toolCheck in toolChecks {
                allPassed =
                    await check(
                        name: toolCheck.name,
                        formatter: formatter
                    ) {
                        try await Self.passes(toolCheck.probe, shell: shell)
                    } && allPassed
            }

            allPassed =
                await check(
                    name: "Shipfile.yml parseable",
                    formatter: formatter
                ) {
                    true
                } && allPassed

            if platform == .ios {
                let ascCredentialsPresent = hasCompleteASCCredentials(config: config)
                switch ascDiagnosticsMode {
                case .optionalForLocalOnlyWorkflows:
                    if ascCredentialsPresent {
                        formatter.printCheckmark("App Store Connect credentials present", passed: true)
                    } else {
                        formatter.printWarning("App Store Connect credentials not configured (ok for local-only workflows)")
                        formatter.print("  Configured workflows only use local actions, so ASC setup can be skipped.")
                        formatter.print(
                            "  If you later add upload, testflight, metadata, or provision, set ASC_KEY_ID + ASC_ISSUER_ID + exactly one of ASC_PRIVATE_KEY or ASC_PRIVATE_KEY_PATH."
                        )
                        formatter.print("  Find them in App Store Connect > Users and Access > Integrations > App Store Connect API")
                    }
                case .required, .unknown:
                    let credentialsCheckPassed = await check(
                        name: "App Store Connect credentials present",
                        formatter: formatter
                    ) {
                        ascCredentialsPresent
                    }
                    allPassed = credentialsCheckPassed && allPassed

                    if !credentialsCheckPassed {
                        printASCCredentialsGuidance(formatter: formatter)
                        if ascDiagnosticsMode == .unknown {
                            formatter.print(
                                "  No workflows clearly indicate whether ASC is optional, so doctor keeps this as a required check.")
                        }
                    }
                }

            }

            formatter.printDivider()
            if allPassed {
                formatter.printSuccess("All doctor checks passed!")
            } else {
                formatter.printError("Some checks failed. Review the output above and fix the issues.")
                throw ExitCode(2)
            }
        } catch let error as ShipItError {
            outputError(action: "doctor", error: error, format: global.output, colorMode: global.effectiveColorMode)
            throw ExitCode(error.exitCode)
        }
    }

    static func passes(_ probe: ToolCheck.Probe, shell: ShellContext) async throws -> Bool {
        switch probe {
        case .command(let command):
            let output = try await command.run(in: shell)
            return output.exitCode == 0
        case .executableFile(let path):
            return FileManager.default.isExecutableFile(atPath: path)
        }
    }

    private func check(
        name: String,
        formatter: HumanFormatter,
        block: @escaping @Sendable () async throws -> Bool
    ) async -> Bool {
        do {
            let passed = try await block()
            if passed {
                formatter.printCheckmark(name, passed: true)
            } else {
                formatter.printCheckmark(name, passed: false)
            }
            return passed
        } catch {
            formatter.printCheckmark("\(name) [error: \(error.localizedDescription)]", passed: false)
            return false
        }
    }

    func hasCompleteASCCredentials(config: ResolvedConfig) -> Bool {
        config.ascKeyID != nil && config.ascIssuerID != nil && config.ascPrivateKeyData != nil
    }

    func printASCCredentialsGuidance(formatter: HumanFormatter) {
        formatter.printWarning(
            "App Store Connect credentials are only required for ASC-backed actions like upload, testflight, metadata, and provision.")
        formatter.print("  If you only use build, test, archive, or export locally, you can ignore this check.")
        formatter.print("  Required values: ASC_KEY_ID + ASC_ISSUER_ID + exactly one of ASC_PRIVATE_KEY or ASC_PRIVATE_KEY_PATH")
        formatter.print("  Find them in App Store Connect > Users and Access > Integrations > App Store Connect API")
        formatter.print("  ASC_KEY_ID: the API key's Key ID")
        formatter.print("  ASC_ISSUER_ID: the page-level Issuer ID (not inside the .p8 file)")
        formatter.print("  ASC_PRIVATE_KEY / ASC_PRIVATE_KEY_PATH: the downloaded .p8 contents or file path")
    }

    /// Returns the universal and platform-specific tool presence checks.
    ///
    /// `git` is always checked. iOS adds the full Xcode toolchain (`xcode-select`,
    /// `xcodebuild`, `security`, `xcrun simctl`). Android adds `java` (required by
    /// Gradle). Build-system extras (Flutter, Node, KMP) are handled separately by
    /// ``buildSystemToolCheckCommands(shell:config:)``.
    static func toolCheckCommands(shell: ShellContext, platform: Platform) -> [ToolCheck] {
        var checks: [ToolCheck] = [
            // git is universal
            ToolCheck(name: "git on PATH", command: GitCLI(context: shell).version().command())
        ]

        switch platform {
        case .ios:
            checks += [
                ToolCheck(name: "Xcode installed", command: XcodeSelect(context: shell).printPath().command()),
                ToolCheck(
                    name: "xcodebuild available",
                    command: Xcrun(context: shell).tool("xcodebuild", arguments: ["-version"]).command()),
                ToolCheck(name: "security CLI available", command: SecurityCLI(context: shell).help().command()),
                ToolCheck(name: "xcrun simctl available", command: Simctl(context: shell).list(json: true).command()),
            ]
        case .android:
            checks += [
                ToolCheck(name: "java on PATH (for Gradle)", command: JavaCLI(context: shell).version().command())
            ]
        }

        return checks
    }

    /// Returns toolchain checks gated on the resolved build system for each platform.
    /// Empty when both platforms resolve to `AppFramework.native`.
    static func buildSystemToolCheckCommands(
        shell: ShellContext,
        config: ResolvedConfig
    ) -> [ToolCheck] {
        let active: Set<AppFramework> = Set(
            [(config.platform == .ios ? config.iosBuildSystem : config.androidBuildSystem)].filter { $0 != .native }
        )
        var checks: [ToolCheck] = []
        if config.platform == .android, config.androidCLI.enabled == true {
            let androidCLI = AndroidCLI(
                context: shell,
                executablePath: config.androidCLI.executablePath ?? "android"
            )
            .sdk(config.androidCLI.sdkPath)
            checks.append(ToolCheck(name: "AndroidCLI 1.0+ available", command: androidCLI.version().command()))
            checks.append(ToolCheck(name: "AndroidCLI skills catalog available", command: androidCLI.skillsList(long: true).command()))
        }
        for system in active.sorted(by: { $0.rawValue < $1.rawValue }) {
            switch system {
            case .native:
                continue
            case .flutter:
                checks.append(ToolCheck(name: "flutter on PATH", command: Flutter(context: shell).version().command()))
            case .reactNative:
                checks.append(ToolCheck(name: "node on PATH", command: NodeCLI(context: shell).version().command()))
                checks.append(
                    ToolCheck(name: "npx on PATH (for react-native)", command: NpxCLI(context: shell).version().command()))
            case .kmp:
                checks.append(ToolCheck(name: "java on PATH (for Gradle/Kotlin)", command: JavaCLI(context: shell).version().command()))
                checks.append(
                    ToolCheck(
                        name: "gradlew present in project root",
                        executableFile: config.gradlewPath ?? "\(config.gradleProjectDir)/gradlew"
                    )
                )
            }
        }
        return checks
    }

    static func ascDiagnosticsMode(for config: ResolvedConfig) -> ASCDiagnosticsMode {
        var pending = config.workflows.values.flatMap { $0.steps.map(\.action) }
        var actions: [String] = []
        var visited: Set<String> = []
        while let action = pending.popLast() {
            if let custom = config.customActions[action] {
                if visited.insert(action).inserted { pending += custom.steps.map(\.action) }
            } else {
                actions.append(action.lowercased())
            }
        }

        guard !actions.isEmpty else {
            return .unknown
        }

        return actions.contains(where: { ascBackedActions.contains($0) })
            ? .required
            : .optionalForLocalOnlyWorkflows
    }
}
