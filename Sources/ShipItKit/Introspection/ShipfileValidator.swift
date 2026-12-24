import Foundation
import MobileCore
import Yams

public struct ShipfileValidator: Sendable {
    private let environment: [String: String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    public func validate(shipfilePath: String, actionDescriptors: [ActionDescriptor]) async -> ValidationReport {
        let absolutePath = URL(fileURLWithPath: shipfilePath).path

        guard FileManager.default.fileExists(atPath: absolutePath) else {
            return ValidationReport(
                shipfilePath: absolutePath,
                issues: [.init(severity: .error, path: "$", message: "Shipfile not found at \(absolutePath)")]
            )
        }

        let contents: String
        do {
            contents = try String(contentsOfFile: absolutePath, encoding: .utf8)
        } catch {
            return ValidationReport(
                shipfilePath: absolutePath,
                issues: [.init(severity: .error, path: "$", message: "Failed to read Shipfile: \(error.localizedDescription)")]
            )
        }

        return await validate(shipfileContents: contents, shipfilePath: absolutePath, actionDescriptors: actionDescriptors)
    }

    /// Validates Shipfile text. The directory of `shipfilePath` is where the project is looked for, as it is when the
    /// workflows run; a placeholder such as the default stands for the current directory.
    public func validate(
        shipfileContents: String, shipfilePath: String = "<generated>", actionDescriptors: [ActionDescriptor]
    ) async -> ValidationReport {
        var issues: [ValidationIssue] = []
        let normalizedPath = shipfilePath

        let rawJSON: JSONValue
        do {
            rawJSON = try SchemaValidator.jsonValue(fromYAML: shipfileContents, environment: environment)
            issues.append(contentsOf: SchemaValidator.validate(value: rawJSON, against: BuiltInSchemaCatalog.shipfileFields()))
        } catch {
            return ValidationReport(
                shipfilePath: normalizedPath,
                issues: [.init(severity: .error, path: "$", message: "Failed to parse Shipfile: \(error.localizedDescription)")]
            )
        }

        let resolvedConfig = await resolvedConfig(from: shipfileContents, shipfilePath: shipfilePath)
        switch resolvedConfig {
        case .failure(let error):
            issues.append(.init(severity: .error, path: "$", message: "Failed to resolve config: \(error.localizedDescription)"))
            return ValidationReport(shipfilePath: normalizedPath, issues: issues)
        case .success(let config):
            issues.append(contentsOf: validationIssues(for: config, actionDescriptors: actionDescriptors))
            return ValidationReport(shipfilePath: normalizedPath, issues: issues)
        }
    }

    public func validatedConfiguration(shipfilePath: String, cliOptions: CLIOptions) async throws -> ResolvedConfig {
        guard let contents = try? String(contentsOfFile: shipfilePath, encoding: .utf8) else {
            throw ShipItError.invalidConfiguration(reason: "Cannot read Shipfile at \(shipfilePath).")
        }
        guard let document = try? SchemaValidator.jsonValue(fromYAML: contents, environment: environment) else {
            throw ShipItError.invalidConfiguration(reason: "Cannot parse Shipfile YAML.")
        }
        let fields = SchemaValidator.validate(value: document, against: BuiltInSchemaCatalog.shipfileFields())
        if let error = fields.first(where: { $0.severity == .error }) {
            throw ShipItError.invalidConfiguration(reason: "Invalid Shipfile field at \(error.path).")
        }
        let resolver = ConfigResolver(environment: Environment(env: environment))
        return try await resolver.resolve(shipfileContents: contents, shipfilePath: shipfilePath, cliOptions: cliOptions)
    }

    private func resolvedConfig(from shipfileContents: String, shipfilePath: String) async -> Result<ResolvedConfig, Error> {
        do {
            let resolver = ConfigResolver(environment: Environment(env: environment))
            return .success(try await resolver.resolve(shipfileContents: shipfileContents, shipfilePath: shipfilePath))
        } catch {
            return .failure(error)
        }
    }

    public func validationIssues(
        for resolvedConfig: ResolvedConfig, actionDescriptors: [ActionDescriptor], workflow: String? = nil
    ) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        if let workflow = resolvedConfig.testWorkflow, resolvedConfig.workflows[workflow] == nil {
            issues.append(.init(severity: .error, path: "$.test_workflow", message: "Unknown workflow '\(workflow)'."))
        }
        let builtInNames = Set(actionDescriptors.map(\.name))
        guard builtInNames.count == actionDescriptors.count else {
            return [.init(severity: .error, path: "$", message: "Duplicate action descriptors.")]
        }
        var descriptorsByName = Dictionary(uniqueKeysWithValues: actionDescriptors.map { ($0.name, $0) })

        // Validate custom actions themselves, then inject pseudo-descriptors so
        // workflow steps referencing them aren't flagged as unknown.
        issues.append(
            contentsOf: customActionIssues(
                customActions: resolvedConfig.customActions,
                builtInNames: builtInNames
            ))

        for (compositeName, config) in resolvedConfig.customActions {
            let compositeSchema = CompositeAction.parameterSchema(for: config)
            descriptorsByName[compositeName] = ActionDescriptor(
                name: compositeName,
                description: config.description ?? "Custom composite action.",
                optionSchema: compositeSchema,
                runJSON: { _, _ in
                    ActionResultEnvelope(action: compositeName, status: "success", payload: nil)
                }
            )
        }

        for (workflowName, workflowConfig) in resolvedConfig.workflows.sorted(by: { $0.key < $1.key }) {
            if let workflow, workflow != workflowName { continue }
            let effective = resolvedConfig.overriding(
                buildVariant: workflowConfig.buildVariant, flavor: workflowConfig.flavor, app: workflowConfig.app,
                build: workflowConfig.build, archive: workflowConfig.archive, export: workflowConfig.export,
                codeSigning: workflowConfig.codeSigning)
            for (index, step) in workflowConfig.steps.enumerated() {
                let stepPath = "$.workflows.\(workflowName)[\(index)]"
                if let condition = step.when, !WorkflowTokenResolver.validCondition(condition, allowPending: true) {
                    issues.append(.init(severity: .error, path: stepPath + ".when", message: "Expected a boolean or {{version_changed}}."))
                }
                for artifact in step.artifacts ?? [] {
                    if artifact.name.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) == nil || artifact.paths.isEmpty
                        || artifact.retentionDays.map({ !(1...90).contains($0) }) == true
                    {
                        issues.append(
                            .init(
                                severity: .error, path: stepPath + ".artifacts",
                                message: "Artifact requires a safe name, nonempty paths, and retention_days between 1 and 90."))
                    }
                }

                guard let descriptor = descriptorsByName[step.action] else {
                    issues.append(.init(severity: .error, path: stepPath + ".action", message: "Unknown action '\(step.action)'."))
                    continue
                }

                if let platforms = descriptor.platforms, !platforms.contains(effective.platform) {
                    issues.append(
                        .init(severity: .error, path: stepPath + ".action", message: "Action unavailable on the selected platform."))
                }
                let optionValue = step.options ?? .object([:])
                if !descriptor.optionSchema.isEmpty {
                    if optionValue.objectValue == nil {
                        issues.append(
                            .init(severity: .error, path: stepPath + ".options", message: "Expected an object of workflow options."))
                    } else {
                        issues.append(
                            contentsOf: SchemaValidator.validate(
                                value: .object(["options": optionValue]),
                                against: [
                                    .object("options", description: "Action options.", properties: descriptor.optionSchema)
                                ]
                            ).map {
                                ValidationIssue(
                                    severity: $0.severity, path: $0.path.replacingOccurrences(of: "$.options", with: stepPath + ".options"),
                                    message: $0.message)
                            })
                    }
                }

                issues.append(
                    contentsOf: semanticIssues(
                        workflowName: workflowName,
                        stepIndex: index,
                        step: step,
                        allSteps: workflowConfig.steps,
                        descriptor: descriptor,
                        config: effective
                    ).map {
                        ValidationIssue(severity: $0.severity, path: stepPath + ($0.path == "$" ? "" : $0.path), message: $0.message)
                    })
            }
        }

        issues.append(contentsOf: ascWarningsIfNeeded(config: resolvedConfig))
        return issues
    }

    private func semanticIssues(
        workflowName: String,
        stepIndex: Int,
        step: WorkflowStepConfig,
        allSteps: [WorkflowStepConfig],
        descriptor: ActionDescriptor,
        config: ResolvedConfig
    ) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        if workflowName.isEmpty {
            issues.append(.init(severity: .warning, path: "$", message: "Workflow names should not be empty."))
        }

        let ctx = ActionValidationContext(
            options: step.options?.objectValue ?? [:],
            stepIndex: stepIndex,
            allSteps: allSteps,
            config: config
        )

        for rule in descriptor.validationRules {
            if let issue = rule.evaluate(context: ctx) {
                issues.append(issue)
            }
        }

        return issues
    }

    private func ascWarningsIfNeeded(config: ResolvedConfig) -> [ValidationIssue] {
        let ascActions: Set<String> = ["upload", "testflight", "metadata", "provision", "dsym"]
        let usesASC = config.workflows.values.flatMap { $0.steps }.contains { ascActions.contains($0.action.lowercased()) }
        guard usesASC else { return [] }

        let credentialsPresent = config.ascKeyID != nil && config.ascIssuerID != nil && config.ascPrivateKeyData != nil
        guard !credentialsPresent else { return [] }

        return [
            .init(
                severity: .warning,
                path: "$",
                message:
                    "ASC-backed workflows are configured, but ASC credentials are not fully resolved in the current environment. Validation assumes they may be supplied by CI environment variables."
            )
        ]
    }

    private func customActionIssues(
        customActions: [String: CustomActionConfig],
        builtInNames: Set<String>
    ) -> [ValidationIssue] {
        guard !customActions.isEmpty else { return [] }
        var issues: [ValidationIssue] = []

        // Collision with built-ins.
        for name in customActions.keys.sorted() where builtInNames.contains(name) {
            issues.append(
                .init(
                    severity: .error,
                    path: "$.custom_actions.\(name)",
                    message: "Custom action '\(name)' collides with a built-in action. Rename the custom action."
                ))
        }

        // Cycle detection.
        if let cycle = ActionRegistry.detectCycle(in: customActions) {
            issues.append(
                .init(
                    severity: .error,
                    path: "$.custom_actions",
                    message: "Custom action cycle detected: \(cycle.joined(separator: " -> "))."
                ))
        }

        let compositeNames = Set(customActions.keys)
        for (compositeName, config) in customActions.sorted(by: { $0.key < $1.key }) {
            let declared = Set((config.parameters ?? [:]).keys)
            let pathPrefix = "$.custom_actions.\(compositeName)"

            if config.steps.isEmpty {
                issues.append(
                    .init(
                        severity: .error,
                        path: pathPrefix + ".steps",
                        message: "Custom action '\(compositeName)' must declare at least one step."
                    ))
            }

            for (index, step) in config.steps.enumerated() {
                let stepPath = pathPrefix + ".steps[\(index)]"

                // Referenced action must be a built-in or another composite.
                if !builtInNames.contains(step.action), !compositeNames.contains(step.action) {
                    issues.append(
                        .init(
                            severity: .error,
                            path: stepPath + ".action",
                            message: "Unknown action '\(step.action)' referenced in custom action '\(compositeName)'."
                        ))
                }

                // `{{param.X}}` references must match a declared parameter.
                for ref in parameterReferences(in: step.options) where !declared.contains(ref) {
                    issues.append(
                        .init(
                            severity: .error,
                            path: stepPath + ".options",
                            message:
                                "Custom action '\(compositeName)' references undeclared parameter '\(ref)'. Add it under custom_actions.\(compositeName).parameters."
                        ))
                }
            }
        }

        return issues
    }

    private func parameterReferences(in value: JSONValue?) -> Set<String> {
        guard let value else { return [] }
        var out: Set<String> = []
        collectParameterReferences(in: value, into: &out)
        return out
    }

    private func collectParameterReferences(in value: JSONValue, into out: inout Set<String>) {
        switch value {
        case .string(let s):
            var cursor = s.startIndex
            while let open = s.range(of: "{{param.", range: cursor..<s.endIndex) {
                guard let close = s.range(of: "}}", range: open.upperBound..<s.endIndex) else { break }
                let key = String(s[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty, !key.contains("{{"), !key.contains("}}") {
                    out.insert(key)
                }
                cursor = close.upperBound
            }
        case .array(let arr):
            for item in arr { collectParameterReferences(in: item, into: &out) }
        case .object(let obj):
            for v in obj.values { collectParameterReferences(in: v, into: &out) }
        default:
            break
        }
    }
}
