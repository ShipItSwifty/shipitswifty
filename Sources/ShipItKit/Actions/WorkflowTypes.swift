import Foundation
import Logging
import MobileCore

/// A single step within a workflow, referencing a registered action by name.
///
/// Steps are defined in `Shipfile.yml` under `workflows:` and decoded into
/// `[WorkflowStep]` sequences for execution by `Workflow.run(context:registry:)`.
public struct WorkflowStep: Codable, Sendable {
    /// The registered action name to execute (e.g. `"build"`, `"testflight"`).
    public let artifacts: [ArtifactDeclaration]?
    public let id: String?
    public let action: String

    /// Options to forward to the action, decoded from YAML or JSON.
    public let options: JSONValue?

    /// Optional condition controlling whether the step runs.
    ///
    /// Reserved workflow tokens (e.g. `{{version_changed}}`) are substituted first, then
    /// the result is evaluated for truthiness (`true`/`1`/`yes`, case-insensitive). When
    /// non-nil and falsy, the step is skipped (recorded with status `"skipped"`) and the
    /// workflow continues.
    public let when: String?

    /// Creates a `WorkflowStep`.
    ///
    /// - Parameters:
    ///   - action: The registered action name to execute.
    ///   - options: Optional JSON options forwarded to the action.
    ///   - when: Optional truthy-token condition; when falsy the step is skipped.
    ///   - artifacts: Evidence to collect after the step, even when it fails.
    public init(action: String, id: String? = nil, options: JSONValue? = nil, when: String? = nil, artifacts: [ArtifactDeclaration]? = nil)
    {
        self.artifacts = artifacts
        self.id = id
        self.action = action
        self.options = options
        self.when = when
    }
}

/// A result builder for constructing workflow step sequences with Swift DSL syntax.
///
/// Supports conditionals, loops, and optional steps, enabling ergonomic
/// programmatic workflow construction alongside YAML-defined workflows.
///
/// ## Usage
/// ```swift
/// let workflow = Workflow("beta") {
///     WorkflowStep(action: "version", options: .object(["bump": .string("build")]))
///     WorkflowStep(action: "archive")
///     if uploadToTestFlight {
///         WorkflowStep(action: "testflight")
///     }
/// }
/// ```
@resultBuilder
public enum WorkflowBuilder {
    /// Builds a step sequence from varargs.
    public static func buildBlock(_ components: [WorkflowStep]...) -> [WorkflowStep] { components.flatMap { $0 } }

    /// Builds from an array of step arrays (e.g. from `for` loops).
    public static func buildArray(_ components: [[WorkflowStep]]) -> [WorkflowStep] { components.flatMap { $0 } }

    /// Handles `if` without `else` (returns empty if nil).
    public static func buildOptional(_ component: [WorkflowStep]?) -> [WorkflowStep] { component ?? [] }

    /// Handles the first branch of an `if/else`.
    public static func buildEither(first component: [WorkflowStep]) -> [WorkflowStep] { component }

    /// Handles the second branch of an `if/else`.
    public static func buildEither(second component: [WorkflowStep]) -> [WorkflowStep] { component }

    /// Wraps a single step in an array (to allow returning `WorkflowStep` directly).
    public static func buildExpression(_ step: WorkflowStep) -> [WorkflowStep] { [step] }
}

/// A named sequence of actions forming a release workflow.
///
/// Workflows are defined in `Shipfile.yml` or programmatically using the `@WorkflowBuilder` DSL.
///
/// ## Usage
/// ```swift
/// let beta = Workflow("beta") {
///     WorkflowStep(action: "version", options: .object(["bump": .string("build")]))
///     WorkflowStep(action: "archive")
///     WorkflowStep(action: "export")
///     WorkflowStep(action: "testflight")
/// }
/// let result = try await beta.run(context: context, registry: registry)
/// ```
public struct Workflow: Sendable {
    /// The unique workflow name, referenced by `shipit run <workflow>`.
    public let continueOnFailure: Bool
    public let name: String

    /// The ordered sequence of steps in this workflow.
    public let steps: [WorkflowStep]

    /// Optional build variant override for all steps in this workflow.
    /// When set, overrides `config.androidBuildVariant` in the `ActionContext` passed to each step.
    public let buildVariant: String?

    /// Optional product flavor override for all steps in this workflow.
    /// When set, overrides `config.androidGradleProperties["flavor"]` in the `ActionContext`.
    public let flavor: String?

    /// Optional app identity override (scheme, bundle ID, team) for all steps in this workflow.
    public let app: AppConfig?

    /// Optional build setting override for all steps in this workflow.
    public let build: BuildConfig?

    /// Optional archive override for all steps in this workflow.
    public let archive: ArchiveConfig?

    /// Optional export override for all steps in this workflow.
    public let export: ExportConfig?

    /// Optional code-signing override for all steps in this workflow.
    public let codeSigning: CodeSigningConfig?

    private let logger = Logger.forType(subsystem: "ShipItSwifty", Workflow.self)

    /// Whether this workflow declares any override at all.
    private var hasOverrides: Bool {
        buildVariant != nil || flavor != nil || app != nil || build != nil || archive != nil
            || export != nil || codeSigning != nil
    }

    /// A log-safe, one-line summary of the overrides this workflow applies.
    ///
    /// Lists only identity and path settings — never credential material such as the
    /// `.p12` password, which `CodeSigningConfig` can also carry.
    private var overrideSummary: String {
        var parts: [String] = []
        if let buildVariant { parts.append("build_variant=\(buildVariant)") }
        if let flavor { parts.append("flavor=\(flavor)") }
        if let scheme = app?.scheme { parts.append("app.scheme=\(scheme)") }
        if let bundleId = app?.bundleId { parts.append("app.bundle_id=\(bundleId)") }
        if let configuration = build?.configuration {
            parts.append("build.configuration=\(configuration)")
        }
        if let method = archive?.exportMethod { parts.append("archive.export_method=\(method)") }
        if let path = archive?.outputPath { parts.append("archive.output_path=\(path)") }
        if let path = export?.archivePath { parts.append("export.archive_path=\(path)") }
        if let directory = export?.outputDirectory {
            parts.append("export.output_directory=\(directory)")
        }
        if let type = codeSigning?.type { parts.append("code_signing.type=\(type)") }
        return parts.isEmpty ? "(none)" : parts.joined(separator: ", ")
    }

    /// Initialize from an explicit array (used by the YAML config decoder).
    ///
    /// - Parameters:
    ///   - name: The workflow identifier.
    ///   - steps: Array of steps to execute in order.
    ///   - continueOnFailure: When `true`, later steps still run after a step fails, and the workflow still fails.
    ///   - buildVariant: Optional build variant override for all steps.
    ///   - flavor: Optional product flavor override for all steps.
    ///   - app: Optional app identity override for all steps.
    ///   - build: Optional build setting override for all steps.
    ///   - archive: Optional archive override for all steps.
    ///   - export: Optional export override for all steps.
    ///   - codeSigning: Optional code-signing override for all steps.
    public init(
        _ name: String,
        steps: [WorkflowStep],
        continueOnFailure: Bool = false,
        buildVariant: String? = nil,
        flavor: String? = nil,
        app: AppConfig? = nil,
        build: BuildConfig? = nil,
        archive: ArchiveConfig? = nil,
        export: ExportConfig? = nil,
        codeSigning: CodeSigningConfig? = nil
    ) {
        self.continueOnFailure = continueOnFailure
        self.name = name
        self.steps = steps
        self.buildVariant = buildVariant
        self.flavor = flavor
        self.app = app
        self.build = build
        self.archive = archive
        self.export = export
        self.codeSigning = codeSigning
    }

    /// Initialize using the `@WorkflowBuilder` result-builder DSL.
    ///
    /// - Parameters:
    ///   - name: The workflow identifier.
    ///   - buildVariant: Optional build variant override for all steps.
    ///   - flavor: Optional product flavor override for all steps.
    ///   - app: Optional app identity override for all steps.
    ///   - build: Optional build setting override for all steps.
    ///   - archive: Optional archive override for all steps.
    ///   - export: Optional export override for all steps.
    ///   - codeSigning: Optional code-signing override for all steps.
    ///   - continueOnFailure: When `true`, later steps still run after a step fails, and the workflow still fails.
    ///   - builder: A result builder closure producing workflow steps.
    public init(
        _ name: String,
        continueOnFailure: Bool = false,
        buildVariant: String? = nil,
        flavor: String? = nil,
        app: AppConfig? = nil,
        build: BuildConfig? = nil,
        archive: ArchiveConfig? = nil,
        export: ExportConfig? = nil,
        codeSigning: CodeSigningConfig? = nil,
        @WorkflowBuilder _ builder: () -> [WorkflowStep]
    ) {
        self.continueOnFailure = continueOnFailure
        self.name = name
        self.steps = builder()
        self.buildVariant = buildVariant
        self.flavor = flavor
        self.app = app
        self.build = build
        self.archive = archive
        self.export = export
        self.codeSigning = codeSigning
    }

    /// Run all steps in this workflow sequentially.
    ///
    /// When the context has project generation configured and the output project
    /// does not exist, this method auto-generates the Xcode project before
    /// executing the first step that requires an Xcode container.
    ///
    /// - Parameters:
    ///   - context: Shared execution context passed to each action.
    ///   - registry: The action registry used to look up descriptors by name.
    /// - Returns: A `WorkflowResult` summarizing the outcomes of all steps.
    /// - Throws: The first error unless collect-all is enabled; cancellation always stops execution.
    public func run(
        context: ActionContext,
        registry: ActionRegistry,
        onEvent: (@Sendable (WorkflowEvent) -> Void)? = nil
    ) async throws -> WorkflowResult {
        try await execute(context: context, registry: registry, history: nil, onEvent: onEvent)
    }

    func execute(
        context: ActionContext, registry: ActionRegistry, history: WorkflowRun?, onEvent: (@Sendable (WorkflowEvent) -> Void)?
    ) async throws -> WorkflowResult {
        logger.info("Starting workflow '\(name)' with \(steps.count) step(s)")
        var record = history
        var stepResults: [ActionResultEnvelope] = history?.steps ?? []
        let startTime = Date()

        // Apply workflow-level overrides to the context config. This derives a new config
        // rather than mutating the shared one, so a staging workflow's scheme, configuration, and
        // export method cannot bleed into the production workflow running from the same Shipfile.
        var effectiveContext: ActionContext
        if hasOverrides {
            let overriddenConfig = context.config.overriding(
                buildVariant: buildVariant,
                flavor: flavor,
                app: app,
                build: build,
                archive: archive,
                export: export,
                codeSigning: codeSigning
            )
            effectiveContext = context.withConfig(overriddenConfig)
            logger.info("Workflow '\(name)' overrides: \(overrideSummary)")
        } else {
            effectiveContext = context
        }

        let runID = history?.id ?? UUID().uuidString
        func emit(_ event: String, index: Int? = nil, status: String? = nil, payload: JSONValue? = nil, message: String? = nil) {
            let redactor = ArgumentRedactor(config: effectiveContext.config)
            onEvent?(
                .init(
                    runID: runID, event: event, workflow: name, index: index.map { $0 + 1 },
                    action: index.map { steps[$0].action }, status: status,
                    result: payload.map(redactor.sanitize), message: message.map(redactor.sanitize)))
        }
        emit("workflow_started")
        var outcome = "failure"
        defer {
            let status = Task.isCancelled ? "cancelled" : outcome
            record?.status = status
            try? record?.save()
            emit("workflow_finished", status: status)
        }
        try? WorkflowRun.prepareRoot()
        try record?.save()
        let artifactRoot = "build/workflow-artifacts/" + runID
        effectiveContext.evidenceRoot = artifactRoot
        // Auto-generate project before running any Xcode-dependent steps
        #if os(macOS)
        if Self.requiresXcodeContainer(steps: steps, customActions: effectiveContext.config.customActions) {
            try await effectiveContext.ensureProjectGenerated()
        }
        #endif

        // Reserved-token resolver (`{{version}}`, `{{build_number}}`, `{{version_changed}}`).
        // Seed best-effort from the current versioning source so tokens resolve even when
        // referenced before a `version` step runs; updated after each step.
        var tokens = await Self.seededTokenResolver(steps: steps, context: effectiveContext)
        tokens.setRunID(runID)
        try Self.checkVersionTokens(steps: steps, tokens: tokens, customActions: effectiveContext.config.customActions)

        var outputs = StepOutputs()
        var ledger = WorkflowArtifactLedger()
        let workingDirectory = CrossPlatformArtifactPaths.shellDirectory(effectiveContext)
        let customActions = effectiveContext.config.customActions

        for (index, step) in steps.enumerated().dropFirst(stepResults.count) {
            try Task.checkCancellation()
            emit("step_started", index: index)
            let previousCount = stepResults.count
            var failure: String?
            defer {
                let status = Task.isCancelled ? "cancelled" : stepResults.count > previousCount ? stepResults[index].status : "failure"
                record?.steps.append(
                    ActionResultEnvelope(
                        action: step.action, status: status, payload: nil,
                        durationSeconds: stepResults.count > previousCount ? stepResults[index].durationSeconds : nil))
                try? record?.save()
                let finished = stepResults.count > previousCount ? stepResults[index].payload : nil
                emit("step_finished", index: index, status: status, payload: finished, message: failure)
            }
            logger.info("Workflow '\(name)' step \(index + 1)/\(steps.count): \(step.action)")
            let stepLabel = "\(index + 1)"
            ledger.currentStep = stepLabel
            effectiveContext.artifactLedger = ledger

            // Evaluate an optional `when:` condition after token substitution.
            if let condition = step.when {
                let resolved = tokens.substitute(in: condition)
                guard WorkflowTokenResolver.validCondition(resolved, allowPending: false) else {
                    throw ShipItError.invalidConfiguration(reason: "Invalid or unresolved condition at step \(stepLabel).")
                }
                if !WorkflowTokenResolver.isTruthy(resolved) {
                    logger.info(
                        "Workflow '\(name)' step '\(step.action)' skipped (when: '\(condition)' → '\(resolved)')")
                    stepResults.append(
                        ActionResultEnvelope(action: step.action, status: "skipped", payload: nil))
                    ledger.recordIncomplete(
                        action: step.action, step: stepLabel, reason: .skipped, customActions: customActions)
                    continue
                }
            }

            guard let descriptor = await registry.descriptor(named: step.action) else {
                throw ShipItError.invalidConfiguration(
                    reason: "Workflow '\(name)': unknown action '\(step.action)'"
                )
            }

            let declarations = (step.artifacts ?? []).map {
                ArtifactDeclaration(name: $0.name, paths: $0.paths.map { tokens.substitute(in: $0) }, retentionDays: $0.retentionDays)
            }
            let result: ActionResultEnvelope
            do {
                let withTokens = step.options.map(tokens.substitute)
                try tokens.requireResolved(withTokens, step: stepLabel)
                let substitutedOptions = try withTokens.map(outputs.resolve)
                result = try await descriptor.runJSON(substitutedOptions, effectiveContext)
            } catch {
                failure = ArgumentRedactor(config: effectiveContext.config).describe(error)
                try? collectWorkflowArtifacts(
                    step: "step-\(index + 1)", action: step.action, declarations: declarations,
                    payload: nil, status: "failure", root: artifactRoot)
                try? writeJSON(
                    WorkflowResult(
                        workflowName: name,
                        stepResults: stepResults.map(\.summary) + [
                            ActionResultEnvelope(
                                action: step.action, status: "failure",
                                payload: .object(["error": .string((error as? ShipItError)?.diagnosticCode ?? "ACTION_FAILED")]))
                        ], duration: Date().timeIntervalSince(startTime), artifactDirectory: artifactRoot),
                    to: URL(fileURLWithPath: artifactRoot).appendingPathComponent("workflow.json"))
                if error is CancellationError || Task.isCancelled { throw error }
                guard continueOnFailure else { throw error }
                if Self.changesVersion(step.action, customActions: customActions) { tokens.invalidateVersion() }
                ledger.recordIncomplete(
                    action: step.action, step: stepLabel, reason: .failed, customActions: customActions)
                stepResults.append(
                    ActionResultEnvelope(
                        action: step.action, status: "failure",
                        payload: .object([
                            "error": .string(ArgumentRedactor(config: effectiveContext.config).describe(error))
                        ])))
                continue
            }
            do {
                try collectWorkflowArtifacts(
                    step: "step-\(index + 1)", action: step.action, declarations: declarations,
                    payload: result.payload, status: result.status, root: artifactRoot)
            } catch { logger.warning("Artifact collection failed: \(error)") }
            stepResults.append(result)
            outputs.record(step.id, result: result)
            tokens.update(from: result)
            ledger.record(result, step: stepLabel, workingDirectory: workingDirectory)
            if let stepDuration = result.durationSeconds {
                logger.info(
                    "Workflow '\(name)' step '\(step.action)' succeeded in \(formatDurationSeconds(stepDuration))")
            } else {
                logger.info("Workflow '\(name)' step '\(step.action)' succeeded")
            }
        }

        let duration = Date().timeIntervalSince(startTime)
        logger.info("Workflow '\(name)' completed in \(formatDurationSeconds(duration))")
        let result = WorkflowResult(workflowName: name, stepResults: stepResults, duration: duration, artifactDirectory: artifactRoot)
        try writeJSON(
            WorkflowResult(
                workflowName: name, stepResults: stepResults.map(\.summary), duration: duration, artifactDirectory: artifactRoot),
            to: URL(fileURLWithPath: artifactRoot).appendingPathComponent("workflow.json"))
        outcome = result.succeeded ? "success" : "failure"
        return result
    }

    /// Builds a token resolver seeded best-effort from the current versioning source.
    ///
    /// Seeding lets `{{version}}` / `{{build_number}}` resolve even when referenced before
    /// a `version` step runs. `{{version_changed}}` seeds to `false` (nothing has changed
    /// yet). Reading is skipped entirely when no step references a token. After a read
    /// failure the tokens stay unresolved until a `version` step supplies them.
    private static func seededTokenResolver(
        steps: [WorkflowStep],
        context: ActionContext
    ) async -> WorkflowTokenResolver {
        guard stepsReferenceTokens(steps) else { return WorkflowTokenResolver() }
        do {
            let current = try await VersionBumper(context: context).readCurrent()
            return WorkflowTokenResolver(values: [
                "version": current.version,
                "build_number": current.buildNumber,
                "version_changed": "false",
            ])
        } catch {
            Logger.forType(subsystem: "ShipItSwifty", Workflow.self).warning(
                "Could not read the current version for workflow tokens: \(error.localizedDescription)")
            return WorkflowTokenResolver()
        }
    }

    /// Fails before anything runs when a step needs a version token that no earlier step can provide. Finding out at
    /// the tag step would be after the upload.
    private static func checkVersionTokens(
        steps: [WorkflowStep], tokens: WorkflowTokenResolver, customActions: [String: CustomActionConfig]
    ) throws {
        for (index, step) in steps.enumerated() {
            if changesVersion(step.action, customActions: customActions) { return }
            guard step.when == nil, let options = step.options, jsonContainsToken(options) else { continue }
            let versionTokens = tokens.unresolvedReferences(in: options).intersection(["version", "build_number", "version_changed"])
            if !versionTokens.isEmpty { try tokens.requireResolved(options, step: "\(index + 1)") }
        }
    }

    private static func changesVersion(_ action: String, customActions: [String: CustomActionConfig]) -> Bool {
        WorkflowArtifactLedger.isProducer(action: action, customActions: customActions, producers: [VersionAction.name])
    }

    /// Returns `true` when any step's `when` or `options` contains a `{{…}}` reference.
    private static func stepsReferenceTokens(_ steps: [WorkflowStep]) -> Bool {
        for step in steps {
            if let condition = step.when, containsVersionToken(condition) { return true }
            if let options = step.options, jsonContainsToken(options) { return true }
        }
        return false
    }

    private static func containsVersionToken(_ text: String) -> Bool {
        text.range(of: #"\{\{\s*(version|build_number)"#, options: .regularExpression) != nil
    }

    private static func jsonContainsToken(_ value: JSONValue) -> Bool {
        switch value {
        case .string(let s): return containsVersionToken(s)
        case .array(let items): return items.contains(where: jsonContainsToken)
        case .object(let dict): return dict.values.contains(where: jsonContainsToken)
        case .null, .bool, .int, .double: return false
        }
    }

    /// Actions that require an `.xcodeproj` or `.xcworkspace` to be present.
    private static let xcodeContainerActions: Set<String> = [
        "build", "test", "archive", "export", "version", "lint", "snapshot", "coverage",
    ]

    /// Returns `true` when any step in the workflow is an action that needs an Xcode container.
    private static func requiresXcodeContainer(
        steps: [WorkflowStep],
        customActions: [String: CustomActionConfig],
        visited: Set<String> = []
    ) -> Bool {
        for step in steps {
            if xcodeContainerActions.contains(step.action) {
                return true
            }

            guard let customAction = customActions[step.action], !visited.contains(step.action) else {
                continue
            }

            if requiresXcodeContainer(
                steps: customAction.steps.map { WorkflowStep(action: $0.action, options: $0.options) },
                customActions: customActions,
                visited: visited.union([step.action])
            ) {
                return true
            }
        }

        return false
    }
}

/// The result of executing a named workflow.
///
/// Contains the per-step results and overall execution duration.
public struct WorkflowResult: Codable, Sendable {
    /// The name of the workflow that was executed.
    public let artifactDirectory: String?
    public let workflowName: String

    /// Results for each step, in execution order.
    public let stepResults: [ActionResultEnvelope]

    /// Total wall-clock duration in seconds.
    public let duration: TimeInterval

    /// Whether all steps completed successfully or were intentionally skipped.
    public var succeeded: Bool {
        stepResults.allSatisfy { $0.status == "success" || $0.status == "skipped" }
    }

    /// Creates a `WorkflowResult`.
    ///
    /// - Parameters:
    ///   - workflowName: The name of the workflow that was executed.
    ///   - stepResults: Ordered results for each step.
    ///   - duration: Total wall-clock execution time in seconds.
    ///   - artifactDirectory: Where this run's evidence was staged, when it was collected.
    public init(workflowName: String, stepResults: [ActionResultEnvelope], duration: TimeInterval, artifactDirectory: String? = nil) {
        self.artifactDirectory = artifactDirectory
        self.workflowName = workflowName
        self.stepResults = stepResults
        self.duration = duration
    }
}

extension ActionResultEnvelope {
    fileprivate var summary: ActionResultEnvelope {
        .init(action: action, status: status, payload: nil, durationSeconds: durationSeconds)
    }
}
