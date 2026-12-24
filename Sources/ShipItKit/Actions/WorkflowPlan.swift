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
            WorkflowStep(action: $0.action, options: $0.options, when: $0.when, artifacts: $0.artifacts)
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

    public func run(context: ActionContext) async throws -> WorkflowResult {
        try await workflow.run(context: context, registry: registry)
    }
}
