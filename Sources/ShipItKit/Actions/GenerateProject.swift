#if os(macOS)
import Foundation
import GradleKit
import Logging
import MobileBuild
import SwiftyShell
import XcodeGenKit

/// Generates an Xcode project from a project spec file (e.g. XcodeGen's `project.yml`).
///
/// This action supports spec-driven iOS project workflows where the `.xcodeproj` is a
/// generated artifact rather than a checked-in source of truth. When configured in
/// `Shipfile.yml`, it runs before any action that requires an Xcode container.
///
/// ## Usage
/// ```swift
/// let result = try await GenerateProjectAction().run(
///     with: .init(),
///     context: context
/// )
/// print("Generated project: \(result.outputProject)")
/// ```
public struct GenerateProjectAction: Action {
    public static let name = "generate_project"
    public static let description = "Generate Xcode project from a spec file (e.g. XcodeGen project.yml)"

    private let logger = Logger.forType(subsystem: "ShipItSwifty", GenerateProjectAction.self)

    /// Creates a `GenerateProjectAction`.
    public init() {}

    /// Configuration for the generate project action.
    public struct Options: Codable, Sendable {
        /// Override the generation command (e.g. `xcodegen generate --spec alt.yml`).
        public var command: String?

        /// Path to the project spec file. Falls back to config `project_generation.spec_path`.
        public var specPath: String?

        /// Path to the expected output project. Falls back to config.
        public var outputProject: String?

        /// Force regeneration even if the output project already exists.
        public var force: Bool?

        /// Creates `Options` for the generate project action.
        public init(
            command: String? = nil,
            specPath: String? = nil,
            outputProject: String? = nil,
            force: Bool? = nil
        ) {
            self.command = command
            self.specPath = specPath
            self.outputProject = outputProject
            self.force = force
        }
    }

    /// Result of project generation.
    public struct Result: Codable, Sendable {
        /// The path to the generated project.
        public let outputProject: String

        /// Whether the project was generated in this run (vs. already existed).
        public let generated: Bool

        /// The command that was executed, if any.
        public let commandExecuted: String?

        /// Creates a `Result`.
        public init(outputProject: String, generated: Bool, commandExecuted: String?) {
            self.outputProject = outputProject
            self.generated = generated
            self.commandExecuted = commandExecuted
        }
    }

    public func run(with options: Options, context: ActionContext) async throws -> Result {
        let config = context.config

        // Resolve the generation command
        let command = options.command ?? config.projectGenerationCommand
        guard let command, !command.isEmpty else {
            throw ShipItError.invalidConfiguration(
                reason: """
                    No project generation command configured. \
                    Set project_generation.command in Shipfile.yml (e.g. "xcodegen generate") \
                    or pass it as an option to the generate_project action.
                    """
            )
        }

        // Resolve spec path for validation
        let specPath = options.specPath ?? config.projectGenerationSpecPath
        if let specPath {
            guard FileManager.default.fileExists(atPath: specPath) else {
                throw ShipItError.invalidConfiguration(
                    reason: """
                        Project spec file not found at '\(specPath)'. \
                        Ensure the spec_path in project_generation config points to an existing file \
                        (e.g. project.yml for XcodeGen).
                        """
                )
            }
        }

        // Resolve output project path
        let outputProject = options.outputProject ?? config.projectGenerationOutputProject

        // Check if generation is needed. A spec edited after the last generation makes the project stale.
        let force = options.force ?? false
        if !force, let outputProject, FileManager.default.fileExists(atPath: outputProject),
            !Self.isStale(project: outputProject, spec: specPath)
        {
            logger.info("Output project '\(outputProject)' already exists, skipping generation")
            return Result(outputProject: outputProject, generated: false, commandExecuted: nil)
        }

        // Execute the generation command
        // The default XcodeGen command takes the configured spec. A custom command runs exactly as written.
        let xcodeGen =
            command.trimmingCharacters(in: .whitespaces) == "xcodegen generate"
            ? Self.xcodeGen(spec: specPath, outputProject: outputProject, context: context) : nil
        let executed = xcodeGen?.command().description ?? command
        logger.info("Generating project with command: \(executed)")

        let output: ShellOutput
        do {
            if let xcodeGen {
                output = try await xcodeGen.run()
            } else {
                output = try await Bash(context: context.shell).script(command).run()
            }
        } catch let ShellError.exitFailure(cmd, shellOutput) {
            let combinedLog = [shellOutput.stdout, shellOutput.stderr]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            logger.error("Project generation failed: \(combinedLog)")
            throw ShipItError.buildFailed(
                exitCode: Int(shellOutput.exitCode),
                log: "Project generation command '\(cmd)' failed:\n\(combinedLog)"
            )
        }

        context.logShellOutput(output, label: "generate_project")

        // Verify the output was created
        if let outputProject {
            guard FileManager.default.fileExists(atPath: outputProject) else {
                throw ShipItError.invalidConfiguration(
                    reason: """
                        Project generation command succeeded but the expected output \
                        '\(outputProject)' was not found. Check that the command produces \
                        output at the configured output_project path.
                        """
                )
            }
            logger.info("Project generated successfully at '\(outputProject)'")
            return Result(outputProject: outputProject, generated: true, commandExecuted: executed)
        }

        // No output project configured — trust the command succeeded
        logger.info("Project generation command completed successfully")
        return Result(
            outputProject: output.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            generated: true,
            commandExecuted: executed
        )
    }

    /// `xcodegen generate` for the configured spec. XcodeGen writes next to the spec unless told otherwise.
    private static func xcodeGen(spec: String?, outputProject: String?, context: ActionContext) -> XcodeGen {
        var directory: String?
        if let spec, let outputProject {
            let output = URL(fileURLWithPath: outputProject).deletingLastPathComponent().standardizedFileURL.path
            let specDirectory = URL(fileURLWithPath: spec).deletingLastPathComponent().standardizedFileURL.path
            directory = output == specDirectory ? nil : output
        }
        return XcodeGen(context: context.shell).spec(spec).generate(project: directory)
    }

    /// Whether the spec file changed after the project was generated.
    private static func isStale(project: String, spec: String?) -> Bool {
        func modified(_ path: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        guard let spec, let specDate = modified(spec),
            let projectDate = modified(project + "/project.pbxproj") ?? modified(project)
        else { return false }
        return specDate > projectDate
    }
}

// MARK: - Project Generation Helper

extension ActionContext {
    /// Actions that require an Xcode container (`.xcodeproj` / `.xcworkspace`) call this
    /// method to ensure the project exists. If project generation is configured and the
    /// output project is missing, this runs the generation command automatically.
    ///
    /// - Throws: `ShipItError` when generation fails or is needed but not configured.
    public func ensureProjectGenerated() async throws {
        let config = self.config
        guard config.projectGenerationTool != nil || config.projectGenerationCommand != nil else {
            // No project generation configured — nothing to do
            return
        }

        guard config.projectGenerationAutoGenerate else {
            // Auto-generation disabled
            return
        }

        // Check if the output project already exists
        if let outputProject = config.projectGenerationOutputProject,
            FileManager.default.fileExists(atPath: outputProject)
        {
            return
        }

        // Need to generate — run the action
        let action = GenerateProjectAction()
        _ = try await action.run(
            with: .init(force: false),
            context: self
        )
    }

    /// Regenerates the Xcode project after ShipIt changed its spec, so the next build uses the new values.
    ///
    /// Does nothing when project generation is not configured or `auto_generate` is off. In that case run
    /// `generate_project` after the version step; it regenerates because the spec is newer than the project.
    func regenerateProjectAfterSpecChange() async throws {
        guard config.projectGenerationCommand != nil else { return }
        guard config.projectGenerationAutoGenerate else {
            logger.warning("The project spec changed and auto_generate is off. Run generate_project before building.")
            return
        }
        _ = try await GenerateProjectAction().run(with: .init(force: true), context: self)
    }

    /// Links the KMP shared framework when targeting iOS with `AppFramework.kmp`.
    ///
    /// - Parameters:
    ///   - buildConfiguration: Effective build configuration for the following `xcodebuild` step.
    ///   - target: KMP iOS target, such as `IosSimulatorArm64` or `IosArm64`.
    ///   - module: Gradle module containing the shared KMP framework tasks.
    public func linkKMPFramework(
        buildConfiguration: String,
        target: String,
        module: String? = nil
    ) async throws {
        guard platform == .ios, config.iosBuildSystem == .kmp else { return }

        let linkTask = GradleTask.linkFramework(
            configuration: buildConfiguration,
            target: target
        ).qualified(module: module ?? config.kmpSharedModule)

        // The Shipfile's `-P` properties are Android's; the iOS framework link does not take them.
        var project = gradleProject()
        project.properties = [:]
        _ = try await mappingBuildFailures(
            { exitCode, log in .buildFailed(exitCode: exitCode, log: log) },
            { try await gradleBuilder(output: .init()).run([linkTask], in: project) })
    }
}
#endif
