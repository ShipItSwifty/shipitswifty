import ArgumentParser
import Foundation
import GitCLIKit
import MobileCore
import ShipItKit
import SwiftyShell

/// Execute a named workflow from Shipfile.yml.
///
/// ## Usage
/// ```
/// shipit run beta
/// shipit run release --ci --output json
/// ```
struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Execute a named workflow from Shipfile.yml"
    )

    @OptionGroup var global: GlobalOptions

    @Argument(help: "Name of the workflow to run")
    var workflow: String

    @Flag(name: .long, help: "Stream NDJSON events during execution (also --output ndjson)")
    var events = false

    var operation = "run"
    var resumeID: String?

    func run() async throws {
        do {
            guard !(events && global.dryRun) else {
                throw ShipItError.invalidConfiguration(reason: "Use JSON output for previews.")
            }
            let path = configuredShipfilePath(from: global)
            loadDotEnvIfPresent(directory: (path as NSString).deletingLastPathComponent)
            let config = try await ShipfileValidator().validatedConfiguration(
                shipfilePath: path, cliOptions: CLIOptions(ci: global.ci, dryRun: global.dryRun, platform: global.platform))
            try await execute(config: config)
        } catch let error as ShipItError {
            if events {
                Self.stream(
                    Self.errorEvent(
                        code: error.diagnosticCode, exitCode: error.exitCode, retryPolicy: error.retryPolicy,
                        message: ArgumentRedactor().sanitize(error.errorDescription ?? "")))
            } else {
                outputError(action: operation, error: error, format: global.output, colorMode: global.effectiveColorMode)
            }
            throw ExitCode(error.exitCode)
        } catch let exit as ExitCode {
            throw exit
        } catch {
            if events {
                Self.stream(
                    Self.errorEvent(
                        code: diagnosticCode(forUnexpected: error), exitCode: 1, retryPolicy: "review_before_retry",
                        message: ArgumentRedactor().describe(error)))
            } else {
                outputUnexpectedError(action: operation, error: error, format: global.output, colorMode: global.effectiveColorMode)
            }
            throw ExitCode(1)
        }
    }

    private static func errorEvent(code: String, exitCode: Int32, retryPolicy: String, message: String) -> JSONValue {
        .object([
            "event": .string("error"), "code": .string(code), "exitCode": .int(Int(exitCode)),
            "retryPolicy": .string(retryPolicy), "message": .string(message),
        ])
    }

    private static func stream<T: Encodable>(_ event: T) {
        guard var line = try? JSONEncoder().encode(event) else { return }
        line.append(10)
        FileHandle.standardOutput.write(line)
    }

    /// The commits of the project and of the directory the workflow runs in, or `nil` unless both are clean. Relative
    /// paths in a workflow resolve against the current directory, which can be another repository.
    private static func cleanRevision(projectRoot: String) async -> String? {
        var heads: [String] = []
        for directory in [projectRoot, FileManager.default.currentDirectoryPath] {
            let git = GitCLI(context: ShellContext(workingDirectory: directory))
            guard let status = try? await git.status(porcelain: true).run(), status.stdout.isEmpty,
                let head = try? await git.revParse("HEAD").run()
            else { return nil }
            heads.append(head.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return heads.joined(separator: "+")
    }

    /// Runs the workflow with configuration that is already resolved, so a caller that has resolved it
    /// (`shipit test` selecting `test_workflow`) does not read the Shipfile a second time.
    func execute(config: ResolvedConfig) async throws {
        let plan = try await WorkflowPlan(named: workflow, config: config)
        let previous = try resumeID.map(WorkflowRun.load)
        let revision = global.dryRun && previous == nil ? nil : await Self.cleanRevision(projectRoot: config.projectRoot)
        let offset = try previous?.resumeIndex(plan: plan, config: config, revision: revision) ?? 0
        let steps = Array(plan.workflow.steps.dropFirst(offset))
        let formatter = makeHumanFormatter(global: global)

        if global.dryRun {
            let w = plan.workflow
            let effective = config.overriding(
                buildVariant: w.buildVariant, flavor: w.flavor, app: w.app, build: w.build, archive: w.archive, export: w.export,
                codeSigning: w.codeSigning)
            switch global.output {
            case .json:
                let reporter = JSONReporter()
                let envelope = ActionResultEnvelope(
                    action: operation,
                    status: "dry_run",
                    payload: .object([
                        "workflow": .string(workflow),
                        "mode": .string("dry_run"),
                        "stepCount": .int(steps.count),
                        "steps": .array(dryRunStepValues(steps, custom: config.customActions, offset: offset)),
                        "sources": .object(effective.sources.mapValues(JSONValue.string)),
                    ])
                )
                print(try reporter.encode(envelope))
            case .human:
                formatter.print("DRY RUN: Would execute workflow '\(workflow)' with \(steps.count) step(s):")
                for (i, step) in steps.enumerated() {
                    let effects = ActionCapabilities(step.action, custom: config.customActions).effects.sorted().joined(separator: ", ")
                    formatter.print("  \(offset + i + 1). \(step.action) [\(effects)]")
                }
            }
            return
        }

        let context = try await buildActionContext(
            config: config, verbose: global.verbose, jsonOutput: events || global.output == .json)
        if events {
            let result = try await plan.run(context: context, revision: revision, resuming: previous, onEvent: { Self.stream($0) })
            if !result.succeeded { throw ExitCode(1) }
            return
        }
        let result = try await plan.run(context: context, revision: revision, resuming: previous)

        switch global.output {
        case .json:
            let reporter = JSONReporter()
            let envelope = ActionResultEnvelope(
                action: operation,
                status: result.succeeded ? "success" : "failure",
                payload: .object([
                    "workflow": .string(workflow),
                    "artifactDirectory": result.artifactDirectory.map(JSONValue.string) ?? .null,
                    "steps": .int(result.stepResults.count),
                    "duration": .double(result.duration),
                    "stepTimings": .array(stepTimingValues(result.stepResults)),
                ])
            )
            print(try reporter.encode(envelope))
        case .human:
            for (i, stepResult) in result.stepResults.enumerated() {
                let stepName = stepResult.action
                if i < offset {
                    formatter.print("  \(stepName): previously completed")
                    continue
                }
                let summary = humanStepSummary(action: stepName, payload: stepResult.payload)
                let timing = stepResult.durationSeconds.map { " (\(formatDurationSeconds($0)))" } ?? ""
                if stepResult.status == "failure" {
                    formatter.printError("  \(stepName): failed\(timing)")
                } else if stepResult.status == "skipped" {
                    formatter.print("  \(stepName): skipped")
                } else if let summary {
                    formatter.printSuccess("  \(stepName): \(summary)\(timing)")
                } else {
                    formatter.printSuccess("  \(stepName)\(timing)")
                }
            }
            if !result.succeeded {
                formatter.printError("Workflow '\(workflow)' failed; evidence: \(result.artifactDirectory ?? "unavailable")")
            } else {
                formatter.printSuccess("Workflow '\(workflow)' completed in \(formatDurationSeconds(result.duration))")
            }
        }
        if !result.succeeded { throw ExitCode(1) }
    }
}

/// Projects per-step timing/status from executed workflow steps for `--output json`,
/// so CI can profile which step dominated the workflow runtime.
func stepTimingValues(_ stepResults: [ActionResultEnvelope]) -> [JSONValue] {
    stepResults.enumerated().map { index, step in
        .object([
            "index": .int(index + 1),
            "action": .string(step.action),
            "status": .string(step.status),
            "durationSeconds": step.durationSeconds.map(JSONValue.double) ?? .null,
        ])
    }
}

func dryRunStepValues(_ steps: [WorkflowStep], custom: [String: CustomActionConfig] = [:], offset: Int = 0) -> [JSONValue] {
    steps.enumerated().map { index, step in
        .object([
            "index": .int(offset + index + 1),
            "action": .string(step.action),
            "id": step.id.map(JSONValue.string) ?? .null,
            "capabilities": ActionCapabilities(step.action, custom: custom).json,
            "options": step.options == nil ? .null : .string("[REDACTED]"),
            "when": step.when.map(JSONValue.string) ?? .null,
        ])
    }
}

// MARK: - Workflow Step Summary Formatting

/// Returns a human-readable summary for a workflow step result, or `nil` for generic steps.
func humanStepSummary(action: String, payload: JSONValue?) -> String? {
    guard let payload, case .object(let dict) = payload else { return nil }

    switch action {
    case "test":
        let namedTestSummaryLimit = 3
        let pass = dict["passCount"]?.intValue ?? 0
        let fail = dict["failCount"]?.intValue ?? 0
        let skip = dict["skipCount"]?.intValue ?? 0
        let passedTests = dict["passedTests"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let failedTests = dict["failedTests"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if pass == 0 && fail == 0 && skip == 0 { return nil }
        func testCountLabel(_ count: Int, suffix: String) -> String {
            "\(count) \(count == 1 ? "test" : "tests") \(suffix)"
        }

        func namedTestsLabel(_ prefix: String, tests: [String]) -> String {
            let visibleTests = Array(tests.prefix(namedTestSummaryLimit))
            var summary = "\(prefix): \(visibleTests.joined(separator: ", "))"
            let remainingCount = tests.count - visibleTests.count
            if remainingCount > 0 {
                summary += ", +\(remainingCount) more"
            }
            return summary
        }

        var parts: [String] = []
        if !passedTests.isEmpty {
            parts.append(namedTestsLabel("passed", tests: passedTests))
        } else {
            parts.append(testCountLabel(pass, suffix: "passed"))
        }

        if !failedTests.isEmpty {
            parts.append(namedTestsLabel("failed", tests: failedTests))
        } else if fail > 0 {
            parts.append(testCountLabel(fail, suffix: "failed"))
        }

        if skip > 0 { parts.append(testCountLabel(skip, suffix: "skipped")) }
        return parts.joined(separator: ", ")

    case "version":
        if let version = dict["version"]?.stringValue {
            if let buildNumber = dict["buildNumber"]?.stringValue, !buildNumber.isEmpty {
                return "\(version) (\(buildNumber))"
            }
            return version
        }
        return nil

    case "archive":
        if let path = dict["artifactPath"]?.stringValue {
            let filename = URL(fileURLWithPath: path).lastPathComponent
            return filename
        }
        return nil

    case "test-results":
        let parsedRun = dict["parsedRun"]?.objectValue
        let summary = parsedRun?["summary"]?.objectValue
        let passed = summary?["passed"]?.intValue ?? 0
        let failed = summary?["failed"]?.intValue ?? 0
        let skipped = summary?["skipped"]?.intValue ?? 0
        return "\(passed) passed, \(failed) failed, \(skipped) skipped"

    default:
        return nil
    }
}
