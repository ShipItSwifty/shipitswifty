import Foundation

public struct WorkflowPlan: Sendable {
    public let workflow: Workflow
    private let registry: ActionRegistry

    public init(named workflow: String, config: ResolvedConfig, descriptors: [ActionDescriptor] = builtInActionDescriptors()) async throws {
        guard let workflowConfig = config.workflows[workflow] else {
            throw ShipItError.invalidConfiguration(
                reason:
                    "Workflow '\(workflow)' not found in Shipfile. Available workflows: \(config.workflows.keys.sorted().joined(separator: ", "))"
            )
        }

        guard !workflowConfig.steps.isEmpty else {
            throw ShipItError.invalidConfiguration(reason: "The selected workflow has no steps.")
        }
        let issues = ShipfileValidator().validationIssues(for: config, actionDescriptors: descriptors, workflow: workflow)
        if let issue = issues.first(where: { $0.severity == .error }) {
            throw ShipItError.invalidConfiguration(reason: "\(issue.path): \(issue.message)")
        }
        let registry = ActionRegistry()
        for descriptor in descriptors { try await registry.register(descriptor) }
        try await registry.registerCustomActions(config.customActions)

        let steps = workflowConfig.steps.map {
            WorkflowStep(action: $0.action, id: $0.id, options: $0.options, when: $0.when, artifacts: $0.artifacts)
        }
        let plan = Workflow(
            workflow,
            steps: steps,
            continueOnFailure: workflowConfig.continueOnFailure ?? false,
            buildVariant: workflowConfig.buildVariant,
            flavor: workflowConfig.flavor,
            app: workflowConfig.app,
            build: workflowConfig.build,
            archive: workflowConfig.archive,
            export: workflowConfig.export,
            codeSigning: workflowConfig.codeSigning
        )

        self.workflow = plan
        self.registry = registry
    }

    public func run(
        context: ActionContext, revision: String? = nil, resuming previous: WorkflowRun? = nil,
        onEvent: (@Sendable (WorkflowEvent) -> Void)? = nil
    ) async throws -> WorkflowResult {
        let offset = try previous?.resumeIndex(plan: self, config: context.config, revision: revision) ?? 0
        let prefix = workflow.steps.prefix(offset).map { ActionResultEnvelope(action: $0.action, status: "reused", payload: nil) }
        var record = WorkflowRun(
            id: UUID().uuidString, workflow: workflow.name, revision: revision, started: WorkflowRun.timestamp(),
            fingerprint: try WorkflowRun.fingerprint(config: context.config, name: workflow.name), steps: prefix, status: "running",
            resumedFrom: previous?.id)
        record.processID = ProcessInfo.processInfo.processIdentifier
        return try await workflow.execute(context: context, registry: registry, history: record, onEvent: onEvent)
    }
}
